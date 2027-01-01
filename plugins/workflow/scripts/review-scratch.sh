#!/usr/bin/env bash
# review-scratch — the ONE derivation of the ship-issue review loop's scratch
# directory (issue #1094).
#
# The review recipes write files.txt, diff.txt and each cycle's result JSON
# under $HOME/.cache/librarian-review/<repo-key>/<gid>/, and the next cycle feeds the
# earlier JSONs back to review-convergence.sh as --prev-result history. That
# history decides `novel` vs `duplicate` and therefore when the loop stops — so
# a stale file is not clutter, it is a wrong input to a stop decision.
#
# Before #1094 three docs each spelled the derivation inline as
# `gid={GOLEM_ID or "solo"}`. GOLEM_ID is exported only by golem-launch.sh, so
# EVERY solo run shared `solo/`, which was never cleared: one machine held ~35
# files from six issues, and a refused Write of `solo/cycle1.json` left another
# issue's findings in place for convergence to read (`findings=4 novel=4` on a
# three-finding cycle). Two fixes, both here:
#
#   1. gid = $GOLEM_ID, else `solo-<issue>` — two solo runs on different issues
#      never share a directory.
#   2. `init` empties the directory — the first attempt of a review loop never
#      sees a file an earlier run left behind.
#
# #1157 ties the directory to ONE run. `init` writes a stamp file naming the
# issue and a fresh run nonce; `path` refuses a directory whose stamp is absent
# or names another issue, and echoes the stamp's nonce. The caller passes that
# nonce to the review harness (`args.run`, stamped into every result) and to
# `review-convergence.sh check --run`, which refuses any result file from a
# different run — even one with the same issue and cycle, which #1150's stamp
# cannot tell apart. `path` no longer creates the directory: a later attempt
# that finds no stamp has lost its run, and silently starting a fresh one would
# drop the --prev-result history the loop's stop decision reads.
#
# WHY A SCRIPT, and not a fourth copy of the inline spelling: three copies of a
# recipe drift (that is how this bug's fallback was duplicated in the first
# place), and the callers run worktree-isolated, where the Bash tool refuses a
# command substitution (#815). So this prints key=value lines the caller READS
# — next-issue/worktree-safe-recipes.md § Pattern 1 — instead of being
# `$(...)`-captured.
#
# #1166 adds `remove`, the teardown half: worktree-rm.sh calls it so a finished
# issue's directory does not outlive the issue. It deliberately IGNORES
# $GOLEM_ID — teardown runs from the main checkout, where GOLEM_ID is unset or
# names some OTHER golem — and removes BOTH ids the issue can have used:
# `golem-<issue>` (the id golem-launch.sh exports) and `solo-<issue>`.
#
# #1472 adds <repo-key>: issue numbers are unique only per repo and this cache
# is one per HOME, so two repos' issue N shared `golem-N/`, and tearing one down
# deleted the other's live convergence state. The key is config.sh's
# golem_repo_id, the same one the golem's tmux session name embeds (#1357),
# taken from the MAIN checkout of --root or else the cwd (a linked worktree resolves
# to it, so the writer in the worktree and the remover in the main checkout
# agree). No resolvable repo is an error, never a fallback to the shared root.
#
# Inside a submodule that repo is the SUPERPROJECT's main checkout, so the two
# share a key.
#
# A bare repo is its own root (#1585), so srv/a.git and srv/b.git get two keys.
#
# A LEGACY unqualified `<gid>/` is never read by init/path. `remove` deletes it
# only when the review diff saved in it points to this repo (its stamp names no
# repo): see legacy_owner below, including what that cannot tell apart.
# Otherwise it is reported and left, the rule worktree-rm.sh applies to a legacy
# `golem-N` session.
#
# #1616 adds `evidence`, the reader half: the orchestrate train merges PRs that
# OTHER sessions reviewed, so it needs the last cycle's files without knowing
# which gid wrote them. Like `remove` it ignores $GOLEM_ID and looks at both ids.
# It only locates a FINISHED cycle; merge-ready.sh judges what the files say.
#
# Usage (every verb also takes --root DIR, the absolute path of an existing
# directory: a checkout, a bare repo, or any directory inside one):
#   review-scratch.sh init --issue N   # empty + create + stamp; first attempt of a loop
#   review-scratch.sh path --issue N   # verify the stamp, keep contents
#   review-scratch.sh remove --issue N # delete this repo's golem-N/ and solo-N/ (teardown)
#   review-scratch.sh evidence --issue N # read-only: the last review cycle's files
#
# Output (stdout), init / path:
#   dir=<absolute path>
#   gid=<golem id or solo-N>
#   run=<run nonce from the stamp>
# Output (stdout), remove — one line per directory actually deleted:
#   removed=<absolute path>
# Output (stdout), evidence — merge-ready.sh takes result= and verdict=:
#   dir=<absolute path>     the one last active, if golem-N/ and solo-N/ both exist
#   attempt=<n>             the highest attempt number started in it
#   result=<dir>/attempt<n>.json
#   verdict=stop|continue   from <dir>/attempt<n>.convergence
#   review_head=<sha>       from <dir>/attempt<n>.head
#
# Exit codes: 0 = success; 2 = usage error, an unsafe input, or (path) a
# missing / foreign / malformed stamp. remove: 0 = nothing refused (an absent
# directory is not a refusal); 1 = at least one directory was refused (a legacy
# one left in place included) or could not be deleted, each named by a WARNING
# on stderr. evidence: 1 = no finished review cycle to read, with the reason on
# stderr; never read it as reviewed. An unsafe input fails loud
# rather than falling back to a shared directory: falling back is exactly the collision
# this script exists to remove.
#
# Runtime: bash-only, bash-3.2 clean, BSD clean, coreutils via `command`.

