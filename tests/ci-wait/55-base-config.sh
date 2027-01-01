# shellcheck shell=bash
# ci-wait.sh repo config: read from the PR's base branch, and librarian.toml (#1870).
#
# Sourced, not executed: dispatched by tests/validate-ci-wait.sh, which sources
# the shared stubs/helpers (tests/lib/ci-wait-sandbox.sh) first.
#
# mk_base_repo builds the base (origin/main) and a linked worktree, the PR's checkout.

YML=.claude/ci-wait.yml

# toml <line>... — a librarian.toml body with these lines under [ci_wait].
toml() {
    command printf 'schema_version = 1\n[ci_wait]\n'
    command printf '%s\n' "$@"
}

# pr_commit — commit whatever the PR's checkout holds now, as a PR would.
pr_commit() {
    command env -uBASH_ENV "${CIW_GIT_SCRUB[@]/#/-u}" git -C "${CFG_WT:?}" add -A &&
        command env -uBASH_ENV "${CIW_GIT_SCRUB[@]/#/-u}" git -C "${CFG_WT:?}" \
            -c user.name=t -c user.email=t@t commit -q -m pr
}

# git_stub <subcommand> <action> — print a directory with a git that does <action> for
# that subcommand, and is the real one for every other.
git_stub() {
    local dir="$SB/git-stub-$1"
    command mkdir -p "$dir"
    command cat >"$dir/git" <<STUB
#!/usr/bin/env bash
[ "\$1" != "$1" ] || $2
exec "$(command -v git)" "\$@"
STUB
    command chmod +x "$dir/git"
    command printf '%s' "$dir"
}

GATE_TOML="$(toml 'required_checks = ["Merge gate"]')"

test_base_pr_cannot_change_its_gate() {
    need_jq || return 0
    local base edit
    for base in librarian.toml "$YML"; do
        for edit in delete change opt-in-toml opt-in-yml; do
            case "$base" in
                librarian.toml) mk_base_repo "$base" "$GATE_TOML" || return 0 ;;
                *) mk_base_repo "$base" 'required_checks: Merge gate' || return 0 ;;
            esac
            command mkdir -p "$CFG_WT/.claude"
            case "$edit:$base" in
                delete:*) command rm "${CFG_WT:?}/${base:?}" ;;
                change:librarian.toml) toml 'required_checks = ["build"]' >"$CFG_WT/$base" ;;
                change:*) command printf 'required_checks: build\n' >"$CFG_WT/$base" ;;
                opt-in-toml:*) toml 'required_checks = ["Merge gate"]' 'allow_unverified_required = true' >"$CFG_WT/librarian.toml" ;;
                opt-in-yml:*) command printf 'required_checks: Merge gate\nallow_unverified_required: true\n' >"$CFG_WT/$YML" ;;
            esac
            pr_commit
            reset "$ONLY_BUILD"
            run_cfg "$CFG_WT" -- 7 --level 2
            assert_exit 8 "$RC" "base $base, PR does $edit: Merge gate is still required"
            assert_contains "$OUT" "$base requires: Merge gate" "base $base, PR does $edit: the base's file is announced"
            assert_not_contains "$OUT" "requires: build" "base $base, PR does $edit: the PR's names are not read"
            reset 'PAT403'
            runs "$SHA_A" "[$(run_json CI 2026-01-01T00:00:00Z completed success)]"
            run_cfg "$CFG_WT" -- 7 --level 3
            assert_refused "base $base, PR does $edit"
        done
    done
    # A base that declares nothing: the PR's first declaration waits for its merge.
    mk_base_repo || return 0
    command printf '%s\n' "$GATE_TOML" >"$CFG_WT/librarian.toml"
    pr_commit
    reset "$ONLY_BUILD"
    run_cfg "$CFG_WT" -- 7 --level 3
    assert_exit 0 "$RC" "a declaration that only the PR has does not apply yet"
    assert_equals "-" "$(val required_verified "$OUT")" "and nothing is declared"
}

