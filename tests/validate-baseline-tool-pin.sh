#!/usr/bin/env bash
# Gate: bin/baseline-tool-pin.sh, and the CI installs that read it (#1289).
#
# CI used to install no rumdl, so `Markdown lint (.claude/memory/)` exited 77 and
# rendered `[SKIP]` on every leg. A rumdl bump could then break every local
# pre-push while main stayed green. ci.yml and release.yml now install the
# repo-baseline pin, verified against templates/core/tools.sha256, through this
# one reader.
#
# Two halves:
#   1. The reader's contract. It must fail LOUD, because an empty answer degrades
#      the caller to an unpinned or unverified download. Each refusal is pinned by
#      exit code AND message, so a refusal that prints nothing cannot pass.
#   2. The workflows' wiring. They run only in CI, so what is checkable here is
#      their content: each resolves the pin through the reader with an explicit
#      `|| exit 1` and verifies the sha before extracting. Definitions use
#      assert_file_defines (#830), so the prose comments that quote these lines
#      can never satisfy the assertion.
#
# The rumdl step's BEHAVIOR (download, verify, refuse on a bad hash) was exercised
# by hand when it landed, since it needs the network. The lefthook (#1708) and
# typos (#1674) steps are executed here instead, with stubs for curl and sudo.

set -euo pipefail

SCRIPT_DIR="$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)"
REPO_ROOT="$(cd "$SCRIPT_DIR/.." && pwd)"

# shellcheck source=tests/lib/harness.sh
source "$SCRIPT_DIR/lib/harness.sh"

test_suite "baseline tool-pin reader + CI rumdl + lefthook + typos installs (#1289, #1708, #1674)"

READER="$REPO_ROOT/bin/baseline-tool-pin.sh"
CI_YML="$REPO_ROOT/.github/workflows/ci.yml"
REL_YML="$REPO_ROOT/.github/workflows/release.yml"
GOOD_SHA="0123456789abcdef0123456789abcdef0123456789abcdef0123456789abcdef"

WORK="$(command mktemp -d)" || exit 2
trap 'command rm -rf "$WORK"' EXIT

command printf '# comment\nalpha=1.2.3\nbeta=0.1.0-alpha.33\nbad=1.2\nempty=\ndup=1.0.0\ndup=2.0.0\n' >"$WORK/versions"
command printf '# comment\nalpha-x86_64 %s\nshort-x86_64 abc123\nupper-x86_64 %s\ndup-x86_64 %s\ndup-x86_64 %s\n' \
    "$GOOD_SHA" "0123456789ABCDEF0123456789ABCDEF0123456789ABCDEF0123456789ABCDEF" \
    "$GOOD_SHA" "$GOOD_SHA" >"$WORK/sha"

# run_reader <args...>: runs the reader on the fixtures and sets OUT, ERR and RC.
# The status is absorbed explicitly because the harness turns on `set -e`.
run_reader() {
    RC=0
    OUT="$(BASELINE_TOOL_VERSIONS="$WORK/versions" BASELINE_TOOL_SHA256="$WORK/sha" \
        bash "$READER" "$@" 2>"$WORK/err")" || RC=$?
    ERR="$(command cat "$WORK/err")"
}

test_version_happy_path() {
    run_reader version alpha
    assert_exit 0 "$RC" "a well-formed version resolves"
    assert_equals "1.2.3" "$OUT" "prints the bare version"

    run_reader version beta
    assert_exit 0 "$RC" "a pre-release version resolves"
    assert_equals "0.1.0-alpha.33" "$OUT" "prints the pre-release version intact"
}

test_sha256_happy_path() {
    run_reader sha256 alpha-x86_64
    assert_exit 0 "$RC" "a well-formed sha resolves"
    assert_equals "$GOOD_SHA" "$OUT" "prints the bare sha"
}

