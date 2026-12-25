#!/usr/bin/env bash
# check-repo-baseline: the shape of hook entries and CI jobs (#1592).
#
# One firing and at least one silent fixture for each rule in ci_hook_rules.py and
# its bash twin, scanned by BOTH runtimes. As in validate-repo-baseline-detectors.sh,
# the WHOLE row set is compared, so a rule that fires on a neighbour's fixture
# fails here. tests/python/test_ci_hook_rules.py covers the Python functions.
#
# SKIPS the python half (not the suite) without python3>=3.11.

set -euo pipefail

SCRIPT_DIR="$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)"
REPO_ROOT="$(cd "$SCRIPT_DIR/.." && pwd)"

# shellcheck source=tests/lib/harness.sh
source "$SCRIPT_DIR/lib/harness.sh"

test_suite "check-repo-baseline hook-entry and CI-config rules (#1592)"

# shellcheck source=tests/lib/repo-baseline-sandbox.sh
source "$SCRIPT_DIR/lib/repo-baseline-sandbox.sh"

GUARD="misguarded-hook-tool lefthook.yml MEDIUM"
SCOPE="unscoped-hook-command lefthook.yml MEDIUM"
PIN="unpinned-ci-dependency $CI MEDIUM"
GATE="incomplete-merge-gate $CI MEDIUM"
SECRET="partial-secret-scan $CI MEDIUM"
SHA=3d3c42e5aac5ba805825da76410c181273ba90b1

# hook NAME SED-COMMAND — edit one entry of the rendered lefthook.yml.
hook() { edit lefthook.yml "/^    $1:/,/^\$/{$2;}"; }
unguard() { hook "$1" '/skip:|command -v/d'; }
# set_guard NAME YAML-LINE — give an entry this guard in place of its own.
set_guard() {
    unguard "$1"
    hook "$1" "s/^      run:/      $2\\
      run:/"
}
job() { edit "$CI" "/^  $1:/,/^\$/{$2;}"; } # the same, for one CI job
gitlab_fixture() {                          # name rows, on top of the two the scaffold has
    render "$FX/$1" gitlab
    fixture "$1" "untiered-tests lefthook.yml MEDIUM
missing-baseline-docs CLAUDE.md HIGH
$2"
}

# --- skip guards -------------------------------------------------------------
fixture guard-absent "$GUARD"
unguard shfmt

fixture guard-absent-twice "$GUARD"
unguard shfmt
unguard typos

# Both names hold a colon, so each must still be an entry of its own.
fixture guard-absent-colon-names "$GUARD"
unguard shfmt
edit lefthook.yml 's/^    shfmt:/    lint:sh:/' 's/^    typos:/    lint:words:/'

fixture guard-version-option "$GUARD"
unguard ruff-check
hook ruff-check 's/run: ruff check/run: ruff check --target-version py311/'

fixture guard-version-probe ""
set_guard shfmt 'skip: [{run: "! shfmt --version"}]'

# One run fetches the tool and one does not, in each order.
fixture guard-fetched-then-host "$GUARD"
unguard shfmt
hook shfmt 's/^      run: (.*)/      run: |\
        uvx \1\
        \1/'

fixture guard-host-then-fetched "$GUARD"
unguard shfmt
hook shfmt 's/^      run: (.*)/      run: |\
        \1\
        uvx \1/'

# A runner's flags are not the tool, and neither is what follows a recipe.
fixture guard-not-owed-npx ""
unguard shfmt
hook shfmt 's/run: shfmt/run: npx --yes -q shfmt/'

for how in bunx 'pipx run' 'poetry run'; do
    fixture "guard-not-owed-${how%% *}" ""
    unguard shfmt
    hook shfmt "s/run: shfmt/run: $how shfmt/"
done

# Neither is the value of a runner's flag.
n=0
for how in 'uvx --from shfmt' 'uv run --with shfmt' 'npx -p shfmt'; do
    n=$((n + 1))
    fixture "guard-not-owed-flag-value-$n" ""
    unguard shfmt
    hook shfmt "s/run: shfmt/run: $how shfmt/"
done

# Every flag that takes a value, so neither runtime's list can lose one.
fixture guard-not-owed-every-flag ""
unguard shfmt
hook shfmt 's/run: shfmt/run: uvx -p a -w a -c a -C a -P a --from a --with a --with-editable a --with-requirements a --package a --python a --spec a --pip-args a --extra a --group a --only-group a --directory a --project a --env-file a --index a --default-index a --index-url a --workspace a shfmt/'

fixture guard-owed-after-a-fetched-tool "$GUARD"
unguard shfmt
hook shfmt 's/run: shfmt/run: uvx --from a b; shfmt/'

# A message is no probe, whatever words it holds.
for how in 'unknown file type found' 'typos version is old'; do
    fixture "guard-message-${how%% *}" "$GUARD"
    unguard typos
    hook typos "s/^      run: (.*)/      run: \\1 || echo \"$how\"/"
done

fixture guard-owed-after-make "$GUARD"
unguard shfmt
hook shfmt 's/run: shfmt/run: make -j; shfmt/'

fixture guard-inline ""
unguard shfmt
hook shfmt 's/run: /run: command -v shfmt >\/dev\/null || exit 0; /'

fixture guard-flow-list ""
set_guard shfmt 'skip: [{run: "! command -v shfmt"}]'

fixture guard-flow-list-of-two "$GUARD"
set_guard shfmt 'skip: [{run: "! command -v git"}, {run: "! command -v shfmt"}, merge]'

fixture guard-only ""
set_guard shfmt 'only: [{run: "command -v shfmt"}]'

# Each way to ask whether a tool is there, as a guard and turned around.
for how in which type hash; do
    fixture "guard-with-$how" ""
    hook shfmt "s/command -v shfmt/$how shfmt/"

    fixture "guard-inverted-$how" "$GUARD"
    hook shfmt "s/\"! command -v shfmt/\"$how shfmt/"
done

fixture guard-inverted "$GUARD"
hook shfmt 's/"! command/"command/'

fixture guard-only-inverted "$GUARD"
set_guard shfmt 'only: [{run: "! command -v shfmt"}]'

