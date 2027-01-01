#!/usr/bin/env bash
# librarian-config — read one setting from env, repo, system or default (#1384).
#
#   get KEY [--repo-file PATH]
#             print the key's value (a list prints one item per line)
#   list [--repo-file PATH]
#             print key<TAB>value<TAB>source for every key
#   env       print variable<TAB>value for every key that a file sets and the
#             environment does not (librarian-config-env.sh exports them)
#
# Files: ${CLAUDE_CONFIG_DIR:-$HOME/.claude}/librarian.toml (system) and
# librarian.toml at the checkout root (repo). Both are validated on every call.
# --repo-file reads PATH as the repo's file instead, whoever owns it.
# Keys live in librarian-config.keys.tsv. Contract: docs/librarian-config.md.
#
# Exit codes: 0 = value printed; 2 = usage error or no such key; 3 = unset with
# no default; 4 = config unusable. 1 is never deliberate, so a crash is not an
# answer.
#
# Runtime: librarian-config.py (Python 3.11+, tomllib) is the primary. This bash
# body is the fallback and parses only a strict TOML subset: anything else exits
# 4, never a guess and never a default. PATTERNS_FORCE_BASH=1 forces it. Parity:
# tests/validate-librarian-config.sh. bash-3.2 and BSD clean.
set -euo pipefail
# bash 3.2: without this, a failed `command x || ...` ends the script (#1950).
[ "${BASH_VERSINFO[0]}" -ge 5 ] || command() { if [[ " cd echo printf read " == *" ${1-} "* ]]; then builtin "$@"; else (builtin command "$@"); fi; }

# CDPATH: a caller's exported one would redirect a relative path, or echo it.
_here="$(CDPATH='' cd -- "$(command dirname -- "${BASH_SOURCE[0]}")" && pwd)"
if [ "${PATTERNS_FORCE_BASH:-0}" != "1" ] && [ -f "$_here/librarian-config.py" ] &&
    command -v python3 >/dev/null 2>&1 &&
    python3 -I -c 'import sys; sys.exit(0 if sys.version_info >= (3, 11) else 1)' 2>/dev/null; then
    exec python3 -I "$_here/librarian-config.py" "$@"
fi

# Byte semantics: [[:cntrl:]] and tr must not depend on the caller's locale.
export LC_ALL=C

SCHEMA_VERSION=1
FILE_NAME="librarian.toml"
TRUST_KEY="repo.trusted_roots"
REGISTRY="$_here/librarian-config.keys.tsv"
TAB=$'\t'
NL=$'\n'
BS='\'
DQ='"'

die_usage() {
    command printf 'librarian-config: %s\n' "$1" >&2
    command cat >&2 <<'EOF'
Usage: librarian-config <get KEY|list> [--repo-file PATH]
       librarian-config env
  get KEY   print the key's value (a list prints one item per line)
  list      print key<TAB>value<TAB>source for every key
            --repo-file reads PATH as the repo's file, whoever owns it
  env       print variable<TAB>value for every key that a file sets and the
            environment does not (librarian-config-env.sh exports them)
EOF
    exit 2
}

# Bytes 80-9F, listed because a high-byte range is not portable in a bracket.
C1=$'\200\201\202\203\204\205\206\207\210\211\212\213\214\215\216\217\220\221\222\223\224\225\226\227\230\231\232\233\234\235\236\237'
# Every UTF-8 continuation byte, 80-BF.
CONT="$C1"$'\240\241\242\243\244\245\246\247\250\251\252\253\254\255\256\257'
CONT="$CONT"$'\260\261\262\263\264\265\266\267\270\271\272\273\274\275\276\277'

# The characters check_text refuses and die_config replaces, as globs over UTF-8
# bytes: what can drive a terminal, or make a value differ from what a reader sees.
# librarian-config.py's CONTROL_RE is the same set, and names the ones left out.
HIDDEN=(
    '[[:cntrl:]]'                                         # C0, DEL
    $'\302['"$C1"$'\255]'                                 # C1, U+00AD
    $'\330\234'                                           # U+061C
    $'\341\240\216'                                       # U+180E
    $'\342\200[\213\214\215\216\217]'                     # U+200B-200F
    $'\342\200[\250\251\252\253\254\255\256]'             # U+2028-202E
    $'\342\201[\240\241\242\243\244]'                     # U+2060-2064
    $'\342\201[\246\247\250\251\252\253\254\255\256\257]' # U+2066-206F
    $'\357\273\277'                                       # U+FEFF
    $'\357\277[\271\272\273]'                             # U+FFF9-FFFB
    $'\360\233\262[\240\241\242\243]'                     # U+1BCA0-1BCA3
    $'\360\235\205[\263\264\265\266\267\270\271\272]'     # U+1D173-1D17A
    $'\363\240[\200\201]['"$CONT"']'                      # U+E0000-E007F
)

