#!/usr/bin/env bash
# merge-policy.sh and merge-policy-drift.sh — the paths a repo reserves for a human
# merge, and the warning when GitHub lacks the rules it relies on (#1387).
#
# That merge-ready.sh and `merge-queue.sh arm` obey the answer is pinned by their own
# suites. The gh stub below serves canned rules; no case reaches the network.
#
# Pure bash + git + jq via `command`. bash-3.2 clean, BSD clean.

set -euo pipefail

SCRIPT_DIR="$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)"
REPO_ROOT="$(cd "$SCRIPT_DIR/.." && pwd)"
MP="$REPO_ROOT/plugins/workflow/scripts/merge-policy.sh"
DRIFT="$REPO_ROOT/plugins/workflow/scripts/merge-policy-drift.sh"

# shellcheck source=tests/lib/harness.sh
source "$SCRIPT_DIR/lib/harness.sh"

test_suite "human-merge paths (#1387)"

SANDBOX="$(command mktemp -d)"
trap 'command rm -rf "$SANDBOX"' EXIT
unset GIT_DIR GIT_WORK_TREE GIT_INDEX_FILE GIT_COMMON_DIR GIT_PREFIX GIT_OBJECT_DIRECTORY
export GIT_CONFIG_GLOBAL="$SANDBOX/gitconfig" GIT_CONFIG_NOSYSTEM=1 CLAUDE_CONFIG_DIR="$SANDBOX/no-config"
command printf '[user]\n\tname = t\n\temail = t@t\n[commit]\n\tgpgsign = false\n[init]\n\tdefaultBranch = main\n' >"$GIT_CONFIG_GLOBAL"

REPO="$SANDBOX/repo"
g() { command git -C "${REPO:?}" "$@"; }

