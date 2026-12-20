# shellcheck shell=bash
# merge-queue.sh rebase: local rebase, leased push, conflict/abort, argument
# guards, and the signature guard.
#
# Sourced, not executed: dispatched by tests/validate-merge-queue.sh, which
# sources the shared stubs/helpers (tests/lib/merge-queue-sandbox.sh) first.

# ---------------------------------------------------------------------------
# 4. rebase
# ---------------------------------------------------------------------------

# make_race — a bare origin, a feature clone with one PR commit, and a second
# clone that advances main afterwards. $1 = what main changes: `other` (a file
# the PR does not touch), `overlap` (the PR's file, a distant line), `conflict`
# (the PR's line).
make_race() {
    local kind="$1" i
    command rm -rf "$SB/race"
    command mkdir -p "$SB/race"
    git init -q --bare "$SB/race/origin.git"
    git clone -q "$SB/race/origin.git" "$SB/race/seed" 2>/dev/null
    for i in 1 2 3 4 5 6 7 8 9 10; do echo "line $i"; done >"$SB/race/seed/shared.txt"
    echo base >"$SB/race/seed/other.txt"
    git -C "$SB/race/seed" add -A
    git -C "$SB/race/seed" commit -q -m base
    # A second upstream commit BEFORE the fork point, touching the PR's file:
    # what a stale tracking ref would wrongly drag into the PR's range.
    sed_line 5 "upstream before fork" "$SB/race/seed/shared.txt"
    git -C "$SB/race/seed" commit -q -am "base 2"
    git -C "$SB/race/seed" push -q origin main 2>/dev/null

    git clone -q "$SB/race/origin.git" "$SB/race/pr" 2>/dev/null
    git -C "$SB/race/pr" checkout -q -b feature/x
    sed_line 1 "pr change" "$SB/race/pr/shared.txt"
    git -C "$SB/race/pr" commit -q -am "pr"
    git -C "$SB/race/pr" push -q -u origin feature/x 2>/dev/null

    case "$kind" in
        other) echo moved >"$SB/race/seed/other.txt" ;;
        overlap) sed_line 10 "main change" "$SB/race/seed/shared.txt" ;;
        conflict) sed_line 1 "main change" "$SB/race/seed/shared.txt" ;;
    esac
    git -C "$SB/race/seed" commit -q -am "main moves"
    git -C "$SB/race/seed" push -q origin main 2>/dev/null
}

# sed_line N TEXT FILE — replace line N (portable: awk, no sed -i).
sed_line() {
    command awk -v n="$1" -v t="$2" 'NR == n { print t; next } { print }' "$3" >"$3.tmp"
    command mv "$3.tmp" "$3"
}

test_rebase_moved_base() {
    local out pre
    make_race other
    pre="$(git -C "$SB/race/pr" rev-parse HEAD)"
    out="$(cd "$SB/race/pr" && mq rebase main)"
    assert_equals rebased "$(kv "$out" result)" "a moved base rebases"
    assert_equals no "$(kv "$out" overlap)" "main touched only other.txt -> overlap=no"
    assert_equals "$pre" "$(kv "$out" pre)" "pre is the pushed head"
    assert_equals "$(git -C "$SB/race/pr" rev-parse HEAD)" "$(git -C "$SB/race/origin.git" rev-parse feature/x)" \
        "origin's branch is the rebased head"
    assert_equals "$(git -C "$SB/race/origin.git" rev-parse main)" \
        "$(git -C "$SB/race/pr" merge-base HEAD "$(kv "$out" base_head)")" "the PR now sits on the new main"
    out="$(cd "$SB/race/pr" && mq rebase main)"
    assert_equals up-to-date "$(kv "$out" result)" "a second run is up-to-date"
}

test_rebase_reports_overlap() {
    local out
    make_race overlap
    out="$(cd "$SB/race/pr" && mq rebase main)"
    assert_equals rebased "$(kv "$out" result)" "a distant-line change still rebases"
    assert_equals yes "$(kv "$out" overlap)" "main touched the PR's file -> overlap=yes (re-review)"
}

