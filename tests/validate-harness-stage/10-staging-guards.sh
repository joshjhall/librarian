# shellcheck shell=bash
# The stager refuses or tightens a hostile or pre-existing destination: links,
# a file or directory in the way, and loose or stricter modes.
#
# Harness-stage suite fragment (#1820), sourced by tests/validate-harness-stage.sh.

# A pre-existing symlink at the staging path is refused, not followed. `-d`
# follows links, so the "already existed, skip hardening" branch would otherwise
# stage the harness into whatever directory the link points at — and that file is
# then handed to the `Workflow` tool as a trusted scriptPath.
#
# Note this is a DIFFERENT case from test_symlinked_root_resolves: there the
# link is the stage ROOT the caller passed (legitimate — a worktree reached
# through a link), and resolving it is correct. Here the link is the staging
# directory the script itself creates, which it must own outright.
test_symlinked_staging_dir_refuses() {
    local dest elsewhere
    dest="$(new_tree)"
    elsewhere="$(new_tree)"
    [ -n "$dest" ] && [ -n "$elsewhere" ] || {
        skip_test "mktemp unavailable"
        return 0
    }

    command mkdir -p "$dest/.claude/tmp"
    command ln -s "$elsewhere" "$dest/.claude/tmp/harness" 2>/dev/null || {
        command rm -rf "$dest" "$elsewhere"
        skip_test "cannot create a symlink here"
        return 0
    }

    run_stager "$STAGER" stage orchestrate --dir "$dest"
    assert_equals "3" "$LAST_RC" "a symlinked staging directory exits 3"
    assert_contains "$LAST_OUT" "symlink" "the refusal says the path is a symlink"
    assert_not_contains "$LAST_OUT" "path=" "a refused stage emits no path="

    # The decisive assertion: nothing was written through the link.
    local leaked
    leaked="$(command find "$elsewhere" -name '*.workflow.js' 2>/dev/null || true)"
    assert_equals "" "$leaked" \
        "no harness is staged into the symlink's target directory"

    command rm -rf "$dest" "$elsewhere"
}

# The same refusal for a linked PARENT: `mkdir -p` follows it, so checking only
# the last component stages outside the tree (#1405).
test_symlinked_staging_parent_refuses() {
    local dest elsewhere part
    for part in .claude .claude/tmp; do
        dest="$(new_tree)"
        elsewhere="$(new_tree)"
        [ -n "$dest" ] && [ -n "$elsewhere" ] || {
            skip_test "mktemp unavailable"
            return 0
        }
        [ "$part" = .claude ] || command mkdir -p "$dest/.claude"
        command ln -s "$elsewhere" "$dest/$part" 2>/dev/null || {
            command rm -rf "$dest" "$elsewhere"
            skip_test "cannot create a symlink here"
            return 0
        }

        run_stager "$STAGER" stage orchestrate --dir "$dest"
        assert_equals "3" "$LAST_RC" "a symlinked $part exits 3"
        assert_contains "$LAST_OUT" "is a symlink: $dest/$part" "the refusal names $part"
        assert_equals "" "$(command ls -A "$elsewhere")" "nothing is created through $part"

        # Follow the refusal's advice: keep the link, pass a real directory.
        assert_contains "$LAST_OUT" "--dir" "the refusal for $part names --dir"
        command mkdir "$dest/sub"
        run_stager "$STAGER" stage orchestrate --dir "$dest/sub"
        assert_equals "0" "$LAST_RC" "staging into a real subdirectory exits 0 with $part linked"
        assert_contains "$(value_of path)" "$dest/sub/.claude/tmp/harness/" \
            "the harness is staged under the --dir directory"
        assert_equals "" "$(command ls -A "$elsewhere")" "--dir writes nothing through $part"
        command rm -rf "$dest" "$elsewhere"
    done
}

# The staged FILE's name can be a link too. `mv` onto a link to a directory moves
# into it, and the `chmod 600` then locks that directory (#1405). A plain
# directory squatting on the name is refused as well.
test_non_file_destination_refuses() {
    local dest elsewhere dst
    dest="$(new_tree)"
    elsewhere="$(new_tree)"
    [ -n "$dest" ] && [ -n "$elsewhere" ] || {
        skip_test "mktemp unavailable"
        return 0
    }
    dst="$dest/.claude/tmp/harness/orchestrate.workflow.js"
    command mkdir -p "$dest/.claude/tmp/harness"
    command chmod 755 "$elsewhere"
    command ln -s "$elsewhere" "$dst" 2>/dev/null || {
        command rm -rf "$dest" "$elsewhere"
        skip_test "cannot create a symlink here"
        return 0
    }

    run_stager "$STAGER" stage orchestrate --dir "$dest"
    assert_equals "3" "$LAST_RC" "a symlinked staged file exits 3"
    assert_contains "$LAST_OUT" "is a symlink or a directory: $dst" "the refusal names the file"
    assert_equals "drwxr-xr-x" "$(command ls -ld "$elsewhere" | command cut -c1-10)" \
        "the link target keeps its mode"
    assert_equals "" "$(command ls -A "$elsewhere")" "nothing is moved into the link target"

    command rm -f "$dst"
    command mkdir "$dst"
    run_stager "$STAGER" stage orchestrate --dir "$dest"
    assert_equals "3" "$LAST_RC" "a directory at the staged file's name exits 3"
    assert_equals "" "$(command ls -A "$dst")" "nothing is moved into that directory"

    # A link to a regular file: only the `-L` arm sees it, since `-d` is false.
    command rmdir "$dst"
    command printf 'mine\n' >"$elsewhere/file"
    command ln -s "$elsewhere/file" "$dst"
    run_stager "$STAGER" stage orchestrate --dir "$dest"
    assert_equals "3" "$LAST_RC" "a link to a regular file exits 3"
    assert_equals "mine" "$(command cat "$elsewhere/file")" "the linked file is untouched"
    command rm -rf "$dest" "$elsewhere"
}