test_base_toml_declares() {
    need_jq || return 0
    local force
    # A comma and a # are ordinary characters in a name here; blanks around it are not.
    mk_base_repo librarian.toml "$(toml 'required_checks = ["Merge gate", " Build, #1 "]')" || return 0
    for force in 0 1; do
        reset "$WITH_GATE"
        run_cfg "$CFG_WT" PATTERNS_FORCE_BASH="$force" -- 7 --level 2
        assert_exit 8 "$RC" "force=$force: the second name is unlisted: pending"
        assert_contains "$OUT" "librarian.toml requires: Merge gate" "force=$force: the first name is announced"
        assert_contains "$OUT" "librarian.toml requires: Build, #1" "force=$force: the second name keeps its comma"
        assert_not_contains "$OUT" "deprecated" "force=$force: no notice without the YAML file"
        reset '[{"bucket":"pass","name":"Merge gate"},{"bucket":"pass","name":"Build, #1"}]'
        run_cfg "$CFG_WT" PATTERNS_FORCE_BASH="$force" -- 7 --level 3
        assert_exit 0 "$RC" "force=$force: both listed: pass"
        assert_equals "1" "$(val required_verified "$OUT")" "force=$force: and verified"
    done
    # The combining rules are the YAML file's.
    reset '[{"bucket":"pass","name":"Build, #1"}]'
    run_cfg "$CFG_WT" -- 7 --level 3 --ignore-check "Merge gate"
    assert_exit 0 "$RC" "a name the caller ignores is dropped"
    assert_contains "$OUT" "librarian.toml requires 'Merge gate', but this wait ignores it" "with a note"
    reset '[{"bucket":"pass","name":"Merge gate"},{"bucket":"pass","name":"Build, #1"}]'
    run_cfg "$CFG_WT" -- 7 --level 2 --require-check Deploy
    assert_exit 8 "$RC" "a flag adds to the file"
}

test_base_toml_wins_per_key() {
    need_jq || return 0
    mk_base_repo librarian.toml "$GATE_TOML" "$YML" 'required_checks: Deploy' || return 0
    reset "$WITH_GATE"
    run_cfg "$CFG_WT" -- 7 --level 3
    assert_exit 0 "$RC" "the YAML file's names are replaced, not added"
    assert_not_contains "$OUT" "requires: Deploy" "and not announced"
    assert_contains "$OUT" "ci-wait: .claude/ci-wait.yml is deprecated; move required_checks and allow_unverified_required to the [ci_wait] table of librarian.toml" \
        "the notice names the table"
    assert_equals "1" "$(command grep -c deprecated <<<"$OUT")" "once"

    cfg_base librarian.toml "$(toml 'required_checks = []')" "$YML" 'required_checks: Merge gate'
    reset "$ONLY_BUILD"
    run_cfg "$CFG_WT" -- 7 --level 3
    assert_exit 0 "$RC" "an empty list counts as set"
    assert_equals "-" "$(val required_verified "$OUT")" "and declares nothing"

    # Each key from the file that sets it, and the notice names the opt-in's.
    cfg_base librarian.toml "$(toml 'allow_unverified_required = true')" "$YML" 'required_checks: Merge gate
allow_unverified_required: false'
    reset 'PAT403'
    runs "$SHA_A" "[$(run_json CI 2026-01-01T00:00:00Z completed success)]"
    run_cfg "$CFG_WT" -- 7 --level 3
    assert_exit 0 "$RC" "names from the YAML file, opt-in from librarian.toml"
    assert_contains "$OUT" ".claude/ci-wait.yml requires: Merge gate" "the names' file is announced"
    assert_contains "$OUT" "judging by workflow runs only (librarian.toml [ci_wait] allow_unverified_required = true)" "the opt-in's file is named"

    # The other way round, as in a repo that has moved only the names.
    cfg_base librarian.toml "$GATE_TOML" "$YML" 'allow_unverified_required: true'
    reset 'PAT403'
    runs "$SHA_A" "[$(run_json CI 2026-01-01T00:00:00Z completed success)]"
    run_cfg "$CFG_WT" -- 7 --level 3
    assert_exit 0 "$RC" "names from librarian.toml, opt-in from the YAML file"
    assert_equals "0" "$(val required_verified "$OUT")" "and the gate is marked unverified"
    assert_contains "$OUT" "(.claude/ci-wait.yml allow_unverified_required: true)" "the YAML file is named for the opt-in"

    cfg_base librarian.toml "$(toml 'allow_unverified_required = false')" "$YML" 'required_checks: Merge gate
allow_unverified_required: true'
    reset 'PAT403'
    run_cfg "$CFG_WT" -- 7 --level 3
    assert_refused "librarian.toml false over the YAML file's true"

    # A broken YAML file is still a mistake when librarian.toml sets both keys.
    cfg_base librarian.toml "$(toml 'required_checks = ["build"]' 'allow_unverified_required = false')" "$YML" 'required_check: x'
    reset "$ONLY_BUILD"
    run_cfg "$CFG_WT" -- 7 --level 3
    assert_exit 2 "$RC" "a malformed YAML file beside librarian.toml"
    # A value that librarian.toml overrides is not read.
    cfg_base librarian.toml "$(toml 'required_checks = ["build"]' 'allow_unverified_required = false')" "$YML" 'required_checks:
allow_unverified_required: maybe'
    reset "$ONLY_BUILD"
    run_cfg "$CFG_WT" -- 7 --level 3
    assert_exit 0 "$RC" "bad values that librarian.toml overrides"
}

