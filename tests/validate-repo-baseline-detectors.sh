#!/usr/bin/env bash
# check-repo-baseline detector gate (#1218).
#
# Two halves:
#   1. FIXTURES. Each is a small git repo with one gap (or one near-miss that must
#      stay silent), scanned by BOTH runtimes. The WHOLE row set is compared, so a
#      false "missing" row fails as loudly as a missed gap. Most are the clean
#      base repo plus one edit, which keeps every other check in play.
#   2. TABLE-TO-SPEC. baseline.tsv restates the repo-baseline spec, because the
#      scanner cannot read another plugin at run time. This half fails when the
#      two disagree or when a language slice has no rows.
#
# The scans are independent, so they run a batch at a time in the background and
# the assertions read their saved output.
#
# The table half pins the tool, recommended config and need columns. The pattern,
# checked, applies and stage columns have no counterpart to compare in the spec;
# the fixtures exercise them.
#
# SKIPS the python half (not the suite) without python3>=3.11.

set -euo pipefail

SCRIPT_DIR="$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)"
REPO_ROOT="$(cd "$SCRIPT_DIR/.." && pwd)"

# shellcheck source=tests/lib/harness.sh
source "$SCRIPT_DIR/lib/harness.sh"
# shellcheck source=bin/bounded-run.sh
source "$REPO_ROOT/bin/bounded-run.sh"

test_suite "check-repo-baseline detector fixtures (#1218)"

# shellcheck source=tests/lib/repo-baseline-sandbox.sh
source "$SCRIPT_DIR/lib/repo-baseline-sandbox.sh"

# --- fixtures ----------------------------------------------------------------
fixture good ""

# The scaffold as rendered. Its two rows are true: it ships no agent docs, and it
# has no selector yet (core.md section 9).
for p in github gitlab; do
    render "$FX/scaffold-$p" "$p"
    fixture "scaffold-$p" "untiered-tests lefthook.yml MEDIUM
missing-baseline-docs CLAUDE.md HIGH"
done

command mkdir "$FX/bare"
printf 'echo hi\n' >"$FX/bare/a.sh"
printf 'Hello\n' >"$FX/bare/README.md"
fixture bare "missing-hook-config lefthook.yml HIGH
missing-ci-config $CI HIGH
missing-test-entry tests/run.sh HIGH
missing-baseline-docs CLAUDE.md HIGH
missing-baseline-docs README.md MEDIUM"

fixture hook-file-alternate-name ""
command mv lefthook.yml .lefthook.yaml

fixture stage-absent "missing-hook-config lefthook.yml HIGH"
edit lefthook.yml 's/^commit-msg:/commit-msgx:/'

fixture stage-absent-extends "missing-hook-config lefthook.yml MEDIUM"
edit lefthook.yml 's/^commit-msg:/commit-msgx:/'
printf 'extends:\n  - ../shared.yml\n' >>lefthook.yml

fixture other-runner "missing-hook-config lefthook.yml HIGH"
command mv lefthook.yml .pre-commit-config.yaml

# conform runs only in the husky hook, so it is a CI gap and not a missing tool.
fixture other-runner-husky "missing-hook-config lefthook.yml HIGH
missing-ci-check $CI MEDIUM"
command mkdir .husky
command mv lefthook.yml .husky/pre-commit
without conform "$CI" bin/install-tools.sh

fixture crlf ""
for f in lefthook.yml justfile "$CI"; do
    command awk '{ printf "%s\r\n", $0 }' "$f" >"$WORKDIR/crlf.tmp"
    command cat "$WORKDIR/crlf.tmp" >"$f"
done

fixture tool-absent "missing-baseline-tool lefthook.yml HIGH"
without gitleaks lefthook.yml "$CI" bin/install-tools.sh

fixture tool-absent-extends "missing-baseline-tool lefthook.yml MEDIUM"
without gitleaks lefthook.yml "$CI" bin/install-tools.sh
printf 'extends:\n  - ../shared.yml\n' >>lefthook.yml

fixture hook-script-too-deep "missing-baseline-tool lefthook.yml MEDIUM"
without gitleaks lefthook.yml "$CI" bin/install-tools.sh
edit lefthook.yml 's#bash tests/run.sh#bash tests/run.sh; bash bin/l1.sh#'
printf 'bash bin/l2.sh\n' >bin/l1.sh
printf 'bash bin/l3.sh\n' >bin/l2.sh
printf 'gitleaks detect\n' >bin/l3.sh

# Neither line runs scan.sh, and neither leaves the answer uncertain: one names
# other files, the other downloads a script this repo does not have.
fixture tool-absent-near-names "missing-baseline-tool lefthook.yml HIGH"
without gitleaks lefthook.yml "$CI" bin/install-tools.sh
printf 'gitleaks detect\n' >bin/scan.sh
printf '      - run: cat bin/scan.sha256 bin/scan.sh_disabled\n      - run: curl https://example.com/setup.sh | bash\n' >>"$CI"