# base TOML [FILE…] — a new repo whose origin/main holds TOML (printf %b) and the files.
base() {
    local toml="$1" f
    shift
    command rm -rf "$REPO"
    command git init -q "$REPO"
    [ -z "$toml" ] || command printf '%b' "$toml" >"$REPO/librarian.toml"
    for f in README "$@"; do put "$f" base; done
    g add -A
    g commit -q -m base
    g update-ref refs/remotes/origin/main HEAD
}
put() { # FILE TEXT
    case "$1" in */*) command mkdir -p "$REPO/${1%/*}" ;; esac
    command printf '%s\n' "$2" >"$REPO/$1"
}
commit() {
    g add -A
    g commit -q -m change
}
# stage FILE… — commit new files through the index alone. A Mac's disk cannot hold two names
# that differ only in case.
stage() {
    local f blob
    blob="$(command printf 'x\n' | g hash-object -w --stdin)"
    for f in "$@"; do g update-index --add --cacheinfo "100644,$blob,$f"; done
    g commit -q -m stage
}
# paths LIST — a librarian.toml with that TOML array.
paths() { command printf 'schema_version = 1\\n[review]\\nhuman_merge_paths = [%s]\\n' "$1"; }

RC=0
OUT=""
ERR=""
check() {
    RC=0
    OUT="$(cd "$REPO" && "$MP" check --head "$(g rev-parse HEAD)" --base "${1:-origin/main}" 2>"$SANDBOX/err")" || RC=$?
    ERR="$(command cat "$SANDBOX/err")"
}
# human LABEL PATH… — HEAD needs a human, for exactly these paths.
human() {
    local label="$1" want="human_merge=true
matched=$(($# - 1))" p
    shift
    for p in "$@"; do want="$want
path=$p"; done
    check
    assert_exit 1 "$RC" "$label"
    assert_equals "$want" "$OUT" "$label: output"
}
free() { # LABEL
    check
    assert_exit 0 "$RC" "$1"
    assert_equals $'human_merge=false\nmatched=0' "$OUT" "$1: output"
}
cannot_tell() { # CODE LABEL TEXT
    assert_exit "$1" "$RC" "$2"
    assert_equals "" "$OUT" "$2: no answer"
    assert_contains "$ERR" "$3" "$2: says why"
}

test_no_policy() {
    base ""
    put x.sh 1
    commit
    free "no librarian.toml"
    base 'schema_version = 1\n[branch]\nprefix = "x/"\n'
    put librarian.toml 'schema_version = 1'
    commit
    free "a librarian.toml without the key is not protected"
    base "$(paths '')"
    put librarian.toml 'schema_version = 1'
    commit
    free "an empty list"
}

# #1368 lists these as the files that decide whether a narrowed CI run may merge.
test_the_ci_gate_paths() {
    local f
    base "$(paths '"/.github/workflows/", "/bin/ci-select.sh", "/tests/lib/narrow.sh", "/plugins/workflow/scripts/ci-full-run.sh"')" \
        .github/workflows/ci.yml .github/dependabot.yml bin/ci-select.sh bin/release.sh \
        tests/lib/narrow.sh tests/lib/harness.sh plugins/workflow/scripts/ci-full-run.sh
    for f in .github/workflows/ci.yml .github/workflows/ci-full-label.yml bin/ci-select.sh \
        tests/lib/narrow.sh plugins/workflow/scripts/ci-full-run.sh; do
        g reset -q --hard origin/main
        put "$f" changed
        commit
        human "$f" "$f"
    done
    g reset -q --hard origin/main
    for f in .github/dependabot.yml bin/release.sh tests/lib/harness.sh docs/bin/ci-select.sh; do
        put "$f" changed
    done
    commit
    free "their neighbours"
}

test_the_pr_cannot_change_the_policy() {
    base "$(paths '"/gate.sh"')" gate.sh
    put gate.sh weaker
    put librarian.toml 'schema_version = 1'
    commit
    human "a PR that drops the list" gate.sh librarian.toml
    g reset -q --hard origin/main
    command rm "$REPO/librarian.toml"
    commit
    human "a PR that deletes the file" librarian.toml
    base ""
    put gate.sh x
    command printf '%b' "$(paths '"/gate.sh"')" >"$REPO/librarian.toml"
    commit
    free "a PR that adds the list is not held to it"
}

test_every_way_to_touch_a_file() {
    base "$(paths '"/gate.sh", "/lib/"')" gate.sh lib/a.sh other.sh
    g mv gate.sh moved.sh
    commit
    human "a rename away" gate.sh
    g reset -q --hard origin/main
    g mv -f other.sh lib/b.sh
    commit
    human "a rename in" lib/b.sh
    g reset -q --hard origin/main
    g rm -q lib/a.sh
    commit
    human "a deletion" lib/a.sh
    g reset -q --hard origin/main
    g update-index --chmod=+x gate.sh
    g commit -q -m mode
    human "a mode change" gate.sh
    g reset -q --hard origin/main
    put gate.sh changed
    commit
    put gate.sh base
    commit
    put other.sh changed
    commit
    free "a change that a later commit undoes"
}

test_only_the_prs_own_changes_count() {
    base "$(paths '"/gate.sh"')" gate.sh
    g checkout -q -b pr
    put other.sh x
    commit
    g checkout -q main
    put gate.sh "new on the base"
    commit
    g update-ref refs/remotes/origin/main HEAD
    g checkout -q pr
    free "the base moved a protected file on"
    g merge -q --no-edit origin/main
    free "and the PR merged it"
    put gate.sh base
    commit
    human "a PR that puts the old version back" gate.sh
}

# Two merge bases: the base merged M1 and M2, and the head is the PR author's own merge of
# the same two that keeps M1's weaker gate. Compared with M1 alone it changes nothing.
test_every_merge_base_counts() {
    local m1 m2 tree parents
    base "$(paths '"/gate.sh"')" gate.sh
    m1="$(g rev-parse HEAD)"
    m1="$(g commit-tree -p "$m1" -m M1 "$m1^{tree}")"
    put gate.sh stricter
    commit
    m2="$(g rev-parse HEAD)"
    g update-ref refs/remotes/origin/main "$(g commit-tree -p "$m1" -p "$m2" -m merge "$m2^{tree}")"
    g checkout -q "$m1"
    put other 1
    g add -A
    tree="$(g write-tree)"
    for parents in "-p $m1 -p $m2" "-p $m2 -p $m1"; do
        # shellcheck disable=SC2086
        g reset -q --hard "$(g commit-tree $parents -m 'own merge' "$tree")"
        assert_equals 2 "$(g merge-base --all origin/main HEAD | command grep -c .)" "two merge bases"
        human "the old gate is kept" gate.sh
    done
    # A path that differs from both is named once.
    put gate.sh weaker
    commit
    human "changed against both" gate.sh
    g checkout -q --orphan unrelated
    commit
    check
    cannot_tell 4 "no merge base at all" "git cannot compare"
}

# The base moves files into a reserved directory while the PR is open. git's merge follows.
test_the_base_moved_a_file() {
    local pr setting keep="$GIT_CONFIG_GLOBAL"
    base "$(paths '"/gate/"')"
    command seq 1 40 >"$REPO/a.sh"
    command seq 100 140 >"$REPO/b.sh"
    command mkdir "$REPO/src"
    command seq 50 90 >"$REPO/src/one"
    commit
    g update-ref refs/remotes/origin/main HEAD
    command printf 'weaker\n' >>"$REPO/a.sh"
    command printf 'weaker\n' >>"$REPO/b.sh"
    command printf 'weaker\n' >>"$REPO/src/one"
    put src/new 1
    commit
    pr="$(g rev-parse HEAD)"
    free "before the move"
    g checkout -q refs/remotes/origin/main
    command mkdir "$REPO/gate"
    g mv src gate/src
    # Renamed and edited too: git applies renameLimit only when neither the content nor the
    # file's own name gives the move away, and a limit of 1 takes two of them.
    g rm -q a.sh b.sh
    { command echo first && command seq 1 40; } >"$REPO/gate/x.sh"
    { command echo first && command seq 100 140; } >"$REPO/gate/y.sh"
    commit
    g update-ref refs/remotes/origin/main HEAD
    g checkout -q "$pr"
    human "edits and a new file follow the move" gate/src/new gate/src/one gate/x.sh gate/y.sh
    GIT_CONFIG_GLOBAL="$SANDBOX/hostile"
    for setting in "renames false" "directoryRenames false" "renameLimit 1"; do
        command cp "$keep" "$GIT_CONFIG_GLOBAL"
        command git config --global "merge.${setting% *}" "${setting#* }"
        human "whatever the host's merge.$setting" gate/src/new gate/src/one gate/x.sh gate/y.sh
    done
    GIT_CONFIG_GLOBAL="$keep"
    # A conflict still has a tree.
    g checkout -q refs/remotes/origin/main
    put README theirs
    commit
    g update-ref refs/remotes/origin/main HEAD
    g checkout -q "$pr"
    put README ours
    commit
    human "a PR that conflicts" gate/src/new gate/src/one gate/x.sh gate/y.sh
}

# A config directory that is a repo: its librarian.toml is the host's, which may not
# reserve paths. One that tries is an error, never "nothing is reserved".
test_the_checkout_is_the_config_directory() {
    local keep="$CLAUDE_CONFIG_DIR"
    CLAUDE_CONFIG_DIR="$REPO"
    base "$(paths '"/gate.sh"')"
    put gate.sh 1
    commit
    check
    cannot_tell 4 "a list in the host's own file" "this host's own settings file"
    base 'schema_version = 1\n[worktree]\ndir = "wt"\n'
    put gate.sh 1
    commit
    free "a host's file without repo keys"
    CLAUDE_CONFIG_DIR="$keep"
}

# with_git_failing SUBCOMMAND CODE [N] — check, with a git that fails that one subcommand:
# every call of it, or only the Nth. $SANDBOX/git-calls then has a line for each call.
with_git_failing() {
    command mkdir -p "$SANDBOX/stub-git"
    command cat >"$SANDBOX/stub-git/git" <<STUB
#!/usr/bin/env bash
for a in "\$@"; do
    [ "\$a" = "$1" ] || continue
    echo "\$a" >>"$SANDBOX/git-calls"
    [ -z "${3:-}" ] || [ "\$(grep -c . "$SANDBOX/git-calls")" -eq "${3:-0}" ] || break
    echo "stub: $1" >&2
    exit $2
done
exec "$(command -v git)" "\$@"
STUB
    command chmod +x "$SANDBOX/stub-git/git"
    : >"$SANDBOX/git-calls"
    RC=0
    OUT="$(cd "$REPO" && PATH="$SANDBOX/stub-git:$PATH" "$MP" check --head "$(g rev-parse HEAD)" --base origin/main 2>"$SANDBOX/err")" || RC=$?
    ERR="$(command cat "$SANDBOX/err")"
}

test_git_fails() {
    base "$(paths '"/gate.sh"')"
    put x 1
    commit
    # An older git has no `merge-tree --write-tree`.
    with_git_failing merge-tree 129
    cannot_tell 4 "a git without merge-tree --write-tree" "needs git 2.38 or later"
    with_git_failing check-ignore 128
    cannot_tell 4 "a pattern match that fails" "git cannot match the patterns"
    # An empty diff means that the PR changes no file, so a failed one must not pass for it.
    with_git_failing diff 128 1
    cannot_tell 4 "the PR's own diff fails" "git cannot compare"
    with_git_failing diff 128 2
    cannot_tell 4 "the diff of the merge fails" "git cannot compare"
    # There is no third diff that could fail unseen.
    with_git_failing diff 128 3
    assert_equals "0 human_merge=false matched=0" "$RC ${OUT//$'\n'/ }" "no diff fails"
    assert_equals 2 "$(command grep -c . "$SANDBOX/git-calls")" "the script makes two diffs"
}

test_submodules() {
    local sha
    base "$(paths '"/vendor/lib/"')"
    sha="$(g rev-parse HEAD)"
    g update-index --add --cacheinfo "160000,$sha,vendor/lib"
    command printf '[submodule "l"]\n\tpath = vendor/lib\n\turl = ./x\n\tignore = all\n' >"$REPO/.gitmodules"
    g add .gitmodules
    g commit -q -m add
    human "a submodule added" vendor/lib/
    g update-ref refs/remotes/origin/main HEAD
    g update-index --cacheinfo "160000,$(g rev-parse HEAD),vendor/lib"
    g commit -q -m bump
    human "a bump that .gitmodules hides" vendor/lib/
    g update-ref refs/remotes/origin/main HEAD
    g rm -q --cached vendor/lib
    g commit -q -m remove
    human "a submodule removed" vendor/lib/
}

test_odd_names() {
    base "$(paths '"*.lock", "/#x", "a b/", ":(top)y", "é.sh", "q\\"x", "c, d"')"
    put 'new
line.lock' 1
    put '#x' 1
    put 'a b/c' 1
    put ':(top)y' 1
    put 'é.sh' 1
    put 'q"x' 1
    put 'c, d' 1
    put 'c' 1
    put 'd' 1
    put -- 1
    commit
    check
    assert_exit 1 "$RC" "odd names"
    assert_equals 7 "$(command printf '%s\n' "$OUT" | command sed -n 's/^matched=//p')" "all seven match, and only they"
    assert_contains "$OUT" "path=\$'new\\nline.lock'" "a line break cannot fake a line"
    assert_contains "$OUT" "path=\$'\\303\\251.sh'" "a non-ASCII name is escaped"
}

# Without brackets, `?` is how a list names a path that holds one.
test_bracket_in_a_path() {
    base "$(paths '"/app/?id?/"')"
    put 'app/[id]/page' 1
    put app/id/page 1
    commit
    human "a bracket in a path" 'app/\[id\]/page'
}

# git compares bytes, so `?` is not enough for a character that has two.
test_non_ascii_names() {
    base "$(paths '"/a/café", "/b/caf*"')"
    put a/café 1
    put b/café 1
    commit
    human "written as it is, or covered with *" "\$'a/caf\\303\\251'" "\$'b/caf\\303\\251'"
    base "$(paths '"/caf?"')"
    put café 1
    commit
    free "? is one byte, as the docs say"
}

test_a_long_list_is_cut() {
    local i=0
    base "$(paths '"/d/"')"
    while [ "$i" -lt 25 ]; do
        put "d/$i" x
        i=$((i + 1))
    done
    commit
    check
    assert_equals "1 20" "$RC $(command printf '%s\n' "$OUT" | command grep -c '^path=')" "20 paths are named"
    assert_contains "$OUT" "matched=25" "and all are counted"
}

# On a filesystem that ignores case, a path spelled otherwise is the same file.
test_letter_case() {
    base "$(paths '"/bin/gate.sh", "/Scripts/"')" bin/gate.sh
    stage bin/Gate.sh scripts/run Librarian.toml bin/Gate.shx
    human "names in another case" Librarian.toml bin/Gate.sh scripts/run
}

# Every two-character pattern of these against every two-character name. The shell's own
# globs, on lowercased text, say what must match. The names are in the order git lists them.
test_letter_case_trial() {
    local a b p pattern want names="" missed=""
    for a in G _ g k; do for b in G _ g k; do names="$names $a$b"; done; done
    for a in g G '?' '*' _; do
        for b in g G '?' '*' _; do
            base "$(paths "\"/$a$b\"")"
            # shellcheck disable=SC2086
            stage $names
            pattern="$(lower "$a$b")"
            want=""
            for p in $names; do
                # shellcheck disable=SC2254
                case "$(lower "$p")" in $pattern) want="$want$p " ;; esac
            done
            check
            [ "$(command printf '%s\n' "$OUT" | command sed -n 's/^path=//p' | command tr '\n' ' ')" = "$want" ] ||
                missed="$missed /$a$b"
        done
    done
    assert_equals "" "$missed" "every pattern reserves each name in every case, and no other"
}
lower() { command printf '%s' "$1" | command tr '[:upper:]' '[:lower:]'; }

# Settings of the host that would hide a path or change a match.
test_hostile_settings() {
    local keep="$GIT_CONFIG_GLOBAL"
    base "$(paths '"/sub/gate.sh"')" sub/gate.sh sub2/x
    put sub/gate.sh weaker
    put sub2/x changed
    commit
    stage sub/GATE.sh
    command printf '!gate.sh\n*\n' >"$SANDBOX/ignore"
    command cp "$keep" "$SANDBOX/hostile"
    GIT_CONFIG_GLOBAL="$SANDBOX/hostile"
    command git config --global core.excludesFile "$SANDBOX/ignore"
    command git config --global core.ignoreCase false
    command git config --global diff.relative true
    command git config --global diff.renames copies
    command git config --global diff.ignoreSubmodules all
    command git config --global init.templateDir "$SANDBOX"
    human "hostile global settings" sub/GATE.sh sub/gate.sh
    RC=0
    OUT="$(cd "$REPO/sub2" && GIT_LITERAL_PATHSPECS=1 GIT_DIR="$REPO/.git" "$MP" check \
        --head "$(g rev-parse HEAD)" --base origin/main 2>&1)" || RC=$?
    assert_exit 1 "$RC" "from another directory, with GIT_DIR set"
    assert_contains "$OUT" "path=sub/gate.sh" "names the path"
    GIT_CONFIG_GLOBAL="$keep"
}

test_cannot_tell() {
    local bad
    base "$(paths '"/gate.sh"')" gate.sh
    put gate.sh 1
    commit
    check origin/gone
    cannot_tell 3 "a base that is not in the clone" "cannot read origin/gone"
    g tag origin/gone
    check origin/gone
    cannot_tell 3 "a tag of that name is not the base" "cannot read origin/gone"
    check refs/remotes/origin/main
    assert_equals "1 human_merge=true" "$RC ${OUT%%$'\n'*}" "the full name of the base is accepted"
    g update-ref refs/remotes/origin/same HEAD
    check origin/same
    cannot_tell 4 "a base that contains the head" "not the base of an open PR"
    RC=0
    OUT="$(cd "$REPO" && "$MP" check --head 0123456789abcdef0123456789abcdef01234567 --base origin/main 2>"$SANDBOX/err")" || RC=$?
    ERR="$(command cat "$SANDBOX/err")"
    cannot_tell 4 "a head that is not in the clone" "git cannot compare"
    # Commits that cancel out leave the head ahead of the base with nothing changed.
    g reset -q --hard origin/main
    g commit -q --allow-empty -m empty
    free "a PR that changes no file"
    base 'garbage\n'
    check
    cannot_tell 4 "an unusable file" "unusable"
    # git would skip each of these, never match it, or let it exempt a path.
    for bad in '" "' '"#x"' '"!gate.sh"' '" gate.sh"' '"./gate.sh"' '"../gate.sh"' '"/./gate.sh"' '"/../gate.sh"' '"//gate.sh"' \
        '"a/../gate.sh"' '"a//gate.sh"' '"/"' '"."' '"a/.."' '"gate.s[h"' '"[Gg]ate.sh"' '"gate.sh]"' \
        '"gate.sh "' "'gate.sh\\\\'" "'\\\\gate.sh'"; do
        base "$(paths "\"/ok\", $bad")" gate.sh
        put gate.sh weaker
        commit
        check
        cannot_tell 4 "pattern $bad" "not a usable pattern"
    done
}

# --- without a clone (#1898) ------------------------------------------------------

# no_clone CMD [ARG…] — run it outside any repo, on $SANDBOX/list.toml.
no_clone() {
    local cmd="$1"
    shift
    RC=0
    OUT="$(cd "$SANDBOX" && "$MP" "$cmd" --toml "$SANDBOX/list.toml" "$@" 2>"$SANDBOX/err")" || RC=$?
    ERR="$(command cat "$SANDBOX/err")"
}
# match TOML PATH… — match those paths with that librarian.toml (printf %b).
match() {
    command printf '%b' "$1" >"$SANDBOX/list.toml"
    shift
    : >"$SANDBOX/paths"
    [ "$#" -eq 0 ] || command printf '%s\0' "$@" >"$SANDBOX/paths"
    no_clone match --paths "$SANDBOX/paths"
}

# The same list and the same change must get the same answer from both.
test_match_agrees_with_check() {
    local list want rc
    for list in '"/gate.sh"' '"*.SH"' '"/lib/"' '"/none"' '"/lib/?.txt", "/gate.sh"' '"odd name"' ''; do
        base "$(paths "$list")" gate.sh lib/a.txt other 'odd name'
        put gate.sh 1
        put lib/a.txt 1
        put 'odd name' 1
        put librarian.toml 'schema_version = 1'
        commit
        check
        want="$OUT"
        rc="$RC"
        match "$(paths "$list")" gate.sh lib/a.txt 'odd name' librarian.toml gate.sh
        assert_exit "$rc" "$RC" "match exits as check does: [$list]"
        assert_equals "$want" "$OUT" "match answers as check does: [$list]"
    done
}

test_match() {
    match "$(paths '"/vendor/"')" vendor/
    assert_equals "1 human_merge=true matched=1 path=vendor/" "$RC ${OUT//$'\n'/ }" "a submodule, as a directory"
    match "$(paths '"/x"')"
    assert_equals "0 human_merge=false matched=0" "$RC ${OUT//$'\n'/ }" "nothing changed"
    match "$(paths '"/x"')" ':(top)x' $'a\nb'
    assert_equals "0 human_merge=false matched=0" "$RC ${OUT//$'\n'/ }" "odd names"
    match 'garbage\n' x
    cannot_tell 4 "an unusable file" "unusable"
    match "$(paths '"!x"')" x
    cannot_tell 4 "a bad pattern" "not a usable pattern"
    match "$(paths '"/x"')" a "" b
    cannot_tell 4 "an empty path" "has an empty one"
    command printf 'a\0x' >"$SANDBOX/paths"
    no_clone match --paths "$SANDBOX/paths"
    cannot_tell 4 "a list that was cut short" "does not end with a NUL"
    no_clone match --paths "$SANDBOX/gone"
    cannot_tell 4 "no list of paths" "cannot read"
}

test_patterns() {
    local want list
    for want in 0: '1:"/x"' '2:"/x", "y"'; do
        list="${want#*:}"
        command printf '%b' "$(paths "$list")" >"$SANDBOX/list.toml"
        no_clone patterns
        assert_equals "0 patterns=${want%%:*}" "$RC $OUT" "patterns: [$list]"
    done
    command printf 'schema_version = 1\n' >"$SANDBOX/list.toml"
    no_clone patterns
    assert_equals "0 patterns=0" "$RC $OUT" "patterns: no key"
    command printf '%b' "$(paths '"/x", "#y"')" >"$SANDBOX/list.toml"
    no_clone patterns
    cannot_tell 4 "patterns: a bad one" "not a usable pattern"
    command rm "$SANDBOX/list.toml"
    no_clone patterns
    cannot_tell 4 "patterns: no file" "cannot read"
}

test_usage() {
    local sha=0123456789abcdef0123456789abcdef01234567 args
    base ""
    for args in "" "chk" "check" "check --head $sha" "check --base origin/main" "check --head abc --base origin/main" \
        "check --head $sha --base -x" "check --head $sha --base main" "check --head $sha --base HEAD~1" \
        "check --head $sha --base $sha" "check --head $sha --base feature/x" "check --head $sha --base origin/" \
        "check --head $sha --base origin/main --approved" "check --toml x" "match" "match --toml x" \
        "match --paths x" "match --toml x --base origin/main" "patterns" "patterns --toml x --paths y"; do
        RC=0
        # shellcheck disable=SC2086
        (cd "$REPO" && "$MP" $args) >/dev/null 2>&1 || RC=$?
        assert_exit 2 "$RC" "usage: '$args'"
    done
}

# --- drift ----------------------------------------------------------------------

STUB="$SANDBOX/bin"
command mkdir -p "$STUB"
command cat >"$STUB/gh" <<'STUB'
#!/usr/bin/env bash
args="$*"
printf '%s\n' "$args" >>"$GH_DIR/log"
case "$args" in
    'api --paginate repos/{owner}/{repo}/rules/branches/'*) cat "$GH_DIR/rules" ;;
    'api --paginate repos/{owner}/{repo}/rulesets/'*) cat "$GH_DIR/ruleset-${args##*/}" ;;
    *) exit 1 ;;
