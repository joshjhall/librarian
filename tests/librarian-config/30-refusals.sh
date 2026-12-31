# shellcheck shell=bash
# Files and environment values the loader refuses. Sourced by tests/validate-librarian-config.sh.

# shellcheck disable=SC2034  # ENVS and CWD are read by load() in the sandbox

# --- fail loud ----------------------------------------------------------------

test_unreadable_files() {
    local f
    for f in SYS REPO; do
        fresh
        command mkdir "${!f}"
        refuses "$f is a directory" "is not a regular file"
        fresh
        command ln -s "$WORK/nowhere" "${!f}"
        refuses "$f is a dangling symlink" "librarian.toml"
    done
    fresh
    toml "$R/.librarian.toml" ''
    refuses "hidden spelling" "rename it to librarian.toml"
    fresh
    command rmdir "$H/.claude"
    : >"$H/.claude"
    refuses "config dir is a file" "cannot tell whether it exists"
}

test_permission_denied() {
    if [ "$(command id -u)" = 0 ]; then
        skip_test "root ignores file modes"
        return 0
    fi
    fresh
    toml "$SYS" ''
    command chmod 000 "$SYS"
    refuses "unreadable file" "cannot read"
    fresh
    toml "$SYS" ''
    command chmod 600 "$H/.claude"
    refuses "unsearchable directory" "cannot tell whether it exists"
}

test_malformed() {
    fresh
    bad "unterminated string" "malformed" '[golem]\nmodel = "x\n'
    bad "junk line" "malformed" 'hello\n'
    bad "text after a value" "malformed" '[golem]\nlevel = 2 3\n'
    bad "text after a header" "malformed" '[golem] x\n'
    bad "bare word" "malformed" '[golem]\nmodel = opus\n'
    bad "double comma" "malformed" '[golem]\nmodel = ["a",,]\n'
    bad "missing comma" "malformed" '[golem]\nmodel = ["a" "b"]\n'
    bad "leading zero" "malformed" '[golem]\nlevel = 02\n'
    bad "duplicate key" "librarian.toml" '[golem]\nlevel = 2\nlevel = 3\n'
    bad "duplicate table" "librarian.toml" '[golem]\nlevel = 2\n[golem]\n'
    bad "NUL byte" "librarian.toml" '[golem]\nmodel = "a\0000b"\n'
    bad "escape byte in a comment" "librarian.toml" '# \0033[2J\n'
    bad "DEL in a string" "librarian.toml" '[golem]\nmodel = "a\0177b"\n'
    bad "invalid UTF-8" "librarian.toml" '# \0377\n'
    # glibc's iconv accepts all four of these.
    bad "above U+10FFFF" "librarian.toml" '# \0364\0220\0200\0200\n'
    bad "above U+10FFFF, last pair" "librarian.toml" '# \0364\0277\0200\0200\n'
    bad "lead byte F5" "librarian.toml" '# \0365\0200\0200\0200\n'
    bad "five-byte sequence" "librarian.toml" '# \0370\0210\0200\0200\0200\n'
}

test_schema_version() {
    fresh
    : >"$REPO"
    refuses "empty file" "schema_version is missing"
    command printf 'schema_version = 2\n' >"$REPO"
    refuses "newer version" "newer librarian"
    command printf 'schema_version = 18446744073709551617\n' >"$REPO"
    refuses "past 64 bits" "newer librarian"
    command printf 'schema_version = -1\n' >"$REPO"
    refuses "negative" "schema_version must be 1"
    command printf 'schema_version = 0\n' >"$REPO"
    refuses "zero" "schema_version must be 1"
    command printf 'schema_version = "1"\n' >"$REPO"
    refuses "string" "schema_version must be 1"
}

test_unknown_misplaced_and_mistyped() {
    fresh
    bad "typo in a key" "unknown key: golem.lvl" '[golem]\nlvl = 2\n'
    bad "typo in an empty table" "unknown key or table: golme" '[golme]\n'
    bad "top-level key" "unknown key" 'level = 2\n'
    bad "system key in the repo file" "worktree.dir belongs in the system-level file" '[worktree]\ndir = "x"\n'
    bad "string for an int" "golem.level: must be" '[golem]\nlevel = "2"\n'
    bad "int for a string" "golem.model: must be" '[golem]\nmodel = 2\n'
    bad "list for a string" "golem.model: must be" '[golem]\nmodel = ["x"]\n'
    bad "bool for an int" "golem.level: must be" '[golem]\nlevel = true\n'
    bad "string for a bool" "ci_wait.allow_unverified_required: must be" '[ci_wait]\nallow_unverified_required = "true"\n'
    bad "int for a bool" "ci_wait.allow_unverified_required: must be" '[ci_wait]\nallow_unverified_required = 1\n'
    bad "capital True" "malformed" '[ci_wait]\nallow_unverified_required = True\n'
    bad "text after a bool" "malformed" '[ci_wait]\nallow_unverified_required = trueish\n'
    bad "unknown enum value" "identity.golem: must be one of operator, separate" '[identity]\ngolem = "bot"\n'
    bad "two enum values" "identity.golem: must be one of" '[identity]\ngolem = "operator,separate"\n'
    bad "empty enum" "identity.golem: must be one of" '[identity]\ngolem = ""\n'
    bad "bool for an enum" "identity.golem: must be" '[identity]\ngolem = true\n'
    bad "below range" "from 1 to 4" '[golem]\nlevel = 0\n'
    bad "above range" "from 1 to 4" '[golem]\nlevel = 5\n'
    bad "past 64 bits" "from 1 to 4" '[golem]\nlevel = 18446744073709551618\n'
    bad "empty string" "is empty" '[golem]\nmodel = ""\n'
    bad "tab in a string" "control or invisible character" '[golem]\nmodel = "a\tb"\n'
    # Whichever key was asked for, and whatever env supplies.
    ENVS=("HOME=$H" "GOLEM_LEVEL=3")
    bad "env does not excuse a bad file" "unknown key" '[golem]\nlvl = 2\n'
    command rm "$REPO"
    toml "$SYS" '[branch]\nprefix = "x"\n'
    refuses "repo key in the system file" "branch.prefix belongs in the repo-level file"
    toml "$SYS" '[worktree]\nlocal_files = ["a", ""]\n'
    refuses "empty list item" "is empty"
}

test_bad_env() {
    local v
    fresh
    for v in high 0 5 03 " 3" 99999999999999999999; do
        ENVS=("HOME=$H" "GOLEM_LEVEL=$v")
        refuses "GOLEM_LEVEL='$v'" "GOLEM_LEVEL"
    done
    ENVS=("HOME=$H" "GOLEM_MODEL=a${TAB}b")
    refuses "control or invisible character" "GOLEM_MODEL" golem.model
    ENVS=("HOME=$H" "GOLEM_MODEL=a"$'\177'"b")
    refuses "DEL" "control or invisible character" golem.model
    ENVS=("HOME=$H" "GOLEM_WORKTREE_LOCAL_FILES=ok a"$'\001'"b")
    refuses "control character in a list item" "GOLEM_WORKTREE_LOCAL_FILES" worktree.local_files
}

test_unusual_env() {
    fresh
    ENVS=("HOME=$H" "GOLEM_WORKTREE_LOCAL_FILES= ")
    expect "a blank list is empty, not defaulted" 0 "" get worktree.local_files
    ENVS=("HOME=$H" "GOLEM_WORKTREE_DIR=a"$'\377'"b")
    expect "a non-UTF-8 value round-trips" 0 "a"$'\377'"b" get worktree.dir
}
