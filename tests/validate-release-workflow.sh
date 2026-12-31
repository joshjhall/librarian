#!/usr/bin/env bash
# release.yml, checked before a tag is ever pushed (issue #1066).
#
# Only a real vX.Y.Z tag runs that workflow, so a defect in it surfaces after the
# tag is public. For v0.15.0 the validate job ran the whole suite serially under a
# 15-minute cap, was cancelled, and no Release was published (#1064). Checks:
#
#   1. the suite call   release.yml runs `run-all.sh --shard <matrix leg>`, never the
#                       serial entry point, and nothing makes that step optional.
#                       (That the matrix lists exactly run-all.sh's SHARDS is
#                       tests/validate-shards.sh direction 5, not repeated here.)
#   2. the toolchain    every setup step of ci.yml's quality-gates job is in
#                       release.yml's validate job, identical, before the suite. A
#                       missing tool makes its gate SKIP, and the release goes out
#                       without it: v0.24.0 shipped with pytest and typos skipped.
#   3. the caps         every job has one, and a suite cap clears the slowest leg
#                       observed by a margin.
#   4. the publish path the real `run:` bodies are EXECUTED in a tagged sandbox repo
#                       with stub cosign and gh. Plus the wiring no body shows:
#                       publish needs validate, and only a tag push publishes.
#
# Every check is a function that takes workflow files and prints one line per
# problem, so the same code judges the real files and the broken copies below. Each
# broken copy is made from the real release.yml, and the case fails if the edit
# changed nothing.
#
# What this cannot see: GitHub's own evaluation of the file, and real OIDC signing.
# `gh workflow run release.yml --ref <branch>` covers the first (validate only).
#
# Exits 77 (did not run) without git or tar. bash-3.2 clean, no GNU-only regex.

set -euo pipefail

SCRIPT_DIR="$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)"
REPO_ROOT="$(cd "$SCRIPT_DIR/.." && pwd)"
CI_YML="$REPO_ROOT/.github/workflows/ci.yml"
REL_YML="$REPO_ROOT/.github/workflows/release.yml"

for tool in git tar; do
    if ! command -v "$tool" >/dev/null 2>&1; then
        echo "validate-release-workflow: $tool not found, so the publish path cannot run"
        exit 77
    fi
done

# shellcheck source=tests/lib/harness.sh
source "$SCRIPT_DIR/lib/harness.sh"
# shellcheck source=tests/lib/workflow-steps.sh
source "$SCRIPT_DIR/lib/workflow-steps.sh"

test_suite "Release workflow (#1066)"

# Physical path: macOS $TMPDIR is under a symlink (#932).
WORKDIR="$(command mktemp -d)"
WORKDIR="$(cd "$WORKDIR" && command pwd -P)"
trap 'command rm -rf "$WORKDIR"' EXIT

# Git's hook-exported environment, scrubbed so a pre-push run stays hermetic.
GIT_SCRUB=(GIT_DIR GIT_INDEX_FILE GIT_WORK_TREE GIT_COMMON_DIR
    GIT_PREFIX GIT_OBJECT_DIRECTORY GIT_ALTERNATE_OBJECT_DIRECTORIES)

# shellcheck disable=SC2016 # literal GitHub expressions, not shell
{
    SUITE_STEP='Run test suite (shard ${{ matrix.shard }})'
    SUITE_CALL='        run: bash tests/run-all.sh --shard ${{ matrix.shard }}'
    TARBALL_ENV='          TARBALL: ${{ steps.sign.outputs.tarball }}'
    TOKEN_ENV='          GH_TOKEN: ${{ github.token }}'
    REPO_ENV='          GH_REPO: ${{ github.repository }}'
}
VERSION_STEP="Assert VERSION matches the tag"
BUILD_STEP="Build and sign release tarball"
CREATE_STEP="Create release"
CHECKOUT_STEP="Checkout code"
COSIGN_STEP="Install cosign"
PUSH_ONLY="github.event_name == 'push'"

# The whole `on:` block. PUSH_ONLY means "a pushed tag" only while push has no
# trigger but this tag filter: adding `branches:` would publish from a branch.
TRIGGERS='on:
  push:
    tags:
      - "v[0-9]+.[0-9]+.[0-9]+"
  workflow_dispatch:'

# ci.yml setup steps release.yml may lack. agnix is best-effort in CI (ADR 0001):
# its gate may skip there too, so a release without it loses nothing CI guarantees.
EXEMPT_STEPS="Restore cached agnix binary
Install agnix (pinned)"

# Slowest passing shard leg in the runs of docs/verification/shard-balance-e2e-1862.md
# (40-delivery in run 53033365903, before that issue's re-balance). A cap must clear it by
# CAP_MARGIN_PCT, since a slow runner is normal. This is a floor for the cap, not a
# prediction: raise it only when a slower PASSING leg is measured.
SLOWEST_LEG_SECONDS=865
CAP_MARGIN_PCT=25

NL='
'

# --- The checks ---------------------------------------------------------------

# has_line <text> <line> — is <line> one whole line of <text>?
has_line() {
    case "
$1
" in
        *"
$2
"*) return 0 ;;
    esac
    return 1
}

