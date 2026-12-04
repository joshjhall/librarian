# shellcheck shell=bash
# golem-launch.sh — `plugin-dir` read-access check (#1281): is the plugin's
# STABLE install root in permissions.additionalDirectories, and is a decline
# remembered? Exercises plugin-dir-access.sh through golem-launch.sh.
#
# Sourced by tests/validate-golem-scripts.sh, which defines the path consts
# (SCRIPTS / LAUNCH / REAL_BASH / GIT_SCRUB) and sources tests/lib/golem-sandbox.sh
# (new_sandbox) BEFORE this file. This fragment only DEFINES test functions; the
# entry point dispatches them.
#
# Each case copies the scripts dir into a fabricated install shape the fixture
# controls — never the real host's install.

# _pda_tree — a fresh directory outside every sandbox repo, printed physically
# (`pwd -P`), since the helper reports physical roots.
_pda_tree() {
    local d
    d="$(command mktemp -d "$WORKDIR/pda.XXXXXX")" || return 1
    (cd "$d" && command pwd -P)
}

# _pda_install <plugin_root> — copy the real scripts dir under <plugin_root>.
_pda_install() {
    command mkdir -p "$1"
    command cp -R "$SCRIPTS" "$1/scripts"
}

# _pda_cache_install <tree> — a cache-shaped install
# <tree>/.claude/plugins/cache/librarian/workflow/9.9.9; prints its launcher.
_pda_cache_install() {
    local pr="$1/.claude/plugins/cache/librarian/workflow/9.9.9"
    _pda_install "$pr"
    command printf '%s\n' "$pr/scripts/golem-launch.sh"
}

# _pda_dir_install <tree> — a directory marketplace source at <tree>/mkt
# (holding .claude-plugin/marketplace.json); prints its launcher.
_pda_dir_install() {
    command mkdir -p "$1/mkt/.claude-plugin"
    command printf '{}\n' >"$1/mkt/.claude-plugin/marketplace.json"
    _pda_install "$1/mkt/plugins/workflow"
    command printf '%s\n' "$1/mkt/plugins/workflow/scripts/golem-launch.sh"
}

# _pda_run <sb> <launcher> [VAR=val ...] -- <args...> — run the launcher from the
# sandbox repo with a sandbox HOME, sandbox settings, and a sandbox decline
# record. Sets RUN_OUT (stdout), RUN_ERR (stderr) and RUN_RC.
_pda_run() {
    local sb="$1" launcher="$2" extra=()
    shift 2
    while [ "$#" -gt 0 ] && [ "$1" != "--" ]; do
        extra+=("$1")
        shift
    done
    [ "${1:-}" = "--" ] && shift
    RUN_RC=0
    RUN_OUT="$(cd "$sb" &&
        /usr/bin/env "${GIT_SCRUB[@]/#/-u}" \
            HOME="$sb" GOLEM_WORKTREE_DIR=.worktrees \
            GOLEM_PLUGIN_PROBE="$sb/no-plugin-probe" \
            CLAUDE_PROJECT_SETTINGS=proj-settings.json \
            CLAUDE_GLOBAL_SETTINGS="$sb/global-settings.json" \
            GOLEM_PLUGIN_DIR_DECLINES="$sb/declined" \
            ${extra[@]+"${extra[@]}"} \
            "$REAL_BASH" "$launcher" "$@" 2>"$sb/stderr.log")" || RUN_RC=$?
    RUN_ERR="$(command cat "$sb/stderr.log" 2>/dev/null)"
}

# _pda_settings <file> <entry...> — a settings file whose additionalDirectories
# lists exactly the given entries (none → an empty `{}`).
_pda_settings() {
    local file="$1" body="" e
    shift
    if [ "$#" -eq 0 ]; then
        command printf '{}\n' >"$file"
        return 0
    fi
    for e in "$@"; do body="${body:+$body, }\"$e\""; done
    command printf '{ "permissions": { "additionalDirectories": [%s] } }\n' "$body" >"$file"
}

_pda_need_jq() {
    command -v jq >/dev/null 2>&1 && return 0
    skip_test "jq not available (the covered/missing/declined paths need it)"
    return 1
}

