# shellcheck shell=bash
# Repo key — golem-notify hook tests (#1467).
#
# `golem` on a feed line is `golem-N`, unique only per repo, so two repos' golem
# #16 used to emit identical lines to a host-level sink. Every line now also
# carries `repo`: GOLEM_REPO when golem-launch.sh stamped it, else the hook's
# inline twin of config.sh golem_repo_id derived from the main root. These cases
# pin the acceptance criterion (two repos' golem-16 are told apart by a host-level
# consumer), the twin's parity with config.sh, and both encoder paths.
#
# Sourced by tests/validate-golem-notify.sh after tests/lib/golem-notify-sandbox.sh
# (new_sandbox, run_notify_sinks, poll_capture_count, assert_valid_json). This
# fragment only DEFINES test functions.

# _repo_sandbox <outvar> <parent> — a git repo named `proj` under
# $WORKDIR/<parent>, so two calls give two repos that SHARE a basename (the
# case a basename-only key would conflate).
_repo_sandbox() {
    local __out="$1" dir="$WORKDIR/$2/proj"
    command mkdir -p "$dir/.worktrees/.status" || return 1
    /usr/bin/env "${GIT_SCRUB[@]/#/-u}" git -C "${dir:?}" init -q 2>/dev/null || return 1
    printf -v "$__out" '%s' "$dir"
}

# _run_notify_repo <dir> <GOLEM_REPO|-> [jq|nojq] [root] — run the hook from
# <dir> as golem-16, with GOLEM_REPO set AFTER the scrub (`-` = truly unset). The
# feed is read under [root], the root the hook should resolve; it defaults to
# <dir> and differs in a linked worktree, a submodule or a subdirectory. Sets
# NOTIFY_RC and NOTIFY_LINE (the last feed line).
_run_notify_repo() {
    local dir="$1" repo="$2" mode="${3:-}" path_arg=() repo_arg=()
    local feed="${4:-$dir}/.worktrees/.status/feed.jsonl"
    command rm -f "$feed"
    [ "$repo" = - ] || repo_arg=(GOLEM_REPO="$repo")
    if [ "$mode" = nojq ]; then
        command mkdir -p "$dir/stub-bin"
        command ln -sf "$REAL_BASH" "$dir/stub-bin/bash"
        path_arg=(PATH="$dir/stub-bin")
    fi
    NOTIFY_RC=0
    (
        cd "$dir" &&
            command printf '%s' '{"message":"Claude needs your permission to use Bash"}' |
            /usr/bin/env "${GIT_SCRUB[@]/#/-u}" "${GOLEM_SCRUB[@]/#/-u}" -uBASH_ENV \
                ${path_arg[@]+"${path_arg[@]}"} HOME="$dir" GOLEM_ID=golem-16 \
                ${repo_arg[@]+"${repo_arg[@]}"} \
                "$REAL_BASH" "$NOTIFY"
    ) >/dev/null 2>&1 || NOTIFY_RC=$?
    NOTIFY_LINE="$(command tail -n 1 "$feed" 2>/dev/null || true)"
}

# _config_repo_id <root> — config.sh's golem_repo_id for <root>, the constructor
# the hook's derivation must agree with.
_config_repo_id() {
    "$REAL_BASH" -c '. "$1" && golem_repo_id "$2"' _ "$CONFIG_SH" "$1" 2>/dev/null
}

