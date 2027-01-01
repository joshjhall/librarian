# shellcheck shell=bash
# Is everything that a `cp`, `install`, `ln`, `tee` or `dd` writes a scratch path?
#
# Sourced by bash-guard.sh, not executed (#1939): it defines functions and decides
# nothing when loaded. The rules and the accepted gaps are in that file's header.
#
# It also uses operand_ok and scratch_chars_ok from bash-guard-scratch.sh, and shares
# the `copy_*` variables with the walk.
# shellcheck disable=SC2034,SC2154  # variables shared with bash-guard.sh

# --- Copies and links (#1945) -------------------------------------------------
# copy_word <word> -> sets `_cw` to the word without the one pair of quotes around all
# of it. A `$` in single quotes is plain text, so that word keeps its quotes and is
# refused later.
copy_word() {
    _cw="$1"
    case "$_cw" in
        \"*\")
            _cw="${_cw#\"}"
            _cw="${_cw%\"}"
            ;;
        \'*'$'*\') ;;
        \'*\')
            _cw="${_cw#\'}"
            _cw="${_cw%\'}"
            ;;
    esac
}

# copy_target_ok <name> <word> -> return 0 when a file written there is scratch. `cp`,
# `tee` and `dd` write to a device; `ln` and `install` would replace it.
#
# The mktemp variable may also come from `d="$(mktemp -d)"`, which $mktemp_var does not
# read: `rm` and `mv` keep that stricter reading, so no denial is lost. It is looked up
# on first use, since this hook runs before every command. A bare `mktemp` makes a
# file, which is as good a target.
copy_target_ok() {
    if [ -z "${copy_mktemp_var+set}" ]; then
        copy_mktemp_var="${mktemp_var:-$(printf '%s' "$norm" |
            "$TR" ';&|' '\n\n\n' |
            "$SED" -E -n 's/.*(^|[^A-Za-z0-9_])([A-Za-z_][A-Za-z0-9_]*)="?[`$][({]*mktemp([[:space:])`].*|$)/\2/p' |
            "$HEAD" -n1)}"
    fi
    local mktemp_var="$copy_mktemp_var"
    copy_word "$2"
    case "$1:$_cw" in
        cp:/dev/null | tee:/dev/null | dd:/dev/null) return 0 ;;
        tee:/dev/stdout | tee:/dev/stderr | tee:/dev/tty | dd:/dev/stdout | dd:/dev/stderr) return 0 ;;
    esac
    operand_ok "$_cw" && scratch_chars_ok "$_cw"
}

# copy_quote_open <text> -> return 0 when the text ends inside quotes. It reads them in
# order, so a `'` inside double quotes does not count.
copy_quote_open() {
    local rest="$1" tail quote
    while :; do
        case "$rest" in
            *[\"\']*) ;;
            *) return 1 ;;
        esac
        tail="${rest#*[\"\']}"
        quote="${rest%"$tail"}"
        quote="${quote#"${quote%?}"}"
        case "$tail" in
            *"$quote"*) rest="${tail#*"$quote"}" ;;
            *) return 0 ;;
        esac
    done
}