set -euo pipefail
# bash 3.2: without this, a failed `command x || ...` ends the script (#1950).
[ "${BASH_VERSINFO[0]}" -ge 5 ] || command() { if [[ " cd echo printf read " == *" ${1-} "* ]]; then builtin "$@"; else (builtin command "$@"); fi; }

SCRIPT_DIR="$(cd "$(command dirname "${BASH_SOURCE[0]}")" && pwd)"
# shellcheck source=./config.sh
. "$SCRIPT_DIR/config.sh" || exit 2

USAGE="Usage: review-scratch.sh init|path|remove|evidence --issue N [--root DIR]"

# die <message> — fail loud: actionable message + usage on stderr, exit 2.
die() {
    command printf '%s\n%s\n' "$1" "$USAGE" >&2
    exit 2
}

[ "$#" -ge 1 ] || die "a subcommand is required"
_subcmd="$1"
shift
case "$_subcmd" in
    init | path | remove | evidence) ;;
    *) die "unknown subcommand: $_subcmd" ;;
esac

_issue=""
_repo=""
while [ "$#" -gt 0 ]; do
    case "$1" in
        --issue)
            [ "$#" -ge 2 ] || die "--issue requires a value"
            _issue="$2"
            shift 2
            ;;
        --root)
            [ "$#" -ge 2 ] || die "--root requires a value"
            case "$2" in
                /*) ;;
                *) die "--root must be an absolute path, got '$2'" ;;
            esac
            _repo="$2"
            shift 2
            ;;
        *) die "unknown flag: $1" ;;
    esac
done

# Canonical form only — no `0`, no leading zero — the same spelling
# review-convergence.sh's is_nonneg_int accepts. The stamp is an identity key
# compared as a string, so `007` and `7` must not both be valid (#1157).
case "$_issue" in
    '' | *[!0-9]* | 0*) die "--issue must be an issue number (digits, no leading zero), got '$_issue'" ;;
esac

[ -n "${HOME:-}" ] || die "HOME is unset or empty; refusing to guess a scratch root"
case "$HOME" in
    /*) ;;
    *) die "HOME must be an absolute path, got '$HOME'" ;;
esac

_root="$HOME/.cache/librarian-review"

if [ -z "$_repo" ]; then
    _repo="$(repo_root)" || _repo=""
    [ -n "$_repo" ] || die "cannot resolve the repo from '$PWD'; run inside the repo or pass --root"
else
    # Resolve --root as the cwd would be, so both spellings reach one key.
    _given="$_repo"
    [ -d "$_given" ] || die "--root must be an existing directory, got '$_given'"
    _repo="$(cd "$_given" && command pwd -P)" || die "cannot enter --root '$_given'"
    if ! _next="$(cd "$_repo" && repo_root 2>/dev/null)"; then
        if [ -f "$_repo/HEAD" ] && [ -d "$_repo/objects" ] && [ -d "$_repo/refs" ]; then
            # git may refuse a bare repo by cwd (safe.bareRepository=explicit) yet
            # serve its worktrees, whose init made the dir to remove. Its root
            # needs only the path.
            _next="$(golem_root_of_common_dir "$_repo")"
        else
            # The second call only prints why, if git is too old to answer (#1551).
            (cd "$_repo" && git_answers_path_format) || true
            die "cannot resolve the repo from --root '$_given'"
        fi
    fi
    _repo="$_next"
fi
# From inside a submodule repo_root answers the superproject's WORKING TREE,
# which can itself be a linked worktree (or a submodule). Both have a `.git`
# FILE, so climb until the answer is a main checkout or stops changing. --root
# climbs too: worktree-rm.sh passes its own repo_root, which has the same gap.
# "Stops changing" is a checkout whose .git file names a bare repo beside it.
while [ -f "$_repo/.git" ]; do
    _next="$(cd "$_repo" && repo_root)" || _next=""
    [ -n "$_next" ] || die "cannot resolve the main checkout of '$_repo'"
    [ "$_next" != "$_repo" ] || break
    _repo="$_next"
done
# golem_repo_id's alphabet is [A-Za-z0-9_-], so the key is one safe segment.
_key="$(golem_repo_id "$_repo")" || _key=""
[ -n "$_key" ] || die "cannot derive a repo key from '$_repo'"

# legacy_owner <dir>: does this repo own a pre-#1472 unqualified scratch dir?
#   0  owned: every blob its diff.txt names exists in this repo's object
#      database, at least one of them on the NEW side
#   1  foreign: at least one of those blobs does not
#   2  unknown: no readable diff.txt, it names no usable NEW-side blob, or git
#      does not answer $_repo as its own root
# Clones share the OLD-side blobs, so only the new side tells them apart, and a
# deletion-only diff is unknown. The empty blob exists in every repo, so it
# proves nothing and is skipped. So is a submodule bump: its ids are the
# submodule's commits, which this repo need not hold. LIMIT: a blob id depends
# only on content, so a legacy dir for the same issue reads as owned when this
# repo holds all of its blobs for another reason: it fetched that clone's pushed
# branch, or the other repo made the same edit to an identical file.
legacy_owner() {
    local diff="$1/diff.txt" _line _range _old _new _oid _oids="" _new_seen="" _gitlink=""
    [ -f "$diff" ] && [ ! -L "$diff" ] && [ -r "$diff" ] || return 2
    # Column 0 only: a file's own text is prefixed by ` `, `+` or `-` in a diff.
    while IFS= read -r _line || [ -n "$_line" ]; do
        case "$_line" in
            "diff --git "*)
                _gitlink=""
                continue
                ;;
            # An added or deleted submodule carries its mode here, a bumped one
            # on the `index` line itself.
            "new file mode 160000" | "deleted file mode 160000")
                _gitlink=1
                continue
                ;;
            "index "*" 160000") continue ;;
            "index "*)
                [ -z "$_gitlink" ] || continue
                _range="${_line#index }"
                ;;
            *) continue ;;
        esac
        _range="${_range%% *}"
        case "$_range" in
            *..*) ;;
            *) continue ;;
        esac
        _old="${_range%%..*}"
        _new="${_range#*..}"
        for _oid in "$_old" "$_new"; do
            case "$_oid" in
                '' | *[!0-9a-f]*) return 2 ;;
                e69de29* | 473a0f4*) continue ;; # sha1 / sha256
                *[!0]*) ;;
                *) continue ;; # all zeros: the absent side of an add/delete
            esac
            [ "${#_oid}" -ge 7 ] || return 2
            _oids="$_oids $_oid"
            [ "$_oid" != "$_new" ] || _new_seen=1
        done
    done <"$diff"
    [ -n "$_new_seen" ] || return 2
    # Not just "git works here": inside an outer repo, git would answer from that
    # repo's objects and prove ITS legacy dir ours.
    [ "$(cd "$_repo" && repo_root 2>/dev/null)" = "$_repo" ] || return 2
    # No transport: in a partial clone, asking for a missing full-length id would
    # fetch it, and so turn a foreign blob into one this repo holds.
    for _oid in $_oids; do
        (GIT_ALLOW_PROTOCOL=none _repo_root_git -C "$_repo" cat-file -e "$_oid^{blob}") >/dev/null 2>&1 || return 1
    done
    return 0
}

if [ "$_subcmd" = "remove" ]; then
    # Both gids are built from the validated issue number, so neither can carry
    # a separator or `..`, and the repo key is one safe segment. What remains to refuse is a leaf symlink (live or
    # dangling), a leaf that is not a directory, and one another user owns on
    # a shared HOME. The root ITSELF may be a link — the same rule as
    # cache-entry.sh's cache_entry_path. The canonical comparison after the
    # `-L` test catches a symlinked <repo-key> dir, whose leaf is a real
    # directory somewhere else. The uncanonicalizable-root arm is a deliberate
    # dead guard with no test: a leaf exists only under an existing root, which
    # readlink -f always resolves. Like cache_entry_path this is one snapshot
    # of a name; the window to a by-name `rm` is accepted for a per-user cache.
    # Refusals warn and carry on to the other gid; the exit status reports
    # them, and the caller (worktree-rm.sh) treats it as best-effort.
    _rc=0
    _root_real="$(command readlink -f "$_root" 2>/dev/null)" || _root_real=""
    # This repo's dirs first, then the legacy unqualified ones (#1472).
    for _gid in "$_key/golem-$_issue" "$_key/solo-$_issue" "golem-$_issue" "solo-$_issue"; do
        _dir="$_root/$_gid"
        # `-L` first: a dangling link fails `-e` but is still not ours to follow.
        if [ ! -L "$_dir" ] && [ ! -e "$_dir" ]; then
            continue
        fi
        _why=""
        if [ -L "$_dir" ]; then
            _why="it is a symlink"
        elif [ ! -d "$_dir" ]; then
            _why="it is not a directory"
        elif [ -z "$_root_real" ] || [ "$_root_real" = "/" ]; then
            _why="the scratch root '$_root' cannot be canonicalized"
        elif [ "$(command readlink -f "$_dir" 2>/dev/null || true)" != "$_root_real/$_gid" ]; then
            _why="it does not canonicalize to '$_root_real/$_gid'"
        elif [ ! -O "$_dir" ]; then
            _why="it is not owned by the current user"
        elif [ "$_gid" = "${_gid#*/}" ]; then
            _own=0
            legacy_owner "$_dir" || _own=$?
            case "$_own" in
                0) ;;
                1) _why="it is a legacy unqualified dir holding another repo's diff (#1472)" ;;
                *) _why="it is a legacy unqualified dir and nothing in it proves which repo owns it (#1472); delete it by hand if it is this repo's" ;;
            esac
        fi
        if [ -n "$_why" ]; then
            command printf 'review-scratch: WARNING: refusing to remove %s: %s\n' "$_dir" "$_why" >&2
            _rc=1
            continue
        fi
        # No trailing slash, and the leaf was just proven not to be a link.
        if command rm -rf -- "$_dir" 2>/dev/null && [ ! -e "$_dir" ]; then
            command printf 'removed=%s\n' "$_dir"
        else
            command printf 'review-scratch: WARNING: could not remove %s\n' "$_dir" >&2
            _rc=1
        fi
    done
    exit "$_rc"