# A cache install resolves to its STABLE parent …/cache/librarian — never the
# <version> folder, which stops matching after `claude plugin update`.
test_plugin_dir_cache_root_is_stable_parent() {
    _pda_need_jq || return 0
    local sb tree launcher
    new_sandbox sb
    tree="$(_pda_tree)"
    launcher="$(_pda_cache_install "$tree")"
    _pda_settings "$sb/proj-settings.json"
    _pda_settings "$sb/global-settings.json"
    _pda_run "$sb" "$launcher" -- plugin-dir
    assert_contains "$RUN_OUT" "plugin_dir_root=$tree/.claude/plugins/cache/librarian" \
        "the root is the marketplace dir under the cache"
    assert_not_contains "$RUN_OUT" "9.9.9" "the recommended root never names the version folder"
    assert_contains "$RUN_OUT" "plugin_dir_status=missing" "an uncovered root is missing"
}

# A directory marketplace source resolves to the dir holding marketplace.json.
test_plugin_dir_directory_source_root() {
    _pda_need_jq || return 0
    local sb tree launcher
    new_sandbox sb
    tree="$(_pda_tree)"
    launcher="$(_pda_dir_install "$tree")"
    _pda_settings "$sb/proj-settings.json"
    _pda_settings "$sb/global-settings.json"
    _pda_run "$sb" "$launcher" -- plugin-dir check
    assert_contains "$RUN_OUT" "plugin_dir_root=$tree/mkt" "the root is the marketplace directory"
    assert_not_contains "$RUN_OUT" "plugin_dir_root=$tree/mkt/plugins" "not the plugin subdir"
}

# Missing in both scopes: exit 3, both scopes' exact JSON carry the root, the
# guidance names the decline/undecline commands, and NO settings file is written.
test_plugin_dir_missing_recommends_and_never_writes() {
    _pda_need_jq || return 0
    local sb tree launcher root before after
    new_sandbox sb
    tree="$(_pda_tree)"
    launcher="$(_pda_dir_install "$tree")"
    root="$tree/mkt"
    _pda_settings "$sb/proj-settings.json" "/somewhere/else"
    _pda_settings "$sb/global-settings.json"
    before="$(command cksum "$sb/proj-settings.json" "$sb/global-settings.json")"
    _pda_run "$sb" "$launcher" -- plugin-dir
    after="$(command cksum "$sb/proj-settings.json" "$sb/global-settings.json")"
    assert_exit 3 "$RUN_RC" "a missing root exits 3"
    assert_contains "$RUN_OUT" "plugin_dir_status=missing" "status is missing"
    assert_contains "$RUN_OUT" "plugin_dir_add_global={\"permissions\":{\"additionalDirectories\":[\"$root\"]}}" \
        "exact global JSON carries the root"
    assert_contains "$RUN_OUT" "plugin_dir_add_project={\"permissions\":{\"additionalDirectories\":[\"$root\"]}}" \
        "exact project JSON carries the root"
    assert_contains "$RUN_ERR" "plugin-dir decline" "guidance names how to decline"
    assert_contains "$RUN_ERR" "plugin-dir undecline" "and how to undo a decline"
    assert_equals "$before" "$after" "neither settings file was written"
}

# Covered in the project scope alone, then in the global scope alone.
test_plugin_dir_covered_each_scope() {
    _pda_need_jq || return 0
    local sb tree launcher root
    new_sandbox sb
    tree="$(_pda_tree)"
    launcher="$(_pda_dir_install "$tree")"
    root="$tree/mkt"
    _pda_settings "$sb/proj-settings.json" "$root"
    _pda_settings "$sb/global-settings.json"
    _pda_run "$sb" "$launcher" -- plugin-dir
    assert_exit 0 "$RUN_RC" "project-scope coverage exits 0"
    assert_contains "$RUN_OUT" "plugin_dir_status=covered" "project scope covers it"

    _pda_settings "$sb/proj-settings.json"
    _pda_settings "$sb/global-settings.json" "$root/"
    _pda_run "$sb" "$launcher" -- plugin-dir
    assert_exit 0 "$RUN_RC" "global-scope coverage exits 0"
    assert_contains "$RUN_OUT" "plugin_dir_status=covered" "global scope (trailing slash) covers it"
}

