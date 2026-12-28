# shellcheck shell=bash
# Fixtures for the secret scan's range: which commits a CI gitleaks job covers.
# Sourced by validate-repo-baseline-ci-hook-rules.sh, whose helpers and SHA it uses.
# The Python code under test is ci_jobs.py.

# shellcheck disable=SC2154 # the sandbox sets CI
SECRET="partial-secret-scan $CI MEDIUM"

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
fires;contains(fromJSON('["pull_request","schedule"]'), github.event_name)
fires;contains(fromJSON('["workflow_dispatch", "pull_request"]'), github.event_name)
;contains(fromJSON('["pull_request", "merge_group"]'), github.event_name)
;github.event_name == 'pull_request' && contains(fromJSON('["a", "b"]'), github.actor)
;github['event_name'] == 'pull_request'
;github.event['pull_request'].number
fires;contains(fromJSON('[]'), github.event_name)
;contains(fromJSON('["pull_request"]'), github.event_name) || contains(fromJSON('["merge_group"]'), github.event_name)
fires;contains(fromJSON('["pull_request"]'), github.event_name) || contains(fromJSON('["schedule"]'), github.event_name)
fires;contains(fromJSON('["schedule"]'), github.event_name) || contains(fromJSON('["pull_request"]'), github.event_name)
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

test_secret_evidence_names_the_cause() {
    evidence_says <<'PAIRS'
secret-shallow|the checkout is shallow
secret-last-commit|only the last commit
secret-continued-line|only the last commit
secret-files-only|reads files and no commits
secret-no-base-branch|no full-history branch
secret-no-choice-of-range|no full-history branch
secret-step-name|no full-history branch
secret-range-form-1|it reads only the last commit
secret-range-form-2|it reads files and no commits
secret-every-cause|no base; it reads files and no commits; it reads only the last commit; the checkout is shallow.
secret-action|the checkout is shallow
PAIRS
}
