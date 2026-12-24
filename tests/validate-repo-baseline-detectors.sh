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
# The ONE place the spec's location is named. #1270 will delete this copy in
# favor of joshjhall/containers-db's baseline/; that change repoints this line.
SPEC_DIR="$REPO_ROOT/plugins/dev-core/skills/repo-baseline"
SK="$REPO_ROOT/plugins/review-audit/skills/check-repo-baseline"
BATCH=6

# shellcheck source=tests/lib/harness.sh
source "$SCRIPT_DIR/lib/harness.sh"
# shellcheck source=bin/bounded-run.sh
source "$REPO_ROOT/bin/bounded-run.sh"

test_suite "check-repo-baseline detector fixtures (#1218)"

IMPLS="sh"
if python3 -c 'import sys; sys.exit(0 if sys.version_info >= (3, 11) else 1)' 2>/dev/null; then
    IMPLS="sh py"
fi

# PHYSICAL path: on macOS $TMPDIR is a symlink and git prints the resolved one.
WORKDIR="$(command mktemp -d)"
WORKDIR="$(cd "$WORKDIR" && command pwd -P)"
trap 'command rm -rf "$WORKDIR"' EXIT
FX="$WORKDIR/fx"
OUT="$WORKDIR/out"
command mkdir -p "$FX" "$OUT"
printf 'README.md\njustfile\n' >"$WORKDIR/list"
: >"$WORKDIR/empty"

# --- fixtures ----------------------------------------------------------------
render() { # dir platform
    bash "$SPEC_DIR/templates/render.sh" --slices shell,python --ci "$2" --out "$1" >/dev/null
    printf 'echo hi\n' >"$1/bin/b.sh"
    printf 'print(1)\n' >"$1/bin/a.py"
    printf '# Demo\n\nRun `just lint`, `just test` and `just install-hooks`.\n' >"$1/README.md"
}

# fixture NAME EXPECTED — start NAME from the clean base and enter it. EXPECTED is
# one `category file certainty` row per line, or empty for a clean scan.
NAMES=""
fixture() {
    NAMES="$NAMES $1"
    printf '%s\n' "$2" | command sed '/^$/d' | command sort >"$OUT/$1.want"
    [ -d "$FX/$1" ] || command cp -R "$FX/good" "$FX/$1"
    cd "$FX/$1"
}

# edit FILE SED-EXPR... — portable in-place sed.
edit() {
    local f="$1" args=() e
    shift
    for e in "$@"; do args+=(-e "$e"); done
    command sed -E "${args[@]}" "$f" >"$WORKDIR/edit.tmp"
    command cat "$WORKDIR/edit.tmp" >"$f"
}

without() { # TOOL-ERE FILE... — drop every mention of a tool
    local rx="$1" f
    shift
    for f in "$@"; do edit "$f" "s/$rx/zzz/g"; done
}

# A whole test selector: the label, the fallback and the diff. The base repo keeps
# it in its test entry point, which both sides call.
selector() {
    command cat <<'EOF'
case "$PR_LABELS" in *ci::full-tests*) ALL=1 ;; esac
[ -f tests/map ] || { echo "full suite: no map"; ALL=1; }
[ -n "$ALL" ] || git diff --name-only "$BASE...HEAD"
EOF
}

CI=.github/workflows/ci.yml
render "$FX/good" github
(
    cd "$FX/good"
    printf '# Agents\n' >CLAUDE.md
    command ln -s CLAUDE.md AGENTS.md
    selector >"$WORKDIR/run.sh"
    command cat tests/run.sh >>"$WORKDIR/run.sh"
    command cat "$WORKDIR/run.sh" >tests/run.sh
)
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
without conform bin/install-tools.sh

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

fixture ci-no-lint-too-deep "missing-ci-config $CI MEDIUM"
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
# (tool-config-name-only).
fixture ci-reusable-named-after-tool ""
without gitleaks lefthook.yml "$CI" bin/install-tools.sh
printf '  secrets:\n    uses: org/shared/.github/workflows/gitleaks.yml@v1\n' >>"$CI"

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
for how in 'run: pre-commit run --all-files' 'uses: pre-commit/action@v3'; do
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
missing-test-entry $CI MEDIUM
unshared-test-selector $CI MEDIUM"
printf 'jobs:\n  all:\n    uses: org/shared/.github/workflows/ci.yml@v1\n' >"$CI"

