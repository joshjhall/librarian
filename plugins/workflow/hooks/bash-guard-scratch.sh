# shellcheck shell=bash
# Is the target of an rm, mv, truncate, git clean or redirect a scratch path?
#
# Sourced by bash-guard.sh, not executed (#1939): it defines functions and decides
# nothing when loaded. The rules and the accepted gaps are in that file's header.
#
# It reads the command and the caller from bash-guard.sh's variables.
# shellcheck disable=SC2154  # variables shared with bash-guard.sh

# is_scratch <path> -> return 0 only when the path is PREFIX-anchored under a
# recognized scratch root (/tmp, /var/tmp, $TMPDIR). A substring match would
# wrongly carve out a live path that merely contains `/tmp/` (`src/tmp/live`) or
# one that escapes via `..` (`/tmp/../etc`), so anchor to the prefix and reject
# any `..` traversal segment (#448 review).
is_scratch() {
    case "$1" in
        *".."*) return 1 ;; # a traversal can escape the sandbox
    esac
    case "$1" in
        /tmp | /var/tmp) return 0 ;;
        /tmp/* | /var/tmp/*) return 0 ;;
        '$TMPDIR'* | '${TMPDIR}'*) return 0 ;;
        '"$TMPDIR"'* | '"${TMPDIR}"'*) return 0 ;;
    esac
    return 1
}

# var_reassigned <name> -> return 0 when the command also sets <name> to something
# other than `$(mktemp …)`, or unsets it (#1933). It reads text, in any order, so it
# can refuse a harmless command. Pure bash: it runs only for a word that starts with
# the variable, and starts no process. The answer is kept per name, because a scan for
# every word took 72 s on a 55 KB command.
reassigned_memo=" "
var_reassigned() {
    case "$reassigned_memo" in
        *" $1=yes "*) return 0 ;;
        *" $1=no "*) return 1 ;;
    esac
    local name="$1" text=";$command_str;" rhs end start re before after
    local quotes=$'["\'\\\\]'
    text=${text//$'\\\n'/}
    text=${text//$'\n'/;}
    text=${text//$'\t'/ }
    # `d=$d` leaves the variable safe, and is mostly text such as `echo "d=$d"`. It is
    # dropped while the quotes are still there, and only when the value ends with the
    # word: `d="$d /live"` and `d=$d" /live"` add a second path.
    before='[ ;&|({`]'
    # No backtick: after `$d` it opens a substitution that adds to the value.
    # Nor `<(` or `>(`, for the same reason; any other `<` or `>` is a redirect.
    for after in '[ ;&|)]' '[<>][!(]'; do
        for rhs in "\$$name" "\${$name}"; do
            text=${text//$before"$name=$rhs"$after/;}
            text=${text//$before"\"$name=$rhs\""$after/;}
            text=${text//$before"$name=\"$rhs\""$after/;}
        done
    done
    text=${text//$quotes/}
    # A `&` or `|` that is part of a redirect does not end the command.
    text=${text//>[&|]/>}
    text=${text//<&/<}
    text=${text//&>/>}
    # Its own mktemp leaves it safe too.
    for rhs in '$(mktemp' '`mktemp'; do
        for end in ' ' ';' '&' '|' ')' '`'; do
            text=${text//"$name=$rhs$end"/;}
        done
    done
    # All that can stand right before a command word; `)` ends a `case` pattern.
    start='(^|[[:space:];&|(){`])'
    end='($|[[:space:];&|)<>[])'
    for re in "$start$name(\\+?=|\\[|:=)" \
        "$start(unset|read|local|declare|typeset|mapfile|readarray|getopts|wait|coproc)[[:space:]<>]([^;&|]*[[:space:]])?$name$end" \
        "${start}read[[:space:]<>]([^;&|]*[[:space:]])?-[[:alpha:]]*a$name$end" \
        "${start}wait[[:space:]<>]([^;&|]*[[:space:]])?-[[:alpha:]]*p$name$end" \
        "$start(for|select)[[:space:]]+$name$end" \
        "${start}printf[[:space:]<>]([^;&|]*[[:space:]])?-v[[:space:]]*$name$end"; do
        if [[ $text =~ $re ]]; then
            reassigned_memo+="$name=yes "
            return 0
        fi
    done
    reassigned_memo+="$name=no "
    return 1
}

# scratch_chars_ok <word> -> return 0 only when the word, as typed, is made of
# characters that bash leaves alone (#1912). is_scratch reads text, and quotes, a
# backslash, a glob, braces or an expansion can all spell a `..` that it cannot see.
# So refuse those characters instead of parsing them: the parsing rewrite tried in
# #1889 allowed commands that this guard denied. ALWAYS used together with is_scratch
# or operand_ok, never instead, so it can only add a denial.
#
# `$TMPDIR` and the mktemp variable may lead the word. A `*` is fine except inside a
# component that starts with a dot: bash before 5.2 matches `..` with `.*`.
# An unquoted variable is refused when the command mentions IFS, which can split it.
scratch_chars_ok() {
    local word="$1" name prefix
    case "$word" in
        '$'*) case "$norm" in *IFS*) return 1 ;; esac ;;
    esac
    for name in TMPDIR ${mktemp_var:+"$mktemp_var"}; do
        for prefix in "\$$name" "\${$name}" "\"\$$name\"" "\"\${$name}\""; do
            case "$word" in
                "$prefix" | "$prefix"/*)
                    # The main session has no Rule A, so it skips the work.
                    [ -n "$agent_id" ] && var_reassigned "$name" && return 1
                    word="${word#"$prefix"}"
                    break 2
                    ;;
            esac
        done
    done
    case "$word" in
        *[!A-Za-z0-9/_.*-]* | *..*) return 1 ;;
    esac
    while :; do
        case "$word" in
            */.*) ;;
            *) break ;;
        esac
        word="${word#*/.}"
        case "${word%%/*}" in
            *'*'*) return 1 ;;
        esac
    done
    return 0
}

