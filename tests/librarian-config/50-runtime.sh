# shellcheck shell=bash
# How the loader runs: usage, the bash subset, fallback, locale, broken installs.
# Sourced by tests/validate-librarian-config.sh.

# shellcheck disable=SC2034  # ENVS and CWD are read by load() in the sandbox

test_removed_directory() {
    local rt force gone
    fresh
    gone="$R/gone"
    for rt in $RUNTIMES; do
        force=1
        [ "$rt" = bash ] || force=0
        command mkdir "$gone"
        RC=0
        OUT="$(cd "$gone" && command rmdir "$gone" &&
            command env -i "PATH=$PATH" "PATTERNS_FORCE_BASH=$force" "HOME=$H" \
                "$REAL_BASH" "$LOADER" get golem.level 2>"$WORK/err")" || RC=$?
        assert_exit 4 "$RC" "$rt: removed directory: exit code"
        assert_equals "" "$OUT" "$rt: removed directory: prints no value"
        assert_contains "$(command cat "$WORK/err")" "cannot read the current directory" "$rt: removed directory: says why"
    done
}

test_usage() {
    local rt args
    fresh
    for rt in $RUNTIMES; do
        for args in "" "get" "get a b" "list x" "frob" "get no.such" "get --repo-file x" \
            "env --repo-file x" "list --repo-file" "list --repo-file x --repo-file y"; do
            # shellcheck disable=SC2086  # each case is a word list
            load "$rt" $args
            assert_exit 2 "$RC" "$rt: '$args' is a usage error"
            assert_contains "$ERR" "Usage:" "$rt: '$args' prints usage"
        done
        load "$rt" list --repo-file ""
        assert_exit 2 "$RC" "$rt: an empty --repo-file"
        load "$rt" get $'a\033[2J'
        assert_exit 2 "$RC" "$rt: a key with an escape byte"
        assert_contains "$ERR" "no such key: a?[2J" "$rt: the escape byte is not echoed"
        # U+200B and U+202E.
        load "$rt" get $'a\342\200\213\342\200\256b'
        assert_exit 2 "$RC" "$rt: a key with invisible characters"
        assert_contains "$ERR" "no such key: a??b" "$rt: the invisible characters are not echoed"
        # A selector after a letter stays. A run, U+E0100 and one after U+200B do not.
        load "$rt" get $'a\357\270\217b\357\270\217\357\270\200c\363\240\204\200d\342\200\213\357\270\217'
        assert_contains "$ERR" $'no such key: a\357\270\217b??c?d??' "$rt: hidden variation selectors are not echoed"
        load "$rt" get $'a\342\240\200b\342\240\200\315\217c'
        assert_contains "$ERR" $'no such key: a\342\240\200b??c' "$rt: a run of fillers is not echoed, one filler is"
    done
}

# --- the subset boundary --------------------------------------------------------

# outside LABEL FILE BODY WANT KEY — python reads WANT; bash refuses.
outside() {
    toml "$2" "$3"
    load bash get "$5"
    assert_exit 4 "$RC" "bash refuses: $1"
    assert_equals "" "$OUT" "bash prints no value: $1"
    case "$RUNTIMES" in *python*) ;; *) return 0 ;; esac
    load python get "$5"
    assert_exit 0 "$RC" "python reads: $1"
    assert_equals "$4" "$OUT" "python's value: $1"
}

test_outside_the_subset() {
    fresh
    outside "escape in a string" "$REPO" '[golem]\nmodel = "a\\u0062"\n' "ab" golem.model
    outside "multi-line string" "$REPO" '[golem]\nmodel = """ab"""\n' "ab" golem.model
    outside "inline table" "$REPO" 'golem = { level = 2 }\n' "2" golem.level
    outside "dotted key" "$REPO" 'golem.level = 2\n' "2" golem.level
    outside "quoted key" "$REPO" '[golem]\n"level" = 2\n' "2" golem.level
    outside "hex integer" "$REPO" '[golem]\nlevel = 0x2\n' "2" golem.level
    outside "signed integer" "$REPO" '[golem]\nlevel = +2\n' "2" golem.level
    outside "CRLF" "$REPO" '[golem]\r\nlevel = 2\r\n' "2" golem.level
}

# The route base macOS takes: nothing forced, and a python3 too old to use.
test_falls_back_without_python() {
    local stub="$WORK/stub"
    fresh
    command mkdir "$stub"
    command printf '#!/usr/bin/env sh\nexit 1\n' >"$stub/python3"
    command chmod +x "$stub/python3"
    toml "$REPO" '[golem]\nlevel = 2\n'
    ENVS=("HOME=$H" "PATH=$stub:$PATH")
    load python get golem.level
    assert_exit 0 "$RC" "an old python3 falls back to bash"
    assert_equals "2" "$OUT" "the fallback reads the file"
}