# check_suite_call <release.yml>
check_suite_call() {
    local wf="$1" jobs calls line
    jobs="$(for j in $(job_names "$wf"); do job_block "$wf" "$j"; done)"
    calls="$(command printf '%s\n' "$jobs" | command grep 'run-all\.sh' || true)"
    if [ -z "$calls" ]; then
        echo "no job runs tests/run-all.sh"
    else
        while IFS= read -r line; do
            [ "$line" = "$SUITE_CALL" ] || echo "suite call is not the sharded one: $line"
        done <<<"$calls"
    fi
    has_line "$(step_block "$wf" validate "$SUITE_STEP")" "$SUITE_CALL" ||
        echo "validate has no '$SUITE_STEP' step running the shard"
    [ -z "$(step_key "$wf" validate "$SUITE_STEP" if)" ] || echo "the suite step has an if:"
    [ -z "$(job_key "$wf" validate if)" ] || echo "the validate job has an if:"
    case "$jobs" in
        *continue-on-error:*) echo "continue-on-error is set" ;;
    esac
}

# check_toolchain <ci.yml> <release.yml>
check_toolchain() {
    local ci="$1" rel="$2" ci_steps rel_steps rel_setup step want flags flag seen=0 shared=""
    ci_steps="$(job_steps "$ci" quality-gates)"
    rel_steps="$(job_steps "$rel" validate)"
    if ! has_line "$ci_steps" "$SUITE_STEP"; then
        echo "ci.yml's quality-gates job has no '$SUITE_STEP' step"
        return 0
    fi
    # Only a step BEFORE the suite equips it.
    rel_setup="$(command printf '%s\n' "$rel_steps" |
        command awk -v stop="$SUITE_STEP" '$0 == stop { done = 1 } !done { print }')"
    while IFS= read -r step; do
        [ "$step" != "$SUITE_STEP" ] || break
        if [ "$step" = "(unnamed)" ]; then
            echo "ci.yml has an unnamed setup step, which cannot be compared"
            continue
        fi
        ! has_line "$EXEMPT_STEPS" "$step" || continue
        seen=$((seen + 1))
        want="$(step_block "$ci" quality-gates "$step")"
        if ! has_line "$rel_setup" "$step"; then
            echo "missing before the suite: $step"
            continue
        fi
        shared="$shared$step$NL"
        # The body exactly as written too: step_block drops comments, and one inside
        # a `\` continuation ends the command.
        if [ "$want" != "$(step_block "$rel" validate "$step")" ] ||
            [ "$(step_lines "$ci" quality-gates "$step" | extract_step_body - "$step")" != \
                "$(step_lines "$rel" validate "$step" | extract_step_body - "$step")" ]; then
            echo "differs from ci.yml: $step"
        fi
    done <<<"$ci_steps"
    # A step can read an earlier one's output: with the uv pin resolved after the
    # install, setup-uv gets an empty version and installs a floating one.
    [ "${shared%"$NL"}" = "$(while IFS= read -r step; do
        ! has_line "$shared" "$step" || command printf '%s\n' "$step"
    done <<<"$rel_setup")" ] || echo "the setup steps are not in ci.yml's order"
    [ "$seen" -gt 0 ] || echo "ci.yml yielded no setup steps to compare"

    # The flags that turn a tool-absent SKIP into a failure.
    flags="$(step_block "$ci" quality-gates "$SUITE_STEP" |
        command grep -E '^          LIBRARIAN_[A-Z_]+_REQUIRED:' || true)"
    if [ -z "$flags" ]; then
        echo "ci.yml's suite step sets no LIBRARIAN_*_REQUIRED flag"
        return 0
    fi
    while IFS= read -r flag; do
        has_line "$(step_block "$rel" validate "$SUITE_STEP")" "$flag" ||
            echo "suite step does not set:$(command printf '%s' "$flag" | command tr -s ' ')"
    done <<<"$flags"
}