test_base_toml_opt_in() {
    need_jq || return 0
    mk_base_repo librarian.toml "$GATE_TOML" || return 0
    reset 'PAT403'
    run_cfg "$CFG_WT" -- 7 --level 3
    assert_refused "names in librarian.toml, no opt-in"
    assert_contains "$OUT" "every declaration here comes from librarian.toml — 'librarian.toml [ci_wait] allow_unverified_required = true' on the PR's base branch" \
        "the refusal says where to opt in"
    cfg_base librarian.toml "$(toml 'required_checks = ["Merge gate"]' 'allow_unverified_required = true')"
    reset 'PAT403'
    runs "$SHA_A" "[$(run_json CI 2026-01-01T00:00:00Z completed success)]"
    run_cfg "$CFG_WT" -- 7 --level 3
    assert_exit 0 "$RC" "the opt-in covers the file's names"
    assert_equals "0" "$(val required_verified "$OUT")" "required_verified=0"
    reset 'PAT403'
    run_cfg "$CFG_WT" -- 7 --level 3 --require-check Deploy
    assert_refused "librarian.toml's opt-in and a flag name"
}

test_base_unusable_toml() {
    need_jq || return 0
    local body tmp="$SB/ref-tmp"
    command mkdir -p "$tmp"
    mk_base_repo || return 0
    for body in 'required_checks = "Merge gate"' 'required_checks = [""]' 'required_check = ["x"]' \
        'allow_unverified_required = "true"' 'allow_unverified_required = 1' 'required_checks = ['; do
        cfg_base librarian.toml "$(toml "$body")"
        reset "$ONLY_BUILD"
        run_cfg "$CFG_WT" TMPDIR="$tmp" -- 7 --level 3
        assert_exit 3 "$RC" "unusable: $body"
        assert_contains "$OUT" "librarian.toml at origin/main is unusable" "$body: names the file and branch"
        assert_equals "0" "$(polls)" "$body: stops before polling"
    done
    assert_equals "" "$(command ls "$tmp")" "no temp file is left"
    cfg_base librarian.toml "$GATE_TOML"
    reset "$ONLY_BUILD"
    # Only the reader's own temp file: a bad TMPDIR would stop the gh call before it.
    command mkdir -p "$SB/mktemp-stub"
    command cat >"$SB/mktemp-stub/mktemp" <<STUB
#!/usr/bin/env bash
case "\$*" in *librarian-config-ref*) exit 1 ;; esac
exec "$(command -v mktemp)" "\$@"
STUB
    command chmod +x "$SB/mktemp-stub/mktemp"
    run_cfg "$CFG_WT" PATH="$SB/mktemp-stub:$STUB_BIN:$PATH" -- 7 --level 3
    assert_exit 3 "$RC" "no temp file can be made"
    assert_contains "$OUT" "cannot create a temp file for librarian.toml" "says so"
    assert_equals "0" "$(polls)" "and stops before polling"
    cfg_base .librarian.toml "$GATE_TOML"
    reset "$ONLY_BUILD"
    run_cfg "$CFG_WT" -- 7 --level 3
    assert_exit 3 "$RC" "a .librarian.toml at the base"
    assert_contains "$OUT" "rename it to librarian.toml" "says what to do"
    # A name the loader accepts and a check cannot have is a usage error, as for a flag.
    for body in "required_checks = ['a\"b']" "required_checks = ['a\\b']" 'required_checks = [" "]'; do
        cfg_base librarian.toml "$(toml "$body")"
        reset "$ONLY_BUILD"
        run_cfg "$CFG_WT" -- 7 --level 3
        assert_exit 2 "$RC" "a bad name: $body"
        assert_contains "$OUT" "librarian.toml: ci_wait.required_checks" "$body: names the key"
    done
}