# A `~`-spelled entry and an ANCESTOR entry both cover the root; a sibling whose
# name merely PREFIXES the root's does not.
test_plugin_dir_covered_tilde_and_ancestor() {
    _pda_need_jq || return 0
    local sb tree launcher
    new_sandbox sb
    tree="$(_pda_tree)"
    launcher="$(_pda_cache_install "$tree")"
    _pda_settings "$sb/proj-settings.json"
    # HOME=<tree> for this case, so ~/.claude/plugins/cache/librarian is the root.
    # shellcheck disable=SC2088  # a LITERAL ~ entry is the subject under test
    _pda_settings "$sb/global-settings.json" "~/.claude/plugins/cache/librarian"
    _pda_run "$sb" "$launcher" HOME="$tree" -- plugin-dir
    assert_contains "$RUN_OUT" "plugin_dir_status=covered" "a ~-spelled entry covers the root"

    _pda_settings "$sb/global-settings.json" "$tree/.claude/plugins"
    _pda_run "$sb" "$launcher" -- plugin-dir
    assert_contains "$RUN_OUT" "plugin_dir_status=covered" "an ancestor entry covers the root"

    # HOME empty: `~/<rest>` must NOT collapse to `/<rest>` — here that would be
    # the root's own absolute path, so a collapse would wrongly read as covered.
    # shellcheck disable=SC2088  # a LITERAL ~ entry is the subject under test
    _pda_settings "$sb/global-settings.json" "~${tree}/.claude/plugins/cache/librarian"
    _pda_run "$sb" "$launcher" HOME= -- plugin-dir
    assert_contains "$RUN_OUT" "plugin_dir_status=missing" "an empty HOME leaves ~ unexpanded, not covering"

    _pda_settings "$sb/global-settings.json" "$tree/.claude/plugins/cache/librar"
    _pda_run "$sb" "$launcher" -- plugin-dir
    assert_contains "$RUN_OUT" "plugin_dir_status=missing" "a string-prefix sibling does not cover it"
}

# An entry that reaches the root through a SYMLINK covers it: existing entries
# are resolved with `pwd -P`, exactly as the root is. A nonexistent entry is kept
# raw (and here covers nothing).
test_plugin_dir_covered_through_symlink() {
    _pda_need_jq || return 0
    local sb tree launcher root link
    new_sandbox sb
    tree="$(_pda_tree)"
    launcher="$(_pda_dir_install "$tree")"
    root="$tree/mkt"
    link="$tree/link-to-root"
    command ln -s "$root" "$link"
    _pda_settings "$sb/proj-settings.json"
    _pda_settings "$sb/global-settings.json" "$link"
    _pda_run "$sb" "$launcher" -- plugin-dir
    assert_contains "$RUN_OUT" "plugin_dir_status=covered" "a symlink to the root covers it"

    _pda_settings "$sb/global-settings.json" "$tree/no-such-dir"
    _pda_run "$sb" "$launcher" -- plugin-dir
    assert_contains "$RUN_OUT" "plugin_dir_status=missing" "a nonexistent entry covers nothing"
}

# decline → declined (exit 0) and recorded once; undecline → missing again.
test_plugin_dir_decline_round_trip() {
    _pda_need_jq || return 0
    local sb tree launcher root
    new_sandbox sb
    tree="$(_pda_tree)"
    launcher="$(_pda_dir_install "$tree")"
    root="$tree/mkt"
    _pda_settings "$sb/proj-settings.json"
    _pda_settings "$sb/global-settings.json"
    _pda_run "$sb" "$launcher" -- plugin-dir decline
    assert_exit 0 "$RUN_RC" "decline exits 0"
    _pda_run "$sb" "$launcher" -- plugin-dir decline
    assert_equals "1" "$(command grep -cFx -- "$root" "$sb/declined")" \
        "a repeated decline records the root exactly once"
    _pda_run "$sb" "$launcher" -- plugin-dir
    assert_exit 0 "$RUN_RC" "a declined root exits 0"
    assert_contains "$RUN_OUT" "plugin_dir_status=declined" "status is declined"
    assert_not_contains "$RUN_OUT" "plugin_dir_add_" "no recommendation once declined"
    _pda_run "$sb" "$launcher" -- plugin-dir undecline
    assert_exit 0 "$RUN_RC" "undecline exits 0"
    _pda_run "$sb" "$launcher" -- plugin-dir
    assert_contains "$RUN_OUT" "plugin_dir_status=missing" "undecline brings the recommendation back"
}