# any_of BYTES — sets ANY to an extended regex for one of them. An alternation,
# because BSD sed may reject raw high bytes in a bracket.
any_of() {
    local i=1
    ANY="${1:0:1}"
    while [ "$i" -lt "${#1}" ]; do
        ANY="$ANY|${1:i:1}"
        i=$((i + 1))
    done
    ANY="($ANY)"
}

# Regexes for the rule that hidden_text.py explains: the selectors U+FE00-FE0F and
# U+E0100-E01EF, what is not visible, so that a selector after it is hidden, and
# RUN, a selector or a filler: two or more in a row are hidden, and one filler alone
# stays (#1837). \002 marks a character already replaced.
any_of "${C1:0:16}"
VS=$'\357\270'"$ANY"
any_of "$CONT"
VS_EXT=$'\363\240((\204|\205|\206)'"$ANY"
any_of "${CONT:0:48}"
VS_EXT="$VS_EXT|"$'\207'"$ANY)"
any_of "${C1:0:11}"$'\257'
BLANK=$'^|\002| |\302\240|\341\232\200|\342\200'"$ANY"$'|\342\201\237|\343\200\200'
RUN="($VS"$'|\315\217|\341\205(\237|\240)|\341\236(\264|\265)|\341\240(\213|\214|\215|\217)'
RUN="$RUN"$'|\342\240\200|\343\205\244|\357\276\240|\360\226\277\244|\360\235\205\231)'

# printable TEXT — prints TEXT, for an error message, with `?` for each character in
# HIDDEN, each hidden variation selector and each filler of a run: they could drive
# the terminal, fake a line or hide text. Another user can choose the paths and keys
# that a message quotes.
printable() {
    local msg="$1" pat shown ascii_only=0 m=$'\002' s=$'\003'
    # [[:cntrl:]] comes first in HIDDEN, so none of the text's own $m or $s is left.
    for pat in "${HIDDEN[@]}"; do
        msg="${msg//$pat/$m}"
    done
    # $s marks a character of a run, or a selector from U+E0100 up. A pair is marked
    # whole, then each selector or filler beside a mark. If sed fails, no high byte is
    # shown.
    shown="$(command printf '%s' "$msg" | command sed -E -e "s/$VS_EXT/$s/g" \
        -e ':a' -e "s/$RUN($RUN|$s)/$s$s/g" -e "s/$s$RUN/$s$s/g" -e 'ta' \
        -e "s/($BLANK)$VS/\\1$s/g")" && msg="$shown" || ascii_only=1
    msg="${msg//[$m$s]/?}"
    # A lone byte 80-9F is also a control character to an 8-bit terminal, so text
    # that is not UTF-8 loses every high byte. F4-FF count as invalid because
    # glibc's iconv passes code points above U+10FFFF.
    if [ "$ascii_only" -eq 1 ] ||
        [ -n "$(command printf '%s' "$msg" | command tr -d '\000-\363')" ] ||
        ! command printf '%s' "$msg" | command iconv -f UTF-8 -t UTF-8 >/dev/null 2>&1; then
        msg="$(command printf '%s' "$msg" | command tr '\200-\377' '[?*]')"
    fi
    command printf '%s' "$msg"
}

die_config() {
    command printf 'librarian-config: %s\n' "$(printable "$1")" >&2
    exit 4
}

# --- registry ----------------------------------------------------------------
# Parallel arrays, one slot per key. A list value is its items joined by newlines,
# which no item can contain; the *_SET flag tells an empty list from an unset key.
K_NAME=()
K_TYPE=()
K_SCOPE=()
K_ENV=()
K_DEFAULT=()
SYS_SET=()
SYS_VAL=()
REPO_SET=()
REPO_VAL=()
K_N=0