esac
STUB
command chmod +x "$STUB/gh"
export GH_DIR="$SANDBOX/gh"

# drift_repo REVIEW IDENTITY — origin/main expects REVIEW (a TOML array body).
drift_repo() {
    base "schema_version = 1\\n[review]\\nexpected_rules = [$1]\\n${2:+[identity]\\ngolem = \"$2\"\\n}"
    g remote add origin https://github.com/acme/widgets.git
    command rm -rf "$GH_DIR"
    command mkdir "$GH_DIR"
    command printf '%s\n' '[{"type":"required_status_checks","ruleset_id":1,"parameters":{"required_status_checks":[{"context":"Gate"}]}}]' \
        '[{"type":"pull_request","ruleset_id":2,"parameters":{"require_code_owner_review":true,"require_extra_approval_for_unattributed_changes":false}}]' >"$GH_DIR/rules"
    bypass 1 never
    bypass 2 pull_requests_only
}
bypass() { command printf '{"id":%s,"current_user_can_bypass":"%s"}\n' "$1" "$2" >"$GH_DIR/ruleset-$1"; }
# drift ANSWER LABEL [TEXT] — run it; it never fails, and stderr holds TEXT or nothing.
drift() {
    RC=0
    OUT="$(cd "$REPO" && PATH="$STUB:$PATH" "$DRIFT" check --base origin/main 2>"$SANDBOX/err")" || RC=$?
    ERR="$(command cat "$SANDBOX/err")"
    assert_equals "0 drift=$1" "$RC $OUT" "$2"
    if [ -n "${3:-}" ]; then assert_contains "$ERR" "$3" "$2: says why"; else assert_equals "" "$ERR" "$2: quiet"; fi
}