# check_caps <ci.yml> <release.yml>
check_caps() {
    local ci="$1" rel="$2" wf job cap ci_cap rel_cap
    for wf in "$ci" "$rel"; do
        [ -n "$(job_names "$wf")" ] || echo "$(command basename "$wf"): no jobs found"
        for job in $(job_names "$wf"); do
            cap="$(job_key "$wf" "$job" timeout-minutes)"
            case "$cap" in
                '' | *[!0-9]*) echo "$(command basename "$wf"): $job has no whole-number timeout-minutes" ;;
            esac
        done
    done
    ci_cap="$(job_key "$ci" quality-gates timeout-minutes)"
    rel_cap="$(job_key "$rel" validate timeout-minutes)"
    case "${ci_cap:-x}${rel_cap:-x}" in
        *[!0-9]*) return 0 ;; # reported above
    esac
    for cap in "ci.yml:$ci_cap" "release.yml:$rel_cap"; do
        [ $((${cap#*:} * 60 * 100)) -ge $((SLOWEST_LEG_SECONDS * (100 + CAP_MARGIN_PCT))) ] ||
            echo "${cap%%:*}: suite cap ${cap#*:}m is under the slowest leg (${SLOWEST_LEG_SECONDS}s) + ${CAP_MARGIN_PCT}%"
    done
    [ "$rel_cap" -ge "$ci_cap" ] || echo "release.yml: suite cap ${rel_cap}m is under ci.yml's ${ci_cap}m"
}

# check_publish_wiring <release.yml> — what the executed bodies cannot show.
check_publish_wiring() {
    local wf="$1" job
    [ "$(trigger_block "$wf")" = "$TRIGGERS" ] ||
        echo "the triggers are not exactly a vX.Y.Z tag push and workflow_dispatch"
    [ "$(job_key "$wf" publish needs)" = "validate" ] || echo "publish does not need validate"
    # Exact, because a status function such as always() drops the implicit
    # success() and would publish after a failed validate.
    [ "$(job_key "$wf" publish if)" = "$PUSH_ONLY" ] || echo "publish is not limited to a tag push"
    [ "$(step_key "$wf" validate "$VERSION_STEP" if)" = "$PUSH_ONLY" ] ||
        echo "the VERSION check does not run on exactly a tag push"
    [ "$(step_key "$wf" publish "$BUILD_STEP" id)" = "sign" ] || echo "the build step's id is not 'sign'"
    has_line "$(step_block "$wf" publish "$CREATE_STEP")" "$TARBALL_ENV" ||
        echo "the create step does not take TARBALL from the build step"
    # run_body supplies these itself, and stubs what the first two steps provide,
    # so a publish job that lost one would still pass the executed check.
    has_line "$(step_block "$wf" publish "$CREATE_STEP")" "$TOKEN_ENV" || echo "the create step has no GH_TOKEN"
    has_line "$(step_block "$wf" publish "$CREATE_STEP")" "$REPO_ENV" || echo "the create step has no GH_REPO"
    [ "$(job_steps "$wf" publish)" = "$CHECKOUT_STEP$NL$COSIGN_STEP$NL$BUILD_STEP$NL$CREATE_STEP" ] ||
        echo "publish's steps are not checkout, cosign, build, create"
    case "$(step_key "$wf" publish "$CHECKOUT_STEP" uses)" in
        actions/checkout@*) ;;
        *) echo "publish does not check out the tag" ;;
    esac
    has_line "$(step_block "$wf" publish "$CHECKOUT_STEP")" "          fetch-tags: true" ||
        echo "publish's checkout does not fetch tags"
    case "$(step_key "$wf" publish "$COSIGN_STEP" uses)" in
        sigstore/cosign-installer@*) ;;
        *) echo "publish does not install cosign" ;;
    esac
    # run_body runs a body whatever its step's if: says.
    [ -z "$(job_block "$wf" publish | command grep -E '^      [- ] if:' || true)" ] ||
        echo "a publish step has an if:"
    has_line "$(job_block "$wf" publish)" "      id-token: write" || echo "publish cannot mint an OIDC token"
    has_line "$(job_block "$wf" publish)" "      contents: write" || echo "publish cannot create a release"
    for job in $(job_names "$wf"); do
        [ "$job" != publish ] || continue
        # Exact: a job with no block of its own inherits the workflow's or the
        # repository's default, which can be write.
        [ "$(job_key_block "$wf" "$job" permissions)" = "    permissions:${NL}      contents: read" ] ||
            echo "$job's permissions are not exactly contents: read"
    done
}

# make_release_repo — a repo tagged v1.2.3, with the real bin/, in $SB/repo, and
# stub cosign and gh in $SB/stub. Sets SB.
#
# One `&&` chain, because callers put this left of `||`, which turns `set -e` off
# inside it. If any step fails nothing after it runs: carrying on would commit and
# tag v1.2.3 in whatever repo encloses the current directory.
make_release_repo() {
    SB="$(command mktemp -d "$WORKDIR/rel.XXXXXX")" || return 1
    (
        unset "${GIT_SCRUB[@]}"
        export GIT_CONFIG_GLOBAL=/dev/null GIT_CONFIG_SYSTEM=/dev/null
        command mkdir -p "$SB/repo" "$SB/stub" "$SB/tmp" &&
            cd "$SB/repo" &&
            command cp -R "$REPO_ROOT/bin" bin &&
            command printf '1.2.3\n' >VERSION &&
            command printf '# Changelog\n\n## [1.2.3] - 2026-01-02\n\n- the 1.2.3 note\n\n## [1.2.2] - 2026-01-01\n\n- an older note\n' \
                >CHANGELOG.md &&
            git init -q . &&
            git add -A &&
            git -c user.name=t -c user.email=t@example.invalid commit -q -m init &&
            git tag v1.2.3
    ) >"$SB/git.log" 2>&1 || {
        command cat "$SB/git.log" >&2
        return 1
    }
    # Writes the bundle where --bundle says, as cosign 3 does.
    command cat >"$SB/stub/cosign" <<'STUB'
#!/usr/bin/env bash
printf '%s\n' "$@" >"$SB/cosign.args"
[ "${COSIGN_RC:-0}" -eq 0 ] || exit "$COSIGN_RC"
while [ "$#" -gt 0 ]; do
    if [ "$1" = --bundle ]; then echo bundle >"$2"; fi
    shift
done
STUB
    # Like gh, refuses an asset that is not on disk. Keeps the notes: the step
    # deletes its own copy on exit.
    command cat >"$SB/stub/gh" <<'STUB'
#!/usr/bin/env bash
printf '%s\n' "$@" >"$SB/gh.args"
[ "$1 $2" = "release create" ] || exit 9
shift 3
while [ "$#" -gt 0 ]; do
    case "$1" in
        --notes-file) cp "$2" "$SB/notes" || exit 1; shift ;;
        --title) shift ;;
        -*) ;;
        *) [ -s "$1" ] || { echo "no such asset: $1" >&2; exit 1; } ;;
    esac
    shift