test_missing_key_fails_loud() {
    run_reader version gamma
    assert_exit 1 "$RC" "a missing version key fails"
    assert_output_empty "$OUT" "nothing on stdout for a missing key"
    assert_contains "$ERR" "no version entry for gamma" "names the missing key"

    run_reader sha256 alpha-aarch64
    assert_exit 1 "$RC" "a missing sha key fails"
    assert_contains "$ERR" "no sha256 entry for alpha-aarch64" "names the missing sha key"

    # An empty value is a missing pin, not a pin to the empty string.
    run_reader version empty
    assert_exit 1 "$RC" "an empty value fails"
    assert_contains "$ERR" "no version entry for empty" "an empty value reads as missing"
}

test_duplicate_key_fails_loud() {
    # Two rows for one key must refuse, never pick one. Even IDENTICAL sha rows
    # refuse: the reader cannot tell a harmless repeat from a half-done bump.
    run_reader version dup
    assert_exit 1 "$RC" "a duplicated version key fails"
    assert_output_empty "$OUT" "nothing on stdout for a duplicated key"
    assert_contains "$ERR" "duplicate version entry for dup" "names the duplicated key"

    run_reader sha256 dup-x86_64
    assert_exit 1 "$RC" "a duplicated sha key fails"
    assert_contains "$ERR" "duplicate sha256 entry for dup-x86_64" "names the duplicated sha key"
}

test_key_is_literal_not_a_pattern() {
    # The tool name is never a regex, so `alp.a` must not match `alpha`.
    run_reader version 'alp.a'
    assert_exit 1 "$RC" "a regex-shaped key matches nothing"
}

test_malformed_values_fail_loud() {
    run_reader version bad
    assert_exit 1 "$RC" "a non-X.Y.Z version fails"
    assert_contains "$ERR" "malformed: 1.2" "names the malformed version"

    run_reader sha256 short-x86_64
    assert_exit 1 "$RC" "a short sha fails"
    assert_contains "$ERR" "malformed: abc123" "names the malformed sha"

    # Policy, not necessity: `sha256sum -c` accepts an uppercase digest (measured,
    # GNU coreutils). Pins stay canonical lowercase, matching sha256sum output
    # and upstream sidecars, so the shape check enforces one spelling.
    run_reader sha256 upper-x86_64
    assert_exit 1 "$RC" "an uppercase sha fails"
    assert_contains "$ERR" "malformed: 0123456789ABCDEF" \
        "the uppercase refusal comes from the shape check, not another path"
}

test_missing_file_fails_loud() {
    RC=0
    OUT="$(BASELINE_TOOL_VERSIONS="$WORK/absent" bash "$READER" version alpha 2>"$WORK/err")" || RC=$?
    ERR="$(command cat "$WORK/err")"
    assert_exit 1 "$RC" "a missing versions file fails"
    assert_contains "$ERR" "$WORK/absent not found" "names the missing file"

    # The sha256 verb has its own require_file call; without it awk would still
    # fail non-zero, but the actionable "not found" message would be lost.
    RC=0
    OUT="$(BASELINE_TOOL_SHA256="$WORK/absent.sha" bash "$READER" sha256 alpha-x86_64 2>"$WORK/err")" || RC=$?
    ERR="$(command cat "$WORK/err")"
    assert_exit 1 "$RC" "a missing sha256 file fails"
    assert_contains "$ERR" "$WORK/absent.sha not found" "names the missing sha256 file"
}

test_bad_usage_fails() {
    run_reader bogus alpha
    assert_exit 2 "$RC" "an unknown verb is a usage error"
    assert_contains "$ERR" "usage:" "prints usage"

    run_reader version
    assert_exit 2 "$RC" "a missing key is a usage error"
}

test_live_rumdl_pin_resolves() {
    local v s rc=0
    v="$(bash "$READER" version rumdl)" || rc=$?
    assert_exit 0 "$rc" "the repo's rumdl version pin resolves"
    assert_not_empty "$v" "the rumdl version is non-empty"
    local arch
    for arch in x86_64 aarch64; do
        rc=0
        s="$(bash "$READER" sha256 "rumdl-$arch")" || rc=$?
        assert_exit 0 "$rc" "the repo's rumdl-$arch sha resolves"
        assert_equals "64" "${#s}" "the rumdl-$arch sha is 64 hex characters"
    done
}