fixture nested-jobs ""
command cat >lefthook.yml <<'EOF'
pre-commit:
  jobs:
    - name: fixers
      group:
        jobs:
          - run: dprint fmt {staged_files}
          - run: taplo fmt {staged_files}
          - run: shfmt -w {staged_files}
          - run: ruff check {staged_files}
    - name: checks
      group:
        jobs:
          - run: gitleaks protect --staged
          - run: rumdl check {staged_files}
          - run: actionlint
          - run: shellcheck {staged_files}
commit-msg:
  jobs:
    - run: conform enforce --commit-msg-file {1}
pre-push:
  jobs:
    - run: typos
    - run: ./tests/run.sh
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
missing-test-entry $CI MEDIUM
unshared-test-selector $CI MEDIUM"
printf 'jobs:\n  build:\n    steps:\n      - run: docker build .\n' >"$CI"

fixture ci-no-lint-remote "missing-ci-config .gitlab-ci.yml MEDIUM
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

# --- one selector for both sides. Each fixture starts from a repo whose entry
# point always runs everything, then gives pre-push and CI their own way in.
PUSH_SEL=bin/select.sh
two_sides() { # pre-push-command ci-command
    command cp "$FX/scaffold-github/tests/run.sh" tests/run.sh
    edit lefthook.yml "s#bash tests/run.sh#$1#"
    edit "$CI" "s#just test#$2#"
}
selector_script() { # path — a complete selector that hands over to the entry point
    {
        selector
        echo 'bash tests/run.sh'
    } >"$1"
}

fixture selector-shared-script ""
two_sides 'bash bin/select.sh' 'bash bin/select.sh'
selector_script "$PUSH_SEL"

# Both wrappers source one mapping through a variable the scan cannot evaluate, as
# librarian's do. Neither wrapper has to be the shared file itself.
fixture selector-shared-library ""
two_sides 'bash bin/push.sh' 'bash bin/ci.sh'
command mkdir lib
selector >lib/map.sh
printf '. "$HERE/lib/map.sh"\nbash tests/run.sh\n' >bin/push.sh
printf '. "$HERE/lib/map.sh"\nbash tests/run.sh\n' >bin/ci.sh

# Each side finds its own changed paths but hands them to one script. The entry
# point does not count as that script (selector-different-inline).
fixture selector-shared-consumer ""
two_sides 'git diff --name-only @{push} | bash bin/pick.sh' 'git diff --name-only origin/main | bash bin/pick.sh'
printf 'bash tests/run.sh\n' >bin/pick.sh
printf '      - run: run_full=1\n        if: contains(labels, "full")\n' >>"$CI"

fixture selector-shared-python ""
two_sides 'python3 bin/select_tests.py; just test' 'python3 bin/select_tests.py --ci'
printf 'LABEL = "ci::full-tests"\nFULL_SUITE = ["tests"]\nchanged_paths = []\n' >bin/select_tests.py
printf '      - run: bash tests/run.sh\n' >>"$CI"

# The tool is not the test entry point, which is its own finding.
fixture selector-shared-tool "missing-test-entry lefthook.yml MEDIUM
missing-test-entry $CI MEDIUM"
two_sides 'pytest --testmon' 'pytest -q --testmon $FULL_SUITE'
printf '    env:\n      FULL: contains(labels, "full")\n' >>"$CI"

fixture selector-shared-recipe ""
two_sides 'just picked' 'just picked'
printf 'picked:\n    git diff --name-only | xargs bash tests/run.sh || just run-full ci::full-tests\n    FULL_SUITE=1\n' >>justfile

fixture selector-push-only "unshared-test-selector $CI MEDIUM"
two_sides 'bash bin/select.sh' 'just test'
selector_script "$PUSH_SEL"

fixture selector-ci-only "unshared-test-selector lefthook.yml MEDIUM"
two_sides 'bash tests/run.sh' 'bash bin/select.sh'
selector_script "$PUSH_SEL"