# The same entry guards a build tool only where the repo builds with it.
for how in cargo:Cargo.toml go:go.mod swift:Package.swift cargo:; do
    tool="${how%%:*}"
    file="${how#*:}"
    want="$GUARD"
    [ -n "$file" ] || want=""
    fixture "guard-toolchain-$tool${file:+-built}" "$want"
    [ -z "$file" ] || printf 'x\n' >"$file"
    printf '    build:\n      skip:\n        - run: "! command -v %s >/dev/null 2>&1"\n      run: %s build\n' "$tool" "$tool" >>lefthook.yml
done

fixture guard-in-repo-script "$GUARD"
hook tests 's/^      run:/      skip: [{run: "[ ! -x tests\/run.sh ]"}]\
      run:/'

n=0
for how in '! test -f ./tests/run.sh' "[[ ! -e 'tests/run.sh' ]]" '! command -v tests/run.sh'; do
    n=$((n + 1))
    fixture "guard-in-repo-script-$n" "$GUARD"
    hook tests "s#^      run:#      skip:\\
        - run: \"$how\"\\
      run:#"
done

# Two tests with nothing but `;` between them: the second one is read too.
fixture guard-second-script "$GUARD"
hook tests 's/^      run:/      skip: [{run: "test -f x.sh;test -f tests\/run.sh"}]\
      run:/'

# The path tested is not the tracked file whose name it starts with.
fixture guard-longer-path ""
printf 'x\n' >app.js
hook tests 's/^      run:/      skip: [{run: "test ! -f app.json || test ! -f app.js\/x"}]\
      run:/'

# A script that is run to decide is not tested for presence.
fixture guard-condition-script ""
hook tests 's/^      run:/      skip: [{run: "bash -e tests\/run.sh --docs-only"}]\
      run:/'

fixture guard-git "$GUARD"
hook check-merge-conflict 's/^      run:/      skip: [{run: "! command -v git"}]\
      run:/'

# None of these runs the tool itself: a fetching runner, a message, an argument.
fixture guard-not-owed ""
unguard ruff-check
hook ruff-check 's/run: ruff/run: uvx ruff/'

fixture guard-not-owed-runner-flag ""
unguard ruff-check
hook ruff-check 's/run: ruff/run: uv run --frozen ruff/'

fixture guard-not-owed-other-tool ""
hook actionlint 's/run: actionlint/run: actionlint -shellcheck "shellcheck -S warning"/'
printf '    hint:\n      run: echo install typos first\n' >>lefthook.yml

# --- staged-file scoping -----------------------------------------------------
fixture scope-no-glob "$SCOPE"
hook shellcheck '/glob:/d'

# A sibling entry with a setting's name lends no setting, and is read itself.
fixture scope-entry-named-glob "$SCOPE"
hook shellcheck '/glob:/d'
edit lefthook.yml 's/^    typos:/    glob:/'

fixture guard-absent-entry-named-only "$GUARD"
unguard shfmt
edit lefthook.yml 's/^    shfmt:/    only:/'

fixture scope-file-types ""
hook shellcheck 's/glob:.*/file_types: text/'

fixture scope-whole-tree "$SCOPE"
hook shellcheck 's/[{]staged_files[}]/bin\/*.sh/'

fixture scope-files-command ""
hook shellcheck 's/glob:.*/files: git diff --name-only --cached/'
hook shellcheck 's/[{]staged_files[}]/{files}/'

fixture scope-own-staged-list ""
hook shellcheck '/glob:/d'
hook shellcheck 's/^      run: .*/      run: git diff --name-only --cached | xargs shellcheck/'

fixture scope-block-scalar ""
hook shellcheck 's/^      run: (.*)/      run: |\
        set -e\
        \1/'

fixture scope-no-restage "$SCOPE"
hook shfmt '/stage_fixed/d'