fi

# read_stamp <dir>: is <dir> a scratch dir that init stamped for THIS issue?
# 0 and $_run set, or 1 and $_stamp_err set. A pure-bash parse (CLAUDE.md runtime
# policy: no sed for a trivial format). Unknown keys are ignored; a missing key
# is malformed.
read_stamp() {
    local stamp="$1/.scratch-stamp" st_issue="" k v bad_run=0
    _run=""
    _stamp_err=""
    if [ -L "$1" ] || [ ! -d "$1" ]; then
        _stamp_err="no scratch dir for this run at '$1'"
        return 1
    fi
    if [ ! -f "$stamp" ] || [ ! -r "$stamp" ]; then
        _stamp_err="scratch dir '$1' has no readable run stamp (made before #1157, or not by init)"
        return 1
    fi
    while IFS='=' read -r k v || [ -n "$k" ]; do
        case "$k" in
            issue) st_issue="$v" ;;
            run) _run="$v" ;;
        esac
    done <"$stamp"
    # Exactly the shape init writes: a canonical issue number and a 16-hex
    # nonce. Anything else was not written by init, so it fails HERE with the
    # malformed-stamp message rather than downstream as a misleading mismatch.
    case "$st_issue" in
        '' | *[!0-9]* | 0*)
            _stamp_err="scratch dir '$1' has a malformed run stamp (issue='$st_issue')"
            return 1
            ;;
    esac
    case "$_run" in
        *[!0-9a-f]*) bad_run=1 ;;
    esac
    if [ "$bad_run" -eq 1 ] || [ "${#_run}" -ne 16 ]; then
        _stamp_err="scratch dir '$1' has a malformed run stamp (run='$_run')"
        return 1
    fi
    if [ "$st_issue" != "$_issue" ]; then
        _stamp_err="scratch dir '$1' is stamped for issue $st_issue, not --issue $_issue — another issue's run (a GOLEM_ID reused across issues?)"
        return 1
    fi
}