fixture selector-different "unshared-test-selector lefthook.yml MEDIUM"
two_sides 'bash bin/select.sh' 'bash bin/ci-pick.sh'
selector_script "$PUSH_SEL"
selector_script bin/ci-pick.sh

# Two copies are two selectors, in any language. The bare `//` line is a comment.
fixture selector-different-js "unshared-test-selector lefthook.yml MEDIUM"
two_sides 'node bin/a.js; just test' 'node bin/b.js; just test'
printf '//\nconst changed_paths = [];\nconst label = "ci::full-tests";\nconst FULL_SUITE = 1;\n' >bin/a.js
command cp bin/a.js bin/b.js

# Copies stay two selectors when the diff sits inside a message, which the scan
# rewrites as it follows the script.
fixture selector-different-logged "unshared-test-selector lefthook.yml MEDIUM"
two_sides 'bash bin/select.sh' 'bash bin/ci-pick.sh'
for f in "$PUSH_SEL" bin/ci-pick.sh; do
    printf 'echo "files: $(git diff --name-only $BASE)"\n' >"$f"
    selector >>"$f"
    echo 'bash tests/run.sh' >>"$f"
done

# One name in two directories is two selectors, and so is one name for two
# consumers of an inline diff.
fixture selector-same-name "unshared-test-selector lefthook.yml MEDIUM"
two_sides 'bash bin/select.sh' 'bash ./ci/select.sh'
command mkdir ci
selector_script "$PUSH_SEL"
selector_script ci/select.sh

fixture selector-same-name-rooted "unshared-test-selector lefthook.yml MEDIUM"
two_sides 'bash $ROOT/bin/select.sh' 'bash $ROOT/ci/select.sh'
command mkdir ci
selector_script "$PUSH_SEL"
selector_script ci/select.sh

fixture selector-same-name-consumer "unshared-test-selector lefthook.yml MEDIUM"
two_sides 'git diff --name-only @{push} | bash bin/pick.sh' 'git diff --name-only origin/main | bash ci/pick.sh'
command mkdir ci
printf 'bash tests/run.sh\n' | command tee bin/pick.sh >ci/pick.sh
printf '      - run: run_full=1\n        if: contains(labels, "full")\n' >>"$CI"
printf '    full-suite:\n      run: "true"\n' >>lefthook.yml

# An unrelated script that shares the entry point's name is not on either side.
fixture selector-unrelated-name "untiered-tests lefthook.yml MEDIUM"
two_sides 'bash tests/run.sh' 'bash tests/run.sh'
command mkdir -p examples/x
selector >examples/x/run.sh

# Two selecting tools are two selectors.
fixture selector-different-tool "missing-test-entry lefthook.yml MEDIUM
missing-test-entry $CI MEDIUM
unshared-test-selector lefthook.yml MEDIUM"
two_sides 'pytest --testmon $FULL_SUITE' 'nx affected -t test $FULL_SUITE'
printf '    env:\n      FULL: contains(labels, "full")\n' >>"$CI"

# One tool in two spellings, whose only fallback is the entry point with --all.
fixture selector-tool-spelling ""
two_sides 'jest --changedSince=main; bash tests/run.sh --all' 'jest --changed-since=main; bash tests/run.sh --all'
printf '    env:\n      FULL: contains(labels, "full")\n' >>"$CI"

fixture selector-nx "missing-test-entry lefthook.yml MEDIUM
missing-test-entry $CI MEDIUM"
two_sides 'nx affected -t test || nx run-many --all -t test' 'nx  affected -t test'
printf '    env:\n      FULL: contains(labels, "full")\n' >>"$CI"

# Neither --all here runs every test.
fixture selector-unrelated-all "incomplete-test-selector lefthook.yml MEDIUM"
two_sides 'jest --changedSince=main; bash tests/run.sh --all-targets' 'jest --changedSince=main; bash tests/run.sh'
printf '      - run: git fetch --all\n    env:\n      FULL: contains(labels, "full")\n' >>"$CI"

