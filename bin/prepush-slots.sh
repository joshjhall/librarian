#!/usr/bin/env bash
# Host-wide slots for the pre-push suite (#1604). Sourced by
# bin/prepush-quality-gates.sh, not executed.
#
# WHY. Each pre-push runs every shard at once. Four golems pushing together put
# sixteen shards on ten cores (load average 29.8), which slows all of them and
# every other golem on the host. So at most N suites run at once and the rest
# wait their turn.
#
#   prepush_slot_take     wait for a slot. ALWAYS returns 0: the suite is never
#                         skipped. When the wait runs out, or the slot directory
#                         is unusable, it says so and the suite runs without one.
#   prepush_slot_run      run `bash <args>`, the suite, and return its status.
#   prepush_slot_release  give it back, unless our suite still runs. Safe to call
#                         twice, or with none held.
#
#   LIBRARIAN_PREPUSH_SLOTS      N. Default max(1, cores / 4), from when
#                                a suite was four shards (#1604). #1772 split the
#                                same work over five. 0 turns the cap off.
#   LIBRARIAN_PREPUSH_SLOT_WAIT  longest wait in seconds. Default 600.
#   LIBRARIAN_PREPUSH_SLOT_DIR   where the slots live. Default
#                                /tmp/librarian-prepush-slots.<uid>.
#
# A SLOT is a symlink `slot.<i>` whose target is the holder's pid. `ln -s` fails
# if the name exists, so taking one is atomic, and the owner is part of the same
# call: a mkdir lock with a pid file inside has a moment with no owner in which it
# looks stale. No flock, which macOS lacks.
#
# THE DIRECTORY is under /tmp on purpose. $TMPDIR can differ between sessions,
# which would then not see each other. A directory in the repo can be mounted into
# several containers, where a pid from one means nothing in another. So the cap is
# per container when golems run in containers.
#
# A STALE SLOT, left by a push that was SIGKILLed, is one whose pid is gone or now
# belongs to something that is not this hook. It is removed under a guard lock,
# and checked again there. Without the guard, two waiters can both see a dead
# holder, and the second removes the slot the first has just taken.
#
# A HOOK THAT DIED WHILE ITS SUITE RUNS ON still holds its slot (#1682). A signal
# to the hook alone does not reach the suite. So the suite records its own pid, as a
# symlink `suite.<i>.<hook pid>` beside the slot. The slot is stale only once that
# process is gone too, and a hook that is terminated leaves it behind until then.
# The <i> keeps the record safe from a later hook that gets the same pid: it takes
# another slot, so it makes and removes another record.
# Not covered: a hook killed in the moment before the record is made, and shards that
# outlive a run-all.sh that was SIGKILLed as well. Either lets extra suites run until
# the orphans finish.
#
# Bash-3.2 and BSD clean.

_PREPUSH_SLOT=""

_prepush_cores() {
    local n
    n="$(command getconf _NPROCESSORS_ONLN 2>/dev/null)" ||
        n="$(command sysctl -n hw.ncpu 2>/dev/null)" || n=""
    case "$n" in "" | *[!0-9]*) n=1 ;; esac
    command printf '%s' "$n"
}

# _prepush_number <env name> <value> <default> — <value> if it is a plain number
# of at most six digits, else <default>, with a complaint on stderr unless empty.
_prepush_number() {
    case "$2" in
        "") command printf '%s' "$3" ;;
        *[!0-9]* | ???????*)
            command printf 'quality-gates: %s=%s is not a usable number, using %s\n' "$1" "$2" "$3" >&2
            command printf '%s' "$3"
            ;;
        *) command printf '%s' "$((10#$2))" ;;
    esac
}

# _prepush_alive <pid> <text> — is it a running process with <text> in its command
# line? When `ps` cannot say what a live pid is, assume it is: waiting is bounded,
# over-running is not.
# Our own pid is stale. It is never another push's hook or suite, so a link naming it
# was left by a dead push that had the same pid (a restarted container reuses low
# ones).
_prepush_alive() {
    local args
    case "$1" in "" | 0* | *[!0-9]* | "$$") return 1 ;; esac
    kill -0 "$1" 2>/dev/null || return 1
    args="$(command ps -ww -o args= -p "$1" 2>/dev/null)" || return 0
    case "$args" in "" | *"$2"*) return 0 ;; esac
    return 1
}

# _prepush_holder_alive <pid> — is it a running pre-push hook?
_prepush_holder_alive() { _prepush_alive "$1" prepush-quality-gates; }

# _prepush_suite_record <slot path> <holder pid> — where that holder's suite is recorded.
_prepush_suite_record() { command printf '%s' "${1%/*}/suite.${1##*.}.$2"; }

# _prepush_suite_alive <slot path> <holder pid> — is the suite that holder started
# still running?
_prepush_suite_alive() {
    _prepush_alive "$(command readlink "$(_prepush_suite_record "$1" "$2")" 2>/dev/null)" run-all
}