done
STUB
    command chmod +x "$SB/stub/cosign" "$SB/stub/gh"
}

# run_body <release.yml> <job> <step> [VAR=value...] — run the step's real body as
# the runner does: `bash -e`, umask 0002, in the checkout. Sets RC and OUT. An
# absent body is RC 99, never an empty script that succeeds. No sandbox is RC 98.
run_body() {
    local wf="$1" job="$2" step="$3" body
    shift 3
    step_lines "$wf" "$job" "$step" >"$SB/step.yml"
    body="$(extract_step_body "$SB/step.yml" "$step")"
    if [ -z "$body" ]; then
        RC=99 OUT="no run: body for '$step'"
        return 0
    fi
    command printf '%s\n' "$body" >"$SB/step.sh"
    RC=0
    OUT="$(
        cd "$SB/repo" || exit 98
        umask 0002
        unset "${GIT_SCRUB[@]}"
        command env -uBASH_ENV SB="$SB" PATH="$SB/stub:$PATH" TMPDIR="$SB/tmp" \
            GIT_CONFIG_GLOBAL=/dev/null GIT_CONFIG_SYSTEM=/dev/null \
            GITHUB_REF_NAME=v1.2.3 GITHUB_OUTPUT="$SB/output" GH_REPO=o/r GH_TOKEN=stub \
            "$@" bash -e "$SB/step.sh" 2>&1
    )" || RC=$?
}

# check_args <tool> <want> — report the stub <tool>'s arguments, unless they are
# exactly <want>. Whole, because a lost --yes or an added --draft breaks a release
# as surely as a wrong asset. The notes path is random, so it reads as NOTES.
check_args() {
    local got
    got="$(command awk 'prev == "--notes-file" { $0 = "NOTES" } { printf "%s%s", sep, $0; sep = " "; prev = $0 }' \
        "$SB/$1.args" 2>/dev/null || true)"
    [ "$got" = "$2" ] || echo "$1 ran with: $got"
}

# check_publish_run <release.yml> — build, sign and create, for tag v1.2.3.
check_publish_run() {
    local wf="$1" tb="librarian-1.2.3.tar.gz" entries stray out
    make_release_repo || {
        echo "could not build the sandbox repo"
        return 0
    }
    run_body "$wf" publish "$BUILD_STEP"
    if [ "$RC" -ne 0 ]; then
        echo "the build step failed ($RC): $OUT"
        return 0
    fi
    out="$(command sed -n 's/^tarball=//p' "$SB/output" 2>/dev/null || true)"
    [ "$out" = "$tb" ] || echo "the tarball output is '$out', not $tb"
    if [ ! -s "$SB/repo/$tb" ]; then
        echo "no tarball named $tb"
    else
        entries="$(command tar -tzf "$SB/repo/$tb")"
        stray="$(command printf '%s\n' "$entries" | command grep -v '^librarian-1\.2\.3/' || true)"
        [ -z "$stray" ] || echo "entries outside librarian-1.2.3/: $(command printf '%s' "$stray" | command tr '\n' ' ')"
        [ "$(command tar -xzOf "$SB/repo/$tb" librarian-1.2.3/VERSION 2>/dev/null || true)" = "1.2.3" ] ||
            echo "the tarball has no librarian-1.2.3/VERSION reading 1.2.3"
    fi
    check_args cosign "sign-blob --yes $tb --bundle $tb.sigstore.json"
    [ -s "$SB/repo/$tb.sigstore.json" ] || echo "no bundle named $tb.sigstore.json"

    # The step output feeds TARBALL, as check_publish_wiring confirms.
    run_body "$wf" publish "$CREATE_STEP" "TARBALL=$out"
    [ "$RC" -eq 0 ] || echo "the create step failed ($RC): $OUT"
    check_args gh "release create v1.2.3 --title Release v1.2.3 --notes-file NOTES $tb $tb.sigstore.json"
    case "$(command cat "$SB/notes" 2>/dev/null || true)" in
        *"an older note"*) echo "the notes include another version" ;;
        *"the 1.2.3 note"*) ;;
        *) echo "the notes lack the CHANGELOG section" ;;
    esac
}

# --- Broken copies ------------------------------------------------------------

# broken <old> <new> [<file>] — a copy of <file> (default release.yml) with the
# first <old> replaced. Sets BROKEN, and fails the case when <file> lacks <old>: an unchanged
# copy would test nothing. Prefix and suffix are cut by hand because
# ${v/old/new} treats quotes and `&` in <new> differently across bash versions.
broken() {
    local src file="${3:-$REL_YML}"
    src="$(command cat "$file")"
    BROKEN="$WORKDIR/broken.yml"
    case "$src" in
        *"$1"*) ;;
        *)
            assert_equals "present" "absent" "$(command basename "$file") contains the text this case edits: $1"
            command printf '%s\n' "$src" >"$BROKEN"
            return 0
            ;;
    esac
    command printf '%s\n' "${src%%"$1"*}$2${src#*"$1"}" >"$BROKEN"
}

