# shellcheck shell=bash
# Values, precedence, lists and file location. Sourced by tests/validate-librarian-config.sh.

# shellcheck disable=SC2034  # ENVS and CWD are read by load() in the sandbox

# --- values and precedence ----------------------------------------------------

test_defaults() {
    fresh
    expect "string default" 0 ".worktrees" get worktree.dir
    expect "int default" 0 "4" get golem.level
    expect "list default" 0 ".env
.claude/settings.local.json" get worktree.local_files
    expect "no default" 3 "" get golem.model
}

test_precedence() {
    fresh
    toml "$SYS" '[golem]\nlevel = 1\nmodel = "host"\n'
    toml "$REPO" '[golem]\nmodel = "repo"\n'
    ENVS=("HOME=$H" "GOLEM_MODEL=env")
    expect "env beats repo" 0 "env" get golem.model
    ENVS=("HOME=$H" "GOLEM_MODEL=")
    expect "empty env is unset; repo beats system" 0 "repo" get golem.model
    command rm "$REPO"
    expect "system beats default" 0 "1" get golem.level
    command rm "$SYS"
    expect "default last" 0 "4" get golem.level
}

# level SYSTEM REPO WANT SOURCE — golem.level with these file values (- for no key).
level() {
    local rt
    toml "$SYS" ''
    toml "$REPO" ''
    [ "$1" = - ] || toml "$SYS" "[golem]\nlevel = $1\n"
    [ "$2" = - ] || toml "$REPO" "[golem]\nlevel = $2\n"
    for rt in $RUNTIMES; do
        load "$rt" list
        assert_exit 0 "$RC" "$rt: system $1, repo $2: exit code"
        assert_contains "$OUT" "golem.level${TAB}$3${TAB}$4" "$rt: system $1, repo $2"
    done
}

test_repo_may_only_lower_the_level() {
    fresh
    level 1 4 1 system
    level 2 3 2 system
    level 3 2 2 repo
    level 2 2 2 repo
    level - 3 3 repo
    level 3 - 3 system
    level - - 4 default
    toml "$SYS" '[golem]\nlevel = 1\n'
    toml "$REPO" '[golem]\nlevel = 2\n'
    ENVS=("HOME=$H" "GOLEM_LEVEL=3")
    expect "env outranks both files" 0 "3" get golem.level
}

test_list_command() {
    local rt
    fresh
    toml "$SYS" "[worktree]\ndir = 'wt'\nlocal_files = ['a b', 'c\"d', 'e\\\\f&']\n"
    toml "$REPO" '[branch]\nprefix = "issue/"\n'
    ENVS=("HOME=$H" "GOLEM_BASE_REF=origin/dev")
    for rt in $RUNTIMES; do
        load "$rt" list
        assert_exit 0 "$RC" "$rt: list: exit code"
        assert_equals "$(command grep -v '^#' "$REGISTRY" | command cut -f 1)" \
            "$(command printf '%s\n' "$OUT" | command cut -f 1)" "$rt: list: every key, in order"
        OUT="$(command printf '%s\n' "$OUT" |
            command grep -E '^(worktree\.(dir|local_files)|golem\..*|branch\..*|repo\..*)'"$TAB")"
        assert_equals "worktree.dir${TAB}wt${TAB}system
worktree.local_files${TAB}[\"a b\", \"c\\\"d\", \"e\\\\f&\"]${TAB}system
golem.model${TAB}-${TAB}unset
golem.level${TAB}4${TAB}default
branch.prefix${TAB}issue/${TAB}repo
branch.base_ref${TAB}origin/dev${TAB}env
repo.trusted_roots${TAB}-${TAB}unset" "$OUT" "$rt: list: values and sources"
    done
}

# A partial table would read as a complete one.
test_list_command_refuses() {
    local rt
    fresh
    toml "$REPO" '[golem]\nlvl = 2\n'
    for rt in $RUNTIMES; do
        load "$rt" list
        assert_exit 4 "$RC" "$rt: list with a bad file"
        assert_equals "" "$OUT" "$rt: list with a bad file prints no rows"
    done
    command rm "$REPO"
    ENVS=("HOME=$H" "GOLEM_LEVEL=high") # a key in the middle of the registry
    for rt in $RUNTIMES; do
        load "$rt" list
        assert_exit 4 "$RC" "$rt: list with a bad env value"
        assert_equals "" "$OUT" "$rt: list with a bad env value prints no rows"
    done
}