# operand_ok <token> -> return 0 when a single destructive operand is safe: a
# scratch-confined path, or a reference to the EXACT variable that a `mktemp -d`
# was assigned to (`$d`/`"$d"`/`${d}` when `d=$(mktemp -d)` staged it). A generic
# "any $-operand" allowance is unsafe — `$HOME/repo` is not scratch — so we bind
# strictly to `mktemp_var` (#448 review #2).
operand_ok() {
    is_scratch "$1" && return 0
    if [ -n "$mktemp_var" ]; then
        case "$1" in
            '$'"$mktemp_var" | '"$'"$mktemp_var"'"' | \
                '${'"$mktemp_var"'}' | '"${'"$mktemp_var"'}"') return 0 ;;
            '$'"$mktemp_var"/* | '"$'"$mktemp_var"'"'/* | \
                '${'"$mktemp_var"'}'/* | '"${'"$mktemp_var"'}"'/*) return 0 ;;
        esac
    fi
    return 1
}

# operand_spelling_ok <segment> -> return 1 when any word of the segment is spelled
# so that target_ok could misread it (#1912). It runs before target_ok's own checks
# and only adds denials. `set -f` keeps the words as typed: target_ok's loop expands
# globs, so it may see file names in place of the pattern.
#
# An operand with a `=` is refused, not checked: after the command name it is a file
# name, never an assignment.
operand_spelling_ok() {
    local head="${1%% *}" seg="${1#* }" tok prev="" plain value rc=0 text rest tgt name tail ended=0
    # Rule A only: the main session may use any spelling.
    [ -n "$agent_id" ] || return 0
    # A word that continues into `$(`, a backtick or `(` was cut there by the split.
    [ "$seg_cut" = "0" ] || return 1
    # $norm turned these into separators, but bash keeps them inside a word.
    text="$(printf '%s' "$command_str" | "$TR" -d '\n\t')"
    case "$text" in
        *[[:cntrl:]]*) return 1 ;;
    esac
    # `rm /tmp/a &>/dev/null live` deletes `live`, but the split below ends the segment
    # at the `&`. So refuse the command when a word follows an `&>` redirect. A line
    # continuation can sit between the `&` and the `>`.
    case "$command_str" in
        *'&\'$'\n'*) return 1 ;;
    esac
    rest="$norm"
    while :; do
        case "$rest" in
            *'&>'*) ;;
            *) break ;;
        esac
        rest="${rest#*'&>'}"
        rest="${rest#>}"
        rest="${rest#"${rest%%[! ]*}"}"
        # Drop the redirect's own target. A quote, a backslash or a `${` in it can hide
        # an operator (`&>"x;" live`), so it must be plain characters, `$name` and
        # `${name}`, with at most one pair of double quotes, which starts it.
        tgt="${rest%%[ ;&|()]*}"
        rest="${rest#"$tgt"}"
        while :; do
            case "$tgt" in
                *'${'*'}'*) ;;
                *) break ;;
            esac
            name="${tgt#*'${'}"
            tail="${name#*'}'}"
            name="${name%%'}'*}"
            case "$name" in
                '' | *[!A-Za-z0-9_]*) return 1 ;;
            esac
            tgt="${tgt%%'${'*}$tail"
        done
        case "$tgt" in
            '"'*'"'*) tgt="${tgt#'"'}" tgt="${tgt%%'"'*}${tgt#*'"'}" ;;
        esac
        case "$tgt" in
            *[!A-Za-z0-9/_.\$-]*) return 1 ;;
        esac
        rest="${rest#"${rest%%[! ]*}"}"
        case "$rest" in
            '' | [';&|)']*) ;;
            *) return 1 ;;
        esac
    done
    set -f
    for tok in $seg; do
        plain=0 value=0
        # The same commands and flags for which target_ok skips a value.
        case "$head" in
            truncate | /bin/truncate | /usr/bin/truncate) # lint-allow-path: deny-set match DATA, not an invocation
                case "$prev" in
                    -s | -r | --size | --reference) value=1 ;;
                esac
                ;;
        esac
        case "$tok" in
            -*) plain=1 ;; # a flag
            */*) ;;        # a path, even where a size goes
            *) plain="$value" ;;
        esac
        # A flag or a truncate size names no target, but an expansion in it can add a
        # second word.
        if [ "$plain" = "1" ]; then
            case "$tok" in
                *[!A-Za-z0-9/_.,%+:=-]*) rc=1 ;;
            esac
            # After `--` it is a file name. `mv` can also carry its destination inside
            # the flag (`-tDIR`, `--target-directory=DIR`); `-t DIR` is checked.
            case "$ended$tok" in
                1-*) rc=1 ;;
            esac
            case "$head" in
                *mv | *mv[\"\'])
                    case "$tok" in
                        --t*=* | -t?* | -[!-]*t?*) rc=1 ;;
                    esac
                    # The word after `-t` is a directory, even one named `-x` (#1923).
                    case "$prev" in
                        -t | -[!-]*t | --t*) rc=1 ;;
                    esac
                    ;;
            esac
        else
            scratch_chars_ok "$tok" || rc=1
        fi
        [ "$tok" = "--" ] && ended=1
        prev="$tok"
        # In `truncate -r -s a=b`, `-s` is the value of `-r`, so `a=b` is a target.
        [ "$value" = "0" ] || prev=""
    done
    set +f
    return "$rc"
}