test_rebase_conflict_aborts_cleanly() {
    local out rc=0 pre
    make_race conflict
    pre="$(git -C "$SB/race/pr" rev-parse HEAD)"
    out="$(cd "$SB/race/pr" && mq rebase main)" || rc=$?
    assert_exit 1 "$rc" "a conflict exits 1"
    assert_equals conflict "$(kv "$out" result)" "and reports result=conflict"
    assert_equals "$pre" "$(git -C "$SB/race/pr" rev-parse HEAD)" "HEAD is back at the pushed commit"
    assert_equals "" "$(git -C "$SB/race/pr" status --porcelain)" "the tree is clean"
    [ ! -d "$SB/race/pr/.git/rebase-merge" ] && [ ! -d "$SB/race/pr/.git/rebase-apply" ] &&
        assert_true true "no rebase left in progress" || _fail "a rebase was left in progress"
}

test_rebase_lease_refuses_a_foreign_push() {
    local out rc=0 pre
    make_race other
    pre="$(git -C "$SB/race/pr" rev-parse HEAD)"
    # Someone else pushes to the PR branch after our last fetch of it.
    git clone -q "$SB/race/origin.git" "$SB/race/c" 2>/dev/null
    git -C "$SB/race/c" checkout -q feature/x
    echo foreign >"$SB/race/c/foreign.txt"
    git -C "$SB/race/c" add -A
    git -C "$SB/race/c" commit -q -m foreign
    git -C "$SB/race/c" push -q origin feature/x 2>/dev/null
    out="$(cd "$SB/race/pr" && mq rebase main)" || rc=$?
    assert_exit 4 "$rc" "the lease refuses to clobber a foreign push"
    assert_equals push-refused "$(kv "$out" result)" "result=push-refused"
    assert_equals "$pre" "$(git -C "$SB/race/pr" rev-parse HEAD)" "local HEAD restored to the pushed state"
    assert_contains "$(git -C "$SB/race/origin.git" log --format=%s feature/x)" foreign "the foreign commit survives"
}

# A remote or base starting with `-` would reach git as an OPTION
# (`--upload-pack=<cmd>` runs a command on fetch): refused before any git call.
test_rebase_refuses_option_shaped_args() {
    local rc=0 evil="$SB/evil.sh"
    make_race other
    # Space-free payload: a whitespace guard must not be what catches it, or
    # the leading-`-` check is never exercised (an earlier draft's mutation
    # survived for exactly that reason).
    command cat >"$evil" <<EOF
#!/usr/bin/env bash
touch "$SB/pwned"
exit 1
EOF
    command chmod +x "$evil"
    (cd "$SB/race/pr" && mq rebase main --remote "--upload-pack=$evil") >/dev/null 2>&1 || rc=$?
    assert_exit 2 "$rc" "an option-shaped --remote is a usage error"
    rc=0
    (cd "$SB/race/pr" && mq rebase "--upload-pack=$evil") >/dev/null 2>&1 || rc=$?
    assert_exit 2 "$rc" "an option-shaped base is a usage error"
    [ ! -e "$SB/pwned" ] && assert_true true "nothing executed" || _fail "an injected option ran"
}

# The fork point is read AFTER the fetch. With a stale tracking ref (older than
# the fork point) a pre-fetch merge-base would count "base 2" — which touched
# shared.txt — as part of the base advance and report a false overlap.
test_rebase_ignores_a_stale_tracking_ref() {
    local out root
    make_race other
    root="$(git -C "$SB/race/pr" rev-list --max-parents=0 HEAD)"
    git -C "$SB/race/pr" update-ref refs/remotes/origin/main "$root"
    out="$(cd "$SB/race/pr" && mq rebase main)"
    assert_equals rebased "$(kv "$out" result)" "rebases"
    assert_equals no "$(kv "$out" overlap)" "a stale tracking ref does not fake an overlap"
}