load_registry() {
    local line tabs name type scope env default
    [ -f "$REGISTRY" ] && [ -r "$REGISTRY" ] ||
        die_config "$REGISTRY: cannot read the key registry"
    while IFS= read -r line || [ -n "$line" ]; do
        case "$line" in '' | '#'*) continue ;; esac
        # Six non-empty columns, checked before `read`: tab is IFS whitespace, so
        # it would collapse an empty column and absorb an extra one.
        tabs="${line//[!$TAB]/}"
        case "${#tabs}:$line" in
            5:"$TAB"* | 5:*"$TAB" | 5:*"$TAB$TAB"*) tabs="" ;;
        esac
        [ "${#tabs}" -eq 5 ] || die_config "$REGISTRY: malformed registry row: $line"
        IFS="$TAB" read -r name type scope env default _ <<<"$line"
        K_NAME[K_N]="$name"
        K_TYPE[K_N]="$type"
        K_SCOPE[K_N]="$scope"
        K_ENV[K_N]="$env"
        K_DEFAULT[K_N]="$default"
        SYS_SET[K_N]=0
        SYS_VAL[K_N]=""
        REPO_SET[K_N]=0
        REPO_VAL[K_N]=""
        K_N=$((K_N + 1))
    done <"$REGISTRY"
    [ "$K_N" -gt 0 ] || die_config "$REGISTRY: the key registry is empty"
}

# key_index NAME — sets KI, or returns 1.
key_index() {
    KI=0
    while [ "$KI" -lt "$K_N" ]; do
        [ "${K_NAME[KI]}" != "$1" ] || return 0
        KI=$((KI + 1))
    done
    return 1
}

known_table() {
    local i=0
    while [ "$i" -lt "$K_N" ]; do
        [ "${K_NAME[i]%%.*}" != "$1" ] || return 0
        i=$((i + 1))
    done
    return 1
}

# --- value checks ------------------------------------------------------------
check_text() { # TEXT WHERE
    local pat
    [ -n "$1" ] || die_config "$2: is empty; remove it to use the default"
    for pat in "${HIDDEN[@]}"; do
        # shellcheck disable=SC2254  # the pattern is a glob
        case "$1" in
            *$pat*) die_config "$2: contains a control or invisible character" ;;
        esac
    done
}

INT_RE='^(0|-?[1-9][0-9]*)$'

check_int() { # TEXT TYPE WHERE
    local range="${2#int:}"
    [[ "$1" =~ $INT_RE ]] || die_config "$3: must be an integer"
    # Longer than any range here, and past what `[ -lt ]` can compare.
    if [ "${#1}" -gt 10 ] || [ "$1" -lt "${range%-*}" ] || [ "$1" -gt "${range#*-}" ]; then
        die_config "$3: must be an integer from ${range%-*} to ${range#*-}"
    fi
}

check_enum() { # TEXT TYPE WHERE
    local allowed="${2#enum:}"
    # A comma in TEXT would let it match two values at once.
    case "$1" in *,*) ;; *) case ",$allowed," in *",$1,"*) return 0 ;; esac ;; esac
    die_config "$3: must be one of ${allowed//,/, }"
}

# split_items TEXT WHERE — sets OUT to the whitespace-separated items.
split_items() {
    local item had_f=0
    OUT=""
    case "$-" in *f*) had_f=1 ;; esac
    set -f
    local IFS=" $TAB$NL"
    # shellcheck disable=SC2086  # splitting is the point; globbing is off
    for item in $1; do
        check_text "$item" "$2: item"
        OUT="${OUT:+$OUT$NL}$item"
    done
    [ "$had_f" = 1 ] || set +f
}

# from_text TEXT TYPE WHERE — check an env value or a registry default; sets OUT.
from_text() {
    case "$2" in
        list) split_items "$1" "$3" ;;
        string)
            check_text "$1" "$3"
            OUT="$1"
            ;;
        bool)
            case "$1" in true | false) ;; *) die_config "$3: must be true or false" ;; esac
            OUT="$1"
            ;;
        enum:*)
            check_enum "$1" "$2" "$3"
            OUT="$1"
            ;;
        *)
            check_int "$1" "$2" "$3"
            OUT="$1"
            ;;
    esac
}