test_drift() {
    if ! command -v jq >/dev/null 2>&1; then
        skip_test "jq not available"
        return 0
    fi
    drift_repo '' operator
    drift not-configured "nothing expected"
    assert_equals "" "$(command cat "$GH_DIR/log" 2>/dev/null)" "and GitHub is not asked"
    drift_repo '"required-checks"' operator
    drift none "a rule that nobody bypasses, on the first page"
    assert_file_contains "$GH_DIR/log" 'rules/branches/main$' "asks about the branch, without the remote's name"
    g update-ref refs/remotes/origin/release/1.0 HEAD
    (cd "$REPO" && PATH="$STUB:$PATH" "$DRIFT" check --base refs/remotes/origin/release/1.0) >/dev/null 2>&1
    assert_file_contains "$GH_DIR/log" 'rules/branches/release%2F1.0$' "a full ref, and a slash in the branch name"
    drift_repo '"code-owner-review", "required-checks"' operator
    drift warn "an admin's bypass" "Only review.human_merge_paths does"
    drift_repo '"code-owner-review"' separate
    drift warn "a separate account that can bypass" "identity.golem is \"separate\""
    bypass 2 never
    drift none "one that cannot"
    drift_repo '"code-owner-review"' ""
    drift warn "no identity named" "this token can bypass it (pull_requests_only)"
    drift_repo '"unattributed-approval"' operator
    drift warn "a rule that is switched off" "no active ruleset has it"
    put librarian.toml 'schema_version = 1'
    commit
    drift warn "a PR that drops expected_rules" "no active ruleset has it"
    command printf '%s\n' '[{"type":"pull_request","ruleset_id":1,"parameters":{"require_extra_approval_for_unattributed_changes":true}},{"type":"required_status_checks","ruleset_id":1,"parameters":{"required_status_checks":[]}}]' >"$GH_DIR/rules"
    drift none "the same rule switched on"
    drift_repo '"required-checks"' operator
    command printf '%s\n' '[{"type":"required_status_checks","ruleset_id":1,"parameters":{"required_status_checks":[]}}]' >"$GH_DIR/rules"
    drift warn "required checks that name none" "no active ruleset has it"
    drift_repo '"code-owner"' operator
    drift warn "a misspelt rule" "is not a rule this script knows"
    drift_repo '"code-owner-review"' operator
    command rm "$GH_DIR/ruleset-2"
    drift unknown "a ruleset that cannot be read" "cannot read whether"
    command printf '{"id":2}\n' >"$GH_DIR/ruleset-2"
    drift unknown "a ruleset that does not say" "cannot read whether"
    # A warning outranks "unknown" in either order.
    local rules
    for rules in '"unattributed-approval", "code-owner-review"' '"code-owner-review", "unattributed-approval"'; do
        drift_repo "$rules" operator
        command rm "$GH_DIR/ruleset-2"
        drift warn "missing and unread: $rules" "cannot read whether"
    done
    # A second ruleset holds the rule although the first can be bypassed.
    drift_repo '"code-owner-review"' operator
    command printf '%s\n' '[{"type":"pull_request","ruleset_id":2,"parameters":{"require_code_owner_review":true}},{"type":"pull_request","ruleset_id":3,"parameters":{"require_code_owner_review":true}}]' >"$GH_DIR/rules"
    bypass 3 never
    drift none "a rule held by one ruleset of two"
    command printf '<html>\n' >"$GH_DIR/rules"
    drift unknown "a page that is not JSON" "is not a list of rules"
    command rm "$GH_DIR/rules"
    drift unknown "GitHub does not answer" "cannot read GitHub's rules"
    g remote set-url origin https://gitlab.com/acme/widgets.git
    drift unsupported "GitLab" "on GitHub only"
    base 'garbage\n'
    drift unknown "an unusable file" "unusable"
}