test_rebase_refuses_whitespace_args() {
    local rc=0
    make_race other
    (cd "$SB/race/pr" && mq rebase "main x") >/dev/null 2>&1 || rc=$?
    assert_exit 2 "$rc" "whitespace in base is a usage error"
    rc=0
    (cd "$SB/race/pr" && mq rebase main --remote "origin x") >/dev/null 2>&1 || rc=$?
    assert_exit 2 "$rc" "whitespace in --remote is a usage error"
}

# A branch with no commits of its own (HEAD an ancestor of the fetched base)
# reports empty-branch — not signature-unreadable, which names the wrong cause.
test_rebase_empty_branch() {
    local out rc=0 pre
    make_race other
    # Strict ancestor — the realistic case: the branch has no commits of its
    # own AND main has moved past it ("main moves" was pushed after the fork).
    git -C "$SB/race/pr" reset -q --hard origin/main
    pre="$(git -C "$SB/race/pr" rev-parse HEAD)"
    out="$(cd "$SB/race/pr" && mq rebase main 2>/dev/null)" || rc=$?
    assert_exit 1 "$rc" "an empty branch exits 1"
    assert_equals empty-branch "$(kv "$out" result)" "result=empty-branch"
    assert_equals no "$(kv "$out" overlap)" "overlap=no"
    assert_equals "$pre" "$(git -C "$SB/race/pr" rev-parse HEAD)" "HEAD unchanged"
    assert_not_contains "$(git -C "$SB/race/origin.git" log --format=%H feature/x)" \
        "$(git -C "$SB/race/origin.git" rev-parse main)" "nothing pushed to the PR branch"
}

# <base> is a refspec to `git fetch`: a `src:dst` or `+src:dst` form would
# write a local ref. Refused before any git call; the target ref never appears.
test_rebase_refuses_refspec_shaped_base() {
    local rc=0 b
    make_race other
    for b in "main:refs/heads/hijack" "+main:refs/heads/hijack" "+main" "main~1" "ma*n"; do
        rc=0
        (cd "$SB/race/pr" && mq rebase "$b") >/dev/null 2>&1 || rc=$?
        assert_exit 2 "$rc" "refspec-shaped base '$b' is a usage error"
    done
    assert_equals "" "$(git -C "$SB/race/pr" for-each-ref refs/heads/hijack)" "no ref was written"
}

# --remote must name a CONFIGURED remote: a URL would send the force-push to an
# arbitrary destination. Uses a real, pushable bare repo so the refusal is the
# guard's doing, not a failed fetch.
test_rebase_requires_a_configured_remote() {
    local out rc=0 pre
    make_race other
    pre="$(git -C "$SB/race/pr" rev-parse HEAD)"
    git init -q --bare "$SB/race/elsewhere.git"
    git -C "$SB/race/elsewhere.git" fetch -q "$SB/race/origin.git" "+refs/heads/*:refs/heads/*" 2>/dev/null
    out="$(cd "$SB/race/pr" && mq rebase main --remote "$SB/race/elsewhere.git" 2>/dev/null)" || rc=$?
    assert_exit 2 "$rc" "a URL/path --remote is refused"
    assert_equals unknown-remote "$(kv "$out" result)" "result=unknown-remote"
    assert_equals "$pre" "$(git -C "$SB/race/elsewhere.git" rev-parse feature/x)" "nothing pushed to the unconfigured destination"
    assert_equals "$pre" "$(git -C "$SB/race/pr" rev-parse HEAD)" "HEAD untouched"
}

test_rebase_refuses_a_dirty_tree() {
    local rc=0
    make_race other
    echo dirty >>"$SB/race/pr/shared.txt"
    (cd "$SB/race/pr" && mq rebase main) >/dev/null 2>&1 || rc=$?
    assert_exit 3 "$rc" "a dirty tree is refused, not stashed"
}

