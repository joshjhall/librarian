# shellcheck shell=bash
# Rule B: does a git verb of the main session hit another tree's worktree?
#
# Sourced by bash-guard.sh, not executed (#1939): it defines functions and decides
# nothing when loaded. The rules and the accepted gaps are in that file's header.
#
# It reads what the walk found (`matched`, `matched_dir`, `cd_dir`, `git_C`), and ends
# the hook itself when it denies.
# shellcheck disable=SC2154  # variables shared with bash-guard.sh

# `_abs_git_dir <dir> <--git-dir|--git-common-dir>` echoes that git dir as an
# ABSOLUTE path, or "" when <dir> is not in a repo / git errors. Used only by Rule
# B (#662), whose whole comparison is git-dir identity — a relative answer would
# make two different trees' `.git` compare equal and silently disarm the rule.
#
# Deliberately NOT `rev-parse --path-format=absolute`, despite that flag reading
# cleaner and having precedent elsewhere in this repo (config.sh,
# golem-event-listener.py). It requires git >= 2.31, and on an older git it
# neither degrades to a relative path nor fails: rev-parse ECHOES the unknown
# option and exits 0 (measured on 2.30.9, #1551), so the `cd` below would fail and
# yield "", a permanent silent fail-open. A guard that quietly stops guarding on
# an old git is the one outcome worth extra lines to avoid, and this hook's whole
# point is running identically on host / bare-linux / container / base macOS. So
# absolutize the way the sibling worktree-guard.sh does: `cd` into the answer and
# `pwd`, which works on every git and needs no version gate.
_abs_git_dir() {
    _agd_raw="$(git -C "$1" rev-parse "$2" 2>/dev/null || true)"
    [ -n "$_agd_raw" ] || return 0
    (cd "$1" 2>/dev/null && cd "$_agd_raw" 2>/dev/null && pwd) || true
}

# `_rule_b_target` echoes the target directory frozen at a git-verb match: the
# chained `-C` operand when this invocation had a usable one, else the `cd` in
# effect at this point in statement order, else "" meaning "the payload cwd".
#
# It exists so the poison rule lives in ONE place. `git_C_bad` is set when any
# `-C` operand in the invocation was unresolvable (a `$var`/backtick), and it must
# discard the WHOLE chain rather than just that operand — git re-chdirs on every
# `-C`, so an earlier literal says nothing about where the command actually lands.
# Falling back to `cd_dir`/cwd is the fail-open direction. Three call sites (one
# per git verb) route through here; inlining the rule would be the
# harden-one-knob-grep-every-sibling class waiting to happen (#662 review 3).
_rule_b_target() {
    if [ "${git_C_bad:-0}" = "1" ] || [ -z "${git_C:-}" ]; then
        printf '%s' "${cd_dir:-}"
        return 0
    fi
    printf '%s' "$git_C"
}