# --- Cases --------------------------------------------------------------------

test_suite_call() {
    assert_equals "" "$(check_suite_call "$REL_YML")" "release.yml runs the suite one shard per leg"
}

# shellcheck disable=SC2016 # literal GitHub expressions, not shell
test_suite_call_negatives() {
    # The #1064 shape: the matrix is still there, the call ignores it.
    broken 'run-all.sh --shard ${{ matrix.shard }}' 'run-all.sh'
    assert_contains "$(check_suite_call "$BROKEN")" "not the sharded one" "a serial call is reported"

    broken "$SUITE_CALL" "        run: 'true'"
    assert_contains "$(check_suite_call "$BROKEN")" "no job runs" "a workflow that never runs the suite is reported"

    broken "      - name: $SUITE_STEP$NL" "      - name: $SUITE_STEP$NL        if: false$NL"
    assert_contains "$(check_suite_call "$BROKEN")" "suite step has an if:" "a conditional suite step is reported"

    broken "      - name: $SUITE_STEP$NL" "      - name: $SUITE_STEP$NL        continue-on-error: true$NL"
    assert_contains "$(check_suite_call "$BROKEN")" "continue-on-error" "a suite step that may fail is reported"

    broken "$NL  validate:$NL" "$NL  validate:$NL    if: false$NL"
    assert_equals "the validate job has an if:" "$(check_suite_call "$BROKEN")" "a conditional validate job is reported"

    broken "      - name: $SUITE_STEP$NL" "      - name: Something else$NL"
    assert_equals "validate has no '$SUITE_STEP' step running the shard" "$(check_suite_call "$BROKEN")" \
        "a renamed suite step is reported"
}

test_toolchain() {
    local step
    assert_equals "" "$(check_toolchain "$CI_YML" "$REL_YML")" "release.yml has ci.yml's toolchain"
    # An exemption that no longer names a step would silently exempt nothing, or a
    # future step of that name.
    while IFS= read -r step; do
        assert_true "has_line \"\$(job_steps \"\$CI_YML\" quality-gates)\" '$step'" "the exempt step exists in ci.yml: $step"
    done <<<"$EXEMPT_STEPS"
}

test_toolchain_negatives() {
    local out
    broken "      - name: Install typos$NL" "      - name: Not typos$NL"
    assert_equals "missing before the suite: Install typos" "$(check_toolchain "$CI_YML" "$BROKEN")" \
        "a missing install step is reported"

    broken 'uv_version="$(bash bin/python-test-pin.sh uv)"' 'uv_version="0.0.1"'
    assert_equals "differs from ci.yml: Resolve uv pin" "$(check_toolchain "$CI_YML" "$BROKEN")" \
        "a step that drifted from ci.yml is reported"

    broken 'uv_version="$(bash bin/python-test-pin.sh uv)"' "# only a comment$NL"'          uv_version="$(bash bin/python-test-pin.sh uv)"'
    assert_equals "differs from ci.yml: Resolve uv pin" "$(check_toolchain "$CI_YML" "$BROKEN")" \
        "a comment added inside a setup script is reported"

    # Only a `with:` key differs, so the run: bodies still match.
    broken 'version: ${{ steps.uv-pin.outputs.version }}' 'version: latest'
    assert_equals "differs from ci.yml: Install uv" "$(check_toolchain "$CI_YML" "$BROKEN")" \
        "a drifted action input is reported"

    broken "          LIBRARIAN_PYTEST_REQUIRED: \"1\"$NL" ""
    assert_equals 'suite step does not set: LIBRARIAN_PYTEST_REQUIRED: "1"' "$(check_toolchain "$CI_YML" "$BROKEN")" \
        "a dropped REQUIRED flag is reported"

    # Installed, but only after the suite has already skipped its gate.
    local block
    block="$(step_block "$REL_YML" validate "Install uv")"
    broken "      - name: Install uv$NL" "      - name: Was uv$NL"
    # Not `-v`: BSD awk rejects a newline in a -v value.
    BLOCK="$block" command awk '
        /^      - name: Assert VERSION/ { print ENVIRON["BLOCK"] }
        { print }' "$BROKEN" >"$BROKEN.late"
    out="$(check_toolchain "$CI_YML" "$BROKEN.late")"
    assert_true "has_line \"\$(job_steps \"\$BROKEN.late\" validate)\" 'Install uv'" "the fixture still installs uv"
    assert_equals "missing before the suite: Install uv" "$out" "an install after the suite is reported"

    # Same steps, but the pin is resolved after the install that reads it.
    command awk '
        /^      - / { held = ($0 == "      - name: Resolve uv pin") }
        held { buf = buf $0 "\n"; next }
        $0 == "      - name: Install typos" { printf "%s", buf }
        { print }' "$REL_YML" >"$BROKEN.order"
    assert_equals "the setup steps are not in ci.yml's order" "$(check_toolchain "$CI_YML" "$BROKEN.order")" \
        "a reordered setup step is reported"
}