# Every pinned tool has a well-formed version AND a sha row for both arches the
# template installer downloads. This is the offline half of the drift check:
# a row that is missing or malformed fails here. Only a network re-hash can
# catch a STALE row (#1339, which would have caught the 10 #1289 corrected).
test_every_pinned_tool_has_both_sha_rows() {
    local versions="$REPO_ROOT/plugins/dev-core/skills/repo-baseline/templates/core/tools.versions"
    local tools tool arch rc out want n=0
    tools="$(command awk -F= '/^[[:space:]]*#/ { next } NF >= 2 { print $1 }' "$versions")"
    for tool in $tools; do
        n=$((n + 1))
        rc=0
        out="$(bash "$READER" version "$tool" 2>/dev/null)" || rc=$?
        assert_exit 0 "$rc" "tools.versions pins $tool to a well-formed version"
        # The value, not just the status: a reader that exits 0 with the wrong
        # field would otherwise pass.
        want="$(command awk -F= -v k="$tool" '$1 == k { sub(/^[^=]*=/, ""); print; exit }' "$versions")"
        assert_equals "$want" "$out" "the reader returns $tool's pinned version"
        for arch in x86_64 aarch64; do
            rc=0
            out="$(bash "$READER" sha256 "$tool-$arch" 2>/dev/null)" || rc=$?
            assert_exit 0 "$rc" "tools.sha256 has a well-formed $tool-$arch row"
            assert_equals "64" "${#out}" "the $tool-$arch sha is 64 hex characters"
        done
    done
    # Vacuity guard: zero tools parsed means the awk stopped matching, not that
    # nothing is pinned. A loop over nothing would otherwise pass in silence.
    assert_true "[ '$n' -ge 9 ]" "parsed every pinned tool from tools.versions (got $n)"
}

test_workflows_install_the_pinned_rumdl() {
    local w b
    for w in "$CI_YML" "$REL_YML"; do
        b="$(command basename "$w")"
        assert_file_defines "$w" 'rumdl_version="$(bash bin/baseline-tool-pin.sh version rumdl)" || exit 1' \
            "$b resolves the rumdl version through the reader with an explicit failure check"
        assert_file_defines "$w" 'rumdl_sha256="$(bash bin/baseline-tool-pin.sh sha256 rumdl-x86_64)" || exit 1' \
            "$b resolves the rumdl sha through the reader with an explicit failure check"
        assert_file_contains "$w" '"$rumdl_sha256" "$tmp/rumdl.tar.gz" | sha256sum -c -' \
            "$b verifies the download against the pinned sha"
        assert_file_contains "$w" '[ "$(rumdl --version)" = "rumdl $rumdl_version" ]' \
            "$b refuses a rumdl that is not the pinned version"

        # ORDER: the verify must come before the extract. A grep for each line
        # alone passes even if someone moves `tar` above `sha256sum -c`. Both
        # patterns name the rumdl tarball: a generic `sha256sum -c -` would match
        # another tool's verify step placed earlier in the file (#1226 will add
        # some), and the check would then pass on the wrong line.
        local verify_ln extract_ln
        verify_ln="$(command grep -n '"$tmp/rumdl.tar.gz" | sha256sum -c -' "$w" | command head -1 | command cut -d: -f1)"
        extract_ln="$(command grep -n 'tar -xzf "$tmp/rumdl.tar.gz"' "$w" | command head -1 | command cut -d: -f1)"
        assert_not_empty "$verify_ln" "$b has a sha256 verify line"
        assert_not_empty "$extract_ln" "$b has a rumdl extract line"
        assert_true "[ '${verify_ln:-0}' -lt '${extract_ln:-0}' ]" \
            "$b verifies the sha before extracting the tarball"
    done

    assert_file_contains "$CI_YML" 'command -v rumdl >/dev/null || { echo "rumdl missing on PATH"; exit 1; }' \
        "ci.yml's PATH check names rumdl"
}

# step_body <workflow> <step name> — that step's `run: |` body, dedented.
step_body() {
    N="      - name: $2" command awk '
        /^      - / { ins = ($0 == ENVIRON["N"]); inb = 0; next }
        ins && /^        run: \|$/ { inb = 1; next }
        inb && NF && !/^          / { inb = 0 }
        inb { print substr($0, 11) }' "$1"
}