fixture tool-in-comment-only "missing-baseline-tool lefthook.yml HIGH"
without gitleaks lefthook.yml "$CI" bin/install-tools.sh
printf '# gitleaks protect --staged\n' >>lefthook.yml
printf '# gitleaks detect\n' >>"$CI"

fixture tool-config-name-only "missing-baseline-tool lefthook.yml HIGH"
without dprint lefthook.yml justfile bin/install-tools.sh
printf '\n# paths filter\nenv:\n  WATCH: "dprint.json"\n' >>"$CI"

fixture ci-check-absent "missing-ci-check $CI MEDIUM"
without typos justfile bin/install-tools.sh

# A script CI runs may hold tool names as data, or print them. Neither runs one.
fixture ci-check-data-only "missing-ci-check $CI MEDIUM"
command mv justfile justfile.old
printf 'lint:\n    dprint check\n    taplo fmt\n    rumdl check .\n    actionlint\n    ruff check\n    shellcheck -x b\n    shfmt -d .\ntest:\n    bash tests/run.sh\nfull:\n    typos\n' >justfile
without typos bin/install-tools.sh
printf 'case "$t" in\n    typos) check "typos" ;;\n    typos|x) : ;;\nesac\necho "run just full"\necho "first; just full"\necho "a \\" | typos "\necho "open; just full\n%s\nprintf typos now\nassert_has \\\n    "just full" x\n' "$(
    command cat <<'EOF'
echo 'first; just full'
echo >&2 "failed; just full"
echo >&2 "install typos first"
echo &>log "missing tool (typos)"
echo run this\; just full
echo 'use `just full`'
echo 'use $(just full)' "or \$(just full)"
echo it\'s "'" 'use $(just full)'
echo "$((n + 1)) files left (of $(printf '(%s)' x)); just full"
echo $(date; wc -l $(ls)) 'use $(just full)' just full
command echo 'first; just full'
command printf 'first; just full\n'
echo "$(date): install typos first"
EOF
)" >bin/versions.sh
printf '      - run: bash bin/versions.sh\n' >>"$CI"

# The same tools really run, each followed by a shell terminator.
fixture ci-check-terminators ""
without '(typos|dprint|taplo)' bin/install-tools.sh justfile
printf 'if true; then typos; fi\n(cd . && dprint)\ntaplo&\n' >bin/checks.sh
printf '      - run: bash bin/checks.sh\n' >>"$CI"

# A message that feeds or precedes a tool does not hide it.
fixture ci-check-after-message ""
without '(typos|dprint|taplo|rumdl|actionlint|shfmt|shellcheck|ruff)' bin/install-tools.sh justfile
command cat >bin/checks.sh <<'EOF'
printf "%s\n" "a; b" | xargs typos
echo start && typos
echo "x | y"; dprint check
@echo 'a; b'; rumdl check .
echo starting >&2; actionlint
printf '%s' "$((n + $(shellcheck x | awk '{ print length($0) }')))"
echo "$(grep -c '(' x; taplo fmt)"
echo "formatted: $(shfmt -d . |
echo 'took:' "it's $(ruff check $(git ls-files |
EOF
printf '      - run: bash bin/checks.sh\n' >>"$CI"