# AC2 — two repos sharing a basename each run golem-16 against ONE host-level
# sink. The POSTed payloads carry the same `golem` and different `repo`, so a
# consumer keyed by (repo, golem) sees two golems where `golem` alone sees one.
test_repo_key_tells_two_repos_apart() {
    if ! command -v jq >/dev/null 2>&1; then
        skip_test "jq not available (needed to read the payloads)"
        return 0
    fi
    local a b capdir f merged
    _repo_sandbox a repo-a || {
        assert_true "false" "sandbox repo a was created"
        return 0
    }
    _repo_sandbox b repo-b || {
        assert_true "false" "sandbox repo b was created"
        return 0
    }
    capdir="$WORKDIR/repo-key-cap"
    command rm -rf "$capdir"
    command mkdir -p "$capdir"
    run_notify_sinks "$a" '{"message":"Claude needs your permission to use Bash"}' \
        "golem-16" "http://127.0.0.1:9/host" "$capdir"
    assert_exit 0 "$NOTIFY_RC" "repo a: hook exits 0"
    run_notify_sinks "$b" '{"message":"Claude needs your permission to use Bash"}' \
        "golem-16" "http://127.0.0.1:9/host" "$capdir"
    assert_exit 0 "$NOTIFY_RC" "repo b: hook exits 0"
    poll_capture_count "$capdir" 2
    merged=""
    for f in "$capdir"/*; do
        [ -f "$f" ] || continue
        merged="$merged$(command sed -n 2p "$f")"$'\n'
    done
    assert_equals "2" "$(command printf '%s' "$merged" | jq -s 'length')" \
        "the host-level sink received one POST from each repo"
    assert_equals "1" "$(command printf '%s' "$merged" | jq -s '[.[].golem] | unique | length')" \
        "control: both repos emit the SAME golem id (the collision)"
    assert_equals "2" "$(command printf '%s' "$merged" | jq -s '[.[] | [.repo, .golem]] | unique | length')" \
        "a consumer keyed by (repo, golem) tells the two golem-16s apart"
    assert_contains "$merged" "\"repo\":\"$(_config_repo_id "$a")\"" "repo a's key is golem_repo_id of its root"
    assert_contains "$merged" "\"repo\":\"$(_config_repo_id "$b")\"" "repo b's key is golem_repo_id of its root"
}

# Parity — with no GOLEM_REPO, the hook's inline derivation equals config.sh's
# golem_repo_id on BOTH encoder paths, including for a basename that needs
# sanitizing (dots and a non-ASCII byte, which the djb2 walk hashes bytewise).
test_repo_key_derived_matches_config() {
    if ! command -v jq >/dev/null 2>&1; then
        skip_test "jq not available (needed to read the feed line)"
        return 0
    fi
    local dir parent mode want
    for parent in plain "odd.é"; do
        dir="$WORKDIR/repo-parity-$parent/my.repo-é"
        command mkdir -p "$dir/.worktrees/.status"
        /usr/bin/env "${GIT_SCRUB[@]/#/-u}" git -C "${dir:?}" init -q 2>/dev/null
        want="$(_config_repo_id "$dir")"
        assert_not_empty "$want" "control: config.sh golem_repo_id resolved ($parent)"
        for mode in jq nojq; do
            _run_notify_repo "$dir" - "$mode"
            assert_exit 0 "$NOTIFY_RC" "$mode/$parent: hook exits 0"
            assert_valid_json "$NOTIFY_LINE" "$mode/$parent: line is valid JSON"
            assert_equals "$want" "$(command printf '%s' "$NOTIFY_LINE" | jq -r '.repo')" \
                "$mode/$parent: derived repo == config.sh golem_repo_id"
        done
    done
}

# GOLEM_REPO (golem-launch.sh's stamp) wins over the derivation, and a hostile
# value is reduced to the key alphabet identically on both paths.
test_repo_key_env_wins_and_is_sanitized() {
    if ! command -v jq >/dev/null 2>&1; then
        skip_test "jq not available (needed to read the feed line)"
        return 0
    fi
    local sb mode empty derived
    new_sandbox sb
    derived="$(_config_repo_id "$sb")"
    assert_not_empty "$derived" "control: config.sh golem_repo_id resolved for the sandbox"
    for mode in jq nojq; do
        # A GOLEM_REPO that is empty, or that sanitizes to empty, must fall back
        # to the derived key, never emit `"repo":""` (losing the discriminator).
        for empty in "" '!!!'; do
            _run_notify_repo "$sb" "$empty" "$mode"
            assert_equals "$derived" "$(command printf '%s' "$NOTIFY_LINE" | jq -r '.repo')" \
                "$mode: GOLEM_REPO='$empty' falls back to the derived golem_repo_id"
        done
        _run_notify_repo "$sb" "stamped-123" "$mode"
        assert_equals "stamped-123" "$(command printf '%s' "$NOTIFY_LINE" | jq -r '.repo')" \
            "$mode: GOLEM_REPO is used verbatim when already in the alphabet"
        _run_notify_repo "$sb" 'x"},"evil":"1\y z' "$mode"
        assert_valid_json "$NOTIFY_LINE" "$mode: a hostile GOLEM_REPO keeps the line valid JSON"
        assert_equals "xevil1yz" "$(command printf '%s' "$NOTIFY_LINE" | jq -r '.repo')" \
            "$mode: a hostile GOLEM_REPO is reduced to [A-Za-z0-9_-]"
        assert_equals "false" "$(command printf '%s' "$NOTIFY_LINE" | jq 'has("evil")')" \
            "$mode: no injected key"
        assert_equals "golem-16|gate" "$(command printf '%s' "$NOTIFY_LINE" | jq -r '"\(.golem)|\(.event)"')" \
            "$mode: golem id stays repo-local golem-N"
    done
}

# _repo_git <dir> <git args...> — git in <dir>, scrubbed, able to commit and to
# clone a local-path submodule.
_repo_git() {
    local dir="$1"
    shift
    /usr/bin/env "${GIT_SCRUB[@]/#/-u}" git -C "${dir:?}" \
        -c user.name=T -c user.email=t@example.com -c commit.gpgsign=false \
        -c protocol.file.allow=always "$@" >/dev/null 2>&1
}

# _assert_repo_from <label> <cwd> <root> <GOLEM_REPO|-> <want> — run the hook from
# <cwd> on both encoder paths; the line must land in <root>'s feed with repo=<want>.
_assert_repo_from() {
    local label="$1" cwd="$2" root="$3" stamp="$4" want="$5" mode
    for mode in jq nojq; do
        _run_notify_repo "$cwd" "$stamp" "$mode" "$root"
        assert_exit 0 "$NOTIFY_RC" "$mode: $label: hook exits 0"
        assert_equals "$want" "$(command printf '%s' "$NOTIFY_LINE" | jq -r '.repo')" \
            "$mode: $label"
    done
}

# Linked worktree (#1528) — where golems actually run. The derived key must be the
# MAIN root's (the session key golem-launch.sh uses), never the worktree's own,
# and a GOLEM_REPO stamp stays authoritative there.
test_repo_key_from_linked_worktree() {
    if ! command -v jq >/dev/null 2>&1; then
        skip_test "jq not available (needed to read the feed line)"
        return 0
    fi
    local main wt want
    if ! _repo_sandbox main repo-linked ||
        ! _repo_git "$main" commit -q --allow-empty -m seed ||
        ! _repo_git "$main" worktree add -q "$main/.worktrees/issue-16"; then
        assert_true "false" "main checkout with a linked worktree was created"
        return 0
    fi
    wt="$main/.worktrees/issue-16"
    command mkdir -p "$wt/deep"
    want="$(_config_repo_id "$main")"
    assert_not_empty "$want" "control: golem_repo_id resolved for the main root"
    assert_true "[ '$want' != '$(_config_repo_id "$wt")' ]" \
        "control: keying on the worktree root would give a different repo"
    _assert_repo_from "worktree: derived repo == golem_repo_id of the main root" \
        "$wt" "$main" - "$want"
    _assert_repo_from "worktree subdir: derived repo == golem_repo_id of the main root" \
        "$wt/deep" "$main" - "$want"
    _assert_repo_from "worktree: GOLEM_REPO stays authoritative" \
        "$wt" "$main" "stamped-123" "stamped-123"
}

# Main-checkout subdirectory (#1528) — git answers a RELATIVE `../.git` only here,
# and hashing the unresolved `<main>/sub/..` gave the key `__-<hash>`.
test_repo_key_from_main_subdir() {
    if ! command -v jq >/dev/null 2>&1; then
        skip_test "jq not available (needed to read the feed line)"
        return 0
    fi
    local main
    _repo_sandbox main repo-subdir || {
        assert_true "false" "sandbox repo was created"
        return 0
    }
    command mkdir -p "$main/sub/deep"
    _assert_repo_from "main subdir: derived repo == golem_repo_id of the main root" \
        "$main/sub/deep" "$main" - "$(_config_repo_id "$main")"
}

# Submodule (#1528) — the one checkout where the two roots DIFFER: config.sh's
# repo_root is the superproject, the hook's is <super>/.git/modules. That diverged
# key is a contract, not an accident: golem-gate-watch.sh _local_repo_keys lists it
# so a solo golem's gate still reads as local (#1538). It is also why a launched
# golem's GOLEM_REPO stamp must win.
test_repo_key_from_submodule() {
    if ! command -v jq >/dev/null 2>&1; then
        skip_test "jq not available (needed to read the feed line)"
        return 0
    fi
    local inner super session derived
    if ! _repo_sandbox inner repo-sub-inner || ! _repo_sandbox super repo-sub-super ||
        ! _repo_git "$inner" commit -q --allow-empty -m seed; then
        assert_true "false" "submodule source repos were created"
        return 0
    fi
    if ! _repo_git "$super" submodule add -q "$inner" mod; then
        skip_test "git submodule add unavailable: cannot build the fixture"
        return 0
    fi
    session="$(cd "$super/mod" && /usr/bin/env "${GIT_SCRUB[@]/#/-u}" \
        "$REAL_BASH" -c '. "$1" && golem_repo_id' _ "$CONFIG_SH" 2>/dev/null)"
    assert_equals "$(_config_repo_id "$super")" "$session" \
        "control: the session key inside a submodule is the superproject's"
    derived="$(_config_repo_id "$super/.git/modules")"
    assert_true "[ '$session' != '$derived' ]" "control: the hook's own root gives a different key"
    _assert_repo_from "submodule: derived repo is the key _local_repo_keys expects" \
        "$super/mod" "$super/.git/modules" - "$derived"
    _assert_repo_from "submodule: a GOLEM_REPO session-key stamp wins" \
        "$super/mod" "$super/.git/modules" "$session" "$session"
}

# Bare repo (#1585): the hook's twin of golem_root_of_common_dir must agree with
# config.sh, or the feed lands where no reader looks. `hub`, `crlf`, `abs`
# and `sym` each hold a .bare that their .git leads to, so the root stays the hub;
# `hub/other.git` (beside a .git file that leads elsewhere) and `out/x.git` (in an
# ordinary checkout) are their own roots.
test_repo_key_from_bare_repo() {
    if ! command -v jq >/dev/null 2>&1; then
        skip_test "jq not available (needed to read the feed line)"
        return 0
    fi
    local seed base root cwd hub
    if ! _repo_sandbox seed repo-bare-seed || ! _repo_git "$seed" commit -q --allow-empty -m seed; then
        assert_true "false" "seed repo was created"
        return 0
    fi
    base="$(cd "$WORKDIR" && pwd -P)/repo-bare"
    command mkdir -p "$base/hub" "$base/crlf" "$base/abs" "$base/sym" "$base/out"
    _repo_git "$seed" clone -q --bare "$seed" "$base/a.git"
    for hub in hub crlf abs sym; do
        _repo_git "$seed" clone -q --bare "$seed" "$base/$hub/.bare"
    done
    _repo_git "$seed" clone -q --bare "$seed" "$base/hub/other.git"
    command printf 'gitdir: ./.bare\n' >"$base/hub/.git"
    command printf 'gitdir: ./.bare\r\n' >"$base/crlf/.git"
    command printf 'gitdir: %s\n' "$base/abs/.bare" >"$base/abs/.git"
    command ln -s .bare "$base/sym/.git"
    _repo_git "$base/out" init -q
    _repo_git "$seed" clone -q --bare "$seed" "$base/out/x.git"
    for root in "$base/a.git" "$base/hub/other.git" "$base/out/x.git" "$base/hub" "$base/crlf" "$base/abs" "$base/sym"; do
        _repo_git "$root" worktree add -q "$root/.worktrees/issue-16"
        for cwd in "$root" "$root/.worktrees/issue-16"; do
            assert_equals "$root" "$(cd "$cwd" && /usr/bin/env "${GIT_SCRUB[@]/#/-u}" \
                "$REAL_BASH" -c '. "$1" && repo_root' _ "$CONFIG_SH" 2>/dev/null)" \
                "control: config.sh answers $root from ${cwd#"$base"/}"
            _assert_repo_from "${cwd#"$base"/}: feed and key are the bare host's" \
                "$cwd" "$root" - "$(_config_repo_id "$root")"
        done
    done
}