# --- the TOML subset ---------------------------------------------------------
# Every pattern accepts only text tomllib reads the same way.
TAIL_RE="^[ $TAB]*(#.*)?\$"
TABLE_RE="^\\[[ $TAB]*([A-Za-z0-9_-]+)[ $TAB]*\\](.*)\$"
PAIR_RE="^([A-Za-z0-9_-]+)[ $TAB]*=[ $TAB]*(.*)\$"
BASIC_RE='^"([^"\\]*)"(.*)$'
LITERAL_RE="^'([^']*)'(.*)\$"
NUMBER_RE='^(0|-?[1-9][0-9]*)(.*)$'
BOOL_RE='^(true|false)(.*)$'

WHERE="" # "<file>: line N", for messages
REST=""  # the unparsed remainder of the line

die_subset() {
    die_config "$WHERE: malformed, or TOML the bash fallback does not read ($1); see docs/librarian-config.md, or install python3 >= 3.11"
}

ltrim() { REST="${REST#"${REST%%[! $TAB]*}"}"; }

take_string() { # consumes a string from REST into STR
    [[ "$REST" =~ $BASIC_RE ]] || [[ "$REST" =~ $LITERAL_RE ]] || return 1
    STR="${BASH_REMATCH[1]}"
    REST="${BASH_REMATCH[2]}"
}

# skip_blank — moves REST to the next text inside an array, over spaces, comments
# and line ends. The lines come from read_layer's stdin, and $n and $file are its own.
skip_blank() {
    ltrim
    while [[ "$REST" =~ $TAIL_RE ]]; do
        IFS= read -r REST || [ -n "$REST" ] || die_subset "an array is not closed"
        n=$((n + 1))
        WHERE="$file: line $n"
        ltrim
    done
}

take_array() { # REST starts after `[`; sets VAL
    VAL=""
    while :; do
        skip_blank
        case "$REST" in
            ']'*) break ;;
        esac
        take_string || die_subset "an array must hold strings"
        check_text "$STR" "$WHERE: item"
        VAL="${VAL:+$VAL$NL}$STR"
        skip_blank
        case "$REST" in
            ,*) REST="${REST#,}" ;;
            ']'*) ;;
            *) die_subset "expected , or ]" ;;
        esac
    done
    REST="${REST:1}"
}

# take_value — consumes REST; sets KIND (string|list|int|bool) and VAL.
take_value() {
    if take_string; then
        KIND=string
        VAL="$STR"
    elif [ "${REST:0:1}" = "[" ]; then
        KIND=list
        REST="${REST:1}"
        take_array
    elif [[ "$REST" =~ $NUMBER_RE ]]; then
        KIND=int
        VAL="${BASH_REMATCH[1]}"
        REST="${BASH_REMATCH[2]}"
    elif [[ "$REST" =~ $BOOL_RE ]]; then
        KIND=bool
        VAL="${BASH_REMATCH[1]}"
        REST="${BASH_REMATCH[2]}"
    else
        die_subset "unsupported value"
    fi
    [[ "$REST" =~ $TAIL_RE ]] || die_subset "text after the value"
}

check_schema_version() { # KIND VAL FILE
    [ "$1" = int ] && [ "${2#-}" = "$2" ] && [ "$2" != 0 ] ||
        die_config "$3: schema_version must be $SCHEMA_VERSION"
    if [ "${#2}" -gt 9 ] || [ "$2" -gt "$SCHEMA_VERSION" ]; then
        die_config "$3: schema_version was written for a newer librarian (this one reads $SCHEMA_VERSION); update the plugin"
    fi
}

# store FILE LAYER NAME — check KIND/VAL against the registry and record it.
store() {
    local file="$1" layer="$2" name="$3" type want
    key_index "$name" || die_config "$file: unknown key: $name"
    case "${K_SCOPE[KI]}" in
        both | both:min | "$layer") ;;
        *) die_config "$file: $name belongs in the ${K_SCOPE[KI]}-level file" ;;
    esac
    type="${K_TYPE[KI]}"
    want="${type%%:*}"
    [ "$want" != enum ] || want=string
    [ "$KIND" = "$want" ] || die_config "$file: $name: must be of type $want"
    case "$type" in
        enum:*) check_enum "$VAL" "$type" "$file: $name" ;;
        string) check_text "$VAL" "$file: $name" ;;
        int:*) check_int "$VAL" "$type" "$file: $name" ;;
    esac
    if [ "$layer" = system ]; then
        SYS_SET[KI]=1
        SYS_VAL[KI]="$VAL"
    else
        REPO_SET[KI]=1
        REPO_VAL[KI]="$VAL"
    fi
}

