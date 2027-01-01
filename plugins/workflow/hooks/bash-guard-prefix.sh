# shellcheck shell=bash
# What stands before the command word: a redirect, or a wrapper with its options.
#
# Sourced by bash-guard.sh, not executed (#1939): it defines functions and decides
# nothing when loaded. The rules and the accepted gaps are in that file's header.
#
# The functions edit the walk's `$seg` and set `path_assigned`, which stops a `cd`
# found behind a prefix from changing the directory that Rule B uses: it was never
# followed there, and following it could turn a denial into an allow.
# shellcheck disable=SC2034,SC2154  # variables shared with bash-guard.sh

# shell_word <text> -> sets `_sw` to the first word as typed, quotes included, and
# `_sw_rest` to what follows. The word ends at a blank or a `;`, `&`, `|`, `(` or `)`
# outside quotes. A quote that never closes takes the rest of the text. The text is
# cut by length, not with `#`, which is quadratic on a long quoted part.
shell_word() {
    local rest="$1" part
    while :; do
        part="${rest%%[\ \;\&\|\(\)\"\'\\]*}"
        rest="${rest:${#part}}"
        case "$rest" in
            \\*) rest="${rest:2}" ;;
            \'*)
                rest="${rest:1}"
                part="${rest%%\'*}"
                rest="${rest:${#part}}"
                rest="${rest:1}"
                ;;
            \"*)
                rest="${rest:1}"
                while :; do
                    part="${rest%%\"*}"
                    rest="${rest:${#part}}"
                    [ -n "$rest" ] || break
                    rest="${rest:1}"
                    # An odd number of backslashes escapes this quote.
                    part="${part##*[!\\]}"
                    [ $((${#part} % 2)) -eq 0 ] && break
                done
                ;;
            *) break ;;
        esac
    done
    _sw_rest="$rest"
    _sw="${1:0:$((${#1} - ${#rest}))}"
}

# prefix_drop -> removes the first word of $seg and the blanks after it.
prefix_drop() {
    shell_word "$seg"
    seg="${_sw_rest#"${_sw_rest%%[! ]*}"}"
}

# prefix_redirect -> removes a redirect from the start of $seg, with its file when that
# is the next word. Returns 1 when there is none.
prefix_redirect() {
    local word="${seg%% *}"
    case "$word" in
        [\<\>]* | [0-9][\<\>]* | [0-9][0-9][\<\>]*) ;;
        *) return 1 ;;
    esac
    # `>a=b` is left to the walk, which has always read it as an assignment.
    case "$word" in
        */*) ;;
        *=*) return 1 ;;
    esac
    path_assigned=1
    prefix_drop
    case "$word" in
        *[\<\>] | *'<<-') prefix_drop ;;
    esac
    return 0
}

# prefix_options <wrapper> -> removes the wrapper's own options from the start of $seg,
# with the values that are separate words, and the duration of `timeout`.
prefix_options() {
    local wrapper="$1" valued="" long="" word flag
    # The options that take a value: short letters, then long names.
    case "$wrapper" in
        env) valued="uCPa" long=" --unset --chdir --argv0 " ;;
        sudo) valued="ugphCDRTUrt" long=" --user --group --prompt --host --close-from --chdir --chroot --command-timeout --other-user --role --type " ;;
        nice) valued="n" long=" --adjustment " ;;
        time) valued="of" long=" --format --output " ;;
        exec) valued="a" ;;
        xargs) valued="nPILsdaE" long=" --max-args --max-procs --max-lines --max-chars --delimiter --arg-file --process-slot-var " ;;
        timeout) valued="sk" long=" --signal --kill-after " ;;
    esac
    while :; do
        word="${seg%% *}"
        case "$word" in
            --)
                path_assigned=1
                prefix_drop
                break
                ;;
            -*=*)
                # Cut at the first blank, as the walk does for `NAME=value`.
                case "$word" in */*) path_assigned=1 ;; esac
                case "$seg" in
                    *" "*) seg="${seg#* }" ;;
                    *) seg="" ;;
                esac
                continue
                ;;
            --*)
                path_assigned=1
                prefix_drop
                case "$long" in *" $word "*) prefix_drop ;; esac
                continue
                ;;
            -*) ;;
            *) break ;;
        esac
        # `command -v rm` only prints the name.
        case "$wrapper$word" in
            command-*[vV]*) return 0 ;;
        esac
        path_assigned=1
        prefix_drop
        [ -n "$valued" ] || continue
        # `-n5` carries its value; `-n 5` and `-0n 5` take the next word.
        flag="${word#"${word%%[$valued]*}"}"
        [ "${#flag}" -ne 1 ] || prefix_drop
    done
    if [ "$wrapper" = "timeout" ]; then
        path_assigned=1
        prefix_drop
    fi
    return 0
}

# Keep this last: it tells bash-guard.sh that the whole file was read.
# shellcheck disable=SC2034  # read by bash-guard.sh
_part_loaded=1