# suite_requires_lefthook <workflow> — yes when the step that runs the suite sets
# LIBRARIAN_LEFTHOOK_REQUIRED. On any other step it would do nothing.
suite_requires_lefthook() {
    command awk '
        /^      - / { ins = ($0 == "      - name: Run test suite (shard ${{ matrix.shard }})"); in_env = 0; next }
        /^  [^ ]/ { ins = 0 }
        ins && /^        [^ ]/ { in_env = ($0 == "        env:") }
        ins && in_env && $0 == "          LIBRARIAN_LEFTHOOK_REQUIRED: \"1\"" { yes = 1 }
        END { print (yes ? "yes" : "no") }' "$1"
}

# run_install_step <workflow> <pinned sha> <version the binary reports> [tool]
# Runs the step as GitHub does (`bash -e`), from the repo root. curl writes a fake
# binary (for typos, a tarball holding one, as upstream ships), and sudo's `install`
# lands in $LH/bin, never in /usr/local/bin.
run_install_step() {
    local tool="${4:-lefthook}"
    LH="$WORK/lh"
    command rm -rf "$LH"
    command mkdir -p "$LH/bin" "$LH/tmp"
    command printf '#!/usr/bin/env sh\necho %s\n' "$3" >"$LH/asset"
    if [ "$tool" = typos ]; then
        command printf '#!/usr/bin/env sh\necho typos-cli %s\n' "$3" >"$LH/typos"
        command chmod +x "$LH/typos"
        command tar -czf "$LH/asset" -C "${LH:?}" ./typos
    fi
    command printf '%s=9.8.7\n' "$tool" >"$LH/versions"
    command printf '%s-x86_64 %s\n' "$tool" "${2:-$(command sha256sum "$LH/asset" | command cut -d' ' -f1)}" >"$LH/sha"
    command cat >"$LH/bin/curl" <<'STUB'
#!/usr/bin/env bash
while [ "$#" -gt 0 ]; do
    case "$1" in
        -o) out="$2"; shift ;;
        https://*) echo "$1" >"$LH/url" ;;
    esac
    shift
done
cp "$LH/asset" "$out"
STUB
    command cat >"$LH/bin/sudo" <<'STUB'
#!/usr/bin/env bash
[ "$1 $2 $3 $5" = "install -m 0755 /usr/local/bin/$TOOL" ] || exit 9
install -m 0755 "$4" "$LH/bin/$TOOL"
STUB
    command chmod +x "$LH/bin/curl" "$LH/bin/sudo"
    step_body "$1" "Install $tool" >"$LH/step.sh"
    RC=0
    OUT="$(cd "$REPO_ROOT" && export LH TOOL="$tool" && TMPDIR="$LH/tmp" PATH="$LH/bin:$PATH" BASH_ENV='' \
        BASELINE_TOOL_VERSIONS="$LH/versions" BASELINE_TOOL_SHA256="$LH/sha" bash -e "$LH/step.sh" 2>&1)" || RC=$?
}