# ci.yml is the reference, so a ci.yml that yields nothing to compare must not pass.
test_toolchain_reference_negatives() {
    local gates="$NL  quality-gates:$NL" broken_ci="$WORKDIR/broken-ci.yml"

    broken "      - name: Resolve uv pin$NL" "      - run: 'true'$NL      - name: Resolve uv pin$NL" "$CI_YML"
    assert_equals "ci.yml has an unnamed setup step, which cannot be compared" \
        "$(check_toolchain "$BROKEN" "$REL_YML")" "an unnamed ci.yml step is reported"

    broken "$gates" "$NL  other-gates:$NL" "$CI_YML"
    assert_equals "ci.yml's quality-gates job has no '$SUITE_STEP' step" \
        "$(check_toolchain "$BROKEN" "$REL_YML")" "a ci.yml without the job is reported"

    command awk -v job="  quality-gates:" -v step="      - name: $SUITE_STEP" '
        { print }
        $0 == job { injob = 1 }
        injob && $0 == "    steps:" { print step; injob = 0 }' "$CI_YML" >"$broken_ci"
    assert_equals "ci.yml yielded no setup steps to compare" \
        "$(check_toolchain "$broken_ci" "$REL_YML")" "a ci.yml with no setup steps is reported"

    command grep -v 'LIBRARIAN_[A-Z_]*_REQUIRED:' "$CI_YML" >"$broken_ci"
    assert_equals "ci.yml's suite step sets no LIBRARIAN_*_REQUIRED flag" \
        "$(check_toolchain "$broken_ci" "$REL_YML")" "a ci.yml with no REQUIRED flag is reported"
}

test_caps() {
    assert_equals "" "$(check_caps "$CI_YML" "$REL_YML")" "every job is capped, and the suite caps are reachable"
}

test_caps_negatives() {
    local out
    broken "    timeout-minutes: 20$NL" "    timeout-minutes: 15$NL"
    out="$(check_caps "$CI_YML" "$BROKEN")"
    assert_contains "$out" "suite cap 15m is under the slowest leg" "the 15-minute cap of #1064 is reported"
    assert_contains "$out" "under ci.yml's 20m" "a release cap below CI's is reported"

    broken "    timeout-minutes: 10$NL" ""
    assert_equals "broken.yml: publish has no whole-number timeout-minutes" "$(check_caps "$CI_YML" "$BROKEN")" \
        "a job without a cap is reported"

    broken "${NL}jobs:$NL" "${NL}job:$NL"
    assert_equals "broken.yml: no jobs found" "$(check_caps "$CI_YML" "$BROKEN")" "a file with no readable job is reported"
}

test_publish_wiring() {
    assert_equals "" "$(check_publish_wiring "$REL_YML")" "publish is gated on validate and on a tag push"
}

# shellcheck disable=SC2016 # literal GitHub expressions, not shell
test_publish_wiring_negatives() {
    broken "    needs: validate$NL" ""
    assert_equals "publish does not need validate" "$(check_publish_wiring "$BROKEN")" "a dropped needs: is reported"

    broken "$NL    if: $PUSH_ONLY" "$NL    if: always() && $PUSH_ONLY"
    assert_equals "publish is not limited to a tag push" "$(check_publish_wiring "$BROKEN")" "always() on publish is reported"

    broken "$NL    if: $PUSH_ONLY" ""
    assert_equals "publish is not limited to a tag push" "$(check_publish_wiring "$BROKEN")" \
        "a publish job that a dry run would start is reported"

    broken "        if: $PUSH_ONLY$NL" "        if: false$NL"
    assert_contains "$(check_publish_wiring "$BROKEN")" "VERSION check" "a disabled VERSION check is reported"

    broken "        id: sign$NL" ""
    assert_contains "$(check_publish_wiring "$BROKEN")" "id is not 'sign'" "a lost step id is reported"

    broken "$TARBALL_ENV" '          TARBALL: ${{ steps.build.outputs.tarball }}'
    assert_contains "$(check_publish_wiring "$BROKEN")" "does not take TARBALL" "a rewired TARBALL is reported"

    broken "$TOKEN_ENV$NL" ""
    assert_equals "the create step has no GH_TOKEN" "$(check_publish_wiring "$BROKEN")" "a lost GH_TOKEN is reported"

    broken "$REPO_ENV$NL" ""
    assert_equals "the create step has no GH_REPO" "$(check_publish_wiring "$BROKEN")" "a lost GH_REPO is reported"

    broken "      - name: $COSIGN_STEP$NL" "      - name: Not cosign$NL"
    assert_contains "$(check_publish_wiring "$BROKEN")" "steps are not checkout, cosign, build, create" \
        "a lost cosign step is reported"

    broken "uses: sigstore/cosign-installer@" "uses: other/action@"
    assert_equals "publish does not install cosign" "$(check_publish_wiring "$BROKEN")" "another action in its place is reported"

    # The first checkout in the file is validate's, so edit from publish: on.
    command awk '
        /^  publish:/ { pub = 1 }
        pub { sub(/actions\/checkout@/, "other/checkout@") }
        { print }' "$REL_YML" >"$BROKEN"
    assert_equals "publish does not check out the tag" "$(check_publish_wiring "$BROKEN")" "a lost checkout is reported"

    broken "          fetch-tags: true$NL" ""
    assert_equals "publish's checkout does not fetch tags" "$(check_publish_wiring "$BROKEN")" "a lost fetch-tags is reported"

    broken "      id-token: write$NL" ""
    assert_contains "$(check_publish_wiring "$BROKEN")" "OIDC" "a lost id-token permission is reported"

    broken "      contents: write$NL" ""
    assert_equals "publish cannot create a release" "$(check_publish_wiring "$BROKEN")" "a lost contents permission is reported"

    # The job that runs the tree's own code must not hold a write token.
    local perms="validate's permissions are not exactly contents: read"
    broken "      contents: read$NL" "      contents: write$NL"
    assert_equals "$perms" "$(check_publish_wiring "$BROKEN")" "a write token in validate is reported"

    broken "    permissions:$NL      contents: read$NL" ""
    assert_equals "$perms" "$(check_publish_wiring "$BROKEN")" "a validate job on the default token is reported"

    local step
    for step in "$BUILD_STEP" "$CREATE_STEP"; do
        broken "      - name: $step$NL" "      - name: $step$NL        if: false$NL"
        assert_equals "a publish step has an if:" "$(check_publish_wiring "$BROKEN")" "a conditional step is reported: $step"
    done

    local triggers="the triggers are not exactly a vX.Y.Z tag push and workflow_dispatch"
    broken "$NL  push:$NL" "$NL  push:$NL    branches: [main]$NL"
    assert_equals "$triggers" "$(check_publish_wiring "$BROKEN")" "a branch push that would publish is reported"

    broken "$NL  workflow_dispatch:$NL" "$NL"
    assert_equals "$triggers" "$(check_publish_wiring "$BROKEN")" "a lost dry-run trigger is reported"
}