# check_bytes FILE — reject what tomllib rejects and `read` would hide: control
# bytes (NUL included) and invalid UTF-8. CR is refused too: outside the subset.
check_bytes() {
    local n high
    n="$(command tr -d '\011\012\040-\176\200-\377' <"$1" | command wc -c)" ||
        die_config "$1: cannot read"
    [ "$((n))" -eq 0 ] ||
        die_config "$1: contains a control character or a CRLF line ending"
    n="$(command tr -d '\000-\177' <"$1" | command wc -c)" || die_config "$1: cannot read"
    [ "$((n))" -eq 0 ] || command iconv -f UTF-8 -t UTF-8 <"$1" >/dev/null 2>&1 ||
        die_config "$1: is not valid UTF-8, or iconv is missing to check it"
    # glibc's iconv passes code points above U+10FFFF: lead bytes F5-FF, and F4
    # before 90-BF. The second tr folds 90-BF to 90, leaving one pair to look for.
    n="$(command tr -d '\000-\364' <"$1" | command wc -c)" || die_config "$1: cannot read"
    high="$(command tr '\220-\277' '[\220*]' <"$1")" || die_config "$1: cannot read"
    case "$((n)):$high" in
        0:*$'\364\220'*) ;;
        0:*) return 0 ;;
    esac
    die_config "$1: is not valid UTF-8"
}

# exists PATH — true for anything there, dangling symlinks included. Only "no such
# file" is absent: a permission error must not read as all defaults.
exists() {
    local why
    if [ -e "$1" ] || [ -L "$1" ]; then return 0; fi
    why="$(command ls -d -- "$1" 2>&1 >/dev/null)" && return 0
    case "$why" in
        *"No such file or directory"*) return 1 ;;
        *) die_config "$1: cannot tell whether it exists: $why" ;;
    esac
}

# read_layer FILE LAYER — parse and fully validate one file, if it is there.
read_layer() {
    local file="$1" layer="$2" line n=0 table="" name version=0 seen="$NL"
    exists "$file" || return 0
    [ -f "$file" ] || die_config "$file: is not a regular file"
    [ -r "$file" ] || die_config "$file: cannot read: permission denied"
    check_bytes "$file"
    while IFS= read -r line || [ -n "$line" ]; do
        n=$((n + 1))
        WHERE="$file: line $n"
        REST="$line"
        ltrim
        [[ "$REST" =~ $TAIL_RE ]] && continue
        if [[ "$REST" =~ $TABLE_RE ]]; then
            table="${BASH_REMATCH[1]}"
            REST="${BASH_REMATCH[2]}"
            [[ "$REST" =~ $TAIL_RE ]] || die_subset "text after the table header"
            known_table "$table" || die_config "$file: unknown key or table: $table"
            name="[$table]"
        elif [[ "$REST" =~ $PAIR_RE ]]; then
            name="${table:+$table.}${BASH_REMATCH[1]}"
            REST="${BASH_REMATCH[2]}"
            take_value
            if [ "$name" = schema_version ]; then
                check_schema_version "$KIND" "$VAL" "$file"
                version=1
            else
                store "$file" "$layer" "$name"
            fi
        else
            die_subset "not a table header or a key = value line"
        fi
        case "$seen" in *"$NL$name$NL"*) die_config "$WHERE: duplicate $name" ;; esac
        seen="$seen$name$NL"
    done <"$file"
    [ "$version" = 1 ] ||
        die_config "$file: schema_version is missing; add \`schema_version = $SCHEMA_VERSION\`"
}