# A root whose path holds a double quote and a backslash still yields VALID JSON
# that round-trips to the exact root — the snippet is built by jq, not by string
# interpolation.
test_plugin_dir_recommendation_json_escapes_root() {
    _pda_need_jq || return 0
    local sb tree launcher root line
    new_sandbox sb
    tree="$(_pda_tree)"
    command mkdir -p "$tree/we\"ird\\dir"
    launcher="$(_pda_dir_install "$tree/we\"ird\\dir")"
    root="$tree/we\"ird\\dir/mkt"
    _pda_settings "$sb/proj-settings.json"
    _pda_settings "$sb/global-settings.json"
    _pda_run "$sb" "$launcher" -- plugin-dir
    line="$(command printf '%s\n' "$RUN_OUT" | command grep '^plugin_dir_add_global=' || true)"
    assert_equals "$root" \
        "$(command printf '%s' "${line#plugin_dir_add_global=}" | jq -r '.permissions.additionalDirectories[0]' 2>/dev/null)" \
        "the recommended JSON parses and names the exact root"
}

# No cache shape and no marketplace.json above it (a --plugin-dir style install):
# the root is the plugin root itself — never an unrelated ancestor or `/`.
test_plugin_dir_fallback_root_is_plugin_root() {
    _pda_need_jq || return 0
    local sb tree launcher
    new_sandbox sb
    tree="$(_pda_tree)"
    _pda_install "$tree/plain/workflow"
    launcher="$tree/plain/workflow/scripts/golem-launch.sh"
    _pda_settings "$sb/proj-settings.json"
    _pda_settings "$sb/global-settings.json"
    _pda_run "$sb" "$launcher" -- plugin-dir
    assert_contains "$RUN_OUT" "plugin_dir_root=$tree/plain/workflow" "the root is the plugin root"
    assert_contains "$RUN_OUT" "plugin_dir_status=missing" "and it is checked like any other root"
}

# A settings file jq cannot read is LOUD (unverifiable, exit 3, names the file),
# never a silent "missing" — unless the OTHER scope covers the root.
test_plugin_dir_malformed_settings_is_loud() {
    _pda_need_jq || return 0
    local sb tree launcher root
    new_sandbox sb
    tree="$(_pda_tree)"
    launcher="$(_pda_dir_install "$tree")"
    root="$tree/mkt"
    command printf '{ "permissions": { "additionalDirectories": [ \n' >"$sb/proj-settings.json"
    _pda_settings "$sb/global-settings.json"
    _pda_run "$sb" "$launcher" -- plugin-dir
    assert_exit 3 "$RUN_RC" "an unreadable settings file exits 3"
    assert_contains "$RUN_OUT" "plugin_dir_status=unverifiable" "status is unverifiable"
    assert_not_contains "$RUN_OUT" "plugin_dir_status=missing" "never a silent missing"
    assert_contains "$RUN_ERR" "proj-settings.json" "the warning names the unreadable file"

    _pda_settings "$sb/global-settings.json" "$root"
    _pda_run "$sb" "$launcher" -- plugin-dir
    assert_contains "$RUN_OUT" "plugin_dir_status=covered" "the other scope's coverage still wins"
}

# Value shapes jq reads differently: an entry of "/" covers every root; a
# non-string element is ignored, not an error; a non-ARRAY value is unreadable,
# so it is loud (unverifiable), never a silent missing.
test_plugin_dir_entry_shapes() {
    _pda_need_jq || return 0
    local sb tree launcher root
    new_sandbox sb
    tree="$(_pda_tree)"
    launcher="$(_pda_dir_install "$tree")"
    root="$tree/mkt"
    _pda_settings "$sb/proj-settings.json"
    _pda_settings "$sb/global-settings.json" "/"
    _pda_run "$sb" "$launcher" -- plugin-dir
    assert_contains "$RUN_OUT" "plugin_dir_status=covered" "an entry of / covers the root"

    command printf '{ "permissions": { "additionalDirectories": [42, "%s"] } }\n' "$root" \
        >"$sb/global-settings.json"
    _pda_run "$sb" "$launcher" -- plugin-dir
    assert_contains "$RUN_OUT" "plugin_dir_status=covered" "a number beside the root is ignored"

    command printf '{ "permissions": { "additionalDirectories": "%s" } }\n' "$root" \
        >"$sb/global-settings.json"
    _pda_run "$sb" "$launcher" -- plugin-dir
    assert_exit 3 "$RUN_RC" "a non-array value exits 3"
    assert_contains "$RUN_OUT" "plugin_dir_status=unverifiable" "a non-array value is unverifiable"

    # An OBJECT is not a list either, even though jq's .[] would iterate it.
    command printf '{ "permissions": { "additionalDirectories": { "a": "%s" } } }\n' "$root" \
        >"$sb/global-settings.json"
    _pda_run "$sb" "$launcher" -- plugin-dir
    assert_contains "$RUN_OUT" "plugin_dir_status=unverifiable" "an object value is unverifiable, not covered"
}