# Signatures: the PR commit is SSH-signed. Rebasing with signing ON keeps the
# branch signed; with signing OFF the result would be unsigned — that must push
# NOTHING. Detection reads the gpgsig header, because %G? prints N for an
# SSH-signed commit when gpg.ssh.allowedSignersFile is unset (measured).
test_rebase_guards_signatures() {
    if ! command -v ssh-keygen >/dev/null 2>&1; then
        skip_test "ssh-keygen not available"
        return
    fi
    local out rc=0 pre
    make_race other
    ssh-keygen -q -t ed25519 -N '' -f "$SB/race/key" >/dev/null
    git -C "$SB/race/pr" config gpg.format ssh
    git -C "$SB/race/pr" config user.signingkey "$SB/race/key"
    git -C "$SB/race/pr" commit -q --amend -S --no-edit
    git -C "$SB/race/pr" push -q -f origin feature/x 2>/dev/null
    pre="$(git -C "$SB/race/pr" rev-parse HEAD)"

    git -C "$SB/race/pr" config commit.gpgsign false
    out="$(cd "$SB/race/pr" && mq rebase main)" || rc=$?
    assert_exit 5 "$rc" "an unsigned rebase of a signed branch is refused"
    assert_equals signature-lost "$(kv "$out" result)" "result=signature-lost"
    assert_equals "$pre" "$(git -C "$SB/race/origin.git" rev-parse feature/x)" "nothing was pushed"
    assert_equals "$pre" "$(git -C "$SB/race/pr" rev-parse HEAD)" "local HEAD restored"

    git -C "$SB/race/pr" config commit.gpgsign true
    out="$(cd "$SB/race/pr" && mq rebase main)"
    assert_equals rebased "$(kv "$out" result)" "a signing rebase goes through"
    assert_equals yes "$(kv "$out" signed_after)" "and the rebased commits are signed"
}

# Fail closed: when the branch's commits cannot be read, the signature guard
# must refuse — never push on a "0 0" that reads as unsigned/fully-signed.
test_rebase_signature_read_fails_closed() {
    local out rc=0 pre real
    make_race other
    pre="$(git -C "$SB/race/pr" rev-parse HEAD)"
    real="$(command -v git)"
    command mkdir -p "$SB/gitfail"
    command cat >"$SB/gitfail/git" <<STUB
#!/usr/bin/env bash
[ "\$1" = rev-list ] && exit 128
exec "$real" "\$@"
STUB
    command chmod +x "$SB/gitfail/git"
    out="$(cd "$SB/race/pr" && PATH="$SB/gitfail:$PATH" mq rebase main 2>/dev/null)" || rc=$?
    assert_exit 3 "$rc" "an unreadable commit range is exit 3"
    assert_equals signature-unreadable "$(kv "$out" result)" "result=signature-unreadable"
    assert_equals "$pre" "$(git -C "$SB/race/origin.git" rev-parse feature/x)" "nothing was pushed"
}

# Every PR commit already upstream: the rebase succeeds but leaves nothing.
# That is a human's call, never an "unreadable signatures" environment error.
test_rebase_empty_after_rebase() {
    local out rc=0 pre
    make_race other
    pre="$(git -C "$SB/race/pr" rev-parse HEAD)"
    sed_line 1 "pr change" "$SB/race/seed/shared.txt"
    git -C "$SB/race/seed" commit -q -am "same change lands upstream"
    git -C "$SB/race/seed" push -q origin main 2>/dev/null
    out="$(cd "$SB/race/pr" && mq rebase main)" || rc=$?
    assert_exit 1 "$rc" "an emptied PR exits 1"
    assert_equals empty-after-rebase "$(kv "$out" result)" "result=empty-after-rebase"
    assert_equals "$pre" "$(git -C "$SB/race/pr" rev-parse HEAD)" "HEAD restored"
    assert_equals "$pre" "$(git -C "$SB/race/origin.git" rev-parse feature/x)" "nothing pushed"
}