# Only the tools that the script needs are on PATH, so this runs with or without jq.
test_drift_without_jq() {
    local bin="$SANDBOX/no-jq" tool
    drift_repo '"unattributed-approval"' operator
    command mkdir -p "$bin"
    for tool in bash cat dirname env git grep ls mktemp rm sed sleep tr wc; do
        command ln -sf "$(command -v "$tool")" "$bin/$tool"
    done
    command ln -sf "$STUB/gh" "$bin/gh"
    RC=0
    OUT="$(cd "$REPO" && command env -uBASH_ENV PATH="$bin" "$DRIFT" check --base origin/main 2>"$SANDBOX/err")" || RC=$?
    ERR="$(command cat "$SANDBOX/err")"
    assert_equals "0 drift=unknown" "$RC $OUT" "no jq"
    assert_contains "$ERR" "jq is required" "no jq: says why"
    assert_equals "" "$(command cat "$GH_DIR/log" 2>/dev/null)" "and GitHub is not asked"
}

test_drift_usage() {
    local args
    for args in "" "check" "check --base" "check --base main" "check --base -x/y" "check --base release/1.0" "check --base refs/heads/a/b" "check --base origin/"; do
        RC=0
        # shellcheck disable=SC2086
        (cd "$REPO" && "$DRIFT" $args) >/dev/null 2>&1 || RC=$?
        assert_exit 2 "$RC" "usage: '$args'"
    done
}