# Only CI's selector is incomplete, so only CI gets the fallback row.
fixture selector-one-incomplete "unshared-test-selector lefthook.yml MEDIUM
incomplete-test-selector $CI MEDIUM"
two_sides 'bash bin/select.sh' 'bash bin/ci-pick.sh'
selector_script "$PUSH_SEL"
printf 'git diff --name-only | xargs bash tests/run.sh\nLABEL=ci::full-tests\n' >bin/ci-pick.sh

# The fallback sits on the hook line, not in the selecting script.
fixture selector-fallback-at-call ""
two_sides 'bash bin/select.sh || bash tests/run.sh --all' 'bash bin/select.sh'
printf 'git diff --name-only | xargs bash tests/run.sh\nLABEL=ci::full-tests\n' >"$PUSH_SEL"

# A directory the scan cannot read leaves the name, which both sides share.
for how in variable dotdot; do
    fixture "selector-dir-$how" ""
    dir='$A/$B'
    [ "$how" = variable ] || dir=bin/../ci
    two_sides "bash $dir/select.sh; just test" "bash $dir/select.sh; just test"
    command mkdir ci
    selector_script "$PUSH_SEL"
    selector_script ci/select.sh
done

# A path with a space is never matched, so that script does not count as reached.
fixture selector-dir-space "untiered-tests lefthook.yml MEDIUM"
two_sides 'bash $A/$B/select.sh; just test' 'bash $A/$B/select.sh; just test'
command mkdir "my dir"
selector_script "my dir/select.sh"

# Both sides hand their diff to one script that is not in the repo.
fixture selector-untracked-consumer ""
two_sides 'git diff --name-only @{push} | bash gen/pick.sh; just test' 'git diff --name-only origin/main | bash gen/pick.sh; just test'
printf '      - run: run_full=1\n        if: contains(labels, "full")\n' >>"$CI"

# Every wording that counts as a fallback, with the label worded the other way.
for how in full-run full-matrix fall-back falls-open falling-back; do
    fixture "selector-says-$how" ""
    two_sides 'bash bin/select.sh' 'bash bin/select.sh'
    printf 'git diff --name-only | xargs bash tests/run.sh || echo "%s"\n' "$how" >"$PUSH_SEL"
    printf '    env:\n      ALL: full_labels\n' >>"$CI"
done

# The other side runs no tests at all: the selector is still on one side only, and
# it is still checked.
fixture selector-ci-runs-nothing "missing-test-entry $CI MEDIUM
unshared-test-selector $CI MEDIUM
incomplete-test-selector lefthook.yml MEDIUM"
two_sides 'git diff --name-only | xargs bash tests/run.sh' 'true'

fixture selector-push-runs-nothing "missing-test-entry lefthook.yml MEDIUM
unshared-test-selector lefthook.yml MEDIUM
incomplete-test-selector $CI MEDIUM
incomplete-test-selector $CI MEDIUM"
two_sides 'true' 'git diff --name-only | xargs bash tests/run.sh'

# With no CI there are not two files to compare, but the selector is still checked.
fixture selector-no-ci "missing-ci-config $CI HIGH
incomplete-test-selector lefthook.yml MEDIUM"
two_sides 'git diff --name-only | xargs bash tests/run.sh' 'just test'
command rm "$CI"

# One command on both sides is one selector, however each file quotes or lists it.
for how in plain quoted; do
    fixture "selector-same-command-$how" ""
    q=
    [ "$how" = plain ] || q='"'
    two_sides 'npx turbo run test --affected $FULL_SUITE; just test' "${q}npx turbo run test --affected \$FULL_SUITE; just test$q"
    printf '    env:\n      FULL: contains(labels, "full")\n' >>"$CI"
done

# Every name the entry point can have is left out, not only run.sh.
for name in run-all run_all; do
    fixture "selector-different-inline-$name" "unshared-test-selector lefthook.yml MEDIUM"
    two_sides "git diff --name-only @{push} | bash tests/$name.sh \$FULL_SUITE" "git diff --name-only origin/main | bash tests/$name.sh \$FULL_SUITE"
    command mv tests/run.sh "tests/$name.sh"
    edit justfile "s#tests/run[.]sh#tests/$name.sh#"
    printf '    env:\n      FULL: contains(labels, "full")\n' >>"$CI"