test_publish_run() {
    assert_equals "" "$(check_publish_run "$REL_YML")" "the publish steps sign and upload librarian-1.2.3.tar.gz and its bundle"
}

# shellcheck disable=SC2016 # literal workflow text, not shell
test_publish_run_negatives() {
    local tb="librarian-1.2.3.tar.gz" gh="gh ran with: release create v1.2.3 --title Release v1.2.3 --notes-file NOTES"
    broken 'tarball="librarian-${version}.tar.gz"' 'tarball="librarian-v${version}.tar.gz"'
    assert_contains "$(check_publish_run "$BROKEN")" "no tarball named" "a renamed tarball is reported"

    broken '--prefix="librarian-${version}/"' '--prefix="librarian/"'
    assert_contains "$(check_publish_run "$BROKEN")" "entries outside librarian-1.2.3/" "a prefix without the version is reported"

    broken '"$TARBALL" "${TARBALL}.sigstore.json"' '"$TARBALL"'
    assert_equals "$gh $tb" "$(check_publish_run "$BROKEN")" \
        "a release without the bundle is reported"

    broken '"$TARBALL" "${TARBALL}.sigstore.json"' '"${TARBALL}.sigstore.json"'
    assert_equals "$gh $tb.sigstore.json" "$(check_publish_run "$BROKEN")" \
        "a release without the tarball is reported"

    # The v0.4.0 failure: the bundle never reaches the path gh is given.
    broken '--bundle "${tarball}.sigstore.json"' '--bundle "${tarball}.sig"'
    assert_contains "$(check_publish_run "$BROKEN")" "no bundle named" "a bundle written elsewhere is reported"

    broken 'echo "tarball=$tarball"' 'echo "tarball=other.tar.gz"'
    assert_contains "$(check_publish_run "$BROKEN")" "the tarball output is 'other.tar.gz'" "a wrong step output is reported"

    broken '-o "$tarball" "$GITHUB_REF_NAME"' '-o "$tarball" "$GITHUB_REF_NAME" bin'
    assert_equals "the tarball has no librarian-1.2.3/VERSION reading 1.2.3" "$(check_publish_run "$BROKEN")" \
        "a partial archive is reported"

    broken 'sign-blob --yes "$tarball"' 'sign-blob --yes VERSION'
    assert_equals "cosign ran with: sign-blob --yes VERSION --bundle $tb.sigstore.json" "$(check_publish_run "$BROKEN")" \
        "signing another file is reported"

    # Without it cosign waits for a confirmation no one can give.
    broken 'sign-blob --yes "$tarball"' 'sign-blob "$tarball"'
    assert_equals "cosign ran with: sign-blob $tb --bundle $tb.sigstore.json" "$(check_publish_run "$BROKEN")" \
        "a lost --yes is reported"

    broken 'gh release create "$GITHUB_REF_NAME"' 'gh release create "v9.9.9"'
    assert_equals "gh ran with: release create v9.9.9 ${gh#*v1.2.3 } $tb $tb.sigstore.json" "$(check_publish_run "$BROKEN")" \
        "a release for another tag is reported"

    broken '--title "Release $GITHUB_REF_NAME"' '--draft --title "Release $GITHUB_REF_NAME"'
    assert_equals "gh ran with: release create v1.2.3 --draft ${gh#*v1.2.3 } $tb $tb.sigstore.json" \
        "$(check_publish_run "$BROKEN")" "a release left as a draft is reported"

    broken 'generate-release-notes.sh "$version"' 'generate-release-notes.sh "1.2.2"'
    assert_equals "the notes include another version" "$(check_publish_run "$BROKEN")" "another version's notes are reported"

    broken 'bash bin/generate-release-notes.sh "$version"' 'true'
    assert_equals "the notes lack the CHANGELOG section" "$(check_publish_run "$BROKEN")" "empty notes are reported"

    broken '"$TARBALL" "${TARBALL}.sigstore.json"' '"$TARBALL" "${TARBALL}.sigstore.json" absent.txt'
    assert_contains "$(check_publish_run "$BROKEN")" "the create step failed (1): no such asset: absent.txt" \
        "a failed create step is reported"

    broken "      - name: $CREATE_STEP$NL" "      - name: Publish it$NL"
    assert_contains "$(check_publish_run "$BROKEN")" "no run: body for 'Create release'" "a renamed step is reported, not skipped"

    # A comment inside a continuation ends the command, so --bundle never reaches
    # cosign. Only a body run exactly as written shows it.
    broken 'cosign sign-blob --yes "$tarball" \'"$NL" 'cosign sign-blob --yes "$tarball" \'"$NL            # a comment$NL"
    assert_contains "$(check_publish_run "$BROKEN")" "the build step failed" "a comment inside a continuation is reported"
}