# The host's own librarian.toml is not a repo's, but a relative config directory must
# not make the repo's file look like it.
test_base_relative_config_dir() {
    need_jq || return 0
    mk_base_repo librarian.toml "$GATE_TOML" || return 0
    reset "$ONLY_BUILD"
    run_cfg "$CFG_WT" CLAUDE_CONFIG_DIR=. -- 7 --level 3
    assert_exit 3 "$RC" "a relative CLAUDE_CONFIG_DIR hides nothing"
    assert_contains "$OUT" "not an absolute path" "and is named"
    assert_equals "0" "$(polls)" "and the wait stops before polling"
}

test_base_same_named_refs_are_not_read() {
    need_jq || return 0
    local empty rc=0
    mk_base_repo || return 0
    empty="$(command git -C "${CFG_MAIN:?}" rev-parse HEAD)"
    cfg_base librarian.toml "$GATE_TOML"
    { cfg_git tag origin/main "$empty" && cfg_git branch origin/main "$empty"; } || rc=$?
    assert_exit 0 "$rc" "a tag and a branch named like the base were made"
    reset "$ONLY_BUILD"
    run_cfg "$CFG_WT" -- 7 --level 2
    assert_exit 8 "$RC" "the remote-tracking ref is the one read"
    # Nor does one with the ref's full name stand in for a ref that is missing.
    rc=0
    { cfg_git update-ref refs/tags/refs/remotes/origin/main "$empty" &&
        cfg_git update-ref refs/heads/refs/remotes/origin/main "$empty" &&
        cfg_git update-ref -d refs/remotes/origin/main; } || rc=$?
    assert_exit 0 "$rc" "only the lookalikes are left"
    reset "$ONLY_BUILD"
    run_cfg "$CFG_WT" -- 7 --level 3
    assert_exit 3 "$RC" "they are not the base"
    assert_contains "$OUT" "origin/main is not in this clone" "so it is fetched, which fails here"
}

test_base_other_names() {
    need_jq || return 0
    mk_base_repo || return 0
    cfg_base librarian.toml "$GATE_TOML"
    cfg_git update-ref refs/remotes/origin/release/2 HEAD
    cfg_base
    reset "$ONLY_BUILD"
    command printf 'release/2\n' >"$SB/base"
    run_cfg "$CFG_WT" -- 7 --level 2
    assert_exit 8 "$RC" "a PR into release/2 reads that branch"
    # origin is read, wherever it sorts among the remotes.
    cfg_git remote add aaa "$SB/no-such-remote"
    cfg_git update-ref refs/remotes/aaa/release/2 HEAD
    reset "$ONLY_BUILD"
    command printf 'release/2\n' >"$SB/base"
    run_cfg "$CFG_WT" -- 7 --level 2
    assert_exit 8 "$RC" "a remote that sorts before origin is not read"
    cfg_git remote remove aaa
    cfg_git remote rename origin upstream
    reset "$ONLY_BUILD"
    command printf 'release/2\n' >"$SB/base"
    run_cfg "$CFG_WT" -- 7 --level 2
    assert_exit 8 "$RC" "without an origin, the first remote is read"
}