# --- Rule B (#662) ------------------------------------------------------------
# _rule_b_check judges one destructive git verb of the main session. The walk in
# bash-guard.sh sets `matched` and `matched_dir`, then calls it at EACH such verb
# (#1922). It emits the denial and exits, or returns to let the walk go on. The non-git verbs and
# redirection never reach it: they stay allowed from the main session, which is what
# keeps `rm -rf .worktrees/issue-N` teardown working (worktree-rm.sh owns the
# deliberate path and has its own dirty check).
_rule_b_check() {
    # Resolve the target tree. Every failure below ALLOWS — the main session's
    # historical behavior — so Rule B can only ever add a denial (see FAILURE
    # MODE in bash-guard.sh's header).
    command -v git >/dev/null 2>&1 || return 0

    # `matched_dir` is the `-C`/`cd` operand frozen at the match, "" meaning "no
    # explicit target, so the session's own cwd". A relative operand resolves
    # against cwd, which is exactly how the shell would resolve it.
    target_dir="${matched_dir:-$cwd}"

    # Expand a leading `~/` (and a bare `~`) to $HOME BEFORE the absolute-vs-
    # relative test. Tilde expansion is the shell's job and happens before git
    # ever sees the operand, so `git -C ~/wt reset --hard` and
    # `git -C $HOME/wt reset --hard` are the SAME command — but `~/wt` is not
    # absolute by the `/*` test below, so without this it would be glued onto cwd
    # as `<cwd>/~/wt`, a path that does not exist, and the `-d` check would then
    # fail-open. That turns a routine idiom into a SILENT BYPASS of Rule B: the
    # identical worktree denies via an absolute path and allows via `~`
    # (dynamically repro'd, #662 pre-PR review). `~user/...` is deliberately NOT
    # expanded — resolving another user's home needs passwd lookups this hook has
    # no business doing — so it falls through to the fail-open path below, which
    # is the safe direction and is recorded as an accepted gap
    # in bash-guard.sh's header.
    # shellcheck disable=SC2088  # the quoted `~` is a literal match PATTERN (the
    # unexpanded operand as it arrived in the payload), never an expansion — the
    # expansion is the $HOME substitution on the right-hand side, which is exactly
    # what SC2088 asks for.
    case "$target_dir" in
        "~") [ -n "${HOME:-}" ] && target_dir="$HOME" ;;
        "~/"*) [ -n "${HOME:-}" ] && target_dir="$HOME/${target_dir#\~/}" ;;
    esac

    case "$target_dir" in
        /*) ;;
        *)
            [ -n "$cwd" ] || return 0 # nothing to resolve a relative path against
            target_dir="$cwd/$target_dir"
            ;;
    esac
    [ -d "$target_dir" ] || return 0

    # A linked worktree has git-dir != git-common-dir; a primary checkout has them
    # equal. This is the repo-standard idiom (golem/SKILL.md,
    # ship-issue/execute-protocol.md, worktree-guard.sh) — and deriving
    # worktree-ness from git itself rather than from a literal `.worktrees/` path
    # means the env-overridable GOLEM_WORKTREE_DIR is honored for free.
    tgt_git="$(_abs_git_dir "$target_dir" --git-dir)"
    tgt_common="$(_abs_git_dir "$target_dir" --git-common-dir)"
    { [ -n "$tgt_git" ] && [ -n "$tgt_common" ]; } || return 0
    [ "$tgt_git" != "$tgt_common" ] || return 0 # target is a primary checkout: allow

    # The target IS a linked worktree. Allow only when it is the caller's OWN tree
    # — a golem resetting its own worktree, or a bare-repo worktree host working
    # in its only tree. Comparing GIT-DIRS (not paths) is what makes this exact:
    # each linked worktree has a distinct .git/worktrees/<id> dir, so two peers
    # never compare equal, while `cd <own-wt> && git reset --hard` and a bare
    # `git reset --hard` from the same session both resolve to the same one.
    #
    # An UNRESOLVABLE caller tree fails open: cwd is required to establish "own",
    # and without it every worktree target would look foreign — turning a missing
    # payload field into a broad new denial, the one direction this change must
    # never take.
    [ -n "$cwd" ] || return 0
    own_git="$(_abs_git_dir "$cwd" --git-dir)"
    [ -n "$own_git" ] || return 0
    [ "$tgt_git" != "$own_git" ] || return 0 # the caller's own worktree: allow

    reason="Blocked destructive git (\`$matched\`) from the MAIN session against the linked worktree \`${target_dir}\` (#662). That worktree belongs to another session (a golem): it is by design full of UNCOMMITTED work, so this command has no recovery path — no reflog entry, no stash, no PR. Read-only inspection (\`git -C ${target_dir} status\`/\`log\`/\`diff\`) is allowed and is what polling should use. To tear the worktree down deliberately, run \`\${CLAUDE_PLUGIN_ROOT}/scripts/worktree-rm.sh <issue-number|worktree-name>\`, which refuses to discard uncommitted work. To reset YOUR OWN tree, run the command without \`-C\` from your own checkout."
    _emit_deny_reason "$reason"
}

# Keep this last: it tells bash-guard.sh that the whole file was read.
# shellcheck disable=SC2034  # read by bash-guard.sh
_part_loaded=1