# Each place that decides a merge must route the refusal to a human.
test_protocols_route_to_a_human() {
    local skills="$REPO_ROOT/plugins/workflow/skills" f
    for f in ship-issue/merge-step.md ship-issue/execute-protocol.md ship-issue/ci-review-protocol.md \
        orchestrate/train-protocol.md orchestrate/autonomy-levels.md; do
        assert_file_contains "$skills/$f" 'human-merge-path' "$f names the reason"
    done
    assert_file_contains "$skills/ship-issue/execute-protocol.md" 'L1–L2, or `human-merge-path` at any level — stop for a human merge' "the merge gate stops at every level"
    assert_file_contains "$skills/orchestrate/train-protocol.md" 'scripts/merge-policy.sh check --head {head} --base .origin/{base}.' "the train asks before the batch approval"
    assert_file_contains "$skills/orchestrate/train-protocol.md" 'scripts/merge-policy-drift.sh check --base .origin/{base}.' "the train warns about drift"
    assert_file_contains "$skills/ship-issue/merge-step.md" 'scripts/merge-policy-drift.sh check --base .origin/{base}.' "and so does a single ship"
    assert_file_contains "$skills/ship-issue/merge-step.md" 'A failure with no `armed=` line' "and so does a single ship"
    assert_file_contains "$skills/orchestrate/train-protocol.md" 'exits non-zero, whatever `armed=` says' "the train disarms after any refused arm"
    assert_file_contains "$skills/orchestrate/SKILL.md" 'scripts/merge-policy.sh check --head {head} --base .origin/{base}.' "merge #N asks first"
    assert_file_contains "$skills/orchestrate/SKILL.md" 'scripts/merge-policy-drift.sh check --base .origin/{base}.' "merge #N warns about drift"
    assert_file_contains "$skills/orchestrate/SKILL.md" 'never blocks: repeat its stderr lines and carry on' "and the warning never blocks it"
    assert_file_contains "$skills/orchestrate/SKILL.md" 'gh pr merge N {flag} --match-head-commit {head}' "and merges only the head it asked about"
}