# A RELATIVE entry never covers, even when it would resolve to an ancestor of
# the root from the launcher's cwd (here `..` from the sandbox is the shared
# parent of the sandbox and the install tree).
test_plugin_dir_relative_entry_never_covers() {
    _pda_need_jq || return 0
    local sb tree launcher
    new_sandbox sb
    tree="$(_pda_tree)"
    launcher="$(_pda_dir_install "$tree")"
    _pda_settings "$sb/proj-settings.json" ".."
    _pda_settings "$sb/global-settings.json"
    _pda_run "$sb" "$launcher" -- plugin-dir
    assert_contains "$RUN_OUT" "plugin_dir_status=missing" "a relative entry is not coverage"
    _pda_settings "$sb/proj-settings.json" "$(cd "$sb/.." && command pwd -P)"
    _pda_run "$sb" "$launcher" -- plugin-dir
    assert_contains "$RUN_OUT" "plugin_dir_status=covered" "control: the same dir spelled absolute covers"
}

# A decline does not silence an unreadable settings file: unverifiable is
# checked first, so the operator still hears about the broken file.
test_plugin_dir_decline_does_not_hide_unverifiable() {
    _pda_need_jq || return 0
    local sb tree launcher
    new_sandbox sb
    tree="$(_pda_tree)"
    launcher="$(_pda_dir_install "$tree")"
    _pda_settings "$sb/global-settings.json"
    _pda_settings "$sb/proj-settings.json"
    _pda_run "$sb" "$launcher" -- plugin-dir decline
    command printf '{ not json\n' >"$sb/proj-settings.json"
    _pda_run "$sb" "$launcher" -- plugin-dir
    assert_exit 3 "$RUN_RC" "declined + unreadable settings exits 3"
    assert_contains "$RUN_OUT" "plugin_dir_status=unverifiable" "unverifiable outranks declined"
}

# undecline with no record file is a no-op success; an UNREADABLE record makes
# it fail loud and leaves the record untouched — never replaced by an empty or
# partial copy that would silently drop other roots' declines.
test_plugin_dir_undecline_edges() {
    local sb before
    new_sandbox sb
    _pda_run "$sb" "$LAUNCH" -- plugin-dir undecline
    assert_exit 0 "$RUN_RC" "undecline with no record file exits 0"
    if [ "$(command id -u)" = "0" ]; then
        skip_test "running as root: chmod 000 does not make the record unreadable"
        return 0
    fi
    command printf '%s\n' "/other/root" "/another/root" >"$sb/declined"
    command chmod 000 "$sb/declined"
    _pda_run "$sb" "$LAUNCH" -- plugin-dir undecline
    command chmod 600 "$sb/declined"
    before="$(command printf '%s\n' "/other/root" "/another/root")"
    assert_exit 1 "$RUN_RC" "an unreadable record makes undecline exit 1"
    assert_contains "$RUN_ERR" "could not rewrite the decline record" "the failure is named"
    assert_equals "$before" "$(command cat "$sb/declined")" "the record is left intact"
}

# A decline record that cannot be written fails LOUD (exit 1, names the file),
# never a silent success that keeps the operator being asked.
test_plugin_dir_decline_write_failure() {
    local sb
    new_sandbox sb
    _pda_run "$sb" "$LAUNCH" GOLEM_PLUGIN_DIR_DECLINES="$sb/seed.txt/declined" -- plugin-dir decline
    assert_exit 1 "$RUN_RC" "an unwritable decline record exits 1"
    assert_contains "$RUN_ERR" "could not write the decline record" "the failure is named"
}

# undecline removes ONLY its own root; another root's decline survives.
test_plugin_dir_undecline_keeps_other_roots() {
    _pda_need_jq || return 0
    local sb tree launcher root
    new_sandbox sb
    tree="$(_pda_tree)"
    launcher="$(_pda_dir_install "$tree")"
    root="$tree/mkt"
    command printf '%s\n' "/other/root" >"$sb/declined"
    _pda_run "$sb" "$launcher" -- plugin-dir decline
    _pda_run "$sb" "$launcher" -- plugin-dir undecline
    assert_equals "/other/root" "$(command cat "$sb/declined")" \
        "the other root's decline is kept, this root's is gone"
}