test_base_missing_is_fetched() {
    need_jq || return 0
    local remote rc=0
    mk_base_repo librarian.toml "$GATE_TOML" || return 0
    # A second commit: --depth=1 makes a clone shallow only if it cuts something off.
    cfg_base librarian.toml "$GATE_TOML"
    remote="$CFG_MAIN"
    cfg_git update-ref refs/heads/release HEAD
    mk_base_repo || return 0
    cfg_git remote set-url origin "$remote" || rc=$?
    assert_exit 0 "$rc" "the clone has a remote with a branch it never fetched"
    reset "$ONLY_BUILD"
    command printf 'release\n' >"$SB/base"
    run_cfg "$CFG_WT" -- 7 --level 2
    assert_exit 8 "$RC" "the base was fetched, and its declaration applies"
    assert_contains "$OUT" "librarian.toml requires: Merge gate" "and is announced"
    assert_equals "false" "$(command git -C "${CFG_MAIN:?}" rev-parse --is-shallow-repository)" "the clone is still a full one"
    # It is there now, so the next wait needs no remote.
    cfg_git remote set-url origin "$SB/no-such-remote"
    reset "$ONLY_BUILD"
    command printf 'release\n' >"$SB/base"
    run_cfg "$CFG_WT" -- 7 --level 2
    assert_exit 8 "$RC" "and it is not fetched again"
}

test_base_unknown_fails_closed() {
    need_jq || return 0
    local esc base
    esc="$(command printf '\033')"
    mk_base_repo || return 0
    cfg_git update-ref -d refs/remotes/origin/main
    reset "$ONLY_BUILD"
    run_cfg "$CFG_WT" -- 7 --level 3
    assert_exit 3 "$RC" "a base that cannot be fetched"
    assert_contains "$OUT" "the PR's base origin/main is not in this clone, and fetching it failed" "says so"
    assert_equals "0" "$(polls)" "and stops before polling"
    reset "$ONLY_BUILD"
    command printf 'BASEERR\n' >"$SB/base"
    run_cfg "$CFG_WT" -- 7 --level 3
    assert_exit 3 "$RC" "gh cannot name the base"
    assert_contains "$OUT" "cannot read the base branch of PR 7 (gh exit 1: gh stderr: HTTP 502: bad ?gateway" "gh's error is quoted, neutralised"
    assert_not_contains "$OUT" "$esc" "no ESC byte from it"
    for base in '' 'a b' '../x' "$(command printf 'main\nhint: x')"; do
        reset "$ONLY_BUILD"
        command printf '%s\n' "$base" >"$SB/base"
        run_cfg "$CFG_WT" -- 7 --level 3
        assert_exit 3 "$RC" "an answer that is no branch name: '$base'"
        assert_contains "$OUT" "no usable base branch" "'$base': says so"
    done
}

# link_base KIND — make the base's .claude something other than a directory.
link_base() {
    local rc=0
    command rm -rf "${CFG_MAIN:?}/.claude"
    case "$1" in
        inside) command ln -s cfg "$CFG_MAIN/.claude" ;;
        outside) command ln -s "$SB/outside" "$CFG_MAIN/.claude" ;;
        loop) command ln -s .claude "$CFG_MAIN/.claude" ;;
        dangling) command ln -s no-such-dir "$CFG_MAIN/.claude" ;;
    esac
    cfg_git add -A || rc=$?
    [ "$1" != submodule ] || cfg_git update-index --add --cacheinfo "160000,$SHA_A,.claude" || rc=$?
    { cfg_git commit -q -m link && cfg_git update-ref refs/remotes/origin/main HEAD; } || rc=$?
    assert_exit 0 "$rc" "$1: the base was built"
}