# target_ok <segment> -> return 0 (safe, skip the deny) ONLY when EVERY path-like
# operand of the destructive command is safe (operand_ok). A single live-literal
# target makes the whole segment unsafe — so `rm -rf src/live` is never excused by
# a sibling `mktemp -d`, and `rm /tmp/a live/b` (mixed) is denied. Flags (leading
# `-`) and the git subcommand token are skipped; a segment with NO path operand at
# all is NOT auto-safe (returns 1) so a bare destructive verb still denies.
target_ok() {
    local seg="$1" tok saw_path=1 skip_next=0 is_truncate=1
    operand_spelling_ok "$1" || return 1
    # Drop the command head (and, for git, the subcommand) — operands follow.
    case "$1" in
        truncate\ * | /bin/truncate\ * | /usr/bin/truncate\ *) is_truncate=0 ;; # lint-allow-path: deny-set match DATA, not an invocation
    esac
    seg="${seg#* }"
    case "$1" in
        git\ * | /bin/git\ * | /usr/bin/git\ *) seg="${seg#* }" ;; # lint-allow-path: deny-set match DATA, not an invocation
    esac
    for tok in $seg; do
        if [ "$skip_next" = "1" ]; then
            skip_next=0
            # The skipped token is a size/reference VALUE — but if it looks like a
            # path (contains `/`), don't blindly trust it: fall through and check
            # it as an operand so `truncate -s live/file.py x` can't hide a live
            # target in the size slot (#448 review #2).
            case "$tok" in
                */*) ;;        # path-like: check it below
                *) continue ;; # a bare size/ref value: not a path
            esac
        fi
        # Only `truncate` takes a separated value flag whose next token is a size
        # or a reference file, not the target (`truncate -s 0 f`, `-r ref f`).
        # `-r` must NOT be treated this way for rm/mv/git-clean, where it is the
        # boolean recursive switch (#448 review #1) — hence the truncate scoping.
        if [ "$is_truncate" -eq 0 ]; then
            case "$tok" in
                -s | -r | --size | --reference)
                    skip_next=1
                    continue
                    ;;
            esac
        fi
        case "$tok" in
            -*) continue ;; # a flag, not a path operand
            # Reached only by a file name that a `*` expanded to: operand_spelling_ok
            # refuses an operand typed with a `=`.
            *=*) continue ;;
        esac
        saw_path=0
        operand_ok "$tok" || return 1 # any unsafe operand -> not safe
    done
    # No path operand seen -> cannot prove scratch-confinement -> not safe.
    [ "$saw_path" -eq 0 ]
}

# Keep this last: it tells bash-guard.sh that the whole file was read.
# shellcheck disable=SC2034  # read by bash-guard.sh
_part_loaded=1
