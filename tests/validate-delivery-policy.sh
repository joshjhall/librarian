#!/usr/bin/env bash
# delivery-policy.sh — which delivery routes a repo allows, and how its PRs are merged
# (#1386) — and that every protocol which delivers or merges asks it.
#
# The gh and glab stubs below serve canned answers; no case reaches the network.
#
# Pure bash + git + jq via `command`. bash-3.2 clean, BSD clean.

set -euo pipefail

SCRIPT_DIR="$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)"
REPO_ROOT="$(cd "$SCRIPT_DIR/.." && pwd)"
DP="$REPO_ROOT/plugins/workflow/scripts/delivery-policy.sh"

# shellcheck source=tests/lib/harness.sh
source "$SCRIPT_DIR/lib/harness.sh"

test_suite "delivery policy: routes and merge method (#1386)"

SANDBOX="$(command mktemp -d)"
trap 'command rm -rf "$SANDBOX"' EXIT
unset GIT_DIR GIT_WORK_TREE GIT_INDEX_FILE GIT_COMMON_DIR GIT_PREFIX GIT_OBJECT_DIRECTORY BASH_ENV
export GIT_CONFIG_GLOBAL="$SANDBOX/gitconfig" GIT_CONFIG_NOSYSTEM=1 CLAUDE_CONFIG_DIR="$SANDBOX/no-config"
command printf '[user]\n\tname = t\n\temail = t@t\n[commit]\n\tgpgsign = false\n[init]\n\tdefaultBranch = main\n' >"$GIT_CONFIG_GLOBAL"

REPO="$SANDBOX/repo"
ANSWERS="$SANDBOX/answers"
export ANSWERS
g() { command git -C "${REPO:?}" "$@"; }