# ls-tree does not look through a .claude that is a symlink, but a checkout does.
test_base_linked_claude_dir() {
    need_jq || return 0
    mk_base_repo cfg/ci-wait.yml 'required_checks: Merge gate' || return 0
    link_base inside
    reset "$ONLY_BUILD"
    run_cfg "$CFG_WT" -- 7 --level 2
    assert_exit 8 "$RC" "a link inside the repo is followed"
    assert_contains "$OUT" "$YML requires: Merge gate" "and its file announced"
    # A .claude that is a file can hold no settings.
    mk_base_repo .claude x || return 0
    reset "$ONLY_BUILD"
    run_cfg "$CFG_WT" -- 7 --level 3
    assert_exit 0 "$RC" "a .claude that is a regular file: nothing declared"
    assert_equals "-" "$(val required_verified "$OUT")" "and no check is required"
    # The same link without the file: the base declares nothing, whatever the PR adds.
    mk_base_repo cfg/other x || return 0
    link_base inside
    reset "$ONLY_BUILD"
    run_cfg "$CFG_WT" -- 7 --level 3
    assert_exit 0 "$RC" "a link inside the repo, no file: nothing declared"
    command ln -s cfg "$CFG_WT/.claude"
    command printf 'required_checks: Merge gate\n' >"$CFG_WT/cfg/ci-wait.yml"
    pr_commit
    reset "$ONLY_BUILD"
    run_cfg "$CFG_WT" -- 7 --level 3
    assert_exit 0 "$RC" "nor when the PR adds the file"
    assert_equals "-" "$(val required_verified "$OUT")" "its names are not read"
    # A link in the linked directory is not read either.
    command ln -s other "$CFG_MAIN/cfg/ci-wait.yml"
    link_base inside
    reset "$ONLY_BUILD"
    run_cfg "$CFG_WT" -- 7 --level 3
    assert_exit 3 "$RC" "a linked file in a linked directory is refused"
    assert_contains "$OUT" "$YML at origin/main is a symlink" "says why"
}

# A .claude that git cannot look into. Whether the PR's checkout has the file proves
# nothing about the base.
test_base_unreadable_claude_dir() {
    need_jq || return 0
    local kind file
    command mkdir -p "$SB/outside"
    command printf 'required_checks: Merge gate\n' >"$SB/outside/ci-wait.yml"
    for kind in outside submodule loop dangling; do
        mk_base_repo || return 0
        link_base "$kind"
        for file in absent present; do
            if [ "$file" = present ]; then
                command mkdir -p "$CFG_WT/.claude"
                command cp "$SB/outside/ci-wait.yml" "$CFG_WT/$YML"
            fi
            reset "$ONLY_BUILD"
            run_cfg "$CFG_WT" -- 7 --level 3
            assert_exit 3 "$RC" "$kind, file $file in the checkout: refused"
            assert_contains "$OUT" "put a librarian.toml on that branch" "$kind, $file: says what to do"
            assert_equals "0" "$(polls)" "$kind, $file: and stops before polling"
        done
        # With a librarian.toml at the base, that is the one source.
        command printf '%s\n' "$GATE_TOML" >"$CFG_MAIN/librarian.toml"
        link_base "$kind"
        reset "$ONLY_BUILD"
        run_cfg "$CFG_WT" -- 7 --level 2
        assert_exit 8 "$RC" "$kind beside a librarian.toml: its gate is required"
        assert_contains "$OUT" "ci-wait: .claude at origin/main is a submodule, or a symlink" "$kind: and the notice is printed"
    done
}

test_base_git_failures_fail_closed() {
    need_jq || return 0
    local blob
    mk_base_repo librarian.toml "$GATE_TOML" || return 0
    reset "$ONLY_BUILD"
    run_cfg "$CFG_WT" PATH="$(git_stub remote "exit 1"):$STUB_BIN:$PATH" -- 7 --level 3
    assert_exit 3 "$RC" "git cannot list the remotes"
    assert_contains "$OUT" "cannot list the repo's remotes" "says so"
    # A damaged or partial clone: the tree is there, the file is not.
    blob="$(command git -C "${CFG_MAIN:?}" rev-parse HEAD:librarian.toml)"
    command rm -f "${CFG_MAIN:?}/.git/objects/${blob:0:2}/${blob:2}"
    reset "$ONLY_BUILD"
    run_cfg "$CFG_WT" -- 7 --level 3
    assert_exit 3 "$RC" "librarian.toml is listed at the base but cannot be read"
    assert_contains "$OUT" "cannot read librarian.toml at origin/main" "says so"
    assert_equals "0" "$(polls)" "and stops before polling"
    mk_base_repo "$YML" 'required_checks: Merge gate' || return 0
    blob="$(command git -C "${CFG_MAIN:?}" rev-parse HEAD:.claude)"
    command rm -f "${CFG_MAIN:?}/.git/objects/${blob:0:2}/${blob:2}"
    reset "$ONLY_BUILD"
    run_cfg "$CFG_WT" -- 7 --level 3
    assert_exit 3 "$RC" "the directory .claude is listed at the base but cannot be read"
    assert_contains "$OUT" "cannot read .claude at origin/main" "says so"
    assert_equals "0" "$(polls)" "and stops before polling"
}