# Run in a repo standing in for the caller's checkout, with $WORKDIR inside it, so
# git would find that repo from the current directory and from the sandbox.
test_sandbox_fails_closed() {
    local here="$WORKDIR/caller" stub rc
    command mkdir -p "$here" "$WORKDIR/no-repo" "$WORKDIR/fail-mkdir" "$WORKDIR/fail-git"
    # mkdir makes nothing, so `cd` is what fails. git fails at init only.
    command printf '#!/usr/bin/env bash\nexit 0\n' >"$WORKDIR/fail-mkdir/mkdir"
    command printf '#!/usr/bin/env bash\n[ "$1" != init ] || exit 1\nexec "%s" "$@"\n' "$(command -v git)" >"$WORKDIR/fail-git/git"
    command chmod +x "$WORKDIR/fail-mkdir/mkdir" "$WORKDIR/fail-git/git"
    (
        cd "$here" && unset "${GIT_SCRUB[@]}" && git init -q . &&
            git -c user.name=t -c user.email=t@example.invalid commit -q --allow-empty -m base
    ) || return 1
    for stub in fail-mkdir fail-git; do
        rc=0
        (
            cd "$here" || exit 0
            PATH="$WORKDIR/$stub:$PATH"
            WORKDIR="$here"
            make_release_repo || exit 1
        ) >/dev/null 2>&1 || rc=$?
        assert_exit 1 "$rc" "$stub: a sandbox that cannot be made is an error"
        assert_equals "base" "$(cd "$here" && unset "${GIT_SCRUB[@]}" && git log --format=%s && git tag)" \
            "$stub: the caller's repo gets no commit and no tag"
    done

    SB="$WORKDIR/no-repo"
    run_body "$REL_YML" validate "$VERSION_STEP" 2>/dev/null
    assert_exit 98 "$RC" "a body never runs outside the sandbox repo"
}

test_failed_signing_stops_the_release() {
    make_release_repo || return 1
    run_body "$REL_YML" publish "$BUILD_STEP" COSIGN_RC=7
    assert_exit 7 "$RC" "a cosign failure fails the step"
    assert_true "[ -s '$SB/cosign.args' ]" "and it was cosign that failed"
    assert_true "[ ! -s '$SB/output' ]" "and no tarball is handed to the create step"
}

test_version_check() {
    make_release_repo || return 1
    run_body "$REL_YML" validate "$VERSION_STEP"
    assert_exit 0 "$RC" "a tag that matches VERSION passes: $OUT"
    run_body "$REL_YML" validate "$VERSION_STEP" GITHUB_REF_NAME=v1.2.4
    assert_exit 1 "$RC" "a tag that does not match VERSION fails"
    assert_contains "$OUT" "does not match VERSION (1.2.3)" "and says so"
}

run_test test_suite_call "AC1: release.yml runs the suite the way ci.yml does"
run_test test_suite_call_negatives "AC2: a serial, missing, conditional or non-fatal suite call is reported"
run_test test_toolchain "release.yml's validate job has ci.yml's setup steps and REQUIRED flags"
run_test test_toolchain_negatives "a missing, drifted or late setup step, or a dropped flag, is reported"
run_test test_toolchain_reference_negatives "a ci.yml that gives nothing to compare is reported"
run_test test_caps "AC3: every job is capped and the suite caps clear the slowest leg"
run_test test_caps_negatives "AC3: an unreachable or absent cap is reported"
run_test test_publish_wiring "AC4: publish needs validate and runs only for a tag push"
run_test test_publish_wiring_negatives "AC4: each piece of publish wiring is reported when lost"
run_test test_publish_run "AC4: the real publish steps produce and upload both assets"
run_test test_publish_run_negatives "AC4: a wrong name, prefix, bundle or asset list is reported"
run_test test_sandbox_fails_closed "a missing sandbox never falls back to the caller's directory"
run_test test_failed_signing_stops_the_release "a failed signing fails the build step"
run_test test_version_check "the VERSION check compares the tag with VERSION"

generate_report