# copy_may_split <word> -> return 0 when bash can turn the word into several (#1959):
# `live{,.bak}`, `*.md`, `$a`, `"$@"`. Then the last of them is a target. `{}` is text.
copy_may_split() {
    local rest="$1" bare="" part quote
    case "$rest" in
        *'$@'* | *'${@'* | *'[@]'*) return 0 ;;
    esac
    while :; do
        part="${rest%%[\"\']*}"
        bare="$bare$part"
        rest="${rest#"$part"}"
        [ -n "$rest" ] || break
        quote="${rest%"${rest#?}"}"
        rest="${rest#?}"
        rest="${rest#*"$quote"}"
    done
    case "${bare//\{\}/}" in
        *[\{*?[\$]*) return 0 ;;
    esac
    return 1
}

# copy_ok <name> <segment> -> return 0 when everything that `cp`, `install`, `ln`, `tee`
# or `dd` writes is scratch. Only the target counts, so a source may be any path. It can
# only ever add a denial. `set -f` keeps the words as typed.
copy_ok() {
    local rc=0
    set -f
    copy_words_ok "$@" || rc=1
    set +f
    return "$rc"
}

copy_words_ok() {
    local name="$1" seg="$2" tok quote quotes flag cluster
    local valued="St" want="" ended=0 all=0 skip=0 count=0 last="" operands="" target=0
    case "$name" in
        install) valued="Stmog" ;; # the short flags that take a value
        tee) valued="" all=1 ;;
    esac
    # `cp' a b`, from `grep 'x|cp' a b`, is text: a command name has no open quote.
    for quote in \" \'; do
        quotes="${seg%% *}"
        quotes="${quotes//[!$quote]/}"
        [ $((${#quotes} % 2)) -eq 0 ] || return 0
    done
    # Drop a comment: a `#` that starts a word outside quotes. Everything that the
    # split cut off after it is comment too.
    case "$seg" in
        *" #"*)
            flag="${seg%%" #"*}"
            case "$flag" in
                *\\ | *\\[\"\']*) ;; # an escaped blank or quote: do not guess
                *) ! copy_quote_open "$flag" && seg="$flag" copy_comment=1 ;;
            esac
            ;;
    esac
    # A word was cut at `$(`, a backtick or `(`: the target may be in the missing part.
    [ "$seg_cut" = "0" ] || [ "$copy_comment" = "1" ] || return 1
    case "$seg" in
        *" "*) seg="${seg#* }" ;;
        *) seg="" ;;
    esac
    # An open quote means the split cut a quoted word. `ln -s' f`, from
    # `grep 'x|ln -s' f`, is text: the quote closes right after the flag. In
    # `cp -S';' a live` it opens there, so a flag that takes a value is no text.
    for quote in \" \'; do
        quotes="${seg//[!$quote]/}"
        [ $((${#quotes} % 2)) -eq 0 ] && continue
        case "${seg%% *}" in
            -*=* | -*["${valued:-/}"]*) ;;
            -*[\"\']) return 0 ;;
        esac
        return 1
    done
    # The same text in `grep 'ln -s\|cp' f`. A line that goes on was joined before.
    case "$seg" in
        *" "*) ;;
        -*\\) return 0 ;;
    esac
    for tok in $seg; do
        if [ "$skip" = "1" ]; then
            skip=0
            continue
        fi
        case "$tok" in
            [\<\>]* | [0-9][\<\>]*)
                # A redirect, which has its own scan. Its file may be the next word.
                case "$tok" in
                    *[\<\>]) skip=1 ;;
                esac
                continue
                ;;
        esac
        case "$want" in
            target)
                want="" target=1
                copy_target_ok "$name" "$tok" || return 1
                continue
                ;;
            value)
                want=""
                continue
                ;;
        esac
        if [ "$name" = "dd" ]; then
            copy_word "$tok"
            case "$_cw" in
                of=*) copy_target_ok dd "${_cw#of=}" || return 1 ;;
            esac
            continue
        fi
        case "$ended$tok" in
            1* | 0-) ;; # after `--`, or stdin: an operand
            0--)
                ended=1
                continue
                ;;
            0--t*=*)
                target=1
                copy_target_ok "$name" "${tok#*=}" || return 1
                continue
                ;;
            0--t*)
                want="target"
                continue
                ;;
            0--suffix | 0--mode | 0--owner | 0--group | 0--strip-program)
                want="value"
                continue
                ;;
            0-*)
                case "$name$tok" in
                    install--d*) all=1 ;;
                esac
                case "$tok" in
                    --*) cluster="" ;;
                    *)
                        # Split `-rtDIR` into plain flags and the one that takes a value.
                        cluster="${tok#-}"
                        flag="$cluster"
                        [ -n "$valued" ] && flag="${cluster%%[$valued]*}"
                        case "$name$flag" in
                            install*d*) all=1 ;;
                        esac
                        cluster="${cluster#"$flag"}"
                        ;;
                esac
                case "$cluster" in
                    t) want="target" ;;
                    t*)
                        target=1
                        copy_target_ok "$name" "${cluster#t}" || return 1
                        continue
                        ;;
                    ?) want="value" ;;
                esac
                case "$tok" in
                    *[!A-Za-z0-9/_.,%+:=-]*) return 1 ;;
                esac
                continue
                ;;
            0[\"\'\\]-* | 0[\"\'][\"\']-*) return 1 ;; # a quoted flag
        esac
        count=$((count + 1)) last="$tok"
        operands="$operands $tok"
    done
    [ -z "$want" ] || return 1
    [ "$name" != "dd" ] || return 0
    if [ "$all" = "1" ]; then
        for tok in $operands; do
            copy_target_ok "$name" "$tok" || return 1
        done
        return 0
    fi
    [ "$target" = "0" ] || return 0
    case "$name:$count" in
        # Nothing is written: `cp --help`, or text such as `grep 'a|cp '`.
        *:0) return 0 ;;
        cp:1 | install:1)
            ! copy_may_split "$last"
            return
            ;;
        ln:1) return 1 ;; # `ln FILE` writes into the current directory
    esac
    copy_target_ok "$name" "$last"
}

# copy_tail_ok <segment> -> the split also cuts at the `&` of `2>&1` and `&>f`, so the
# next segment can hold more words of the same command: `cp /tmp/a /tmp/b 2>&1 live`.
# Any of them could be the target, so each must be scratch, as for `tee`. Clears
# `copy_head` when the command has ended.
copy_tail_ok() {
    local tail
    if [ "$copy_comment" = "1" ]; then
        copy_head=""
        return 0
    fi
    case "$copy_prev$_cut$1" in
        *[\<\>]"$_cut "*) set -- "${1# }" ;; # `2>& 1`
    esac
    case "$copy_prev$_cut$1" in
        *[\<\>]"$_cut"*" "*) tail="${1#* }" ;; # the first word is the redirect's own
        *[\<\>]"$_cut"*) return 0 ;;
        *"$_cut>"*)
            # `&>f`, not a new command that starts with a redirect.
            case "$norm" in
                *"$copy_prev&$1"*) tail="$1" ;;
                *) copy_head="" && return 0 ;;
            esac
            ;;
        *)
            copy_head=""
            return 0
            ;;
    esac
    case "$tail" in
        *[!\ ]*) copy_ok tee "x $tail" ;;
    esac
}

# Keep this last: it tells bash-guard.sh that the whole file was read.
# shellcheck disable=SC2034  # read by bash-guard.sh
_part_loaded=1