if [ "$_subcmd" = "evidence" ]; then
    # no_evidence <reason> — exit 1, so a caller cannot confuse it with a verdict.
    no_evidence() {
        command printf 'review-scratch: no review evidence for issue %s: %s\n' "$_issue" "$1" >&2
        exit 1
    }
    # last_active <dir>: set $_active to its newest start marker. Only init writes
    # the stamp, so a run's later cycles show in their .head files alone.
    last_active() {
        local f
        _active="$1/.scratch-stamp"
        for f in "$1"/attempt*.head; do
            [ ! "$f" -nt "$_active" ] || _active="$f"
        done
    }
    [ ! -L "$_root/$_key" ] || no_evidence "'$_root/$_key' is a symlink"
    _dir=""
    _dir_active=""
    for _gid in "golem-$_issue" "solo-$_issue"; do
        _cand="$_root/$_key/$_gid"
        [ -L "$_cand" ] || [ -e "$_cand" ] || continue
        # One bad candidate stops the lookup: without its stamp, nothing says
        # whether the other dir holds the later cycle.
        read_stamp "$_cand" || no_evidence "$_stamp_err"
        last_active "$_cand"
        if [ -z "$_dir" ] || [ "$_active" -nt "$_dir_active" ]; then
            _dir="$_cand"
            _dir_active="$_active"
        fi
    done
    [ -n "$_dir" ] || no_evidence "no golem-$_issue or solo-$_issue dir under '$_root/$_key' (torn down, or reviewed on another host)"
    # The LAST attempt started, not the last finished: a .head with no result is
    # a newer cycle still running, and the one before it no longer speaks for the PR.
    _n=0
    for _f in "$_dir"/attempt*.head "$_dir"/attempt*.json; do
        [ -e "$_f" ] || continue
        _k="${_f##*/attempt}"
        _k="${_k%.*}"
        case "$_k" in
            '' | *[!0-9]* | 0* | ???????*) continue ;;
        esac
        [ "$_k" -le "$_n" ] || _n="$_k"
    done
    [ "$_n" -gt 0 ] || no_evidence "'$_dir' holds no PR review cycle"
    _base="$_dir/attempt$_n"
    for _f in "$_base.head" "$_base.json" "$_base.convergence"; do
        [ -f "$_f" ] && [ -r "$_f" ] || no_evidence "attempt $_n is unfinished or was not saved: cannot read '$_f'"
    done
    [ ! "$_base.head" -nt "$_base.json" ] || no_evidence "'$_base.head' is newer than its .json, so attempt $_n was started again and has not finished"
    [ ! "$_base.json" -nt "$_base.convergence" ] || no_evidence "'$_base.json' is newer than its .convergence, so that verdict judged an earlier result"
    _verdict=""
    _lines=0
    while IFS= read -r _line || [ -n "$_line" ]; do
        case "$_line" in
            verdict=*)
                _verdict="${_line#verdict=}"
                _lines=$((_lines + 1))
                ;;
        esac
    done <"$_base.convergence"
    case "$_lines $_verdict" in
        "1 stop" | "1 continue") ;;
        *) no_evidence "'$_base.convergence' does not hold exactly one verdict=stop|continue line" ;;
    esac
    _head=""
    IFS= read -r _head <"$_base.head" || true
    command printf 'dir=%s\nattempt=%s\nresult=%s\nverdict=%s\nreview_head=%s\n' \
        "$_dir" "$_n" "$_base.json" "$_verdict" "$_head"
    exit 0