test_lists() {
    fresh
    toml "$SYS" '[worktree]\nlocal_files = ["a b", "*",]  # trailing comma\n'
    expect "items keep spaces and globs" 0 "a b
*" get worktree.local_files
    toml "$SYS" '[worktree]\nlocal_files = []\n'
    expect "an empty list is set, not defaulted" 0 "" get worktree.local_files
    load bash list
    assert_contains "$OUT" "worktree.local_files${TAB}[]${TAB}system" "bash: list prints an empty list as []"
    ENVS=("HOME=$H" "GOLEM_WORKTREE_LOCAL_FILES= x  * ")
    expect "env splits on whitespace without globbing" 0 "x
*" get worktree.local_files
}

test_subset_spellings() {
    fresh
    command printf '# c\n\n  schema_version=1 # v\n [ golem ] # t\n\tlevel\t=\t2#x\nmodel = "a # b = [c]"' >"$REPO"
    expect "comments, spacing, no final newline" 0 "2" get golem.level
    expect "# = [ inside a string" 0 "a # b = [c]" get golem.model
    toml "$REPO" "[golem]\nmodel = 'C:\\\\x'  # é\n"
    expect "a literal string keeps its backslash" 0 "C:\\x" get golem.model
    toml "$REPO" '[golem]\nmodel = "é"\n'
    expect "UTF-8 value" 0 "é" get golem.model
    toml "$REPO" '[golem]\nmodel = "\0364\0217\0277\0277"\n'
    expect "U+10FFFF, the last code point" 0 $'\364\217\277\277' get golem.model
}

test_config_dir() {
    fresh
    command mkdir -p "$H/other"
    toml "$SYS" '[golem]\nlevel = 1\n'
    toml "$H/other/librarian.toml" '[golem]\nlevel = 2\n'
    ENVS=("HOME=$H" "CLAUDE_CONFIG_DIR=$H/other")
    expect "CLAUDE_CONFIG_DIR wins over HOME" 0 "2" get golem.level
    ENVS=("CLAUDE_CONFIG_DIR=")
    refuses "neither variable set" "cannot locate the system-level file"
    # From a checkout, either would read a committed file as the system level.
    command mkdir "$R/.claude"
    toml "$R/.claude/librarian.toml" '[worktree]\ndir = "planted"\n'
    ENVS=("HOME=$H" "CLAUDE_CONFIG_DIR=.claude")
    refuses "relative CLAUDE_CONFIG_DIR" "CLAUDE_CONFIG_DIR is not an absolute path" worktree.dir
    ENVS=("HOME=.")
    refuses "relative HOME" "HOME is not an absolute path" worktree.dir
}

test_repo_root() {
    fresh
    toml "$REPO" '[golem]\nlevel = 2\n'
    CWD="$R/sub/dir"
    expect "found from a subdirectory" 0 "2" get golem.level
    ENVS=("HOME=$H" "GIT_DIR=$H")
    expect "a hook's GIT_DIR does not redirect it" 0 "2" get golem.level
    # A linked worktree has a .git FILE, and its own copy of the config.
    command printf 'gitdir: x\n' >"$R/sub/.git"
    expect "a worktree does not read the outer repo" 0 "4" get golem.level
    toml "$R/sub/librarian.toml" '[golem]\nlevel = 3\n'
    expect "a worktree reads its own file" 0 "3" get golem.level
    CWD="$H"
    expect "outside any repo" 0 "4" get golem.level
}

test_config_dir_is_the_repo() {
    fresh
    command mkdir "$H/.claude/.git"
    toml "$SYS" '[worktree]\ndir = "wt"\n'
    CWD="$H/.claude"
    expect "one file, read as system" 0 "wt" get worktree.dir
}