# _prepush_reclaim <slot path> — remove it if its holder and its suite are gone.
_prepush_reclaim() {
    local slot="$1" guard="${1%/*}/reclaim" owner
    owner="$(command readlink "$slot" 2>/dev/null)" || return 0
    _prepush_holder_alive "$owner" && return 0
    _prepush_suite_alive "$slot" "$owner" && return 0
    if ! command ln -s "$$" "$guard" 2>/dev/null; then
        # Someone else is reclaiming, for a few milliseconds. If they were killed
        # while doing it, clear the guard so the next poll can. Two waiters doing
        # that together could let one extra suite run once.
        owner="$(command readlink "$guard" 2>/dev/null)" || return 0
        _prepush_holder_alive "$owner" || command rm -f "$guard"
        return 0
    fi
    # Again, now that nobody else can remove it: it may have changed hands. An
    # unreadable slot is one that is already gone.
    if owner="$(command readlink "$slot" 2>/dev/null)" && ! _prepush_holder_alive "$owner" &&
        ! _prepush_suite_alive "$slot" "$owner"; then
        command rm -f "$(_prepush_suite_record "$slot" "$owner")" "$slot" &&
            command printf 'quality-gates: reclaimed a pre-push slot left by pid %s\n' "$owner"
    fi
    command rm -f "$guard"
}

# _prepush_try <dir> <n> — take any free slot; 1 when all are held, 2 when none was
# taken although none is held.
_prepush_try() {
    local i=0 held=0 slot
    while [ "$i" -lt "$2" ]; do
        slot="$1/slot.$i"
        [ ! -L "$slot" ] || _prepush_reclaim "$slot"
        if command ln -s "$$" "$slot" 2>/dev/null; then
            _PREPUSH_SLOT="$slot"
            return 0
        fi
        [ ! -L "$slot" ] || held=1
        i=$((i + 1))
    done
    [ "$held" -eq 1 ] || return 2
    return 1
}

prepush_slot_take() {
    local n max dir start waited rc next=0 failed=0
    n="$(($(_prepush_cores) / 4))"
    [ "$n" -ge 1 ] || n=1
    n="$(_prepush_number LIBRARIAN_PREPUSH_SLOTS "${LIBRARIAN_PREPUSH_SLOTS:-}" "$n")"
    [ "$n" -gt 0 ] || return 0
    max="$(_prepush_number LIBRARIAN_PREPUSH_SLOT_WAIT "${LIBRARIAN_PREPUSH_SLOT_WAIT:-}" 600)"
    dir="${LIBRARIAN_PREPUSH_SLOT_DIR:-/tmp/librarian-prepush-slots.$(command id -u)}"

    # /tmp is shared and the name is predictable, so the directory must be ours.
    (umask 077 && command mkdir -p "$dir") 2>/dev/null
    if [ -L "$dir" ] || [ ! -d "$dir" ] || [ ! -O "$dir" ] || [ ! -w "$dir" ]; then
        command printf 'quality-gates: cannot use the slot directory %s, running without a slot\n' "$dir"
        return 0
    fi

    start="$SECONDS"
    while :; do
        rc=0
        _prepush_try "$dir" "$n" || rc=$?
        [ "$rc" -ne 0 ] || break
        # Once can be a slot that was freed just then. Twice in a row means slots
        # cannot be made here, on a full disk for example, so waiting is no use.
        [ "$rc" -eq 2 ] && failed=$((failed + 1)) || failed=0
        if [ "$failed" -ge 2 ]; then
            command printf 'quality-gates: cannot make a slot in %s, running without a slot\n' "$dir"
            return 0
        fi
        waited=$((SECONDS - start))
        if [ "$waited" -ge "$max" ]; then
            command printf 'quality-gates: no pre-push slot after %ss, running anyway\n' "$waited"
            return 0
        fi
        if [ "$failed" -eq 0 ] && [ "$waited" -ge "$next" ]; then
            command printf 'quality-gates: waiting for a pre-push slot, %s of %s in use on this host (%ss so far, at most %ss). The suite tests this working tree, so leave it unchanged.\n' \
                "$n" "$n" "$waited" "$max"
            next=$((waited + 60))
        fi
        command sleep 1
    done
    [ "$next" -eq 0 ] ||
        command printf 'quality-gates: got a pre-push slot after %ss\n' "$((SECONDS - start))"
    return 0
}

# prepush_slot_run <bash arg...> — the suite, recorded beside the slot if we hold
# one. It records itself and then becomes the suite, so it stays in the foreground
# (Ctrl-C reaches it) and there is no moment when it runs unrecorded. A record that
# cannot be made does not stop it.
prepush_slot_run() {
    if [ -z "$_PREPUSH_SLOT" ]; then
        bash "$@"
        return $?
    fi
    # shellcheck disable=SC2016  # $$ is the new process
    bash -c 'command ln -sfn "$$" "$0" 2>/dev/null; exec bash "$@"' \
        "$(_prepush_suite_record "$_PREPUSH_SLOT" "$$")" "$@"
}

prepush_slot_release() {
    [ -n "$_PREPUSH_SLOT" ] || return 0
    # On TERM or HUP bash runs the EXIT trap at once, with the suite still going.
    # The next push reclaims the slot when the suite has ended.
    if _prepush_suite_alive "$_PREPUSH_SLOT" "$$"; then
        _PREPUSH_SLOT=""
        return 0
    fi
    command rm -f "$(_prepush_suite_record "$_PREPUSH_SLOT" "$$")"
    [ "$(command readlink "$_PREPUSH_SLOT" 2>/dev/null)" != "$$" ] || command rm -f "$_PREPUSH_SLOT"
    _PREPUSH_SLOT=""
}