run_test test_no_policy "no list: nothing is held"
run_test test_the_ci_gate_paths "the CI gate's own files (#1368)"
run_test test_the_pr_cannot_change_the_policy "a PR cannot change its own policy"
run_test test_every_way_to_touch_a_file "renames, deletions and mode changes"
run_test test_only_the_prs_own_changes_count "only the PR's own changes count"
run_test test_every_merge_base_counts "every merge base counts"
run_test test_the_base_moved_a_file "a file that the base moved"
run_test test_the_checkout_is_the_config_directory "a config directory that is a repo"
run_test test_git_fails "a git that is too old, or fails"
run_test test_submodules "submodules"
run_test test_odd_names "odd file names"
run_test test_bracket_in_a_path "a bracket in a path"
run_test test_non_ascii_names "non-ASCII names"
run_test test_letter_case "letter case"
run_test test_letter_case_trial "letter case: every small pattern"
run_test test_a_long_list_is_cut "a long list of paths"
run_test test_hostile_settings "the host's git settings change nothing"
run_test test_cannot_tell "what cannot be told is not 'free'"
run_test test_match_agrees_with_check "match gives the answer of check"
run_test test_match "match: what it reads and refuses"
run_test test_patterns "patterns: how many entries the list has"
run_test test_usage "usage errors"
run_test test_drift "drift from GitHub's rules is a warning"
run_test test_drift_without_jq "drift: no jq"
run_test test_drift_usage "drift: usage errors"
run_test test_protocols_route_to_a_human "the protocols stop for a human"

generate_report