# The re-check AFTER mkdir. A stub mkdir plays the racing process: it makes the
# directory, then swaps its parent for a link, so the first check has passed. The
# target's loose `harness` shows whether the chmod ran through the link.
test_link_planted_during_mkdir_refuses() {
    local dest elsewhere bin
    dest="$(new_tree)"
    elsewhere="$(new_tree)"
    bin="$(new_tree)"
    [ -n "$dest" ] && [ -n "$elsewhere" ] && [ -n "$bin" ] || {
        skip_test "mktemp unavailable"
        return 0
    }
    command mkdir "$elsewhere/harness"
    command chmod 755 "$elsewhere/harness"
    command cat >"$bin/mkdir" <<EOF_STUB
#!/bin/sh
PATH="\${PATH#*:}"
mkdir "\$@" || exit 1
mv "$dest/.claude/tmp" "$dest/.claude/tmp.real"
ln -s "$elsewhere" "$dest/.claude/tmp"
EOF_STUB
    command chmod +x "$bin/mkdir"

    # BASH_ENV: a profile that resets PATH would drop the stub.
    BASH_ENV='' PATH="$bin:$PATH" run_stager "$STAGER" stage orchestrate --dir "$dest"
    assert_equals "3" "$LAST_RC" "a link planted during mkdir exits 3"
    assert_contains "$LAST_OUT" "became a symlink during staging: $dest/.claude/tmp" \
        "the refusal comes from the re-check"
    assert_equals "drwxr-xr-x" "$(command ls -ld "$elsewhere/harness" | command cut -c1-10)" \
        "the chmod did not follow the link"
    assert_equals "" "$(command ls -A "$elsewhere/harness")" "nothing is staged through the link"
    command rm -rf "$dest" "$elsewhere" "$bin"
}

# A PRE-EXISTING but LOOSE staging directory must still be tightened. The first
# version of the hardening keyed on "did this run create the directory", which
# left a directory created by an older version of this script, an unrelated
# tool's `mkdir -p`, or a permissive first run loose for its entire lifetime —
# the hardening bypassed on exactly the directories that needed it.
#
# Its counterpart is test_stricter_dir_mode_is_left_alone below: together they
# pin that the condition is the MODE, not the provenance.
test_loose_preexisting_dir_is_tightened() {
    local dest
    dest="$(new_tree)"
    [ -n "$dest" ] || {
        skip_test "mktemp unavailable"
        return 0
    }

    command mkdir -p "$dest/.claude/tmp/harness"
    command chmod 777 "$dest/.claude/tmp/harness"

    run_stager "$STAGER" stage orchestrate --dir "$dest"
    assert_equals "0" "$LAST_RC" "staging into a loose pre-existing directory succeeds"

    local dirmode
    dirmode="$(command ls -ld "$dest/.claude/tmp/harness" | command cut -c1-10)"
    assert_equals "drwx------" "$dirmode" \
        "a pre-existing world-writable staging directory is tightened to 0700"

    command rm -rf "$dest"
}

# The other direction: a directory deliberately locked STRICTER than 0700 is left
# exactly as found. An unconditional chmod would re-grant write here and turn the
# refusal that test_copy_failure_refuses_loudly pins into a silent success.
test_stricter_dir_mode_is_left_alone() {
    local dest
    dest="$(new_tree)"
    [ -n "$dest" ] || {
        skip_test "mktemp unavailable"
        return 0
    }
    if [ "$(command id -u)" = "0" ]; then
        command rm -rf "$dest"
        skip_test "running as root — permission bits do not apply"
        return 0
    fi

    command mkdir -p "$dest/.claude/tmp/harness"
    command chmod 500 "$dest/.claude/tmp/harness"

    run_stager "$STAGER" stage orchestrate --dir "$dest"
    assert_equals "3" "$LAST_RC" "a 0500 staging directory still refuses (not re-granted)"

    local dirmode
    dirmode="$(command ls -ld "$dest/.claude/tmp/harness" | command cut -c1-10)"
    assert_equals "dr-x------" "$dirmode" \
        "a deliberately stricter mode is left exactly as found"

    command chmod 700 "$dest/.claude/tmp/harness" 2>/dev/null || true
    command rm -rf "$dest"
}

# A regular FILE squatting on the staging path. Not a symlink and not a
# directory, so neither the `-L` guard nor the `-d` check catches it: `mkdir -p`
# fails with EEXIST-not-a-directory. The requirement is only that it refuse
# loudly rather than proceed, which is what this pins.
test_regular_file_at_staging_path_refuses() {
    local dest
    dest="$(new_tree)"
    [ -n "$dest" ] || {
        skip_test "mktemp unavailable"
        return 0
    }

    command mkdir -p "$dest/.claude/tmp"
    command printf 'not a directory\n' >"$dest/.claude/tmp/harness"

    run_stager "$STAGER" stage orchestrate --dir "$dest"
    assert_equals "3" "$LAST_RC" "a regular file at the staging path exits 3"
    assert_not_contains "$LAST_OUT" "path=" "a refused stage emits no path="

    command rm -rf "$dest"
}
