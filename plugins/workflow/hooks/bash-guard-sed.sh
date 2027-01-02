# shellcheck shell=bash
# Is every file that a `sed -i` edits a scratch path?
#
# Sourced by bash-guard.sh, not executed (#1939): it defines functions and decides
# nothing when loaded. The rules and the accepted gaps are in that file's header.
#
# A sed script is full of `;`, `|`, `(` and blanks, where the walk splits, so this reads
# the words again from $norm, with their quotes. It uses shell_word from
# bash-guard-prefix.sh, and copy_word and copy_target_ok from bash-guard-copy.sh.
# shellcheck disable=SC2154  # variables shared with bash-guard.sh

# sed_ok <segment> -> return 0 unless the `sed` that starts the segment edits a file
# that is not scratch. It can only ever add a denial.
#
# The walk does not know where in $norm its segment came from, so the first call reads
# every `sed` there, once, and keeps the segments of the bad ones: a scan per segment
# took 36 s on 600 lines. `sed_no_file` holds those that name no file, which is bad only
# behind `xargs` (`prefix_xargs` is 1), because that adds the files.
sed_bad=""
sed_no_file=""
sed_ok() {
    # A `;` too: $norm has `\;` where a line went on.
    local key flag_re="[ \"';]-(-i|[[:alnum:]]*[iI])"
    # Most commands print with `sed -n`, and need no more than this.
    [[ $norm =~ $flag_re ]] || return 0
    [ -n "$sed_bad" ] || sed_scan
    key="$_cut${1#*sed}$_cut"
    case "$sed_bad" in *"$key"*) return 1 ;; esac
    [ "$prefix_xargs" = "1" ] || return 0
    case "$sed_no_file" in *"$key"*) return 1 ;; esac
    return 0
}

# sed_scan -> fills `sed_bad` and `sed_no_file` with what follows `sed` in each segment.
sed_scan() {
    local text="$norm" part key rc rest window=2000
    sed_bad="$_cut" sed_no_file="$_cut"
    while :; do
        part="${text%%sed[ \"\']*}"
        [ "${#part}" -lt "${#text}" ] || return 0
        text="${text:$((${#part} + 3))}"
        # As the walk splits it.
        key="${text%%[\;\&\|\(\)\`]*}"
        case "${text:${#key}:1}" in '(') key="${key%\$}" ;; esac
        # A short piece first: each word copies the text that is left.
        rc=0
        sed_words_ok "${text:0:$window}" || rc=$?
        # It read to the end of the piece, or to the blanks and the rest of a redirect
        # there: `&>`, `2>& `, `>| `.
        rest="${_sw_rest//[ &|]/}"
        if [ "${#rest}" -le 1 ] && [ "${#text}" -gt "$window" ]; then
            rc=0
            sed_words_ok "$text" || rc=$?
        fi
        case "$rc" in
            1) sed_bad="$sed_bad$key$_cut" ;;
            2) sed_no_file="$sed_no_file$key$_cut" ;;
        esac
    done
}

# sed_skip_parens <text> -> sets `_sw_rest` to what follows the `)` that closes the `(`
# at its start, or to nothing when none does.
sed_skip_parens() {
    local depth=0
    _sw_rest="$1"
    while [ -n "$_sw_rest" ]; do
        case "$_sw_rest" in
            '('*) depth=$((depth + 1)) ;;
            ')'*) depth=$((depth - 1)) ;;
            [\ \;\&\|]*) ;;
            *)
                shell_word "$_sw_rest"
                continue
                ;;
        esac
        _sw_rest="${_sw_rest#?}"
        [ "$depth" -gt 0 ] || return 0
    done
}