fi

# An empty GOLEM_ID is treated as unset — the same reading the inline
# `{GOLEM_ID or "solo"}` gave it.
_gid="${GOLEM_ID:-}"
if [ -z "$_gid" ]; then
    _gid="solo-$_issue"
fi
# The gid becomes one path segment under a directory `init` deletes, so it must
# not be able to name anything else: no separator, no `.`/`..`, no empty.
case "$_gid" in
    . | .. | *[!A-Za-z0-9._-]*)
        die "GOLEM_ID must be one path segment of [A-Za-z0-9._-], got '$_gid'"
        ;;
esac

# `init` deletes under the repo dir, so a link there would aim it elsewhere.
[ ! -L "$_root/$_key" ] || die "'$_root/$_key' is a symlink; refusing to use it"

_dir="$_root/$_key/$_gid"
_stamp="$_dir/.scratch-stamp"

if [ "$_subcmd" = "init" ]; then
    # 16 hex chars from the kernel RNG. `od` + `tr` rather than `xxd` or
    # `openssl`, which base macOS / bare linux may lack. Minted BEFORE the wipe
    # so a host with no RNG fails without having deleted the old run.
    _run="$(command od -An -N8 -tx1 /dev/urandom 2>/dev/null | command tr -d ' \n')" || _run=""
    case "$_run" in
        *[!0-9a-f]*) _run="" ;;
    esac
    [ "${#_run}" -eq 16 ] || die "could not mint a run nonce from /dev/urandom (got '$_run')"
    # No trailing slash: if $_dir is a symlink this removes the LINK, never the
    # tree it points at.
    command rm -rf -- "$_dir"
    command mkdir -p -- "$_dir"
    command printf 'issue=%s\nrun=%s\n' "$_issue" "$_run" >"$_stamp"
else
    # path: the directory must already belong to THIS issue's run.
    _hint="run 'review-scratch.sh init --issue $_issue' on the loop's first attempt, which starts a new run"
    read_stamp "$_dir" || die "$_stamp_err; $_hint"
fi

command printf 'dir=%s\n' "$_dir"
command printf 'gid=%s\n' "$_gid"
command printf 'run=%s\n' "$_run"
