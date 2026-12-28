#!/usr/bin/env bash
# librarian.toml loader gate (#1384): plugins/workflow/scripts/librarian-config.{py,sh}.
#
# Each case states its expected output and exit code, and is run on BOTH runtimes.
# That is content first and parity as a consequence: two runtimes sharing a defect
# agree with each other (see validate-python-ports.sh). Function-level Python cases
# are in tests/python/test_librarian_config.py.
#
# The bash fallback may refuse TOML that python reads. It may never read a file
# differently, so the subset cases pin python's answer beside bash's exit 4.
#
# The python half is skipped, not failed, without python3 >= 3.11. Pure bash +
# coreutils; no network. bash-3.2 / BSD clean.

set -euo pipefail

SCRIPT_DIR="$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)"
REPO_ROOT="$(cd "$SCRIPT_DIR/.." && pwd)"

# shellcheck source=tests/lib/harness.sh
source "$SCRIPT_DIR/lib/harness.sh"

SCRIPTS="$REPO_ROOT/plugins/workflow/scripts"
LOADER="$SCRIPTS/librarian-config.sh"
REGISTRY="$SCRIPTS/librarian-config.keys.tsv"
DOC="$REPO_ROOT/plugins/workflow/docs/librarian-config.md"
REAL_BASH="$(command -v bash)"
TAB=$'\t'

RUNTIMES="bash"
if command -v python3 >/dev/null 2>&1 &&
    python3 -c 'import sys; sys.exit(0 if sys.version_info >= (3, 11) else 1)' 2>/dev/null; then
    RUNTIMES="bash python"
fi

WORK="$(command mktemp -d)"
WORK="$(cd "$WORK" && command pwd -P)"
trap 'command chmod -R u+rwx "${WORK:?}" 2>/dev/null; command rm -rf "${WORK:?}"' EXIT

test_suite "librarian.toml loader (#1384)"

# fresh — a new empty home and empty repo; every case starts from one.
CASE_N=0
fresh() {
    CASE_N=$((CASE_N + 1))
    H="$WORK/$CASE_N/home"
    R="$WORK/$CASE_N/repo"
    command mkdir -p "$H/.claude" "$R/.git" "$R/sub/dir"
    SYS="$H/.claude/librarian.toml"
    REPO="$R/librarian.toml"
    CWD="$R"
    ENVS=("HOME=$H")
}

# toml FILE BODY — write a file with a valid schema_version and BODY after it.
toml() { command printf 'schema_version = 1\n%b' "$2" >"$1"; }

# load RUNTIME ARGS… — sets OUT, ERR and RC. The environment holds only PATH and
# ENVS: the caller may itself be a golem with GOLEM_* exported.
load() {
    local force=1
    [ "$1" = bash ] || force=0
    shift
    RC=0
    OUT="$(cd "$CWD" && command env -i "PATH=$PATH" "PATTERNS_FORCE_BASH=$force" "${ENVS[@]}" \
        "$REAL_BASH" "$LOADER" "$@" 2>"$WORK/err")" || RC=$?
    ERR="$(command cat "$WORK/err")"
}

# expect LABEL RC OUT ARGS… — the same answer from every runtime.
expect() {
    local label="$1" rc="$2" out="$3" rt
    shift 3
    for rt in $RUNTIMES; do
        load "$rt" "$@"
        assert_equals "$out" "$OUT" "$rt: $label: output"
        assert_exit "$rc" "$RC" "$rt: $label: exit code"
    done
}

# refuses LABEL TEXT [KEY] — exit 4, empty stdout, and TEXT on stderr.
refuses() {
    local rt
    for rt in $RUNTIMES; do
        load "$rt" get "${3:-golem.level}"
        assert_exit 4 "$RC" "$rt: $1: exit code"
        assert_equals "" "$OUT" "$rt: $1: prints no value"
        assert_contains "$ERR" "$2" "$rt: $1: says why"
    done
}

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
    fresh
    toml "$SYS" "[worktree]\ndir = 'wt'\nlocal_files = ['a b', 'c\"d', 'e\\\\f&']\n"
    toml "$REPO" '[branch]\nprefix = "issue/"\n'
    ENVS=("HOME=$H" "GOLEM_BASE_REF=origin/dev")
    expect "every key with its source" 0 "worktree.dir${TAB}wt${TAB}system