# sed_words_ok <text> -> the same for one `sed` command, from the text after the name.
# Returns 1 when a file is not scratch, and 2 when it names no file.
sed_words_ok() {
    local rest word body script=0 in_place=0 after_i=0 skip=0 ended=0 files=0 bad=0
    local first="" has_first=0
    rest="$1"
    # The closing quote of `"sed" -i`.
    case "$rest" in [\"\']" "*) rest="${rest#?}" ;; esac
    _sw_rest="$rest"
    while :; do
        rest="${rest#"${rest%%[! ]*}"}"
        case "$rest" in
            '&>'*) rest="${rest#&}" ;;
            '('*)
                # A word was cut at `$(`: the file may be in there. An `-i` can follow.
                bad=1 skip=0
                sed_skip_parens "$rest"
                rest="$_sw_rest"
                # Still the same word: `s#$(echo a)#b#` has no comment.
                case "$rest" in
                    '#'*)
                        shell_word "$rest"
                        rest="$_sw_rest"
                        ;;
                esac
                continue
                ;;
            '' | '#'* | [\;\&\|\)]*) break ;;
        esac
        shell_word "$rest"
        word="$_sw" rest="$_sw_rest"
        # $norm has `\;` where a line went on.
        word="${word#\\;}"
        word="${word%\\;}"
        [ -n "$word" ] || continue
        if [ "$skip" = "1" ]; then
            skip=0
            continue
        fi
        case "$word" in
            [\<\>]* | [0-9][\<\>]*)
                # A redirect, which has its own scan. Its file may be the next word.
                case "$word" in
                    *[\<\>])
                        skip=1
                        rest="${rest#[&|]}"
                        ;;
                esac
                continue
                ;;
            \"-*\" | \'-*\')
                copy_word "$word"
                word="$_cw"
                ;;
        esac
        # BSD sed takes the suffix as its own word: `sed -i '' s/a/b/ f`.
        case "$after_i$word" in
            "1''" | '1""')
                after_i=0
                continue
                ;;
        esac
        after_i=0
        case "$ended$word" in
            0--)
                ended=1
                continue
                ;;
            0--i*)
                in_place=1
                # `--in-place=/dir/*` writes the old file to another directory.
                case "$word" in */*) bad=1 ;; esac
                continue
                ;;
            0--e*=* | 0--fi*=*)
                script=1
                continue
                ;;
            0--e* | 0--fi*)
                script=1 skip=1
                continue
                ;;
            0--l*=*) continue ;;
            0--l*)
                skip=1
                continue
                ;;
            0--*) continue ;;
            0-?*)
                # Split `-nEi.bak` into plain flags and the one that takes the rest.
                body="${word#-}"
                body="${body#"${body%%[efliI]*}"}"
                case "$body" in
                    i) in_place=1 after_i=1 ;;
                    I) in_place=1 skip=1 ;; # BSD: like `-i`, and the suffix is a word
                    # `sed -i' f`, from `grep 'x|sed -i' f`, and `sed -i\|` are text.
                    i[\"\'] | i[\"\'][\ \;\&\|\)]* | i\\*) return 0 ;;
                    i* | I*)
                        in_place=1
                        case "$body" in */*) bad=1 ;; esac
                        ;;
                    [ef]) script=1 skip=1 ;;
                    [ef]*) script=1 ;;
                    l) skip=1 ;;
                esac
                continue
                ;;
        esac
        # The first operand is the script, unless an `-e` or `-f` anywhere gives one.
        if [ "$has_first" = "0" ]; then
            has_first=1 first="$word"
            continue
        fi
        files=1
        copy_target_ok sed "$word" || bad=1
    done
    [ "$in_place" = "1" ] || return 0
    if [ "$script" = "1" ] && [ "$has_first" = "1" ]; then
        files=1
        copy_target_ok sed "$first" || bad=1
    fi
    [ "$bad" = "0" ] || return 1
    [ "$files" = "1" ] || return 2
}

# Keep this last: it tells bash-guard.sh that the whole file was read.
# shellcheck disable=SC2034  # read by bash-guard.sh
_part_loaded=1