done

# The entry point alone does not make two inline selectors one.
fixture selector-different-inline "unshared-test-selector lefthook.yml MEDIUM
incomplete-test-selector lefthook.yml MEDIUM
incomplete-test-selector $CI MEDIUM
incomplete-test-selector $CI MEDIUM"
two_sides 'git diff --name-only @{push} | xargs bash tests/run.sh' 'git diff --name-only origin/main | xargs bash tests/run.sh'

# One shared selector gets one fallback row, not one per side. The label's own line
# mentions the full suite, which is the override and not the fallback.
fixture selector-no-fallback "incomplete-test-selector lefthook.yml MEDIUM"
two_sides 'bash bin/select.sh' 'bash bin/select.sh'
printf 'case "$PR_LABELS" in *ci::full-tests*) full_suite=1 ;; esac\ngit diff --name-only | xargs bash tests/run.sh\n' >"$PUSH_SEL"

# A comment that claims the fallback is not one.
fixture selector-fallback-in-comment "incomplete-test-selector lefthook.yml MEDIUM"
two_sides 'bash bin/select.sh' 'bash bin/select.sh'
printf '# falls back to the full suite\ngit diff --name-only | xargs bash tests/run.sh # ci::full-tests\nLABEL=ci::full-tests\n' >"$PUSH_SEL"

fixture selector-no-label "incomplete-test-selector $CI MEDIUM"
two_sides 'bash bin/select.sh' 'bash bin/select.sh'
selector_script "$PUSH_SEL"
edit "$PUSH_SEL" '/ci::full-tests/d'

# A diff that only feeds a linter selects no tests.
fixture selector-lints-only "untiered-tests lefthook.yml MEDIUM"
two_sides 'bash tests/run.sh' 'just test'
printf '    changed-lint:\n      run: git diff --name-only | xargs shellcheck\n' >>lefthook.yml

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

# The same repo with a selecting line on one side: no code, so no selector row.
fixture no-code-selector ""
command rm -r bin/a.py bin/b.sh tests ruff.toml
edit justfile '/tests.run.sh/d'
edit lefthook.yml 's#bash tests/run.sh#git diff --name-only#'

# --- scans -------------------------------------------------------------------
scan() { # impl name
    cd "$FX/$2"
    local rc=0
    if [ "$1" = py ]; then
        python3 "$SK/patterns.py" "$WORKDIR/list" >"$OUT/$2.$1.raw" 2>"$OUT/$2.$1.err" || rc=$?
    else
        PATTERNS_FORCE_BASH=1 bash "$SK/patterns.sh" "$WORKDIR/list" >"$OUT/$2.$1.raw" 2>"$OUT/$2.$1.err" || rc=$?
    fi
    printf '%s' "$rc" >"$OUT/$2.$1.rc"
}

n=0
for name in $NAMES; do
    (
        cd "$FX/$name"
        command git init -q .
        command git add -A
        for impl in $IMPLS; do scan "$impl" "$name"; done
    ) &
    n=$((n + 1))
    [ $((n % BATCH)) -ne 0 ] || wait
done
wait
cd "$REPO_ROOT"

rows() { # impl name -> `category file certainty`, sorted
    command awk -F '\t' -v r="$FX/$2/" 'index($1, r) == 1 { $1 = substr($1, length(r) + 1) }
        { print $3 " " $1 " " $5 }' "$OUT/$2.$1.raw" | command sort
}

test_fixture() {
    local impl
    for impl in $IMPLS; do
        assert_equals "0" "$(command cat "$OUT/$CASE.$impl.rc")" "$CASE ($impl): exits 0"
        assert_equals "$(command cat "$OUT/$CASE.want")" "$(rows "$impl" "$CASE")" "$CASE ($impl): exact row set"
        assert_equals "" "$(command cat "$OUT/$CASE.$impl.err")" "$CASE ($impl): nothing on stderr"
    done
    [ "$IMPLS" = sh ] ||
        assert_equals "$(command cat "$OUT/$CASE.sh.raw")" "$(command cat "$OUT/$CASE.py.raw")" "$CASE: runtimes emit identical bytes"
}