worktree.local_files${TAB}[\"a b\", \"c\\\"d\", \"e\\\\f&\"]${TAB}system
golem.model${TAB}-${TAB}unset
golem.level${TAB}4${TAB}default
branch.prefix${TAB}issue/${TAB}repo
branch.base_ref${TAB}origin/dev${TAB}env
repo.trusted_roots${TAB}-${TAB}unset" list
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

# --- ownership (#1783) ---------------------------------------------------------
# Without root nothing here can be chowned, so stubs change who is asking (both
# runtimes) or who `ls` says the owner is (bash; pytest covers python).

# as_another_user — put `id` and `python3` stubs on PATH that report another uid.
as_another_user() {
    local stub="$WORK/other-user" real
    if [ ! -d "$stub" ]; then
        command mkdir "$stub"
        command printf '#!/usr/bin/env sh\necho 99999\n' >"$stub/id"
        command chmod +x "$stub/id"
        if real="$(command -v python3)"; then
            command cat >"$stub/run.py" <<'EOF'
import os, runpy, sys
os.geteuid = lambda: 99999
sys.argv = sys.argv[1:]
runpy.run_path(sys.argv[0], run_name="__main__")
EOF
            command printf '#!/usr/bin/env sh\n[ "$2" = -c ] && exec "%s" "$@"\nshift\nexec "%s" -I "%s" "$@"\n' \
                "$real" "$real" "$stub/run.py" >"$stub/python3"
            command chmod +x "$stub/python3"
        fi
    fi
    ENVS=("HOME=$H" "PATH=$stub:$PATH")
}

test_foreign_repo_file() {
    local bad_entry
    fresh
    as_another_user
    expect "no repo file: nothing to refuse" 0 "4" get golem.level
    toml "$REPO" '[golem]\nlevel = 2\n'
    refuses "another user's repo" "$R/.git: is owned by another user"
    refuses "the message names the opt-in and its risk" "if you trust everyone who can write to $R, add it to repo.trusted_roots"
    command printf 'not toml' >"$REPO"
    refuses "refused before it is parsed" "is owned by another user"

    toml "$REPO" '[golem]\nlevel = 2\n'
    toml "$SYS" "[repo]\ntrusted_roots = ['$R']\n"
    expect "trusted by its own path" 0 "2" get golem.level
    toml "$SYS" "[repo]\ntrusted_roots = ['/nowhere', '${R%/*}//']\n"
    expect "trusted by a parent, second in the list" 0 "2" get golem.level
    toml "$SYS" "[repo]\ntrusted_roots = ['/']\n"
    expect "/ trusts everything" 0 "2" get golem.level
    # The last two would cover the repo only as a glob.
    for bad_entry in "${R%o}" "$R/sub" "$H" "${R%/*}/*" "${R%o}?"; do
        toml "$SYS" "[repo]\ntrusted_roots = ['$bad_entry']\n"
        refuses "$bad_entry does not cover the repo" "is owned by another user"
    done
    command rm "$SYS"
    ENVS=("${ENVS[@]}" "LIBRARIAN_TRUSTED_ROOTS=/nowhere $R")
    expect "trusted through the environment" 0 "2" get golem.level
    # The variable replaces the file's list, so it can also narrow it.
    toml "$SYS" "[repo]\ntrusted_roots = ['$R']\n"
    as_another_user
    ENVS=("${ENVS[@]}" "LIBRARIAN_TRUSTED_ROOTS=/nowhere")
    refuses "the environment replaces the file's list" "is owned by another user"
    as_another_user
    ENVS=("${ENVS[@]}" "LIBRARIAN_TRUSTED_ROOTS=")
    expect "an empty variable leaves the file's list" 0 "2" get golem.level
}

# Whoever owns the checkout also chose its name, which the refusal prints.
test_hostile_directory_name() {
    local rt dir
    fresh
    as_another_user
    # ESC, newline and DEL; U+009B, 061C, 200E, 200F, 2028-202E, 2066-2069; then
    # U+00AD, 180E, 200B, 2060, FEFF, FFF9, 1BCA0, 1D173 and E0041.
    dir="$R/"$'a\033[31m\n\177b\302\233\330\234\342\200\216\342\200\217'
    dir="$dir"$'\342\200\250\342\200\251\342\200\252\342\200\253\342\200\254\342\200\255\342\200\256'
    dir="$dir"$'\342\201\246\342\201\247\342\201\250\342\201\251'
    dir="$dir"$'\302\255\341\240\216\342\200\213\342\201\240\357\273\277\357\277\271'
    dir="$dir"$'\360\233\262\240\360\235\205\263\363\240\201\201c'
    command mkdir "$dir" "$dir/.git"
    toml "$dir/librarian.toml" ''
    CWD="$dir"
    for rt in $RUNTIMES; do
        load "$rt" get golem.level
        assert_exit 4 "$RC" "$rt: hostile name: exit code"
        assert_equals "librarian-config: $R/a?[31m??b????????????????????????c/.git: is owned by another user" \
            "${ERR%%, so *}" "$rt: hostile name: control characters are replaced"
        assert_equals "${ERR//[[:cntrl:]]/}" "$ERR" "$rt: hostile name: one plain line"
    done
}

# A lone byte 80-9F drives an 8-bit terminal. Python escapes it, bash writes `?`.
test_non_utf8_directory_name() {
    local rt name
    fresh
    as_another_user
    for name in $'\303\251' $'a\23331m' $'a\365\233\200\200'; do
        # macOS refuses to create a name that is not UTF-8.
        command mkdir "$R/$name" "$R/$name/.git" 2>/dev/null || continue
        toml "$R/$name/librarian.toml" ''
        CWD="$R/$name"
        for rt in $RUNTIMES; do
            load "$rt" get golem.level
            assert_exit 4 "$RC" "$rt: non-ASCII name: exit code"
            if [ "$name" = $'\303\251' ]; then
                assert_equals "librarian-config: $R/$name/.git: is owned by another user" \
                    "${ERR%%, so *}" "$rt: a UTF-8 name is printed as it is"
            else
                assert_equals "" "$(command printf '%s' "$ERR" | LC_ALL=C command tr -d '\040-\176')" \
                    "$rt: a name that is not UTF-8: no raw byte is printed"
            fi
        done
    done
}

# The host's own file is not a repo's, so nobody else's ownership matters.
test_foreign_config_dir_is_the_repo() {
    fresh
    as_another_user
    command mkdir "$H/.claude/.git"
    toml "$SYS" '[golem]\nlevel = 2\n'
    CWD="$H/.claude"
    expect "a foreign config dir that is a repo" 0 "2" get golem.level
}

test_trusted_roots_values() {
    local list
    fresh
    toml "$SYS" '[repo]\ntrusted_roots = ["/ok", "rel"]\n'
    refuses "a relative entry" "rel is not an absolute path"
    for list in '""' '"", "/ok"' '"/ok", ""'; do
        toml "$SYS" "[repo]\ntrusted_roots = [$list]\n"
        refuses "an empty entry in [$list]" "item: is empty"
    done
    command rm "$SYS"
    ENVS=("HOME=$H" "LIBRARIAN_TRUSTED_ROOTS=.")
    refuses "a relative entry in the environment" "is not an absolute path"
    ENVS=("HOME=$H")
    bad "a repo cannot trust itself" "repo.trusted_roots belongs in the system-level file" '[repo]\ntrusted_roots = ["/"]\n'
}

test_each_path_is_checked() {
    local stub="$WORK/ls-stub" name real
    real="$(command -v ls)"
    fresh
    command mkdir "$stub"
    toml "$REPO" '[golem]\nlevel = 2\n'
    ENVS=("HOME=$H" "PATH=$stub:$PATH")
    for name in .git librarian.toml; do
        command printf '#!/usr/bin/env sh\ncase "$*" in -ldn*"/%s") echo "-rw-r--r-- 1 99999 0 0 x" ;; *) exec "%s" "$@" ;; esac\n' \
            "$name" "$real" >"$stub/ls"
        command chmod +x "$stub/ls"
        load bash get golem.level
        assert_exit 4 "$RC" "bash: only $name is foreign"
        assert_contains "$ERR" "$R/$name: is owned by another user" "bash: $name is named"
    done
}

# An owner that cannot be read must not count as ours.
test_owner_lookup_fails() {
    local stub="$WORK/broken-lookup" real body
    real="$(command -v ls)"
    fresh
    command mkdir "$stub"
    toml "$REPO" '[golem]\nlevel = 2\n'
    ENVS=("HOME=$H" "PATH=$stub:$PATH")
    for body in 'exit 1' 'exit 0'; do
        command printf '#!/usr/bin/env sh\n%s\n' "$body" >"$stub/id"
        command chmod +x "$stub/id"
        load bash get golem.level
        assert_exit 4 "$RC" "bash: id: $body"
        assert_equals "" "$OUT" "bash: id: $body: prints no value"
        assert_contains "$ERR" "cannot read the current user id" "bash: id: $body: says why"
    done
    command rm "$stub/id"
    command printf '#!/usr/bin/env sh\ncase "$1" in -ldn) exit 1 ;; esac\nexec "%s" "$@"\n' "$real" >"$stub/ls"
    command chmod +x "$stub/ls"
    load bash get golem.level
    assert_exit 4 "$RC" "bash: ls fails"
    assert_equals "" "$OUT" "bash: ls fails: prints no value"
    assert_contains "$ERR" "cannot read its owner" "bash: ls fails: says why"
}

# The link's owner counts: following it would let a planted link borrow a
# target's owner. Shown from the other side, with our link to root's directory.
test_symlink_owner() {
    if [ "$(command id -u)" = 0 ]; then
        skip_test "root owns both the link and its target"
        return 0
    fi
    fresh
    command rmdir "$R/.git"
    command ln -s / "$R/.git"
    toml "$REPO" '[golem]\nlevel = 2\n'
    expect "our own link to a root-owned directory" 0 "2" get golem.level
}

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

# bad LABEL TEXT BODY — BODY after a valid schema_version, in the repo file.
bad() {
    toml "$REPO" "$3"
    refuses "$1" "$2"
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

# octal CODEPOINT — sets C to its UTF-8 bytes, as `printf %b` escapes.
octal() {
    local n=$(($1))
    if [ "$n" -lt 2048 ]; then
        set -- $((192 + n / 64))
    elif [ "$n" -lt 65536 ]; then
        set -- $((224 + n / 4096)) $((128 + n / 64 % 64))
    else
        set -- $((240 + n / 262144)) $((128 + n / 4096 % 64)) $((128 + n / 64 % 64))
    fi
    C="$(command printf '\\0%o' "$@" $((128 + n % 64)))"
}

# Both ends of every refused range, and the nearest characters that are allowed.
# test_hidden_set_matches_python covers the characters between them.
test_hidden_characters() {
    local c C
    fresh
    octal 0xE0041
    assert_equals '\0363\0240\0201\0201' "$C" "the encoder is right"
    for c in 0x80 0x9F 0xAD 0x61C 0x180E 0x200B 0x200F 0x2028 0x202E 0x2060 0x2064 \
        0x2066 0x206F 0xFEFF 0xFFF9 0xFFFB 0x1BCA0 0x1BCA3 0x1D173 0x1D17A 0xE0000 0xE007F; do
        octal "$c"
        bad "hidden character $c" "control or invisible character" "[golem]\nmodel = \"a${C}b\"\n"
    done
    # The last three are Cf, but they draw or arrange text.
    for c in 0xA0 0xAC 0xAE 0x61B 0x61D 0x180D 0x180F 0x200A 0x2010 0x2027 0x202F 0x205F \
        0x2065 0x2070 0xFEFE 0xFF00 0xFFF8 0xFFFC 0x1BC9F 0x1BCA4 0x1D172 0x1D17B \
        0xDFFFF 0xE0080 0xE0100 0x600 0x110BD 0x13430; do
        octal "$c"
        toml "$REPO" "[golem]\nmodel = \"a${C}b\"\n"
        expect "allowed character $c" 0 "$(command printf 'a%bb' "$C")" get golem.model
    done
}

# HIDDEN against python's CONTROL_RE over every code point from U+0080 up: bash
# spells each byte, so a set changed in one runtime only must fail here.
test_hidden_set_matches_python() {
    local src line pat hit refused=0 missed="" extra=""
    case "$RUNTIMES" in
        *python*) ;;
        *)
            skip_test "python3 >= 3.11 is not available"
            return
            ;;
    esac
    src="$(command sed -n '/^C1=/,/^)/p' "$LOADER")"
    assert_contains "$src" "HIDDEN=(" "the set was found in the script"
    # shellcheck disable=SC2034  # the evaluated source sets and reads them
    local C1 CONT HIDDEN LC_ALL=C
    eval "$src"
    # "R <char>" for each refused character, then "K <128 characters>" for the rest.
    python3 -I -B - "$SCRIPTS/librarian-config.py" >"$WORK/chars" <<'EOF'
import importlib.util, sys
spec = importlib.util.spec_from_file_location("lc", sys.argv[1])
lc = sys.modules["lc"] = importlib.util.module_from_spec(spec)
spec.loader.exec_module(lc)
points = [n for n in range(0x80, 0x110000) if not 0xD800 <= n < 0xE000]
kept = [chr(n) for n in points if not lc.has_control(chr(n))]
lines = [f"R {chr(n)}" for n in points if lc.has_control(chr(n))]
lines += ["K " + "".join(kept[i : i + 128]) for i in range(0, len(kept), 128)]
sys.stdout.buffer.write("".join(f"{line}\n" for line in lines).encode())
EOF
    while IFS= read -r line; do
        hit=0
        for pat in "${HIDDEN[@]}"; do
            # shellcheck disable=SC2254  # the pattern is a glob
            case "$line" in *$pat*)
                hit=1
                break
                ;;
            esac
        done
        case "$hit:$line" in
            1:R*) refused=$((refused + 1)) ;;
            0:R*) missed="$missed $(command printf '%s' "${line#R }" | command od -An -to1)" ;;
            1:K*) extra="$extra $pat" ;;
        esac
    done <"$WORK/chars"
    assert_equals "" "$missed" "bash refuses each character python refuses"
    assert_equals "" "$(command printf '%s' "$extra" | command od -An -to1)" "bash refuses no other character"
    assert_true "[ $refused -gt 150 ]" "the comparison was not empty: $refused"
}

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
        for args in "" "get" "get a b" "list x" "frob" "get no.such"; do
            # shellcheck disable=SC2086  # each case is a word list
            load "$rt" $args
            assert_exit 2 "$RC" "$rt: '$args' is a usage error"
            assert_contains "$ERR" "Usage:" "$rt: '$args' prints usage"
        done
        load "$rt" get $'a\033[2J'
        assert_exit 2 "$RC" "$rt: a key with an escape byte"
        assert_contains "$ERR" "no such key: a?[2J" "$rt: the escape byte is not echoed"
        # U+200B and U+202E.
        load "$rt" get $'a\342\200\213\342\200\256b'
        assert_exit 2 "$RC" "$rt: a key with invisible characters"
        assert_contains "$ERR" "no such key: a??b" "$rt: the invisible characters are not echoed"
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
    command rm "$REPO"
    outside "multi-line array" "$SYS" '[worktree]\nlocal_files = [\n  "a",\n]\n' "a" worktree.local_files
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
    command cp "$LOADER" "$SCRIPTS/librarian-config.py" "$REGISTRY" "$R/tool/"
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
    command cp "$SCRIPTS/librarian-config.sh" "$SCRIPTS/librarian-config.py" "$WORK/broken/"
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