# The stubs: `api` prints the canned file for its endpoint, or fails when there is none.
command mkdir -p "$SANDBOX/bin" "$ANSWERS"
command cat >"$SANDBOX/bin/gh" <<'STUB'
#!/usr/bin/env bash
printf '%s %s\n' "${0##*/}" "$*" >>"$ANSWERS/log"
for last in "$@"; do :; done
case "$*" in "api graphql "*) last=graphql ;; esac
case "$last" in
    graphql) f=queue ;;
    */rules/branches/*) f=rules ;;
    */merge_requests/*) f=mr ;;
    *) f=repo ;;
esac
[ -f "$ANSWERS/$f" ] && cat "$ANSWERS/$f" && [ ! -f "$ANSWERS/$f.fails" ]
STUB
command cp "$SANDBOX/bin/gh" "$SANDBOX/bin/glab"
command chmod +x "$SANDBOX/bin/gh" "$SANDBOX/bin/glab"

# base BODY [REMOTE_URL] — a new repo whose origin/main holds librarian.toml with BODY
# (printf %b), or no such file when BODY is empty.
base() {
    command rm -rf "$REPO"
    command git init -q "$REPO"
    [ -z "$1" ] || command printf "schema_version = 1\n%b" "$1" >"$REPO/librarian.toml"
    command printf 'x\n' >"$REPO/README"
    g add -A
    g commit -q -m base
    g update-ref refs/remotes/origin/main HEAD
    g remote add origin "${2:-https://github.com/acme/widgets.git}"
}
# github SQUASH MERGE REBASE [RULES] — the repo's merge buttons, and the branch's rules.
# GraphQL knows of no merge queue.
github() {
    command printf '{"allow_squash_merge":%s,"allow_merge_commit":%s,"allow_rebase_merge":%s}\n' "$1" "$2" "$3" >"$ANSWERS/repo"
    command printf '%s\n' "${4:-[]}" >"$ANSWERS/rules"
    command printf '{"data":{"repository":{"mergeQueue":null}}}' >"$ANSWERS/queue"
    command rm -f "$ANSWERS/queue.fails"
}
gitlab() { # MERGE_METHOD SQUASH_OPTION
    command printf '{"merge_method":"%s","squash_option":"%s"}\n' "$1" "$2" >"$ANSWERS/repo"
}

RC=0
OUT=""
ERR=""
ask() {
    RC=0
    : >"$ANSWERS/log"
    OUT="$(cd "$REPO" && PATH="$SANDBOX/bin:$PATH" "$DP" "$@" 2>"$SANDBOX/err")" || RC=$?
    ERR="$(command cat "$SANDBOX/err")"
}
method() { ask merge-method --base origin/main "$@"; }
allowed() { # LABEL METHOD FLAG
    assert_exit 0 "$RC" "$1"
    assert_equals "method=$2
flag=$3
source=config" "$OUT" "$1: output"
}
refused() { # CODE LABEL TEXT…
    local code="$1" label="$2"
    shift 2
    assert_exit "$code" "$RC" "$label"
    assert_equals "" "$OUT" "$label: no answer"
    while [ "$#" -gt 0 ]; do
        assert_contains "$ERR" "$1" "$label: says '$1'"
        shift
    done
}

test_routes() {
    local toml want
    while IFS='|' read -r toml want; do
        base "$toml"
        ask routes --base origin/main
        assert_exit 0 "$RC" "routes: '$toml'"
        assert_equals "$want" "$(command printf '%s' "$OUT" | command tr '\n' ' ')" "routes: '$toml': output"
    done <<'ROWS'
|policy=unset routes=pr,direct,commit-only auto_route=pr
[commit]\ndefault_branch = "either"\n|policy=either routes=pr,direct,commit-only auto_route=pr
[commit]\ndefault_branch = "pr-only"\n|policy=pr-only routes=pr,commit-only auto_route=pr
[commit]\ndefault_branch = "direct"\n|policy=direct routes=direct,commit-only auto_route=direct
[merge]\nmethod = "merge"\n|policy=unset routes=pr,direct,commit-only auto_route=pr
ROWS
}

test_the_base_decides_not_the_checkout() {
    base '[commit]\ndefault_branch = "pr-only"\n[merge]\nmethod = "merge"\n'
    command printf 'schema_version = 1\n[commit]\ndefault_branch = "direct"\n[merge]\nmethod = "rebase"\n' >"$REPO/librarian.toml"
    g commit -q -am loosen
    ask routes --base origin/main
    assert_contains "$OUT" "policy=pr-only" "a PR that loosens the policy changes nothing"
    github true true true
    method
    allowed "nor one that changes the method" merge --merge
    ask routes --base refs/remotes/origin/main
    assert_contains "$OUT" "policy=pr-only" "the full ref name works too"
    # A tag or local branch of the same name must not answer for the remote's.
    g branch origin/main
    ask routes --base origin/main
    assert_contains "$OUT" "policy=pr-only" "a local branch called origin/main is not the base"
}

test_unset_method_is_todays() {
    command rm -f "$ANSWERS/repo" "$ANSWERS/rules"
    base ""
    method
    assert_exit 0 "$RC" "GitHub, unset"
    assert_equals $'method=squash\nflag=--squash\nsource=default' "$OUT" "GitHub, unset: squash"
    method --platform gitlab
    assert_equals $'method=project\nflag=\nsource=default' "$OUT" "GitLab, unset: the MR's own setting"
    base "" https://gitlab.com/acme/widgets.git
    method
    assert_contains "$OUT" "method=project" "the platform comes from the remote"
    assert_equals "" "$(command cat "$ANSWERS/log")" "and the forge is never asked"
}

test_github_methods() {
    local m
    for m in squash merge rebase; do
        base "[merge]\nmethod = \"$m\"\n"
        github true true true
        method
        allowed "GitHub allows $m" "$m" "--$m"
        github "$([ $m = squash ] && echo false || echo true)" "$([ $m = merge ] && echo false || echo true)" "$([ $m = rebase ] && echo false || echo true)"
        method
        refused 1 "the repo's $m button is off" "merge.method = \"$m\"" "the GitHub repo allows only:"
        github true true true "[{\"type\":\"pull_request\",\"parameters\":{\"allowed_merge_methods\":[\"$m\"]}}]"
        method
        allowed "a rule that allows $m" "$m" "--$m"
    done
    base '[merge]\nmethod = "merge"\n'
    github false false false
    method
    refused 1 "no button on" "allows only: nothing"
    github true true true '[{"type":"deletion"},{"type":"pull_request","parameters":{"allowed_merge_methods":["squash","rebase"]}}]'
    method
    refused 1 "a rule without the method" "merge.method = \"merge\"" "allows only: squash,rebase"
    github true true true '[{"type":"pull_request","parameters":{"required_approving_review_count":1}}]'
    method
    allowed "a rule that names no methods" merge --merge
    github true true true '[{"type":"required_linear_history"}]'
    method
    refused 1 "linear history refuses merge commits" "linear history"
    github true true true '[{"type":"merge_queue","parameters":{"merge_method":"SQUASH"}}]'
    method
    refused 1 "the queue merges its own way" "merge queue on main uses: squash"
    github true true true '[{"type":"merge_queue","parameters":{}}]'
    method
    refused 1 "a queue that does not say how it merges" "uses: unknown"
    github true true true '[{"type":"merge_queue","parameters":{"merge_method":"MERGE"}}]'
    method
    allowed "a queue with the same method" merge --merge
    # --paginate prints one array per page; the rule that refuses is on the second.
    github true true true '[{"type":"deletion"}]
[{"type":"required_linear_history"}]'
    method
    refused 1 "a rule on the second page" "linear history"
    base '[merge]\nmethod = "rebase"\n'
    method
    allowed "linear history allows a rebase" rebase --rebase
}

# The rules leave out a queue from classic branch protection; GraphQL has it (#1943).
test_a_queue_that_no_rule_names() {
    local body m
    for m in squash merge rebase; do
        base "[merge]\nmethod = \"$m\"\n"
        github true true true
        command printf '{"data":{"repository":{"mergeQueue":{"configuration":{"mergeMethod":"%s"}}}}}' \
            "$(command printf '%s' "$m" | command tr '[:lower:]' '[:upper:]')" >"$ANSWERS/queue"
        method
        allowed "a classic queue that also uses $m" "$m" "--$m"
    done
    base '[merge]\nmethod = "merge"\n'
    method
    refused 1 "a classic queue with another method" "merge.method = \"merge\"" "merge queue on main uses: rebase"
    assert_contains "$(command cat "$ANSWERS/log")" "-f b=main " "the queue of that branch"
    # The stub answers any query, so a misspelt field would only show on GitHub.
    # shellcheck disable=SC2016 # GraphQL variables, not shell expansions
    assert_contains "$(command cat "$ANSWERS/log")" \
        'query=query($o:String!,$n:String!,$b:String!){repository(owner:$o,name:$n){mergeQueue(branch:$b){configuration{mergeMethod}}}}' \
        "the query that GitHub answered"
    : >"$ANSWERS/queue.fails"
    method
    refused 1 "gh fails, yet prints the queue's method" "merge queue on main uses: rebase"
    # What an app token got for bevyengine/bevy on 2027-01-01; gh exits 1.
    command printf '%s' '{"data":{"repository":{"mergeQueue":{"configuration":null}}},"errors":[{"type":"FORBIDDEN","path":["repository","mergeQueue","configuration"],"message":"Resource not accessible by integration"}]}' >"$ANSWERS/queue"
    method
    refused 3 "a queue whose method is hidden" "main has a GitHub merge queue" "may not read how it merges"
    command printf '{"data":{"repository":{"mergeQueue":null}}}' >"$ANSWERS/queue"
    method
    refused 3 "gh fails, and prints no queue" "a merge queue on main is not usable"
    command rm -f "$ANSWERS/queue.fails"
    for body in '{"data":{"repository":{"mergeQueue":null}},"errors":[{"type":"FORBIDDEN"}]}' '{"data":{"repository":null}}' \
        '{"data":{"repository":{}}}' '{"message":"x"}' '<html>proxy</html>' ''; do
        command printf '%s' "$body" >"$ANSWERS/queue"
        method
        refused 3 "a queue answer of '$body'" "a merge queue on main is not usable"
    done
    command rm -f "$ANSWERS/queue"
    method
    refused 3 "gh fails on the queue" "a merge queue on main is not usable"
    # A rule that names the queue is enough, for a token that GraphQL would refuse.
    command printf '[{"type":"merge_queue","parameters":{"merge_method":"MERGE"}}]' >"$ANSWERS/rules"
    method
    allowed "a queue that a rule names" merge --merge
    assert_not_contains "$(command cat "$ANSWERS/log")" graphql "GraphQL is not asked"
}

test_the_rules_of_that_branch() {
    base '[merge]\nmethod = "squash"\n'
    g update-ref refs/remotes/origin/release/1.x HEAD
    github true true true
    ask merge-method --base origin/release/1.x
    allowed "a base with a slash" squash --squash
    assert_contains "$(command cat "$ANSWERS/log")" "rules/branches/release%2F1.x" "its name is encoded"
    assert_contains "$(command cat "$ANSWERS/log")" "-f b=release/1.x " "but not for GraphQL"
}

test_gitlab_methods() {
    local project squash m want
    while read -r m project squash want; do
        base "[merge]\nmethod = \"$m\"\n" https://gitlab.com/acme/widgets.git
        gitlab "$project" "$squash"
        method
        case "$want" in
            ok) allowed "GitLab: $m on $project/$squash" "$m" "$([ "$m" != squash ] || echo --squash)" ;;
            *) refused 1 "GitLab: $m on $project/$squash" "merge.method = \"$m\"" "$want" ;;
        esac
    done <<'ROWS'
squash merge default_off ok
squash ff always ok
squash merge never never
merge merge default_off ok
merge rebase_merge never ok
merge ff never ff
merge merge always always
rebase ff default_on ok
rebase merge never merge
rebase ff always always
ROWS
    base '[merge]\nmethod = "merge"\n' https://gitlab.com/acme/widgets.git
    gitlab merge default_on
    command printf '{"squash":true}\n' >"$ANSWERS/mr"
    method --pr 7
    refused 1 "an MR that squashes" "MR !7 has squashing turned on"
    command printf '{"squash":false}\n' >"$ANSWERS/mr"
    method --pr 7
    allowed "an MR that does not" merge ""
    command printf '{}\n' >"$ANSWERS/mr"
    method --pr 7
    refused 3 "an MR answer without the field" "MR !7 is not usable"
    command rm -f "$ANSWERS/mr"
    method --pr 7
    refused 3 "glab fails on the MR" "glab cannot read"
    command rm -f "$ANSWERS/repo"
    method
    refused 3 "glab fails on the project" "glab cannot read"
}

test_an_unread_forge_is_no_answer() {
    local body
    base '[merge]\nmethod = "squash"\n'
    command rm -f "$ANSWERS/repo" "$ANSWERS/rules"
    method
    refused 3 "gh fails on the repo" "gh cannot read"
    for body in '<html>proxy</html>' '{}' '' '{"allow_squash_merge":null,"allow_merge_commit":true,"allow_rebase_merge":true}'; do
        github true true true
        command printf '%s' "$body" >"$ANSWERS/repo"
        method
        refused 3 "a repo answer of '$body'" "not usable"
    done
    github true true true
    command rm -f "$ANSWERS/rules"
    method
    refused 3 "gh fails on the rules" "gh cannot read"
    for body in '<html>proxy</html>' '{"message":"x"}' ''; do
        github true true true
        command printf '%s' "$body" >"$ANSWERS/rules"
        method
        refused 3 "a rules answer of '$body'" "not usable"
    done
    base '[merge]\nmethod = "squash"\n' https://gitlab.com/acme/widgets.git
    command printf '{"merge_method":"merge"}\n' >"$ANSWERS/repo"
    method
    refused 3 "a GitLab project without squash_option" "not usable"
}

# Every tool on PATH but jq. The first of a name wins, as it does on PATH.
test_a_method_needs_jq() {
    local dir tools="$SANDBOX/tools"
    command mkdir "$tools"
    while IFS= read -r dir; do
        [ ! -d "$dir" ] || command ln -s "$dir"/* "$tools/" 2>/dev/null || true
    done <<<"${PATH//:/$'\n'}"
    command rm -f "$tools/jq"
    base '[merge]\nmethod = "squash"\n'
    github true true true
    PATH="$tools" method
    refused 3 "a host without jq" "jq is required"
}

test_unusable_config() {
    local sub
    for sub in routes merge-method; do
        base '[commit]\ndefault_branch = "sometimes"\n'
        ask "$sub" --base origin/main
        refused 4 "$sub: a value outside the enum" "librarian.toml at origin/main is unusable"
        base '[merge]\nmethod = "octopus"\n'
        ask "$sub" --base origin/main
        refused 4 "$sub: an unknown method" "librarian.toml at origin/main is unusable"
        ask "$sub" --base origin/gone
        refused 3 "$sub: a base this clone lacks" "cannot read origin/gone"
    done
}

test_usage() {
    local args
    base ""
    for args in "" "check" "routes" "routes --base" "routes --base main" "routes --base refs/heads/a/b" \
        "routes --base origin/" "routes --base origin/main --pr 1" "merge-method --base origin/main --pr x" \
        "merge-method --base origin/main --platform bitbucket" "merge-method --base origin/main extra"; do
        # shellcheck disable=SC2086
        ask $args
        refused 2 "usage: '$args'" "Usage:"
    done
}

# The policy holds only where it is asked for: each delivery and merge site must.
test_every_site_asks() {
    local skills="$REPO_ROOT/plugins/workflow/skills" f literal
    for f in ship-issue/merge-step.md orchestrate/SKILL.md orchestrate/train-protocol.md; do
        assert_file_contains "$skills/$f" "scripts/delivery-policy.sh merge-method --base .origin/{base}." "$f asks for the method"
    done
    assert_file_contains "$skills/ship-issue/SKILL.md" "scripts/delivery-policy.sh routes --base" "ship asks for the routes"
    assert_file_contains "$skills/ship-issue/execute-protocol.md" "scripts/delivery-policy.sh routes --base" "and again before a direct push"
    assert_file_contains "$REPO_ROOT/plugins/workflow/scripts/merge-queue.sh" "delivery-policy.sh\" merge-method" "arm asks for the method"
    # No recipe may still spell the method itself.
    literal="$(command grep -rnE '(gh pr merge|glab mr merge).*--(squash|merge|rebase)([^a-z-]|$)' \
        "$skills" "$REPO_ROOT/plugins/workflow/scripts" | command grep -vE '^[^:]*\.sh:[0-9]+:[[:space:]]*#' || true)"
    assert_equals "" "$literal" "no hard-coded merge method is left"
}

# The menu shows what `routes` prints: each route the script can print names an option in
# ship-issue Step 3, and Step 3 has no other.
test_the_ship_menu_matches() {
    local skill="$REPO_ROOT/plugins/workflow/skills/ship-issue/SKILL.md" menu
    menu="$(command sed -n 's/^\*\*Option [0-9] (`\([a-z-]*\)`).*/\1/p' "$skill" | command paste -sd, -)"
    base ""
    ask routes --base origin/main
    assert_contains "$OUT"$'\n' "routes=$menu"$'\n' "the menu's routes, in order"
}

run_test test_routes "each policy's routes"
run_test test_the_base_decides_not_the_checkout "the base branch decides, not the checkout"
run_test test_unset_method_is_todays "no merge.method: today's behaviour"
run_test test_github_methods "GitHub: allowed and refused methods"
run_test test_a_queue_that_no_rule_names "GitHub: a queue from classic branch protection"
run_test test_the_rules_of_that_branch "GitHub: the rules of that branch"
run_test test_gitlab_methods "GitLab: allowed and refused methods"
run_test test_an_unread_forge_is_no_answer "an unread forge is not 'allowed'"
run_test test_a_method_needs_jq "a configured method needs jq"
run_test test_unusable_config "an unusable librarian.toml"
run_test test_usage "usage errors"
run_test test_every_site_asks "every delivery and merge site asks"
run_test test_the_ship_menu_matches "the ship menu matches the routes"

generate_report