test_base_lookup_is_bounded() {
    need_jq || return 0
    mk_base_repo || return 0
    reset "$ONLY_BUILD"
    command printf 'BASEHANG\n' >"$SB/base"
    run_cfg "$CFG_WT" LIBRARIAN_CI_WAIT_POLL_TIMEOUT=1 -- 7 --level 3
    assert_exit 3 "$RC" "gh hangs on the base's name"
    assert_contains "$OUT" "did not answer within 1s, so the PR's base branch is unknown" "says so"
    assert_equals "0" "$(polls)" "and stops before polling"
    cfg_git update-ref -d refs/remotes/origin/main
    reset "$ONLY_BUILD"
    run_cfg "$CFG_WT" PATH="$(git_stub fetch "exec sleep 600"):$STUB_BIN:$PATH" LIBRARIAN_CI_WAIT_POLL_TIMEOUT=1 -- 7 --level 3
    assert_exit 3 "$RC" "the fetch of the base hangs"
    assert_contains "$OUT" "fetching it failed (exit 124" "it was timed out"
    assert_equals "0" "$(polls)" "and the wait stops before polling"
    cfg_base librarian.toml "$GATE_TOML"
    reset "$ONLY_BUILD"
    run_cfg "$CFG_WT" PATH="$(git_stub show "exec sleep 600"):$STUB_BIN:$PATH" LIBRARIAN_CI_WAIT_POLL_TIMEOUT=1 -- 7 --level 3
    assert_exit 3 "$RC" "reading the base's file hangs"
    assert_contains "$OUT" "cannot read librarian.toml at origin/main" "says so"
    assert_equals "0" "$(polls)" "and the wait stops before polling"
}

test_base_no_remotes() {
    need_jq || return 0
    local file elsewhere="$SB/cwt-elsewhere"
    mk_base_repo || return 0
    cfg_git remote remove origin
    reset "$ONLY_BUILD"
    run_cfg "$CFG_WT" -- 7 --level 3
    assert_exit 0 "$RC" "no remotes and no settings file: nothing declared"
    assert_true "[ ! -e \"$SB/base.log\" ]" "and the base is not looked up"
    for file in librarian.toml "$YML"; do
        command mkdir -p "$CFG_WT/.claude"
        case "$file" in
            librarian.toml) command printf '%s\n' "$GATE_TOML" >"$CFG_WT/$file" ;;
            *) command printf 'required_checks: Merge gate\n' >"$CFG_WT/$file" ;;
        esac
        reset "$ONLY_BUILD"
        run_cfg "$CFG_WT" -- 7 --level 3
        assert_exit 3 "$RC" "no remotes and a $file: refused"
        assert_contains "$OUT" "this repo has no remote" "$file: says why"
        command rm "${CFG_WT:?}/${file:?}"
    done
    # The checkout is the work tree git names, not the directory that holds .git.
    command mkdir -p "$elsewhere/.claude" "$CFG_MAIN/.claude"
    cfg_git config core.worktree "$elsewhere"
    command printf 'required_checks: Deploy\n' >"$CFG_MAIN/$YML"
    reset "$ONLY_BUILD"
    run_cfg "$CFG_MAIN/.git" -- 7 --level 3
    assert_exit 0 "$RC" "core.worktree: a file beside .git is not the checkout's"
    command mv "$CFG_MAIN/$YML" "$elsewhere/$YML"
    reset "$ONLY_BUILD"
    run_cfg "$CFG_MAIN/.git" -- 7 --level 3
    assert_exit 3 "$RC" "core.worktree: the configured work tree's file is"
}