test_workflows_install_the_pinned_lefthook() {
    if ! command -v sha256sum >/dev/null 2>&1; then
        skip_test "sha256sum not installed"
        return 0
    fi
    local w b
    for w in "$CI_YML" "$REL_YML"; do
        b="$(command basename "$w")"
        run_install_step "$w" "" 9.8.7
        assert_not_empty "$(command cat "$LH/step.sh")" "$b has an Install lefthook step"
        assert_exit 0 "$RC" "$b installs a verified lefthook: $OUT"
        assert_true "[ -x '$LH/bin/lefthook' ]" "$b puts it on PATH"
        assert_equals "https://github.com/evilmartians/lefthook/releases/download/v9.8.7/lefthook_9.8.7_Linux_x86_64" \
            "$(command cat "$LH/url" 2>/dev/null)" "$b downloads the version tools.versions pins"

        run_install_step "$w" "$GOOD_SHA" 9.8.7
        assert_true "[ '$RC' -ne 0 ]" "$b fails on a download that does not match the pinned sha"
        assert_true "[ ! -e '$LH/bin/lefthook' ]" "$b installs nothing it could not verify"

        run_install_step "$w" "" 1.0.0
        assert_exit 1 "$RC" "$b refuses a lefthook that is not the pinned version"
        assert_contains "$OUT" "not the pinned 9.8.7" "$b says which version it wanted"

        # The step alone does not make the test run: without this, a leg that lost
        # lefthook would skip it and stay green.
        assert_equals "yes" "$(suite_requires_lefthook "$w")" "$b fails the suite when lefthook is missing"
        command awk '
            /^          LIBRARIAN_LEFTHOOK_REQUIRED:/ { next }
            { print }
            $0 == "      - name: Install lefthook" { print "        env:"; print "          LIBRARIAN_LEFTHOOK_REQUIRED: \"1\"" }' "$w" >"$WORK/moved.yml"
        assert_file_contains "$WORK/moved.yml" 'LIBRARIAN_LEFTHOOK_REQUIRED: "1"' "the fixture still sets it, on another step"
        assert_equals "no" "$(suite_requires_lefthook "$WORK/moved.yml")" "$b: the variable on another step does not count"
    done
    assert_file_contains "$CI_YML" 'command -v lefthook >/dev/null || { echo "lefthook missing on PATH"; exit 1; }' \
        "ci.yml's PATH check names lefthook"
}

test_workflows_install_the_pinned_typos() {
    if ! command -v sha256sum >/dev/null 2>&1; then
        skip_test "sha256sum not installed"
        return 0
    fi
    local w b
    for w in "$CI_YML" "$REL_YML"; do
        b="$(command basename "$w")"
        run_install_step "$w" "" 9.8.7 typos
        assert_not_empty "$(command cat "$LH/step.sh")" "$b has an Install typos step"
        assert_exit 0 "$RC" "$b installs a verified typos: $OUT"
        assert_true "[ -x '$LH/bin/typos' ]" "$b puts it on PATH"
        assert_equals "https://github.com/crate-ci/typos/releases/download/v9.8.7/typos-v9.8.7-x86_64-unknown-linux-musl.tar.gz" \
            "$(command cat "$LH/url" 2>/dev/null)" "$b downloads the version tools.versions pins"
        assert_file_contains "$LH/step.sh" 'curl -fsSL --retry 3 --connect-timeout 20 --max-time 300 ' \
            "$b: the download has a retry and a time limit"

        run_install_step "$w" "$GOOD_SHA" 9.8.7 typos
        assert_true "[ '$RC' -ne 0 ]" "$b fails on a download that does not match the pinned sha"
        assert_true "[ ! -e '$LH/bin/typos' ]" "$b installs nothing it could not verify"

        run_install_step "$w" "" 1.0.0 typos
        assert_exit 1 "$RC" "$b refuses a typos that is not the pinned version"
        assert_contains "$OUT" "not the pinned 9.8.7" "$b says which version it wanted"
    done
}

run_test test_version_happy_path "version resolves X.Y.Z and pre-release pins"
run_test test_sha256_happy_path "sha256 resolves a 64-hex pin"
run_test test_missing_key_fails_loud "a missing or empty key fails loud"
run_test test_duplicate_key_fails_loud "a duplicated key fails loud"
run_test test_key_is_literal_not_a_pattern "the key is matched literally"
run_test test_malformed_values_fail_loud "a malformed version or sha fails loud"
run_test test_missing_file_fails_loud "a missing pin file fails loud"
run_test test_bad_usage_fails "bad usage exits 2"
run_test test_live_rumdl_pin_resolves "the repo's live rumdl pins resolve"
run_test test_every_pinned_tool_has_both_sha_rows "every pinned tool has a version and both arch sha rows"
run_test test_workflows_install_the_pinned_rumdl "ci.yml + release.yml install the pinned, verified rumdl"
run_test test_workflows_install_the_pinned_lefthook "ci.yml + release.yml install the pinned, verified lefthook (#1708)"
run_test test_workflows_install_the_pinned_typos "ci.yml + release.yml install the pinned, verified typos (#1674, #1066)"

generate_report