# A suite that tested only the fallback must not read as a full pass.
test_python_half_ran() {
    if [ "$IMPLS" = sh ]; then
        skip_test "no python3 >= 3.11: patterns.py and runtime parity were not tested"
        return
    fi
    assert_equals "sh py" "$IMPLS" "both runtimes ran"
}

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
    assert_contains "$(command cat "$OUT/tool-config-name-only.sh.raw")" "dprint is in neither" "a config filename is not a run of the tool"
}

test_selector_rows_name_both_sides() {
    local name row
    for name in push-only ci-only different; do
        row="$(command cat "$OUT/selector-$name.sh.raw")"
        assert_contains "$row" "bin/select.sh" "selector-$name names the selector"
        assert_contains "$(printf "%s" "$row" | command cut -f4)" "lefthook.yml" "selector-$name names the hook file"
        assert_contains "$(printf '%s' "$row" | command cut -f4)" "$CI" "selector-$name names the CI file"
    done
    assert_contains "$(command cat "$OUT/selector-different.sh.raw")" \
        "pre-push (lefthook.yml via bin/select.sh) and CI ($CI via bin/ci-pick.sh)" "two selectors are both named"
    assert_contains "$(command cat "$OUT/selector-ci-only.sh.raw")" \
        "pre-push (lefthook.yml) shows no test selector" "the side without one is named"
    assert_contains "$(command cat "$OUT/selector-no-fallback.sh.raw")" "no full-suite fallback" "the fallback gap is named"
    assert_contains "$(command cat "$OUT/selector-no-label.sh.raw")" "ci::full-tests" "the label gap is named"
}

# This repo is the reference selector (bin/ci-select.sh, tests/lib/narrow.sh), so a
# row here is a false one. A copy without the pre-push script must get a row, which
# proves the scan reads this repo at all.
test_librarian_selector_is_silent() {
    local impl cmd out broken="$WORKDIR/librarian"
    command mkdir "$broken"
    command git -C "$REPO_ROOT" checkout-index -a --prefix="$broken/"
    command rm "$broken/bin/lefthook/pre-push/quality-gates.sh"
    command git -C "$broken" init -q .
    command git -C "$broken" add -A
    for impl in $IMPLS; do
        cmd="env PATTERNS_FORCE_BASH=1 bash $SK/patterns.sh"
        [ "$impl" = sh ] || cmd="python3 $SK/patterns.py"
        out="$(cd "$broken" && $cmd "$WORKDIR/list" 2>/dev/null)"
        assert_contains "$out" "missing-test-entry" "$impl: a librarian with no pre-push script gets a row"
        out="$(cd "$REPO_ROOT" && $cmd "$WORKDIR/list" 2>/dev/null)"
        assert_equals "0" "$?" "$impl: librarian was scanned"
        assert_not_contains "$out" "test-selector" "$impl: librarian has one complete selector"
        assert_not_contains "$out" "untiered-tests" "$impl: and it is seen as a selector"
        assert_not_contains "$out" "missing-test-entry" "$impl: its pre-push is followed to the entry point"
    done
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
    local impl cmd rc out
    printf 'diff --git a/x b/x\n' >"$WORKDIR/diff"
    command mkdir "$WORKDIR/notable"
    command cp "$SK/patterns.sh" "$SK/patterns.py" "$WORKDIR/notable/"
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
run_test test_selector_rows_name_both_sides "a selector row names both sides"
run_test test_librarian_selector_is_silent "librarian's own selector yields no row"
run_test test_docs_gaps_are_named "the docs row names exactly the missing commands"
run_test test_input_contract "input contract: empty list, diff, missing table"
run_test test_runs_from_a_subdirectory "the scan starts at the git root"
run_test test_git_failure_is_loud "a git failure is an error, not a clean scan"
run_test test_crafted_line_is_quick "a crafted echo line cannot stall the scan"
run_test test_hostile_ci_name "a hostile workflow name cannot forge a row"
run_test test_table_matches_core "baseline.tsv agrees with core.md"
run_test test_table_matches_slices "baseline.tsv agrees with the language slices"

generate_report