test_missing_iconv() {
    local stub="$WORK/no-iconv"
    fresh
    command mkdir "$stub"
    command printf '#!/usr/bin/env sh\nexit 127\n' >"$stub/iconv"
    command chmod +x "$stub/iconv"
    ENVS=("HOME=$H" "PATH=$stub:$PATH")
    toml "$REPO" '[golem]\nlevel = 2\n'
    load bash get golem.level
    assert_exit 0 "$RC" "an ASCII file does not need iconv"
    assert_equals "2" "$OUT" "an ASCII file is read"
    toml "$REPO" '[golem]\nlevel = 2 # é\n'
    load bash get golem.level
    assert_exit 4 "$RC" "a non-ASCII file cannot be checked"
    assert_equals "" "$OUT" "an unchecked file prints no value"
    assert_contains "$ERR" "iconv is missing" "and says why"
}

# A non-ASCII path must be found in every locale, not read as "no file".
test_non_utf8_locale() {
    local loc="$WORK/locale" name=en_US.ISO-8859-1
    fresh
    command mkdir "$loc"
    if ! command -v localedef >/dev/null 2>&1 ||
        ! command localedef -i en_US -f ISO-8859-1 "$loc/$name" >/dev/null 2>&1; then
        skip_test "cannot build an ISO-8859-1 locale here"
        return 0
    fi
    command mkdir "$H/hé"
    toml "$H/hé/librarian.toml" '[golem]\nlevel = 1\n'
    ENVS=("CLAUDE_CONFIG_DIR=$H/hé" "LOCPATH=$loc" "LC_ALL=$name")
    expect "a non-ASCII config dir" 0 "1" get golem.level

    # The same bytes must match as a trusted root, from the file and the variable.
    command mkdir "$R/hé" "$R/hé/.git"
    toml "$R/hé/librarian.toml" '[golem]\nlevel = 2\n'
    CWD="$R/hé"
    as_another_user
    ENVS=("${ENVS[@]}" "LOCPATH=$loc" "LC_ALL=$name")
    refuses "a non-ASCII repo, not trusted" "is owned by another user"
    toml "$SYS" "[repo]\ntrusted_roots = ['$R/hé']\n"
    expect "a non-ASCII trusted root in the file" 0 "2" get golem.level
    command rm "$SYS"
    ENVS=("${ENVS[@]}" "LIBRARIAN_TRUSTED_ROOTS=$R/hé")
    expect "a non-ASCII trusted root in the environment" 0 "2" get golem.level
}

# A relative call must find its own directory, not one an exported CDPATH names.
test_cdpath() {
    local force
    fresh
    command mkdir "$R/tool" "$R/decoy" "$R/decoy/tool"
    command cp "$LOADER" "$SCRIPTS/librarian-config.py" "$SCRIPTS/hidden_text.py" "$REGISTRY" "$R/tool/"
    for force in 1 0; do
        RC=0
        OUT="$(cd "$R" && command env -i "PATH=$PATH" "HOME=$H" "PATTERNS_FORCE_BASH=$force" \
            "CDPATH=$R/decoy:." "$REAL_BASH" tool/librarian-config.sh get golem.level 2>&1)" || RC=$?
        assert_exit 0 "$RC" "relative call with CDPATH, force=$force"
        assert_equals "4" "$OUT" "relative call with CDPATH, force=$force: output"
    done
}

# An empty or relative PYTHONPATH entry must not run a file the checkout supplies.
test_checkout_code_does_not_run() {
    local rt
    fresh
    command printf 'open("%s", "w").close()\n' "$WORK/planted" >"$R/sitecustomize.py"
    ENVS=("HOME=$H" "PYTHONPATH=.")
    for rt in $RUNTIMES; do
        load "$rt" get golem.level
        assert_equals "4" "$OUT" "$rt: still answers"
        assert_true "[ ! -e '$WORK/planted' ]" "$rt: sitecustomize.py from the checkout did not run"
    done
}

# registry_refused LABEL TEXT — both runtimes, on a copy with this registry.
registry_refused() {
    command printf '%b' "$2" >"$WORK/broken/librarian-config.keys.tsv"
    refuses "$1" "registry"
}

test_broken_registry() {
    local LOADER="$WORK/broken/librarian-config.sh" row='a.b\tstring\tboth\tE'
    fresh
    command mkdir "$WORK/broken"
    command cp "$SCRIPTS/librarian-config.sh" "$SCRIPTS/librarian-config.py" "$SCRIPTS/hidden_text.py" "$WORK/broken/"
    refuses "missing registry" "cannot read the key registry"
    registry_refused "empty" ''
    registry_refused "only a comment" '# x\n'
    registry_refused "short row" "$row\t-\n"
    registry_refused "extra column" "$row\t-\td\textra\n"
    registry_refused "empty column" "a.b\t\tboth\tE\t-\td\n"
    registry_refused "empty column hidden by an extra one" "a.b\t\tboth\tE\t-\td\te\n"
    registry_refused "empty first column" "\tstring\tboth\tE\t-\td\n"
    registry_refused "empty last column" "$row\t-\t\n"
}
