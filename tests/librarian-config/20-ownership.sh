# shellcheck shell=bash
# Who owns the repo's files, and repo.trusted_roots (#1783). Sourced by tests/validate-librarian-config.sh.

# shellcheck disable=SC2034  # ENVS and CWD are read by load() in the sandbox

# --- ownership (#1783) ---------------------------------------------------------
# Without root nothing here can be chowned, so stubs change who is asking (both
# runtimes) or who `ls` says the owner is (bash; pytest covers python).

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