# A `$(` left open runs the next words, whatever text comes before it. Each line
# holds the one form that a single branch of the first-open rule reads, and the only
# run of its tool (#1607).
fixture ci-check-in-open-substitution ""
without '(typos|dprint|taplo|rumdl|actionlint)' bin/install-tools.sh justfile
command cat >bin/checks.sh <<'EOF'
echo (a $(typos |
echo "a (b" $(dprint check |
echo "a (b $(taplo fmt |
echo "cost $" $(rumdl check . |
echo $HOME: $(actionlint |
EOF
printf '      - run: bash bin/checks.sh\n' >>"$CI"

# A script outside the repo is not read, so it cannot vouch for a tool. It leaves
# the answer uncertain, as does a chain deeper than the scan follows.
fixture ci-script-outside-repo "missing-baseline-tool lefthook.yml MEDIUM"
without gitleaks lefthook.yml "$CI" bin/install-tools.sh
printf 'gitleaks detect\n' >"$FX/outside.sh"
printf '      - run: bash ../outside.sh\n' >>"$CI"

fixture ci-script-too-deep "missing-baseline-tool lefthook.yml MEDIUM"
without gitleaks lefthook.yml "$CI" bin/install-tools.sh
printf '      - run: bash bin/l1.sh\n' >>"$CI"
printf 'bash bin/l2.sh\n' >bin/l1.sh
printf 'bash bin/l3.sh\n' >bin/l2.sh
printf 'gitleaks detect\n' >bin/l3.sh

# The path is relative to a variable the scan cannot evaluate.
fixture ci-script-unresolved "missing-baseline-tool lefthook.yml MEDIUM"
without gitleaks lefthook.yml "$CI" bin/install-tools.sh
command mkdir -p ci/steps
printf '      - run: bash ci/all.sh\n' >>"$CI"
printf 'bash "$SCRIPT_DIR/steps/scan.sh"\n' >ci/all.sh
printf 'gitleaks detect\n' >ci/steps/scan.sh

# These jobs run no lint and no secret scan: two gaps in one file.
fixture ci-no-lint-too-deep "missing-ci-config $CI MEDIUM
missing-ci-config $CI MEDIUM"
printf 'jobs:\n  all:\n    steps:\n      - run: bash tests/run.sh\n      - run: just l1\n' >"$CI"
selector >tests/run.sh
printf 'l1: l2\nl2: l3\nl3: l4\nl4:\n    dprint check\n' >>justfile

# A quote opens a command after a YAML key; ci-check-data-only has it as data.
fixture ci-quoted-run ""
without '(typos|dprint|taplo|rumdl|actionlint|shellcheck|shfmt|ruff)' bin/install-tools.sh
edit "$CI" 's/run: (just lint)/run: "\1"/' "s/run: (just test)/run: '\\1'/"

fixture ci-just-after-then ""
without '(typos|dprint|taplo|rumdl|actionlint|shellcheck|shfmt|ruff)' bin/install-tools.sh
without 'just lint' "$CI"
printf 'if true; then just lint; fi\n' >bin/checks.sh
printf '      - run: bash bin/checks.sh\n' >>"$CI"

# A workflow file named after the tool is the tool; its config file is not
# (tool-config-name-only). So the one row is for the hooks, which lost it.
fixture ci-reusable-named-after-tool "misplaced-hook-tool lefthook.yml HIGH"
without gitleaks lefthook.yml "$CI" bin/install-tools.sh
printf '  secrets:\n    uses: org/shared/.github/workflows/gitleaks.yml@3d3c42e5aac5ba805825da76410c181273ba90b1 # v1.2.0\n' >>"$CI"

fixture ci-through-just-dir ""
without '(typos|dprint|taplo|rumdl|actionlint|shellcheck|shfmt|ruff)' bin/install-tools.sh
command mkdir just
command mv justfile just/all.just
printf "import 'just/all.just'\n" >justfile

fixture ci-through-lefthook ""
without 'just lint' "$CI"
without '(typos|dprint|taplo|rumdl|actionlint|shellcheck|shfmt|ruff)' bin/install-tools.sh justfile
printf '      - run: lefthook run pre-commit --all-files\n      - run: lefthook run pre-push\n' >>"$CI"

fixture ci-through-make ""
command sed 's/^    @*/	/' justfile >Makefile
command rm justfile
without 'just ' "$CI"
printf '      - run: make lint\n      - run: make test\n' >>"$CI"

# CI may run the whole pre-commit config, through the CLI or the action.
for how in 'run: pre-commit run --all-files' 'uses: pre-commit/action@2c7b3805fd2a0fd8c1884dcaebf91fc102a13ecd # v3.0.1'; do
    case "$how" in run*) name=ci-through-pre-commit ;; *) name=ci-through-pre-commit-action ;; esac
    fixture "$name" "missing-hook-config lefthook.yml HIGH"
    command mv lefthook.yml .pre-commit-config.yaml
    printf 'jobs:\n  all:\n    steps:\n      - %s\n      - run: just test\n' "$how" >"$CI"
done

# The same jobs, reached from each other place CI config can live.
fixture ci-composite-action ""
command mkdir -p .github/actions/checks
command mv "$CI" .github/actions/checks/action.yml
printf 'jobs:\n  all:\n    steps:\n      - uses: ./.github/actions/checks\n' >"$CI"

render "$FX/ci-gitlab-part" gitlab
fixture ci-gitlab-part "untiered-tests lefthook.yml MEDIUM
missing-baseline-docs CLAUDE.md HIGH"
command mkdir -p .gitlab/ci
command mv .gitlab-ci.yml .gitlab/ci/checks.yml
printf 'include:\n  - local: .gitlab/ci/checks.yml\n' >.gitlab-ci.yml

for f in .circleci/config.yml .travis.yml azure-pipelines.yml bitbucket-pipelines.yml Jenkinsfile; do
    fixture "ci-in-$(printf '%s' "$f" | command tr -d './')" ""
    [ "$f" = "${f%/*}" ] || command mkdir -p "${f%/*}"
    command mv "$CI" "$f"
    command rm -r .github
done

# A reusable workflow in another repo cannot be read, so nothing here is certain.
fixture ci-reusable-remote "missing-ci-config $CI MEDIUM
missing-ci-config $CI MEDIUM
unpinned-ci-dependency $CI MEDIUM
missing-test-entry $CI MEDIUM
unshared-test-selector $CI MEDIUM"
printf 'jobs:\n  all:\n    uses: org/shared/.github/workflows/ci.yml@v1\n' >"$CI"

# Settings on a group apply to the jobs inside it.
fixture nested-jobs ""
command cat >lefthook.yml <<'EOF'
pre-commit:
  jobs:
    - name: fixers
      skip:
        - run: "! command -v dprint >/dev/null 2>&1"
      stage_fixed: true
      group:
        jobs:
          - run: dprint fmt {staged_files}
            glob: "*.json"
          - run: taplo fmt {staged_files}
            glob: "*.toml"
          - run: shfmt -w {staged_files}
            glob: "*.sh"
          - run: ruff check {staged_files}
            glob: "*.py"
    - name: checks
      glob: ["*.md", "*.yml", "*.sh"]
      skip:
        - run: "! command -v rumdl >/dev/null 2>&1"
      group:
        jobs:
          - run: gitleaks protect --staged
          - run: rumdl check {staged_files}
          - run: actionlint {staged_files}
          - run: shellcheck {staged_files}
commit-msg:
  jobs:
    - run: conform enforce --commit-msg-file {1}
      skip: [{run: "! command -v conform >/dev/null 2>&1"}]
pre-push:
  jobs:
    - run: ./tests/run.sh
    - name: whole-tree
      skip:
        - run: "! command -v typos >/dev/null 2>&1"
      group:
        jobs:
          - run: typos
          - run: dprint check
          - run: taplo fmt --check
EOF

fixture config-absent "missing-tool-config ruff.toml HIGH"
command rm ruff.toml

fixture config-in-pyproject ""
command rm ruff.toml
printf '[tool.ruff]\nline-length = 88\n' >pyproject.toml

# A pyproject.toml that does not configure the tool is not its config.
fixture config-in-other-pyproject "missing-tool-config ruff.toml HIGH"
command rm ruff.toml
printf '[project]\nname = "demo"\n' >pyproject.toml

fixture config-optional-absent ""
command rm .gitleaks.toml .taplo.toml

fixture ci-absent "missing-ci-config $CI HIGH"
command rm -r .github

fixture ci-no-lint "missing-ci-config $CI HIGH
missing-ci-config $CI HIGH
missing-test-entry $CI MEDIUM
unshared-test-selector $CI MEDIUM"
printf 'jobs:\n  build:\n    steps:\n      - run: docker build .\n' >"$CI"

fixture ci-no-lint-remote "missing-ci-config .gitlab-ci.yml MEDIUM
missing-ci-config .gitlab-ci.yml MEDIUM
missing-test-entry .gitlab-ci.yml MEDIUM
missing-baseline-tool lefthook.yml MEDIUM
unshared-test-selector .gitlab-ci.yml MEDIUM"
command rm -r .github
printf 'include:\n  - remote: https://example.com/ci.yml\n' >.gitlab-ci.yml

fixture entry-absent "missing-test-entry tests/run.sh HIGH"
command rm tests/run.sh
edit justfile 's/^test:/check-all:/'

fixture entry-alternate-name ""
command mv tests/run.sh tests/run-all.sh
edit justfile 's#tests/run.sh#tests/run-all.sh#'
edit lefthook.yml 's#tests/run.sh#tests/run-all.sh#'

# No tests/run.sh, but another single entry point. pre-push does not call it, so
# the row's evidence shows WHICH entry was found (test_evidence_is_actionable).
fixture entry-just "missing-test-entry lefthook.yml MEDIUM"
command rm tests/run.sh
without 'bash tests.run.sh' lefthook.yml

fixture entry-make "missing-test-entry lefthook.yml MEDIUM"
command rm tests/run.sh
without 'bash tests.run.sh' lefthook.yml
edit justfile 's/^test:/check-all:/'
printf 'test:\n\tpytest\n' >Makefile

fixture entry-npm "missing-test-entry lefthook.yml MEDIUM"
command rm tests/run.sh
without 'bash tests.run.sh' lefthook.yml
edit justfile 's/^test:/check-all:/'
printf '{"scripts": {"test": "node --test"}}\n' >package.json

# A recipe whose body is only a comment runs nothing.
fixture entry-empty-recipe "missing-test-entry tests/run.sh HIGH"
command rm tests/run.sh
edit justfile 's/^test:/check-all:/'
printf 'test:\n\t# to do\n\n' >Makefile

fixture entry-not-in-prepush "missing-test-entry lefthook.yml MEDIUM
unshared-test-selector lefthook.yml MEDIUM"
without 'bash tests.run.sh' lefthook.yml

fixture untiered "untiered-tests lefthook.yml MEDIUM"
command cp "$FX/scaffold-github/tests/run.sh" tests/run.sh

# lefthook runs `scripts:` entries from <source_dir>/<stage>/, .lefthook by default.
for how in default source-dir job; do
    fixture "hook-script-$how" ""
    dir=.lefthook
    [ "$how" = default ] || dir=bin/hooks
    command mkdir -p "$dir/pre-push"
    printf 'bash tests/run.sh\n' >"$dir/pre-push/gates.sh"
    [ "$how" = default ] || printf 'source_dir: "bin/hooks"\n' >>lefthook.yml
    if [ "$how" = job ]; then
        edit lefthook.yml 's#run: bash tests/run.sh#script: "gates.sh"#'
    else
        edit lefthook.yml 's#run: bash tests/run.sh#gates.sh:#'
    fi
done

# The same entry with no such file: pre-push really runs nothing.
fixture hook-script-missing "missing-test-entry lefthook.yml MEDIUM
unshared-test-selector lefthook.yml MEDIUM"
edit lefthook.yml 's#run: bash tests/run.sh#gates.sh:#'

fixture agents-absent "missing-baseline-docs AGENTS.md HIGH"
command rm AGENTS.md

fixture claude-absent "missing-baseline-docs CLAUDE.md HIGH"
command rm AGENTS.md
command mv CLAUDE.md AGENTS.md

# One command missing at a time; test_docs_gaps_are_named checks which.
fixture docs-no-lint "missing-baseline-docs README.md MEDIUM"
printf 'Run `just test` and `just install-hooks`.\n' >README.md
fixture docs-no-test "missing-baseline-docs README.md MEDIUM"
printf 'Run `just lint` and `just install-hooks`.\n' >README.md
fixture docs-no-hook "missing-baseline-docs README.md MEDIUM"
printf 'Run `just lint` and `just test`.\n' >README.md
fixture docs-in-contributing ""
command mv README.md CONTRIBUTING.md
printf '# Demo\n' >README.md

fixture docs-none "missing-baseline-docs CLAUDE.md HIGH"
command rm README.md CLAUDE.md AGENTS.md
# No README.md: the row goes to the agent doc.
fixture docs-agent-only "missing-baseline-docs CLAUDE.md MEDIUM"
command rm README.md
fixture docs-blank "missing-baseline-docs README.md MEDIUM"
printf '\n' >README.md
: >CLAUDE.md

fixture docs-no-commands "missing-baseline-docs README.md MEDIUM"
printf '# Demo\n\nPlease run the linters and the tests.\n' >README.md

# Only the scaffold's own scripts and a vendored one are shell, so no shell tool
# is owed.
fixture not-a-shell-repo ""
command rm bin/b.sh .shellcheckrc
without '(shellcheck|shfmt)' lefthook.yml justfile bin/install-tools.sh
command mkdir vendor
printf 'echo hi\n' >vendor/x.sh

fixture no-code ""
command rm -r bin/a.py bin/b.sh tests ruff.toml
edit justfile '/tests.run.sh/d'
edit lefthook.yml '/tests.run.sh/d'

# --- scans -------------------------------------------------------------------
scan_all

test_evidence_is_actionable() {
    local raw entry
    raw="$(command cat "$OUT/bare.sh.raw")"
    assert_contains "$raw" "add .github/workflows/ci.yml or .gitlab-ci.yml" "a CI gap names the file to add"
    assert_contains "$raw" "[core.md section 1]" "a hook gap names the spec section"
    assert_contains "$(command cat "$OUT/other-runner.sh.raw")" "found .pre-commit-config.yaml" "another hook runner is named"
    assert_contains "$(command cat "$OUT/ci-check-absent.sh.raw")" "typos runs in the hooks" "a CI gap names the tool"
    for entry in just make npm; do
        assert_contains "$(command cat "$OUT/entry-$entry.sh.raw")" "($entry test)" "$entry test is accepted as the entry point"
    done
    # Both rows read `missing-ci-config`, so only the evidence tells the gaps apart.
    for entry in no-lint-too-deep reusable-remote; do
        raw="$(command cat "$OUT/ci-$entry.sh.raw")"
        assert_contains "$raw" "CI runs no lint" "ci-$entry: the lint gap is named"
        assert_contains "$raw" "CI has no security stage" "ci-$entry: and so is the security gap"
    done
    assert_contains "$(command cat "$OUT/tool-config-name-only.sh.raw")" "dprint is in neither" "a config filename is not a run of the tool"
}

test_docs_gaps_are_named() {
    local pair
    for pair in "no-lint:lint" "no-test:test" "no-hook:hook install" \
        "no-commands:lint, test, hook install" "blank:lint, test, hook install"; do
        assert_equals "Docs give no exact command for: ${pair#*:} [core.md section 5]" \
            "$(command cut -f4 "$OUT/docs-${pair%%:*}.sh.raw")" "docs-${pair%%:*} names exactly its gaps"
    done
}

test_input_contract() {
    local impl cmd rc out part lone="$WORKDIR/lone"
    printf 'diff --git a/x b/x\n' >"$WORKDIR/diff"
    command mkdir "$WORKDIR/notable"
    command cp "$SK"/*.sh "$SK"/*.py "$WORKDIR/notable/"
    for impl in $IMPLS; do
        cmd="env PATTERNS_FORCE_BASH=1 bash $SK/patterns.sh"
        [ "$impl" = sh ] || cmd="python3 $SK/patterns.py"
        out="$(cd "$FX/bare" && $cmd "$WORKDIR/empty" 2>&1)"
        assert_equals "" "$out" "$impl: an empty list emits nothing, even in a bare repo"
        rc=0
        (cd "$FX/bare" && $cmd "$WORKDIR/diff" >/dev/null 2>&1) || rc=$?
        assert_equals "1" "$rc" "$impl: a diff is refused"
        rc=0
        out="$(cd "$FX/bare" && ${cmd/"$SK"/$WORKDIR/notable} "$WORKDIR/list" 2>&1)" || rc=$?
        assert_equals "1" "$rc" "$impl: a missing baseline.tsv fails loud"
        assert_contains "$out" "baseline.tsv is missing" "$impl: and says so"
        # Every sibling the scanner is split into, missing one at a time.
        for part in "$SK"/*."$impl"; do
            part="${part##*/}"
            [ "$part" != "patterns.$impl" ] || continue
            command rm -rf "$lone"
            command mkdir "$lone"
            command cp "$SK"/*.sh "$SK"/*.py "$SK/baseline.tsv" "$lone/"
            command rm "$lone/$part"
            rc=0
            out="$(cd "$FX/bare" && ${cmd/"$SK"/$lone} "$WORKDIR/list" 2>"$OUT/lone.err")" || rc=$?
            assert_equals "1" "$rc" "$impl: a missing $part fails loud"
            assert_equals "" "$out" "$impl: before any row is printed"
            [ "$impl" = py ] || part="$part is missing beside it; refusing a partial scan"
            assert_contains "$(command cat "$OUT/lone.err")" "${part%.py}" "$impl: and names it"
        done
    done
}

test_runs_from_a_subdirectory() {
    local impl cmd
    for impl in $IMPLS; do
        cmd="env PATTERNS_FORCE_BASH=1 bash $SK/patterns.sh"
        [ "$impl" = sh ] || cmd="python3 $SK/patterns.py"
        assert_equals "$(command cat "$OUT/tool-absent.$impl.raw")" \
            "$(cd "$FX/tool-absent/bin" && $cmd "$WORKDIR/list" 2>/dev/null)" "$impl: the rows do not depend on the cwd"
    done
}

# Without git's file list most checks have nothing to look at. That must not read
# as a clean scan.
test_git_failure_is_loud() {
    local impl cmd rc out d="$WORKDIR/nogit"
    command mkdir "$d"
    printf 'echo hi\n' >"$d/a.sh"
    printf 'Hello\n' >"$d/README.md"
    for impl in $IMPLS; do
        cmd="env PATTERNS_FORCE_BASH=1 bash $SK/patterns.sh"
        [ "$impl" = sh ] || cmd="python3 $SK/patterns.py"
        rc=0
        out="$(cd "$d" && GIT_CEILING_DIRECTORIES="$WORKDIR" $cmd "$WORKDIR/list" 2>"$OUT/nogit.err")" || rc=$?
        assert_equals "1" "$rc" "$impl: outside a git repo the scan fails"
        assert_equals "" "$out" "$impl: and emits no partial rows"
        assert_contains "$(command cat "$OUT/nogit.err")" "git cannot read this repo" "$impl: and says why"
        # The work tree resolves but its index does not.
        rc=0
        command cp -R "$FX/bare" "$d/broken.$impl"
        printf 'garbage' >"$d/broken.$impl/.git/index"
        out="$(cd "$d/broken.$impl" && $cmd "$WORKDIR/list" 2>/dev/null)" || rc=$?
        assert_equals "1" "$rc" "$impl: an unreadable index fails too"
        assert_equals "" "$out" "$impl: with no partial rows"
    done
}

# A line the scanned repo can write must not stall the scan. Each `>&>` splits two
# ways, so a regex that tries both needs 2^40 steps here and hits the bound.
test_crafted_line_is_quick() {
    local impl cmd rc out d="$WORKDIR/crafted"
    command cp -R "$FX/ci-check-data-only" "$d"
    printf 'echo %s\n' "$(printf '>&> %.0s' 1 2 3 4 5 6 7 8 9 10 11 12 13 14 15 16 17 18 19 20 \
        21 22 23 24 25 26 27 28 29 30 31 32 33 34 35 36 37 38 39 40)just full" >>"$d/bin/versions.sh"
    for impl in $IMPLS; do
        cmd="env PATTERNS_FORCE_BASH=1 bash $SK/patterns.sh"
        [ "$impl" = sh ] || cmd="python3 $SK/patterns.py"
        rc=0
        out="$(cd "$d" && bounded_run 30 $cmd "$WORKDIR/list")" || rc=$?
        assert_equals "0" "$rc" "$impl: the scan finishes in time (124 is a timeout)"
        assert_equals "$(command cat "$OUT/ci-check-data-only.$impl.raw")" "${out//"$d"/$FX/ci-check-data-only}" \
            "$impl: and the line changes no row"
    done
}

repeat() { # text count
    command awk -v s="$1" -v n="$2" 'BEGIN { while (i++ < n) printf "%s", s }'
}

# So must a long line of substitutions, which took time with the square of its length
# or worse (#1607). It is left as it is, and the scan says so once. The patterns that
# read it then must take a long run of path characters or of a word in one pass.
test_long_line_is_quick() {
    local impl cmd rc out how count line n=0 d
    for how in '"$(' '$(a)' a / .sh 'diff ' 'full ' 'labels '; do
        n=$((n + 1))
        count=40000
        case "$how" in *'$('*) ;; *) count=$((800000 / ${#how})) ;; esac
        d="$WORKDIR/long$n"
        command cp -R "$FX/ci-check-data-only" "$d"
        line="echo $(repeat "$how" "$count")"
        # Twice, so that a warning for each would show.
        printf '%s\n%s\n' "$line" "$line" >>"$d/bin/versions.sh"
        for impl in $IMPLS; do
            cmd="env PATTERNS_FORCE_BASH=1 bash $SK/patterns.sh"
            [ "$impl" = sh ] || cmd="python3 $SK/patterns.py"
            rc=0
            out="$(cd "$d" && bounded_run 30 $cmd "$WORKDIR/list" 2>"$OUT/long.err")" || rc=$?
            assert_equals "0" "$rc" "$impl: $count of $how are scanned in time (124 is a timeout)"
            assert_equals "$(command cat "$OUT/ci-check-data-only.$impl.raw")" "${out//"$d"/$FX/ci-check-data-only}" \
                "$impl: and change no row"
            assert_equals "Warning: patterns.$impl: an echo or printf line is over 2000 bytes; its text is read as commands" \
                "$(command cat "$OUT/long.err")" "$impl: and the shortcut is reported once"
        done
    done
}

# Both runtimes count bytes: a printed tool name is dropped from a line of 2000 and
# read as a run in one of 2001, so the CI gap goes away.
test_long_line_limit_is_in_bytes() {
    local impl cmd out fill name size count d="$WORKDIR/limit"
    command cp -R "$FX/ci-check-data-only" "$d"
    command cp "$d/bin/versions.sh" "$WORKDIR/versions.sh"
    # The last is one byte that is not UTF-8, as in a Latin-1 file.
    for fill in x é $'\351'; do
        count=1980 name="$fill"
        case "$fill" in x) ;; é) count=990 ;; *) name=Latin-1 ;; esac
        for size in 2000 2001; do
            # 5 for `echo `, 1980 of fill, 7 for ` typos `, and the rest in `a`.
            printf 'echo %s%s typos \n' "$(repeat a $((size - 1992)))" "$(repeat "$fill" "$count")" >"$WORKDIR/line"
            assert_equals "$((size + 1))" "$(($(command wc -c <"$WORKDIR/line")))" "the $name line has $size bytes"
            command cat "$WORKDIR/versions.sh" "$WORKDIR/line" >"$d/bin/versions.sh"
            for impl in $IMPLS; do
                cmd="env PATTERNS_FORCE_BASH=1 bash $SK/patterns.sh"
                [ "$impl" = sh ] || cmd="python3 $SK/patterns.py"
                out="$(cd "$d" && $cmd "$WORKDIR/list" 2>/dev/null)"
                if [ "$size" = 2000 ]; then
                    assert_contains "$out" "missing-ci-check" "$impl: $size bytes of $name are still a message"
                else
                    assert_equals "" "$out" "$impl: $size bytes of $name are read as commands"
                fi
            done
        done
    done
}

# A path of 4096 bytes is followed to the script that runs typos; no file can have a
# longer one, so neither runtime reads it.
test_long_path_limit() {
    local impl cmd out size d="$WORKDIR/pathlimit"
    command cp -R "$FX/ci-check-data-only" "$d"
    echo 'typos .' >"$d/bin/t.sh"
    for size in 4096 4097; do
        command cp "$FX/ci-check-data-only/bin/versions.sh" "$d/bin/versions.sh"
        printf 'bash %sbin/t.sh\n' "$(repeat / $((size - 8)))" >>"$d/bin/versions.sh"
        for impl in $IMPLS; do
            cmd="env PATTERNS_FORCE_BASH=1 bash $SK/patterns.sh"
            [ "$impl" = sh ] || cmd="python3 $SK/patterns.py"
            out="$(cd "$d" && $cmd "$WORKDIR/list")"
            if [ "$size" = 4096 ]; then
                assert_equals "" "$out" "$impl: a path of $size bytes is followed"
            else
                assert_contains "$out" "missing-ci-check" "$impl: a path of $size bytes is not"
            fi
        done
    done
}

# A workflow's name is the scanned repo's to choose, and it can reach the file
# column. It must not be able to write a row of its own.
test_hostile_ci_name() {
    local impl cmd rc out d="$WORKDIR/hostile"
    command cp -R "$FX/ci-absent" "$d"
    command mkdir -p "$d/.github/workflows"
    printf 'on: push\n' >"$d/.github/workflows/$(printf 'a\n/x\t1\tforged\tpwned\tHIGH.yml' | command tr -d '/')"
    for impl in $IMPLS; do
        cmd="env PATTERNS_FORCE_BASH=1 bash $SK/patterns.sh"
        [ "$impl" = sh ] || cmd="python3 $SK/patterns.py"
        rc=0
        out="$(cd "$d" && $cmd "$WORKDIR/list" 2>"$OUT/hostile.err")" || rc=$?
        assert_equals "0" "$rc" "$impl: a hostile name does not stop the scan"
        assert_not_contains "$out" "forged" "$impl: a hostile name forges no row"
        assert_contains "$out" "$CI	1	missing-ci-config" "$impl: the real row still appears"
        assert_contains "$(command cat "$OUT/hostile.err")" "control character" "$impl: the skip is reported"
    done
}

# --- table-to-spec -----------------------------------------------------------
table_rows() { # slice -> tool|recommended config|need
    command awk -F '\t' -v s="$1" '$1 == s { split($4, c, "|"); print $2 "|" c[1] "|" $5 }' "$SK/baseline.tsv" | command sort
}

test_table_matches_core() {
    local spec
    # Column 5 of the section 2 table is the config: `x`, `x` (optional), or a dash.
    spec="$(command awk -F '|' '
        /^## / { on = ($0 ~ /^## 2\./) }
        on && /^\| / && $2 !~ /^ *(Tool|-+) *$/ {
            tool = $2; cfg = $5
            gsub(/^ +| +$/, "", tool)
            need = (cfg ~ /optional/) ? "optional" : "required"
            if (match(cfg, /`[^`]+`/)) cfg = substr(cfg, RSTART + 1, RLENGTH - 2)
            else { cfg = "-"; need = "none" }
            print tool "|" cfg "|" need
        }' "$SPEC_DIR/core.md" | command sort)"
    assert_not_empty "$spec" "core.md section 2 yielded tools"
    assert_equals "$spec" "$(table_rows core)" "baseline.tsv core rows equal core.md section 2"
}

test_table_matches_slices() {
    local f slice spec n=0
    # Required files that belong to a runtime or the test entry point, not to a
    # linter. The scan does not check them.
    local not_linter='^(uv[.]toml|[.]python-version|bin/ruff-version[.]sh|tests/.*)$'
    for f in "$SPEC_DIR"/languages/*.md; do
        [ -f "$f" ] || continue
        n=$((n + 1))
        slice="${f##*/}"
        slice="${slice%.md}"
        spec="$(command awk -F '|' '
            /^## / { on = ($0 ~ /^## Tools & versions/) }
            on && /^\| / && $2 !~ /^ *(Tool|-+) *$/ { gsub(/^ +| +$/, "", $2); print $2 }' "$f" | command sort)"
        assert_not_empty "$spec" "$slice.md yielded tools"
        assert_equals "$spec" "$(table_rows "$slice" | command cut -d'|' -f1)" "baseline.tsv covers every tool in the $slice slice"
        spec="$(command sed -n 's/^`\([^`]*\)` — required.*/\1/p' "$f" | command grep -vE "$not_linter" | command sort)"
        assert_not_empty "$spec" "$slice.md yielded required configs"
        assert_equals "$spec" "$(table_rows "$slice" | command awk -F '|' '$3 == "required" { print $2 }' | command sort)" \
            "baseline.tsv requires exactly the linter configs $slice.md requires"
    done
    assert_equals "$n" "$(command awk -F '\t' '!/^#/ && $1 != "core" { print $1 }' "$SK/baseline.tsv" | command sort -u | command grep -c .)" \
        "every slice in baseline.tsv has a spec file, and there is at least one"
}

for CASE in $NAMES; do run_test test_fixture "fixture: $CASE"; done
run_test test_python_half_ran "the Python scanner is tested as well as the bash fallback"
run_test test_evidence_is_actionable "evidence names the file, tool and spec section"
run_test test_docs_gaps_are_named "the docs row names exactly the missing commands"
run_test test_input_contract "input contract: empty list, diff, missing table or sibling"
run_test test_runs_from_a_subdirectory "the scan starts at the git root"
run_test test_git_failure_is_loud "a git failure is an error, not a clean scan"
run_test test_crafted_line_is_quick "a crafted echo line cannot stall the scan"
run_test test_long_line_is_quick "a long line of substitutions cannot stall the scan"
run_test test_long_line_limit_is_in_bytes "both runtimes stop reading a message at the same byte"
run_test test_long_path_limit "both runtimes stop reading a path at the same byte"
run_test test_hostile_ci_name "a hostile workflow name cannot forge a row"
run_test test_table_matches_core "baseline.tsv agrees with core.md"
run_test test_table_matches_slices "baseline.tsv agrees with the language slices"

generate_report