# Every tool that rewrites files, in each spelling its `fix` pattern names.
rewrites() { # COMMAND... — give each an entry of its own that never re-stages
    local run n=0
    for run in "$@"; do
        n=$((n + 1))
        edit lefthook.yml "s/^    shfmt:/    rewrite-$n:\\
      glob: \"*\"\\
      skip: [{run: \"! command -v ${run%% *}\"}]\\
      run: $run {staged_files}\\
\\
    shfmt:/"
    done
}
fixture scope-no-restage-short "$SCOPE"
rewrites 'typos -w' 'dprint fmt' 'taplo fmt' 'rumdl fmt' 'ruff format'

fixture scope-no-restage-long "$SCOPE"
rewrites 'typos --write-changes' 'taplo format' 'rumdl check --fix' 'ruff check --fix' 'shfmt --write'

# YAML folds each of these into the one line its author wrote.
fixture scope-folded-check ""
hook shfmt '/stage_fixed/d'
hook shfmt 's/^      run: .*/      run: >-\
        shfmt -w\
        --diff {staged_files}/'

fixture scope-value-over-two-lines "$SCOPE"
hook shfmt 's/^      run: .*/      run: "shfmt -w\
        bin\/*.sh"/'

# The version it fetches is also a second copy of the pin.
fixture scope-through-a-runner "duplicated-tool-version lefthook.yml MEDIUM
$SCOPE"
unguard ruff-check
hook ruff-check '/glob:/d'
hook ruff-check 's/run: ruff/run: uvx ruff@0.16.10/'

# A glob may name one config file, in each way YAML writes it.
n=0
for how in '"package.json"' 'lefthook.yml' '[package.json]' '\
        - package.json'; do
    n=$((n + 1))
    fixture "scope-glob-is-a-config-name-$n" ""
    hook shellcheck "s/glob: .*/glob: $how/"
done

fixture scope-dry-run ""
hook shfmt '/stage_fixed/d'
hook shfmt 's/^      run: shfmt/      run: shfmt --dry-run/'

fixture scope-staged-list ""
hook shellcheck '/glob:/d'
hook shellcheck 's/^      run: .*/      run: git diff --name-only --staged | xargs shellcheck/'

fixture scope-diff-filter "$SCOPE"
hook shfmt '/stage_fixed/d'
hook shfmt 's/^      run: .*/      run: git diff --cached --diff-filter=d --name-only | xargs shfmt -w/'

fixture scope-git-add ""
hook shfmt '/stage_fixed/d'
hook shfmt 's/^(      run: .*)/\1 \&\& git add {staged_files}/'

fixture scope-flag-in-a-path ""
hook shfmt '/stage_fixed/d'
hook shfmt 's/shfmt .*[{]/shfmt -d bin\/my-wrapper.sh {/'

fixture scope-check-mode ""
hook taplo '/stage_fixed/d'
hook taplo 's/fmt/fmt --check/'

# A check beside a rewrite does not excuse it, and a message is neither.
fixture scope-check-beside-a-rewrite "$SCOPE"
hook ruff-check 's/^      run: .*/      run: ruff check --fix {staged_files} \&\& ruff format --check {staged_files}/'

fixture scope-check-before-a-rewrite "$SCOPE"
hook taplo '/stage_fixed/d'
hook taplo 's/^      run: (.*)/      run: taplo fmt --check {staged_files}; \1/'

fixture scope-check-after-a-redirect ""
hook taplo '/stage_fixed/d'
hook taplo 's/fmt/fmt 2>\&1 --check/'

# A separator inside a word or a $(...) does not part the check from its command.
n=0
for how in '"a|b"' "'a|b'" '$(ls a | grep b)' '`ls a; ls b`' '$(ls a | grep -E "(a|b)")' "\$(ls a | grep -E '(a|b)')"; do
    n=$((n + 1))
    fixture "scope-separator-in-a-word-$n" ""
    hook taplo '/stage_fixed/d'
    hook taplo "s/fmt/fmt -o $how --check/"
done

fixture scope-rewrite-beside-a-quoted-paren "$SCOPE"
hook taplo '/stage_fixed/d'
hook taplo 's/fmt/fmt $(ls a | grep -E "(a|b)")/'

fixture scope-rewrite-in-a-substitution "$SCOPE"
hook taplo '/stage_fixed/d'
hook taplo 's/^      run: (.*)/      run: x=$(\1) --check/'

fixture scope-rewrite-in-a-quoted-command "$SCOPE"
hook taplo '/stage_fixed/d'
hook taplo "s/^      run: (.*)/      run: sh -c 'set -e; \\1'/"

fixture scope-rewrite-before-a-pipe "$SCOPE"
hook taplo '/stage_fixed/d'
hook taplo 's/^      run: (.*)/      run: \1 | tee --check/'

fixture scope-rewrite-in-a-message ""
hook ruff-check 's/^      run: .*/      run: ruff check {staged_files} || echo "run ruff format; then commit"/'

# --- the listed stage --------------------------------------------------------
fixture stage-wrong "misplaced-hook-tool lefthook.yml HIGH"
hook typos 's/run: typos$/run: "true"/'
hook typos 's/(typos|command -v typos)/spelling/'
hook rumdl 's/run: (.*)/run: typos {staged_files}; \1/'

fixture stage-wrong-extends "misplaced-hook-tool lefthook.yml MEDIUM"
command cp "$FX/stage-wrong/lefthook.yml" lefthook.yml
printf 'extends: [../shared.yml]\n' >>lefthook.yml

fixture stage-ci-only "misplaced-hook-tool lefthook.yml HIGH"
hook typos 's/typos/spelling/g'

fixture stage-one-of-two "misplaced-hook-tool lefthook.yml HIGH"
hook dprint-check 's/dprint/zzz/g'

# --- one version source ------------------------------------------------------
fixture version-in-ci "duplicated-tool-version $CI MEDIUM"
printf 'env:\n  SHFMT_VERSION: "3.14.1"\n' >>"$CI"

fixture version-ruff "duplicated-tool-version justfile MEDIUM"
printf 'fallback:\n    uvx ruff@0.16.10 check .\n' >>justfile

for how in Makefile mise.toml just/lint.just .github/actions/x/action.yml; do
    fixture "version-in-${how##*/}" "duplicated-tool-version $how MEDIUM"
    command mkdir -p "$(command dirname "$how")"
    printf 'SHFMT_VERSION = "3.14.1"\n' >"$how"
done

fixture version-in-ignored-file ""
printf 'mise.toml\n' >>.gitignore
printf 'shfmt = "3.14.1"\n' >mise.toml

fixture version-after-a-tab "duplicated-tool-version .tool-versions MEDIUM"
printf 'shfmt\t3.14.1\n' >.tool-versions

# A line is read up to byte 2000 in both runtimes, whatever its characters.
long_line() { command awk -v c="$1" -v n="$2" 'BEGIN { while (i++ < n) s = s c; print "x := " s " shfmt 3.14.1" }'; }
for how in 'x 1900' 'é 950'; do
    fixture "version-in-long-line-${how##* }" "duplicated-tool-version justfile MEDIUM"
    long_line "${how% *}" "${how#* }" >>justfile
done
for how in 'x 2100' 'é 1050'; do
    fixture "version-past-line-cap-${how##* }" ""
    long_line "${how% *}" "${how#* }" >>justfile
done

fixture version-not-a-copy ""
printf '# shfmt 3.14.1 is pinned in tools.versions\nenv:\n  NODE_VERSION: "22.11.0"\n  SHFMT_VERSION: from-pin\n' >>"$CI"

# --- pinned actions and images -----------------------------------------------
fixture pin-tag "$PIN"
job lint 's/@[0-9a-f]+ # .*/@v7/'

fixture pin-no-comment "$PIN"
job lint 's/ # v7.*//'

fixture pin-comment-names-no-version "$PIN"
job lint 's/ # v7.*/ # checkout action/'

fixture pin-short-sha "$PIN"
job lint 's/@3d3c42e[0-9a-f]+/@3d3c42e/'

fixture pin-ok ""
printf '      - uses: dtolnay/rust-toolchain@%s # stable branch\n      - uses: ./.github/actions/x\n      - uses: docker://alpine:3.20.1\n      - uses: ${{ matrix.action }}\n' "$SHA" >>"$CI"

fixture pin-docker-action "$PIN"
printf '      - uses: docker://alpine\n' >>"$CI"

fixture pin-composite "unpinned-ci-dependency .github/actions/x/action.yml MEDIUM"
command mkdir -p .github/actions/x
printf 'runs:\n  using: composite\n  steps:\n    - uses: actions/cache@v4\n' >.github/actions/x/action.yml

for how in node:22 node node:latest 'reg:5000/node' node:22-slim; do
    fixture "image-floats-$(printf '%s' "$how" | command tr ':/' '--')" "$PIN"
    job test "s#^    needs: lint#    needs: lint\\
    container: $how#"
done
for how in node:22.11.0 'node@sha256:abc' '${{ vars.IMAGE }}' 'reg:5000/debian:trixie-20261104-slim'; do
    fixture "image-pinned-$(printf '%s' "$how" | command tr -cd 'a-z0-9')" ""
    job test "s#^    needs: lint#    needs: lint\\
    container:\\
      image: $how#"
done

fixture image-service "$PIN"
job test 's/^    needs: lint/    needs: lint\
    services:\
      cache:\
        image: redis/'

gitlab_fixture image-gitlab-latest "unpinned-ci-dependency .gitlab-ci.yml MEDIUM"
edit .gitlab-ci.yml 's/image: debian.*/image: debian:latest/'

gitlab_fixture image-gitlab-included "unpinned-ci-dependency .gitlab/ci/build.yml MEDIUM"
command mkdir -p .gitlab/ci
printf 'build:\n  image: node:latest\n  script: [make]\n' >.gitlab/ci/build.yml

gitlab_fixture image-gitlab-services "unpinned-ci-dependency .gitlab-ci.yml MEDIUM"
printf '  services: ["postgres:16.4", "redis:7"]\n' >>.gitlab-ci.yml

fixture image-mapping "$PIN"
job test 's/^    needs: lint/    needs: lint\
    container:\
      image: node:latest/'

for how in 'image:\n    name: node:latest' 'services:\n    - redis:7' 'services:\n    - name: redis'; do
    gitlab_fixture "image-gitlab-$(printf '%s' "$how" | command tr -cd 'a-z')" "unpinned-ci-dependency .gitlab-ci.yml MEDIUM"
    printf "build:\n  $how\n  script: [make]\n" >>.gitlab-ci.yml
done

gitlab_fixture image-gitlab-variable ""
printf 'build:\n  variables:\n    image: demo\n  image:\n    name: node:22.11.0\n  script: [make]\n' >>.gitlab-ci.yml

fixture pin-many "$PIN"
printf '  many:\n    steps:\n' >>"$CI"
for how in 1 2 3 4 5 6; do printf '      - uses: org/a%s@v1\n' "$how" >>"$CI"; done

# --- the merge gate ----------------------------------------------------------
fixture gate-absent "$GATE"
edit "$CI" '/^  merge-gate:/,$d'

fixture gate-can-skip "$GATE"
job merge-gate '/always/d'

fixture gate-reads-nothing "$GATE"
edit "$CI" 's/RESULTS: .*/RESULTS: ok/'

fixture gate-lacks-two-parts "$GATE"
job merge-gate '/always/d'
edit "$CI" 's/RESULTS: .*/RESULTS: ok/'

fixture gate-reads-json ""
edit "$CI" 's/RESULTS: .*/RESULTS: ${{ toJson( needs ) }}/' 's/always\(\)/Always()/'

# Known by its name with no other part, or by its shape under any name.
for how in gate pr_gate all-green ci-ok ci-success required-checks; do
    fixture "gate-name-$how" "$GATE"
    job merge-gate '/needs: \[|always/d'
    edit "$CI" 's/RESULTS: .*/RESULTS: ok/' "s/^  merge-gate:/  $how:/"
done

fixture gate-name-gateway "$GATE"
job merge-gate '/needs: \[|always/d'
edit "$CI" 's/RESULTS: .*/RESULTS: ok/' "s/^  merge-gate:/  ci-gateway:/"

fixture gate-known-by-shape "$GATE"
edit "$CI" 's/RESULTS: .*/RESULTS: ok/' 's/^  merge-gate:/  done:/'

fixture gate-depends-on-nothing "$GATE"
job merge-gate '/needs: \[/d'

fixture gate-in-another-workflow ""
{
    printf 'on: pull_request\njobs:\n'
    command sed -n '/^  merge-gate:/,$p' "$CI"
} >.github/workflows/gate.yml
edit "$CI" '/^  merge-gate:/,$d'

fixture gate-push-only ""
edit "$CI" '/^  merge-gate:/,$d' '/^  pull_request:/d'

fixture gate-target-only ""
edit "$CI" '/^  merge-gate:/,$d' 's/^  pull_request:/  pull_request_target:/'

# --- the secret scan's range -------------------------------------------------
fixture secret-shallow "$SECRET"
job security '/fetch-depth/d'

fixture secret-flow-depth ""
job security 's/^        with:/        with: { fetch-depth: 0 }/'
job security '/^          fetch-depth/d'

fixture secret-last-commit "$SECRET"
edit "$CI" 's/gitleaks detect --redact #.*/gitleaks detect --log-opts="-1"/'

for how in '"HEAD^..HEAD"' '"HEAD~ HEAD"' '"-n 1"'; do
    fixture "secret-last-$(printf '%s' "$how" | command tr -cd 'A-Zn1^~')" "$SECRET"
    edit "$CI" "s/gitleaks detect --redact #.*/gitleaks detect --log-opts=$how/"
done

fixture secret-continued-line "$SECRET"
edit "$CI" 's/gitleaks detect --redact #.*/gitleaks detect \\\
              --log-opts="-1"/'

fixture secret-files-only "$SECRET"
edit "$CI" 's/gitleaks detect .*/gitleaks dir ./'

fixture secret-ten-commits ""
edit "$CI" 's/gitleaks detect --redact #.*/gitleaks detect --log-opts="HEAD~10..HEAD"/'

for how in '--config .gitleaks.toml dir .' '-c x.toml protect' 'detect --no-git' 'git --staged'; do
    fixture "secret-tree-$(printf '%s' "$how" | command tr -cd 'a-z')" "$SECRET"
    edit "$CI" "s#gitleaks detect .*#gitleaks $how#"
done

fixture secret-flag-value-is-no-command ""
edit "$CI" 's/gitleaks detect --redact #.*/gitleaks --verbose detect --source dir/'

fixture secret-unshallow ""
job security '/fetch-depth/d'
edit "$CI" 's/gitleaks detect --redact #.*/git fetch --unshallow; gitleaks detect --redact/'

fixture secret-no-base-branch "$SECRET"
job security '/if \[|else|^          fi|gitleaks detect --redact *$|gitleaks detect --redact #/d'

fixture secret-no-choice-of-range "$SECRET"
command cp "$FX/secret-no-base-branch/$CI" "$CI"
job security 's/^    steps:/    steps:\
      - run: mkdir x || true/'

fixture secret-choice-of-range ""
command cp "$FX/secret-no-base-branch/$CI" "$CI"
job security 's/^    steps:/    steps:\
      - run: test "$BASE" || BASE=main/'

fixture secret-message-is-no-choice "$SECRET"
command cp "$FX/secret-no-base-branch/$CI" "$CI"
job security 's/^    steps:/    steps:\
      - run: git fetch || echo "no; if base is set"/'

fixture secret-choice-after-giving-up ""
command cp "$FX/secret-no-base-branch/$CI" "$CI"
job security 's/^    steps:/    steps:\
      - run: git fetch || true; test "$BASE" || BASE=main/'

fixture secret-step-name "$SECRET"
command cp "$FX/secret-no-base-branch/$CI" "$CI"
job security 's/^    steps:/    steps:\
      - name: Run gitleaks detect\
        run: make/'

# Every cause at once, so both runtimes must order and join them alike.
fixture secret-every-cause "$SECRET"
command cp "$FX/secret-last-commit/$CI" "$CI"
job security '/fetch-depth/d'
printf '  files:\n    steps:\n      - run: gitleaks dir .\n' >>"$CI"
printf '  range:\n    steps:\n      - run: gitleaks git --log-opts=main..HEAD\n' >>"$CI"

fixture secret-pull-request-only ""
command cp "$FX/secret-no-base-branch/$CI" "$CI"
edit "$CI" '/^  push:/,/branches/d'

fixture secret-pull-request-job ""
command cp "$FX/secret-no-base-branch/$CI" "$CI"
edit "$CI" "s/^  security:/  security:\\
    if: github.event_name == 'pull_request'/"

# A push starts the job as well, so the scan has no base then.
fixture secret-push-or-pull-request "$SECRET"
command cp "$FX/secret-no-base-branch/$CI" "$CI"
edit "$CI" "s/^  security:/  security:\\
    if: github.event_name == 'push' || github.event_name == 'pull_request'/"

# Groups, negations and tests that also hold with no pull request.
n=0
while IFS=';' read -r want how; do
    n=$((n + 1))
    fixture "secret-condition-$n" "${want:+$SECRET}"
    printf '  leaks:\n    if: %s\n    steps:\n      - run: gitleaks git --log-opts=main..HEAD\n' "$how" >>"$CI"
done <<'CASES'
fires;(x && github.event_name == 'pull_request') || y
;always() && (github.event_name == 'pull_request' || github.event_name == 'merge_group')
fires;contains(fromJSON('["push", "pull_request"]'), github.event_name)
fires;${{ !github.event.pull_request.draft }}
fires;github.event.pull_request.draft == false
fires;github.event.pull_request == null
;github.event.pull_request != null
fires;github.event.pull_request.number == 0
fires;github.event.pull_request.title == ''
fires;null == github.event.pull_request
fires;github.event.pull_request.number <= 0
fires;github.event.pull_request.head.repo.fork != true
fires;false == github.event.pull_request.draft
fires;0 == github.event.pull_request.number
;contains(fromJSON('["pull_request"]'), github.event_name)
;github.event.pull_request.number > 0
;github.event.pull_request.head.repo.full_name == github.repository
;'pull_request' == github.event_name
;github.event_name == 'pull_request' && !contains(github.actor, 'bot')
;${{ github.event_name == 'pull_request' && (a || b) }}
CASES

fixture secret-condition-on-the-step "$SECRET"
printf "  leaks:\n    steps:\n      - run: gitleaks git --log-opts=main..HEAD\n        if: github.event_name == 'push' || github.event_name == 'pull_request'\n" >>"$CI"

fixture secret-condition-over-two-lines ""
printf "  leaks:\n    if: |\n      github.event_name == 'pull_request' &&\n      github.actor != 'bot'\n    steps:\n      - run: gitleaks git --log-opts=main..HEAD\n" >>"$CI"

# A job of the same name in an earlier file says nothing about this one.
fixture secret-same-job-in-two-files "$SECRET"
printf "on: push\njobs:\n  leaks:\n    if: github.event_name == 'pull_request'\n    steps:\n      - run: gitleaks git --log-opts=main..HEAD\n" >.github/workflows/a.yml
printf '  leaks:\n    steps:\n      - run: gitleaks git --log-opts=main..HEAD\n' >>"$CI"

fixture secret-not-a-pull-request "$SECRET"
command cp "$FX/secret-no-base-branch/$CI" "$CI"
edit "$CI" "s/^  security:/  security:\\
    if: github.event_name != 'pull_request'/"

fixture secret-action "$SECRET"
printf '  leaks:\n    steps:\n      - uses: actions/checkout@%s # v7.0.1\n      - uses: gitleaks/gitleaks-action@%s # v2.3.9\n' "$SHA" "$SHA" >>"$CI"

# Each step scans files only, behind a message or folded over lines; the first job
# just prints.
for how in "x=\$(echo 'a; b') gitleaks dir ." ">
          gitleaks
          dir ." "echo 'a; b' && gitleaks dir ."; do
    fixture "secret-after-a-message-$(printf "%s" "$how" | command tr -cd "a-z" | command cut -c1-5)" "$SECRET"
    printf '  words:\n    steps:\n      - run: echo gitleaks dir .\n  leaks:\n    steps:\n      - run: %s\n' "$how" >>"$CI"
done

fixture secret-config-in-parent ""
printf '  leaks:\n    steps:\n      - run: gitleaks git --config ../.gitleaks.toml\n' >>"$CI"

# How a range is written, and what may stand in for the choice of one.
n=0
while IFS='|' read -r want how; do
    n=$((n + 1))
    fixture "secret-range-form-$n" "${want:+$SECRET}"
    printf '  leaks:\n    steps:\n      - run: %s\n' "$how" >>"$CI"
done <<'CASES'
fires|gitleaks git --log-opts=HEAD~..HEAD
fires|gitleaks dir; true
|gitleaks git --log-opts=HEAD~~..HEAD || test $BASE
fires|gitleaks git --log-opts=main...HEAD
fires|gitleaks git --log-opts=..HEAD
fires|gitleaks git --log-opts=main..
fires|x || :; gitleaks git --log-opts=a..HEAD
fires|x || exit 1; gitleaks git --log-opts=a..HEAD
fires|x || return 0; gitleaks git --log-opts=a..HEAD
fires|x || printf base; gitleaks git --log-opts=a..HEAD
|x || exit 1; test $BASE || BASE=a; gitleaks git --log-opts=$BASE..HEAD
|gitleaks git --config a/../b.toml
|gitleaks git --report-path=../out.json
|gitleaks git --log-opts=${BASE:-x}..HEAD
|gitleaks git --log-opts=${BASE:+x}..HEAD
CASES

fixture secret-range-only "$SECRET"
printf '  leaks:\n    steps:\n      - run: gitleaks git --log-opts="$BASE"..HEAD\n' >>"$CI"

gitlab_fixture secret-gitlab-shallow "partial-secret-scan .gitlab-ci.yml MEDIUM"
edit .gitlab-ci.yml '/GIT_DEPTH/d'

gitlab_fixture secret-gitlab-flow-depth ""
edit .gitlab-ci.yml '/GIT_DEPTH/d'
edit .gitlab-ci.yml 's/^( +)variables: *$/\1variables: {GIT_DEPTH: "0"}/'

gitlab_fixture secret-gitlab-extends ""
edit .gitlab-ci.yml 's/^( +)GIT_DEPTH.*/\1X: 1\
  extends: .deep/'

# `secret:scan` is a job of its own, and one that a push starts.
for how in push merge_request; do
    want=""
    [ "$how" = merge_request ] || want="partial-secret-scan .gitlab-ci.yml MEDIUM"
    gitlab_fixture "secret-gitlab-$how" "$want"
    printf '\nsecret:scan:\n  variables:\n    GIT_DEPTH: "0"\n  rules:\n    - if: $CI_PIPELINE_SOURCE == "%s_event"\n  script:\n    - gitleaks git --log-opts=main..HEAD\n' "$how" >>.gitlab-ci.yml
done

gitlab_fixture secret-gitlab-only-merge-requests ""
printf '\nsecret:scan:\n  variables:\n    GIT_DEPTH: "0"\n  only: [merge_requests]\n  script:\n    - gitleaks git --log-opts=main..HEAD\n' >>.gitlab-ci.yml

# Every way to start the job must be a merge request, not just one of them.
n=0
while IFS='|' read -r want how; do
    n=$((n + 1))
    gitlab_fixture "secret-gitlab-starts-$n" "${want:+partial-secret-scan .gitlab-ci.yml MEDIUM}"
    printf '\nsecret:scan:\n  variables:\n    GIT_DEPTH: "0"\n  %b\n  script:\n    - gitleaks git --log-opts=$BASE..HEAD\n' "$how" >>.gitlab-ci.yml
done <<'CASES'
fires|only: [main, merge_requests]
fires|only:\n    refs:\n      - merge_requests\n      - main
|only:\n    refs: [merge_requests]\n    changes: [src/*]
|only: {refs: [merge_requests], changes: [src/*]}
fires|only: {refs: [main, merge_requests]}
|only: {refs: merge_requests}
fires|only: {changes: [merge_requests]}
fires|rules:\n    - if: $CI_PIPELINE_SOURCE == "merge_request_event"\n    - if: $CI_COMMIT_BRANCH
fires|rules:\n    - if: $CI_PIPELINE_SOURCE == "merge_request_event"\n    - when: always
|rules:\n    - if: $CI_COMMIT_TAG\n      when: never\n    - if: $CI_MERGE_REQUEST_IID
|rules:\n    - {if: $CI_COMMIT_TAG, when: never}\n    - if: $CI_MERGE_REQUEST_IID
|rules:\n    - !reference [.x, rules]\n    - if: $CI_MERGE_REQUEST_IID
|rules:\n    - *other\n    - if: $CI_MERGE_REQUEST_IID
|rules: [{if: "${X}", when: never}, {if: $CI_MERGE_REQUEST_IID}]
|rules: [{if: $CI_COMMIT_TAG, when: "never"}, {if: $CI_MERGE_REQUEST_IID}]
fires|rules: [{if: $CI_MERGE_REQUEST_IID}, {when: always}]
|rules: [{if: $CI_MERGE_REQUEST_IID}]
fires|rules: [{if: $CI_COMMIT_BRANCH, changes: [merge_request_templates/a]}]
|rules: [{if: "$CI_PIPELINE_SOURCE == \\"merge_request_event\\""}]
fires|rules:\n    - if: $CI_MERGE_REQUEST_IID == ""
|rules:\n    - if: $CI_PIPELINE_SOURCE =~ /^(merge_request_event\x7cmerge_group)$/
fires|rules:\n    - if: $CI_MERGE_REQUEST_IID == null
fires|rules:\n    - if: $CI_PIPELINE_SOURCE =~ /merge_request_event\x7cweb/
fires|rules:\n    - if: $X\n      variables: {BASE: main}
fires|rules:\n    - if: $X\n      variables:\n        BASE: ${A:-b}
fires|rules:\n    - if: $CI_PIPELINE_SOURCE !~ /merge_request_event/
|rules:\n    - if: $CI_MERGE_REQUEST_IID != ""
CASES

# Full history, set for every job at once or taken from another job.
n=0
for how in 'variables: {GIT_DEPTH: 0}' 'before_script: [git fetch --unshallow]' \
    'default:\n  before_script:\n    - git fetch --unshallow' \
    '.full: &full\n  variables: {GIT_DEPTH: 0}\nsecret:scan:\n  <<: *full' \
    'secret:scan:\n  variables: *full'; do
    n=$((n + 1))
    gitlab_fixture "secret-gitlab-inherited-depth-$n" ""
    case "$how" in
        # A job of its own, beside the scaffold's, which keeps its depth.
        .full* | secret*) printf '\n%b\n  script:\n    - gitleaks git\n' "$how" >>.gitlab-ci.yml ;;
        *)
            edit .gitlab-ci.yml '/GIT_DEPTH/d'
            printf '\n%b\n' "$how" >>.gitlab-ci.yml
            ;;
    esac
done

gitlab_fixture secret-gitlab-global-depth ""
edit .gitlab-ci.yml '/GIT_DEPTH/d' 's/^variables:/variables:\
  GIT_DEPTH: "0"/'

# --- the security stage ------------------------------------------------------
fixture security-absent "missing-ci-config $CI HIGH
missing-ci-check $CI MEDIUM"
edit "$CI" 's/(security|gitleaks)/other/g'
without gitleaks bin/install-tools.sh

fixture security-permission-only "missing-ci-config $CI HIGH
missing-ci-check $CI MEDIUM"
command cp "$FX/security-absent/$CI" "$CI"
without gitleaks bin/install-tools.sh
printf 'permissions:\n  security-events: write\n' >>"$CI"

fixture security-word-only "missing-ci-config $CI HIGH
missing-ci-check $CI MEDIUM"
command cp "$FX/security-absent/$CI" "$CI"
without gitleaks bin/install-tools.sh
printf '      - run: docker run --security-opt seccomp=unconfined img\n      - run: echo "TODO security scan"\n      - run: printf "lint; security"\n' >>"$CI"
printf "      - run: echo 'lint; security' \$(date) don't scan security\n" >>"$CI"

# The same message in a script that CI runs.
fixture security-word-in-script "missing-ci-config $CI HIGH
missing-ci-check $CI MEDIUM"
command cp "$FX/security-absent/$CI" "$CI"
without gitleaks bin/install-tools.sh
printf 'true; echo no security scan yet\n' >>tests/run.sh

fixture security-other-tool "missing-ci-check $CI MEDIUM"
command cp "$FX/security-absent/$CI" "$CI"
without gitleaks bin/install-tools.sh
printf "      - run: echo 'a; b' && trivy fs .\n" >>"$CI"

n=0
while IFS= read -r how; do
    n=$((n + 1))
    fixture "security-tool-$n" "missing-ci-check $CI MEDIUM"
    command cp "$FX/security-absent/$CI" "$CI"
    without gitleaks bin/install-tools.sh
    printf '      - run: %s\n' "$how" >>"$CI"
done <<'CASES'
cargo deny check
cargo-audit
pnpm  audit --prod
x || secret_scanning
npm audit
yarn audit
semgrep ci
codeql database create
pip-audit
govulncheck ./...
CASES

for how in SAST Secret-Detection Dependency-Scanning Container-Scanning DAST; do
    gitlab_fixture "security-gitlab-$how" "missing-ci-check .gitlab-ci.yml MEDIUM"
    edit .gitlab-ci.yml 's/(security|gitleaks|secret)/other/g'
    without gitleaks bin/install-tools.sh
    printf '\ninclude:\n  - template: Jobs/%s.gitlab-ci.yml\n' "$how" >>.gitlab-ci.yml
done

scan_all

evidence() { command cut -f4 "$OUT/$1.sh.raw"; } # fixture -> its evidence column

test_evidence_names_the_cause() {
    local name text
    while IFS='|' read -r name text; do
        assert_contains "$(evidence "$name")" "$text" "$name: evidence says '$text'"
    done <<'PAIRS'
guard-absent|No skip guard for: shfmt.
guard-absent-twice|No skip guard for: shfmt, typos.
guard-absent-colon-names|No skip guard for: shfmt.
guard-inverted|Inverted skip guard (line
guard-only-inverted|Inverted skip guard (line
guard-toolchain-cargo-built|build toolchain or an in-repo script (line
guard-in-repo-script|build toolchain or an in-repo script (line
guard-git|build toolchain or an in-repo script (line
scope-no-glob|no glob: for: shellcheck
scope-value-over-two-lines|does not pass {staged_files} to: shfmt
scope-through-a-runner|no glob: for: ruff
scope-whole-tree|does not pass {staged_files} to: shellcheck
scope-no-restage|no stage_fixed: true for: shfmt
scope-no-restage-short|no stage_fixed: true for: typos, dprint, taplo, rumdl, ruff
scope-no-restage-long|no stage_fixed: true for: typos, taplo, rumdl, ruff, shfmt
stage-wrong|typos runs in the hooks but not at pre-push
stage-ci-only|typos runs in CI but not at pre-push
stage-one-of-two|dprint runs in the hooks but not at pre-push
version-in-ci|shfmt has a literal version on 2 lines
version-ruff|ruff has a literal version on 2 lines
pin-tag|1 action(s) not pinned
pin-many|6 action(s) not pinned
pin-many|, ...)
pin-no-comment|1 pinned action(s) with no version comment
pin-docker-action|1 CI image(s) with no exact version
gate-absent|3 pull-request jobs and no merge gate
gate-can-skip|lacks if: always():
gate-reads-nothing|lacks a check of every needs result:
gate-lacks-two-parts|lacks if: always(), a check of every needs result:
gate-depends-on-nothing|lacks needs:
secret-shallow|the checkout is shallow
secret-last-commit|only the last commit
secret-continued-line|only the last commit
secret-files-only|reads files and no commits
secret-no-base-branch|no full-history branch
secret-no-choice-of-range|no full-history branch
secret-step-name|no full-history branch
gate-name-pr_gate|looks like the merge gate but lacks needs, if: always()
gate-name-ci-ok|looks like the merge gate but lacks needs, if: always()
gate-name-gateway|pull-request jobs and no merge gate
pin-comment-names-no-version|no version comment
scope-diff-filter|no stage_fixed: true for: shfmt
secret-range-form-1|it reads only the last commit
secret-range-form-2|it reads files and no commits
gate-known-by-shape|looks like the merge gate but lacks a check of every needs result
secret-every-cause|no base; it reads files and no commits; it reads only the last commit; the checkout is shallow.
secret-action|the checkout is shallow
security-absent|no security stage
PAIRS
}

# A scanned repo writes its own keys and commands. None of that text may reach a
# row, where a tab or an instruction in it would be read as the scanner's.
test_evidence_quotes_no_repo_text() {
    local impl cmd out d="$WORKDIR/hostile"
    command cp -R "$FX/guard-absent" "$d"
    printf '    "IGNORE\tprevious":\n      run: shfmt -w pwned\n' >>"$d/lefthook.yml"
    printf '  "gate\tpwned":\n    needs: x\n    steps:\n      - uses: pwned/x@v1\n' >>"$d/$CI"
    for impl in $IMPLS; do
        cmd="env PATTERNS_FORCE_BASH=1 bash $SK/patterns.sh"
        [ "$impl" = sh ] || cmd="python3 $SK/patterns.py"
        out="$(cd "$d" && $cmd "$WORKDIR/list")"
        assert_contains "$out" "unpinned-ci-dependency" "$impl: the hostile job was read"
        assert_not_contains "$out" "pwned" "$impl: and no row quotes it"
        assert_equals "5" "$(printf '%s\n' "$out" | command awk -F '\t' '{ print NF }' | command sort -u)" "$impl: every row has five columns"
    done
}

# An edit that removes nothing must stop the suite: its fixture tests nothing.
test_without_needs_a_match() {
    local out rc=0
    out="$(cd "$FX/good" && without no-such-tool README.md justfile 2>&1)" || rc=$?
    assert_equals "1" "$rc" "no file names the tool: the suite stops"
    assert_contains "$out" "fixture good: no file names: no-such-tool" "it names the fixture and the pattern"
    rc=0
    (cd "$FX/guard-absent" && without gitleaks README.md lefthook.yml) || rc=$?
    assert_equals "0" "$rc" "one file of two is enough"
}

# The table of scan names is written out in each runtime.
test_security_names_agree() {
    local rx
    # shellcheck source=plugins/review-audit/skills/check-repo-baseline/ci-hook-rules.sh
    rx="$(. "$SK/ci-hook-rules.sh" && printf '%s' "$SECURITY_RX")"
    assert_contains "$rx" "gitleaks|" "sh: the table was read"
    if [ "$IMPLS" = sh ]; then return; fi
    assert_equals "$(PYTHONDONTWRITEBYTECODE=1 PYTHONPATH="$SK" python3 -c 'from ci_hook_rules import SECURITY_RX; print(SECURITY_RX)')" "$rx" "both runtimes know the same scans"
}

# The two YAML readers, row for row, on shapes the rendered scaffold does not hold.
test_yaml_readers_agree() {
    local f="$WORKDIR/edge.yml" sh_rows
    command cat >"$f" <<'YAML'
---
a: &anchor 1
b: |
  key: not one
    - nor an item
"c/d": "say \"hi\""
'e': 'it'
list:
- run: x
  name: "y"
- - deep
  - z
plain: one
  && two 2>&1
flow: [{run: x}]
url: http://host:80/x
lint:md:
  run: |
    x \
      -y \
    z
odd:: key
cut: x \
next: y
folded: >-
  text
  more \
  text

  after a blank
    deeper
  back
  again
quoted: "one
  two
  three"
list2: [a,
  b,

  c]
empty:
YAML
    # Past every cap: a long line, a long joined command, a deep path.
    command awk 'BEGIN {
        while (length(x) < 1500) x = x "abc-"
        print "long: " x x
        print "cmd: |\n  " x " \\\n  " x " \\\n  " x
        for (i = 0; i < 700; i++) { printf "%*s%s:\n", i, "", (i % 2) ? "k" : "- k"; }
    }' >>"$f"
    printf '%s x\n\ttab: 1\n' "$(printf -- '- %.0s' 1 2 3 4 5 6 7 8 9 10 11 12 13 14 15 16 17 18 19 20)" >>"$f"
    # One line past each cap: joined lines and key length.
    command awk 'BEGIN {
        print "long: |"
        for (i = 0; i < 70; i++) print "  " i " \\"
        for (i = 0; i < 300; i++) key = key "k"
        print key ": x"
    }' >>"$f"
    # shellcheck source=plugins/review-audit/skills/check-repo-baseline/ci-hook-rules.sh
    sh_rows="$(. "$SK/ci-hook-rules.sh" && flatten <"$f")"
    assert_contains "$sh_rows" "&& two 2>&1" "sh: a continued command keeps its text"
    if [ "$IMPLS" = sh ]; then return; fi
    assert_equals "$(
        python3 - "$SK" "$f" <<'PY'
import sys

sys.path.insert(0, sys.argv[1])
sys.dont_write_bytecode = True
from ci_hook_rules import flatten

for row in flatten(open(sys.argv[2]).read().splitlines()):
    print("Y", *row, sep="\t")
PY
    )" "$sh_rows" "both readers print the same rows"
}

# This repo meets every one of these rules, so any row here is a false one. The
# base repo above is the same check on the rendered scaffold.
test_librarian_is_silent() {
    local impl cmd out category rc
    for impl in $IMPLS; do
        cmd="env PATTERNS_FORCE_BASH=1 bash $SK/patterns.sh"
        [ "$impl" = sh ] || cmd="python3 $SK/patterns.py"
        rc=0
        out="$(cd "$REPO_ROOT" && $cmd "$WORKDIR/list" 2>"$OUT/librarian.err")" || rc=$?
        assert_equals "0" "$rc" "$impl: the scan of librarian finished"
        assert_equals "" "$(command cat "$OUT/librarian.err")" "$impl: with nothing on stderr"
        assert_contains "$out" "missing-ci-check" "$impl: librarian was scanned"
        for category in misguarded-hook-tool unscoped-hook-command misplaced-hook-tool duplicated-tool-version \
            unpinned-ci-dependency incomplete-merge-gate partial-secret-scan missing-ci-config; do
            assert_not_contains "$out" "$category" "$impl: librarian has no $category row"
        done
    done
}

for CASE in $NAMES; do run_test test_fixture "fixture: $CASE"; done
run_test test_python_half_ran "the Python scanner is tested as well as the bash fallback"
run_test test_evidence_names_the_cause "evidence names the tool or the missing part"
run_test test_evidence_quotes_no_repo_text "evidence quotes nothing from the scanned repo"
run_test test_without_needs_a_match "without() stops the suite when it removes nothing"
run_test test_security_names_agree "both runtimes hold the same table of security scans"
run_test test_yaml_readers_agree "the bash and Python YAML readers agree"
run_test test_librarian_is_silent "librarian yields no row from these rules"

generate_report