# --- one source of truth --------------------------------------------------------

# rows — the registry as `key|type|scope|env|default`.
rows() {
    command awk -F '\t' '/^#/ { next } { print $1 "|" $2 "|" $3 "|" $4 "|" ($5 == "-" ? "none" : $5) }' "$REGISTRY"
}

test_doc_matches_registry() {
    local doc
    doc="$(command sed -n '/^## Keys/,/^## Precedence/p' "$DOC" |
        command awk -F ' [|] ' '/^[|] `/ { gsub(/`/, ""); sub(/^[|] /, ""); sub(/ [|]$/, ""); print $1 "|" $2 "|" $3 "|" $4 "|" $5 }')"
    assert_not_empty "$doc" "the doc's key table was found"
    assert_equals "$(rows)" "$doc" "docs/librarian-config.md lists exactly the registry's keys"
}

test_defaults_match_config_sh() {
    local key env default got n=0
    while IFS='|' read -r key _ _ env default; do
        # Read by the loader alone; config.sh has no such setting.
        [ "$key" != repo.trusted_roots ] || continue
        n=$((n + 1))
        [ "$default" != none ] || default=""
        # shellcheck disable=SC2016  # expanded by the child shell
        got="$(command env -i "PATH=$PATH" "$REAL_BASH" -c '. "$1"; printf %s "${!2-UNDEFINED}"' _ "$SCRIPTS/config.sh" "$env")"
        assert_equals "$default" "$got" "$key defaults to config.sh's $env"
    done <<<"$(rows)"
    assert_true "[ $n -ge 6 ]" "the registry was not empty"
}