# --- layers and precedence ---------------------------------------------------
# load_trusted — sets TRUSTED to the directories the host trusts, one per line.
# Runs before the repo file is read, so that file has no say.
load_trusted() {
    local entry
    key_index "$TRUST_KEY" || die_config "$REGISTRY: the key registry has no $TRUST_KEY"
    resolve "$KI"
    TRUSTED="$VAL"
    [ -n "$TRUSTED" ] || return 0
    while IFS= read -r entry; do
        case "$entry" in
            /*) ;;
            *) die_config "$TRUST_KEY: $entry is not an absolute path" ;;
        esac
    done <<<"$TRUSTED"
}

# is_trusted ROOT — whether ROOT is a trusted directory or below one.
is_trusted() {
    local entry
    [ -n "$TRUSTED" ] || return 1
    while IFS= read -r entry; do
        while [ "$entry" != "${entry%/}" ]; do entry="${entry%/}"; done
        case "$1/" in "$entry/"*) return 0 ;; esac
    done <<<"$TRUSTED"
    return 1
}

# check_owner ROOT — refuse a repo file that another user could have planted
# (#1783). `ls -n` and not `[ -O ]`, which follows a symlink to its target's owner.
check_owner() {
    local path me row owner
    ! is_trusted "$1" || return 0
    me="$(command id -u)" && [ -n "$me" ] || die_config "cannot read the current user id"
    for path in "$1/.git" "$1/$FILE_NAME"; do
        row="$(command ls -ldn -- "$path" 2>/dev/null)" ||
            die_config "$path: cannot read its owner"
        read -r _ _ owner _ <<<"$row"
        [ "$owner" = "$me" ] ||
            die_config "$path: is owned by another user, so $1/$FILE_NAME is not read; if you trust everyone who can write to ${1:-/}, add it to $TRUST_KEY in the system-level file or to LIBRARIAN_TRUSTED_ROOTS"
    done
}

load_layers() {
    local system dir name=CLAUDE_CONFIG_DIR
    if [ -n "${CLAUDE_CONFIG_DIR:-}" ]; then
        system="$CLAUDE_CONFIG_DIR/$FILE_NAME"
    elif [ -n "${HOME:-}" ]; then
        name=HOME
        system="$HOME/.claude/$FILE_NAME"
    else
        die_config "cannot locate the system-level file: CLAUDE_CONFIG_DIR and HOME are unset"
    fi
    # Relative to a checkout, it would let the repo supply the system-level file.
    case "$system" in
        /*) ;;
        *) die_config "cannot locate the system-level file: $name is not an absolute path" ;;
    esac
    read_layer "$system" system
    load_trusted

    dir="$(pwd -P 2>/dev/null)" && [ -d "$dir" ] ||
        die_config "cannot read the current directory"
    if [ -n "$REPO_FILE" ]; then
        exists "$REPO_FILE" || die_config "$REPO_FILE: does not exist"
        read_layer "$REPO_FILE" repo
        return 0
    fi
    # No git call: a hook's GIT_DIR must not choose which repo's file is read.
    while ! exists "${dir%/}/.git"; do
        [ "$dir" != / ] || return 0
        dir="${dir%/*}"
        dir="${dir:-/}"
    done
    dir="${dir%/}"
    ! exists "$dir/.$FILE_NAME" ||
        die_config "$dir/.$FILE_NAME: is not read; rename it to $FILE_NAME"
    # A config dir that is itself a repo has one file, not two.
    [ "$dir/$FILE_NAME" -ef "$system" ] && return 0
    exists "$dir/$FILE_NAME" || return 0
    check_owner "$dir"
    read_layer "$dir/$FILE_NAME" repo
}

# resolve INDEX — env > repo > system > default; sets VAL and SOURCE. A both:min
# key takes the smaller of the two files' values instead (#1782).
resolve() {
    local env="${K_ENV[$1]}" type="${K_TYPE[$1]}"
    VAL=""
    [ "$env" = - ] || VAL="${!env:-}" # an empty variable is unset, as in config.sh's `:=`
    if [ -n "$VAL" ]; then
        from_text "$VAL" "$type" "environment: $env"
        VAL="$OUT"
        SOURCE="env"
    elif [ "${REPO_SET[$1]}" = 1 ] &&
        ! { [ "${K_SCOPE[$1]}" = both:min ] && [ "${SYS_SET[$1]}" = 1 ] &&
            [ "${SYS_VAL[$1]}" -lt "${REPO_VAL[$1]}" ]; }; then
        VAL="${REPO_VAL[$1]}"
        SOURCE=repo
    elif [ "${SYS_SET[$1]}" = 1 ]; then
        VAL="${SYS_VAL[$1]}"
        SOURCE=system
    elif [ "${K_DEFAULT[$1]}" = - ]; then
        SOURCE="unset"
    else
        from_text "${K_DEFAULT[$1]}" "$type" "registry default of ${K_NAME[$1]}"
        VAL="$OUT"
        SOURCE=default
    fi
}

# render TYPE — VAL as one line: a list as a TOML array, an unset key as `-`.
render() {
    local item out=""
    if [ "$SOURCE" = unset ]; then
        VAL="-"
    elif [ "$1" = list ]; then
        if [ -n "$VAL" ]; then
            while IFS= read -r item; do
                # Unquoted assignment, quoted parts: bash 3.2 and 5.2 disagree
                # about backslashes in every other spelling.
                item=${item//"$BS"/"$BS$BS"}
                item=${item//"$DQ"/"$BS$DQ"}
                out="${out:+$out, }\"$item\""
            done <<<"$VAL"
        fi
        VAL="[$out]"
    fi
}

cmd_list() {
    local i=0
    load_layers
    local rows=""
    while [ "$i" -lt "$K_N" ]; do
        resolve "$i"
        render "${K_TYPE[i]}"
        rows="$rows${K_NAME[i]}$TAB$VAL$TAB$SOURCE$NL"
        i=$((i + 1))
    done
    command printf '%s' "$rows"
}

cmd_get() {
    local i
    key_index "$1" || die_usage "no such key: $(printable "$1")"
    i="$KI"
    load_layers
    resolve "$i"
    [ "$SOURCE" != unset ] || exit 3
    # An empty list prints nothing, not a blank line.
    [ -z "$VAL" ] || command printf '%s\n' "$VAL"
}

# cmd_env — what the files add to the environment, one variable per line. The trust
# list is left out: it is the loader's own, and exported it would outrank the file.
cmd_env() {
    local i=-1 env where rows=""
    load_layers
    while i=$((i + 1)) && [ "$i" -lt "$K_N" ]; do
        env="${K_ENV[i]}"
        [ "$env" != - ] && [ "${K_NAME[i]}" != "$TRUST_KEY" ] && [ -z "${!env:-}" ] || continue
        resolve "$i"
        case "$SOURCE" in repo | system) ;; *) continue ;; esac
        where="$SOURCE-level $FILE_NAME: ${K_NAME[i]}"
        case "${K_TYPE[i]}:$VAL" in
            # Many of these end up as a word of a git or claude command line.
            string:-*) die_config "$where: must not start with \`-\`" ;;
            # Anyone who can commit to a repo writes its file, and scripts print these
            # in commands for a person to paste.
            string:*[!]A-Za-z0-9._/:@+[-]*)
                [ "$SOURCE" != repo ] ||
                    die_config "$where: may hold only letters, digits and . _ / : @ + [ ] - in a repo's file"
                ;;
            # git reads `:/text` as a search of commit messages, `a...b` as a merge base.
            string::* | string:*..*)
                [ "$SOURCE" != repo ] ||
                    die_config "$where: must not start with \`:\` or contain \`..\` in a repo's file"
                ;;
            # A script splits the variable on whitespace: the item would become two.
            list:*" "*) die_config "$where: an item must not contain a space" ;;
            list:*) VAL="${VAL//"$NL"/ }" ;;
        esac
        rows="$rows$env$TAB$VAL$NL"
    done
    command printf '%s' "$rows"
}

load_registry
REPO_FILE=""
cmd="${1:-}"
name="${2:-}"
case "$#:$cmd:$name" in
    3:list:--repo-file | 4:get:*)
        if [ "$cmd" = list ] || [ "$3" = --repo-file ]; then
            REPO_FILE="${!#}"
            [ -n "$REPO_FILE" ] || die_usage "--repo-file is empty"
            [ "$cmd" = list ] && set -- list || set -- get "$name"
        fi
        ;;
esac
if [ "$#" -eq 1 ] && [ "$1" = list ]; then
    cmd_list
elif [ "$#" -eq 1 ] && [ "$1" = env ]; then
    cmd_env
elif [ "$#" -eq 2 ] && [ "$1" = get ]; then
    cmd_get "$2"
else
    die_usage "expected \`get KEY\`, \`list\` or \`env\`"
fi