# A root INSIDE the repo the check runs from is still checked: a golem's working
# directory is its own worktree, so the repo's plugin dir is outside it.
test_plugin_dir_root_inside_repo_still_checked() {
    _pda_need_jq || return 0
    local sb launcher
    new_sandbox sb
    launcher="$(_pda_dir_install "$sb")"
    _pda_settings "$sb/proj-settings.json"
    _pda_settings "$sb/global-settings.json"
    _pda_run "$sb" "$launcher" -- plugin-dir
    assert_exit 3 "$RUN_RC" "an uncovered root inside the repo exits 3"
    assert_contains "$RUN_OUT" "plugin_dir_status=missing" "it is recommended like any other root"
}

# _pda_nojq_bin <dir> — a link farm of every PATH executable EXCEPT jq, so the
# no-jq case runs with the rest of the toolchain intact (jq usually shares
# /usr/bin with everything else, so dropping a PATH entry cannot isolate it).
_pda_nojq_bin() {
    local out="$1" d f rest="$PATH:"
    command mkdir -p "$out"
    while [ -n "$rest" ]; do
        d="${rest%%:*}"
        rest="${rest#*:}"
        [ -d "$d" ] || continue
        for f in "$d"/*; do
            [ -x "$f" ] && [ ! -d "$f" ] || continue
            [ "${f##*/}" = "jq" ] && continue
            [ -e "$out/${f##*/}" ] || command ln -s "$f" "$out/${f##*/}"
        done
    done
}

# No jq: LOUD — status unverifiable, exit 3, a stderr warning naming the root —
# and never `covered`, even when the settings DO list the root.
test_plugin_dir_no_jq_is_loud() {
    local sb tree launcher root
    new_sandbox sb
    tree="$(_pda_tree)"
    launcher="$(_pda_dir_install "$tree")"
    root="$tree/mkt"
    _pda_settings "$sb/proj-settings.json" "$root"
    _pda_settings "$sb/global-settings.json" "$root"
    _pda_nojq_bin "$sb/nojq-bin"
    _pda_run "$sb" "$launcher" PATH="$sb/nojq-bin" -- plugin-dir
    assert_exit 3 "$RUN_RC" "no jq exits 3"
    assert_contains "$RUN_OUT" "plugin_dir_status=unverifiable" "status is unverifiable"
    assert_not_contains "$RUN_OUT" "plugin_dir_status=covered" "never a silent pass"
    assert_contains "$RUN_ERR" "jq is not installed" "the warning names the missing tool"
    assert_contains "$RUN_ERR" "$root" "and the root to add by hand"
}

# The `preflight` arm reports plugin_dir_status, but its exit code still means
# only "tmux rules missing": rules present + root missing still exits 0.
test_plugin_dir_preflight_reports_without_changing_exit() {
    _pda_need_jq || return 0
    local sb tree launcher
    new_sandbox sb
    tree="$(_pda_tree)"
    launcher="$(_pda_dir_install "$tree")"
    command cat >"$sb/proj-settings.json" <<'EOF'
{ "permissions": { "allow": ["Bash(tmux new-session:*)", "Bash(tmux ls:*)", "Bash(tmux kill-session:*)"] } }
EOF
    _pda_settings "$sb/global-settings.json"
    _pda_run "$sb" "$launcher" -- preflight
    assert_exit 0 "$RUN_RC" "preflight still exits 0 on present tmux rules"
    assert_contains "$RUN_OUT" "plugin_dir_status=missing" "preflight reports the plugin-dir status"

    # tmux rules missing too: preflight's 3 is the tmux verdict, and the
    # plugin-dir line is still reported alongside it.
    _pda_settings "$sb/proj-settings.json"
    _pda_run "$sb" "$launcher" -- preflight
    assert_exit 3 "$RUN_RC" "missing tmux rules still exit 3"
    assert_contains "$RUN_ERR" "NOT authorized" "the tmux remediation is printed"
    assert_contains "$RUN_OUT" "plugin_dir_status=missing" "and the plugin-dir status too"
}

# A bad plugin-dir action is a usage error.
test_plugin_dir_bad_action_exits_2() {
    local sb
    new_sandbox sb
    _pda_run "$sb" "$LAUNCH" -- plugin-dir frobnicate
    assert_exit 2 "$RUN_RC" "an unknown plugin-dir action exits 2"
}