run_test test_defaults "defaults, and exit 3 for a key without one"
run_test test_precedence "env > repo > system > default"
run_test test_repo_may_only_lower_the_level "golem.level: the repo may only lower it (#1782)"
run_test test_list_command "list prints key, value and source"
run_test test_list_command_refuses "list prints no rows from a bad config"
run_test test_lists "list values"
run_test test_subset_spellings "every spelling in the bash subset"
run_test test_config_dir "system file location"
run_test test_repo_root "repo root lookup"
run_test test_config_dir_is_the_repo "a config dir that is a repo"
run_test test_foreign_repo_file "a repo file owned by another user (#1783)"
run_test test_hostile_directory_name "a hostile directory name in the refusal"
run_test test_non_utf8_directory_name "a directory name that is not UTF-8"
run_test test_foreign_config_dir_is_the_repo "a config dir that is another user's repo"
run_test test_trusted_roots_values "repo.trusted_roots values"
run_test test_each_path_is_checked "both .git and librarian.toml are checked"
run_test test_owner_lookup_fails "an owner that cannot be read"
run_test test_symlink_owner "a symlink's own owner counts"
run_test test_unreadable_files "an unreadable file is not 'all defaults'"
run_test test_permission_denied "permission errors"
run_test test_malformed "malformed files"
run_test test_schema_version "schema_version"
run_test test_unknown_misplaced_and_mistyped "unknown, misplaced and mistyped keys"
run_test test_bad_env "invalid environment overrides"
run_test test_unusual_env "blank and non-UTF-8 environment values"
run_test test_hidden_characters "Control, line-separator and invisible characters"
run_test test_hidden_set_matches_python "The bash set is the python set"
run_test test_removed_directory "a removed current directory"
run_test test_usage "usage errors"
run_test test_outside_the_subset "bash refuses what it cannot parse"
run_test test_falls_back_without_python "falls back to bash unforced"
run_test test_missing_iconv "a host without iconv"
run_test test_non_utf8_locale "a non-UTF-8 locale"
run_test test_cdpath "an exported CDPATH"
run_test test_checkout_code_does_not_run "a checkout's sitecustomize.py"
run_test test_broken_registry "a broken key registry"
run_test test_doc_matches_registry "the documented schema is the registry"
run_test test_defaults_match_config_sh "defaults agree with config.sh"
if [ "$RUNTIMES" = bash ]; then
    skip_test "python3 >= 3.11 not available: python half not run"
fi

generate_report
