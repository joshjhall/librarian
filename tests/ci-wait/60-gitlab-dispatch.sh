# shellcheck shell=bash
# ci-wait.sh forge dispatch: a GitLab remote runs ci-wait-gitlab.sh (#1450).
#
# Sourced, not executed: dispatched by tests/validate-ci-wait.sh, which sources
# the shared stubs/helpers (tests/lib/ci-wait-sandbox.sh) first.
#
# The GitLab waiter has its own suite (tests/validate-ci-wait-gitlab.sh); what
# only this one can get wrong is the HAND-OFF: which forge, which arguments
# reach it, that its stdout and exit code come back untouched, and that a
# GitHub-only declaration is refused rather than dropped. So the dispatcher runs
# from a copy of the scripts dir whose ci-wait-gitlab.sh is a stub recording its
# argv and answering a scripted stdout + exit code.

DISP_DIR="$SB/disp"
DISP_CW="$DISP_DIR/ci-wait.sh"
command mkdir -p "$DISP_DIR"
command cp "$(command dirname "$CW")"/{ci-wait.sh,ci-wait-platform.sh,forge-platform.sh,ci-wait-timeout.sh,bounded-run.sh,pr-conflict.sh,ci-wait-config.sh,librarian-config-ref.sh,librarian-config-env.sh,librarian-config.sh,librarian-config.py,librarian-config.keys.tsv,hidden_text.py} "$DISP_DIR/"
command cat >"$DISP_DIR/ci-wait-gitlab.sh" <<'STUB'
#!/usr/bin/env bash
: >"${CIW_SB:?}/glab-waiter.argv"
for a in "$@"; do printf '%s\n' "$a" >>"$CIW_SB/glab-waiter.argv"; done
printf 'result=stub\nhead=%s\n' "${STUB_HEAD:-none}"
exit "${STUB_RC:-0}"
STUB
command chmod +x "$DISP_DIR/ci-wait-gitlab.sh"

# mk_forge_repo <origin-url> — a sandbox git repo with that origin; prints its path. It
# holds an empty origin/main, so a GitHub wait does not fetch its base over the network.
mk_forge_repo() {
    local d g
    d="$(command mktemp -d "$SB/forge.XXXXXX")"
    g=(command env -uBASH_ENV "${CIW_GIT_SCRUB[@]/#/-u}" git -C "${d:?}" -c user.name=t -c user.email=t@t)
    "${g[@]}" init -q &&
        "${g[@]}" remote add origin "$1" &&
        "${g[@]}" commit -q --allow-empty -m base &&
        "${g[@]}" update-ref refs/remotes/origin/main HEAD &&
        command printf '%s' "$d"
}

# run_disp <cwd> [VAR=val]... -- <args>... — run the copied dispatcher from cwd;
# sets OUT (stdout only), ERR, RC. The stub's argv log is reset first.
run_disp() {
    local cwd="$1" envs=()
    shift
    while [ "$#" -gt 0 ] && [ "$1" != -- ]; do
        envs+=("$1")
        shift
    done
    [ "$#" -gt 0 ] && shift
    command rm -f "$SB/glab-waiter.argv"
    RC=0
    OUT="$(CIW_CWD="$cwd" cw_env ${envs[@]+"${envs[@]}"} "$DISP_CW" "$@" 2>"$SB/disp.err")" || RC=$?
    ERR="$(command cat "$SB/disp.err")"
}

waiter_argv() {
    [ -f "$SB/glab-waiter.argv" ] || {
        command printf '<not called>'
        return 0
    }
    command tr '\n' ' ' <"$SB/glab-waiter.argv"
}

test_gitlab_remote_dispatches_verbatim() {
    local repo rc
    repo="$(mk_forge_repo "git@gitlab.example.com:o/r.git")"
    for rc in 0 1 8 9 3; do
        run_disp "$repo" STUB_RC="$rc" STUB_HEAD="$SHA_A" -- 7 --level 3 --expect-head "$SHA_A" --interval 0
        assert_exit "$rc" "$RC" "GitLab origin: the waiter's exit $rc passes through"
        assert_equals "result=stub
head=$SHA_A" "$OUT" "GitLab origin: the waiter's stdout passes through untouched (rc $rc)"
    done
    assert_equals "7 --level 3 --expect-head $SHA_A --interval 0 " "$(waiter_argv)" \
        "GitLab origin: the arguments reach ci-wait-gitlab.sh unchanged"
    run_disp "$repo" -- --sha "$SHA_B" --level 4
    assert_equals "--sha $SHA_B --level 4 " "$(waiter_argv)" "the GitLab waiter's --sha mode is reachable"
}

test_platform_override() {
    local gl
    run_disp "$SB" -- 7 --platform glab --level 3
    assert_exit 0 "$RC" "--platform glab from a non-git cwd dispatches"
    assert_equals "7 --level 3 " "$(waiter_argv)" "--platform is consumed, never forwarded"
    run_disp "$SB" -- 7 --level 3 --platform
    assert_exit 2 "$RC" "--platform with no value -> exit 2"
    run_disp "$SB" -- 7 --level 3 --platform gitlab
    assert_exit 2 "$RC" "--platform must be gh or glab"
    assert_contains "$ERR" "--platform must be gh or glab" "the bad value is named"
    assert_equals "<not called>" "$(waiter_argv)" "a bad --platform never reaches the waiter"

    need_jq || return 0
    gl="$(mk_forge_repo "https://gitlab.com/o/r.git")"
    reset "$GREEN"
    run_disp "$gl" -- 7 --level 3 --platform gh
    assert_exit 0 "$RC" "--platform gh in a GitLab checkout runs the GitHub waiter"
    assert_contains "$OUT" "source=checks" "--platform gh: the GitHub path decided"
    assert_equals "<not called>" "$(waiter_argv)" "--platform gh: the GitLab waiter is never called"
}

# The `=` spellings (#1471): --platform=glab dispatches like --platform glab,
# and a GitHub-only --flag=value is refused by name like its two-word form.
# A --platform that swallows the next flag as its value is a usage error.
test_platform_equals_form_and_eq_flags() {
    local repo flag
    run_disp "$SB" -- 7 --platform=glab --level 3
    assert_exit 0 "$RC" "--platform=glab from a non-git cwd dispatches"
    assert_equals "7 --level 3 " "$(waiter_argv)" "--platform=glab is consumed, never forwarded"
    run_disp "$SB" -- 7 --platform=gitlab --level 3
    assert_exit 2 "$RC" "--platform=gitlab is a bad value -> exit 2"
    assert_contains "$ERR" "--platform must be gh or glab, got 'gitlab'" "the bad = value is named"
    run_disp "$SB" -- 7 --platform= --level 3
    assert_exit 2 "$RC" "an empty --platform= is a usage error, not autodetect"
    assert_contains "$ERR" "--platform needs a value" "the empty = value is named"
    run_disp "$SB" -- 7 --platform "" --level 3
    assert_exit 2 "$RC" "an empty --platform \"\" (two args) is a usage error, not autodetect"
    assert_contains "$ERR" "--platform needs a value" "the empty two-arg value is named"
    assert_equals "<not called>" "$(waiter_argv)" "an empty two-arg --platform never reaches the waiter"
    run_disp "$SB" -- 7 --platform --level 3
    assert_exit 2 "$RC" "--platform swallowing --level -> exit 2"
    assert_equals "<not called>" "$(waiter_argv)" "a swallowed --platform never reaches the waiter"
    repo="$(mk_forge_repo "git@gitlab.example.com:o/r.git")"
    for flag in --require-check=build --ignore-check=x --repo=o/r; do
        run_disp "$repo" -- 7 --level 3 "$flag"
        assert_exit 2 "$RC" "GitLab + $flag -> exit 2, never dropped"
        assert_contains "$ERR" "${flag%%=*} has no GitLab meaning" "the refusal names ${flag%%=*}"
        assert_equals "<not called>" "$(waiter_argv)" "$flag: refused before the waiter runs"
    done
    need_jq || return 0
    repo="$(mk_forge_repo "https://gitlab.com/o/r.git")"
    reset "$GREEN"
    run_disp "$repo" -- 7 --level 3 --platform=gh
    assert_exit 0 "$RC" "--platform=gh in a GitLab checkout runs the GitHub waiter"
    assert_contains "$OUT" "source=checks" "--platform=gh: ci-wait.sh's own parser accepts the = form"
    assert_equals "<not called>" "$(waiter_argv)" "--platform=gh: the GitLab waiter is never called"
}

# A git repo with ZERO remotes stays on gh (#1471, PR #1465 review gap): an
# empty remote must not read as an unknown forge or reach the GitLab waiter.
test_zero_remotes_stays_on_github() {
    need_jq || return 0
    local d
    d="$(command mktemp -d "$SB/noremote.XXXXXX")"
    command env -uBASH_ENV "${CIW_GIT_SCRUB[@]/#/-u}" git -C "${d:?}" init -q
    reset "$GREEN"
    run_disp "$d" -- 7 --level 3
    assert_exit 0 "$RC" "zero remotes: GitHub path"
    assert_contains "$OUT" "source=checks" "zero remotes: the GitHub path decided"
    assert_equals "<not called>" "$(waiter_argv)" "zero remotes: the GitLab waiter is never called"
}

test_github_and_no_repo_stay_on_github() {
    need_jq || return 0
    local gh_repo
    gh_repo="$(mk_forge_repo "git@github.com:o/r.git")"
    reset "$GREEN"
    run_disp "$gh_repo" -- 7 --level 3 --repo o/r
    assert_exit 0 "$RC" "GitHub origin: unchanged GitHub path"
    assert_equals "<not called>" "$(waiter_argv)" "GitHub origin: the GitLab waiter is never called"
    reset "$GREEN"
    run_disp "$SB" -- 7 --level 3
    assert_exit 0 "$RC" "no repo at all: GitHub path"
    assert_equals "<not called>" "$(waiter_argv)" "no repo: the GitLab waiter is never called"
}

test_github_only_declarations_refused_on_gitlab() {
    local repo flag
    repo="$(mk_forge_repo "git@gitlab.example.com:o/r.git")"
    for flag in "--require-check build" "--ignore-check build" "--repo o/r" \
        --require-checks-api --allow-unverified-required; do
        # shellcheck disable=SC2086 # the flag and its value split on purpose
        run_disp "$repo" -- 7 --level 3 $flag
        assert_exit 2 "$RC" "GitLab + ${flag%% *} -> exit 2, never dropped"
        assert_contains "$ERR" "${flag%% *} has no GitLab meaning" "the refusal names ${flag%% *}"
        assert_equals "<not called>" "$(waiter_argv)" "${flag%% *}: refused before the waiter runs"
    done
    run_disp "$repo" LIBRARIAN_CI_WAIT_REQUIRED_CHECKS=build -- 7 --level 3
    assert_exit 2 "$RC" "GitLab + LIBRARIAN_CI_WAIT_REQUIRED_CHECKS -> exit 2"
    assert_contains "$ERR" "LIBRARIAN_CI_WAIT_REQUIRED_CHECKS has no GitLab meaning" "the env refusal names it"
    run_disp "$repo" LIBRARIAN_CI_WAIT_REQUIRE_CHECKS_API=1 -- 7 --level 3
    assert_exit 2 "$RC" "GitLab + LIBRARIAN_CI_WAIT_REQUIRE_CHECKS_API=1 -> exit 2"
    run_disp "$repo" LIBRARIAN_CI_WAIT_REQUIRE_CHECKS_API=0 -- 7 --level 3
    assert_exit 0 "$RC" "REQUIRE_CHECKS_API=0 is not a declaration"
    run_disp "$repo" LIBRARIAN_CI_WAIT_REQUIRE_CHECKS_API= -- 7 --level 3
    assert_exit 0 "$RC" "an EMPTY REQUIRE_CHECKS_API (VAR= in a profile) is not a declaration"
    run_disp "$repo" LIBRARIAN_CI_WAIT_REQUIRE_CHECKS_API=true -- 7 --level 3
    assert_exit 2 "$RC" "REQUIRE_CHECKS_API=true is a declaration -> exit 2"
    if need_jq; then
        reset '[{"bucket":"pass","name":"build"}]'
        run_disp "$repo" -- 7 --level 3 --platform gh --require-check build
        assert_exit 0 "$RC" "--platform gh keeps the GitHub-only flags legal"
        assert_contains "$OUT" "source=checks" "--platform gh + --require-check: the GitHub path decided"
        assert_equals "<not called>" "$(waiter_argv)" "--platform gh + --require-check: the GitLab waiter is never called"
    fi
    run_disp "$repo" LIBRARIAN_CI_WAIT_IGNORED_CHECKS="Merge gate" -- 7 --level 3
    assert_exit 0 "$RC" "a loosening env var does not block the GitLab wait"
    assert_contains "$ERR" "do not apply on GitLab; ignored" "...but it is noted on stderr"
    assert_equals "7 --level 3 " "$(waiter_argv)" "...and nothing extra is forwarded"
    run_disp "$repo" LIBRARIAN_CI_WAIT_ALLOW_UNVERIFIED_REQUIRED=1 -- 7 --level 3
    assert_exit 0 "$RC" "ALLOW_UNVERIFIED_REQUIRED=1 does not block the GitLab wait"
    assert_contains "$ERR" "do not apply on GitLab; ignored" "...and is noted too"
    run_disp "$repo" LIBRARIAN_CI_WAIT_ALLOW_UNVERIFIED_REQUIRED=0 -- 7 --level 3
    assert_not_contains "$ERR" "do not apply on GitLab" "ALLOW_UNVERIFIED_REQUIRED=0 is not noted"
}

test_repo_config_required_checks_refused_on_gitlab() {
    local repo
    repo="$(mk_forge_repo "git@gitlab.example.com:o/r.git")"
    command mkdir -p "$repo/.claude"
    command printf 'required_checks: Merge gate\n' >"$repo/.claude/ci-wait.yml"
    run_disp "$repo" -- 7 --level 3
    assert_exit 2 "$RC" "GitLab + ci-wait.yml required_checks -> exit 2, never dropped"
    assert_contains "$ERR" ".claude/ci-wait.yml declares required_checks" "the refusal names the file and key"
    assert_equals "<not called>" "$(waiter_argv)" "ci-wait.yml: refused before the waiter runs"
    # Parsed by yaml_scalar, ci-wait.sh's own reader (#1471): only a real,
    # non-empty declaration refuses. An empty value declares nothing.
    command printf 'required_checks:\n' >"$repo/.claude/ci-wait.yml"
    run_disp "$repo" -- 7 --level 3
    assert_exit 0 "$RC" "an EMPTY required_checks declares nothing on GitLab"
    assert_equals "7 --level 3 " "$(waiter_argv)" "empty required_checks: the waiter runs"
    command printf 'required_checks: ""\n' >"$repo/.claude/ci-wait.yml"
    run_disp "$repo" -- 7 --level 3
    assert_exit 0 "$RC" "a quoted-empty required_checks declares nothing on GitLab"
    command printf 'required_checks:   # TODO list the gate\n' >"$repo/.claude/ci-wait.yml"
    run_disp "$repo" -- 7 --level 3
    assert_exit 0 "$RC" "a value that is only an inline comment declares nothing"
    command printf '# required_checks: Merge gate\nallow_unverified_required: false\n' >"$repo/.claude/ci-wait.yml"
    run_disp "$repo" -- 7 --level 3
    assert_exit 0 "$RC" "a commented-out required_checks beside a live key declares nothing"
    command printf 'allow_unverified_required: false # not required_checks\n' >"$repo/.claude/ci-wait.yml"
    run_disp "$repo" -- 7 --level 3
    assert_exit 0 "$RC" "the word required_checks in another key's comment is no declaration"
    # The YAML list/block form reads as an EMPTY scalar, but ci-wait.sh rejects
    # it at exit 2, so on GitLab it is still a declaration, never "none".
    command printf 'required_checks:\n  - Build\n' >"$repo/.claude/ci-wait.yml"
    run_disp "$repo" -- 7 --level 3
    assert_exit 2 "$RC" "a list-form required_checks on GitLab is still a declaration -> exit 2"
    assert_equals "<not called>" "$(waiter_argv)" "list-form required_checks: refused before the waiter runs"
    command printf 'required_checks:\n# the gates\n\n    Build, Test\n' >"$repo/.claude/ci-wait.yml"
    run_disp "$repo" -- 7 --level 3
    assert_exit 2 "$RC" "a block-form value after a comment line is still a declaration -> exit 2"
    # Every other shape naming the key is a declaration ci-wait.sh would
    # honour or reject, so GitLab refuses it rather than drop it (#1471 review).
    local shape
    for shape in 'required_checks : Build' "$(command printf '\357\273\277')required_checks: Build" \
        '"required_checks": Build' 'required_checks:\n- Build' \
        'required_checks:\nallow_unverified_required: false\nrequired_checks: Build'; do
        command printf "$shape\n" >"$repo/.claude/ci-wait.yml"
        run_disp "$repo" -- 7 --level 3
        assert_exit 2 "$RC" "malformed/duplicate required_checks ($(command printf '%s' "$shape" | command tr '\n' '|')) -> exit 2"
        assert_equals "<not called>" "$(waiter_argv)" "malformed required_checks: refused before the waiter runs"
    done
    command printf 'required_checks:\r\n' >"$repo/.claude/ci-wait.yml"
    run_disp "$repo" -- 7 --level 3
    assert_exit 0 "$RC" "a CRLF empty required_checks declares nothing"
    command printf 'required_checks:\n\tBuild\n' >"$repo/.claude/ci-wait.yml"
    run_disp "$repo" -- 7 --level 3
    assert_exit 2 "$RC" "a tab-indented continuation is still a declaration -> exit 2"
    command printf 'allow_unverified_required: false\nrequired_checks:\n' >"$repo/.claude/ci-wait.yml"
    run_disp "$repo" -- 7 --level 3
    assert_exit 0 "$RC" "an empty required_checks at EOF declares nothing"
    command printf 'required_checks:\nallow_unverified_required: false\n' >"$repo/.claude/ci-wait.yml"
    run_disp "$repo" -- 7 --level 3
    assert_exit 0 "$RC" "an empty required_checks followed by another column-0 key declares nothing"
    command printf 'required_checks: "Build #1"\n' >"$repo/.claude/ci-wait.yml"
    run_disp "$repo" -- 7 --level 3
    assert_exit 2 "$RC" "a quoted value holding # is still a declaration -> exit 2"
    command printf 'allow_unverified_required: true\n' >"$repo/.claude/ci-wait.yml"
    run_disp "$repo" -- 7 --level 3
    assert_exit 0 "$RC" "a ci-wait.yml without required_checks does not block"
    # Unreadable: fail closed at exit 3. Root reads a mode-000 file anyway, so
    # the case is skipped visibly there rather than passing vacuously.
    command printf 'required_checks: x\n' >"$repo/.claude/ci-wait.yml"
    command chmod 000 "$repo/.claude/ci-wait.yml"
    if [ -r "$repo/.claude/ci-wait.yml" ]; then
        skip_test "running as root: a mode-000 ci-wait.yml is still readable"
    else
        run_disp "$repo" -- 7 --level 3
        assert_exit 3 "$RC" "an unreadable ci-wait.yml on GitLab is exit 3, never 'none declared'"
        assert_equals "<not called>" "$(waiter_argv)" "unreadable ci-wait.yml: refused before the waiter runs"
    fi
    command chmod 644 "$repo/.claude/ci-wait.yml"
}

# The librarian.toml key (#1870), read from the checkout by the loader.
test_toml_required_checks_refused_on_gitlab() {
    local repo
    repo="$(mk_forge_repo "git@gitlab.example.com:o/r.git")"
    command mkdir -p "$repo/.claude" "$repo/sub"
    command printf 'schema_version = 1\n[ci_wait]\nrequired_checks = ["Merge gate"]\n' >"$repo/librarian.toml"
    run_disp "$repo/sub" HOME="$SB" -- 7 --level 3
    assert_exit 2 "$RC" "GitLab + librarian.toml required_checks -> exit 2, never dropped"
    assert_contains "$ERR" "librarian.toml declares ci_wait.required_checks, which has no GitLab meaning" "the refusal names the file and key"
    assert_equals "<not called>" "$(waiter_argv)" "librarian.toml: refused before the waiter runs"
    # It decides for the key it sets, and the YAML file for one it does not.
    command printf 'schema_version = 1\n[ci_wait]\nrequired_checks = []\n' >"$repo/librarian.toml"
    command printf 'required_checks: Merge gate\n' >"$repo/.claude/ci-wait.yml"
    run_disp "$repo" HOME="$SB" -- 7 --level 3
    assert_exit 0 "$RC" "an empty list in librarian.toml declares nothing"
    command printf 'schema_version = 1\n[ci_wait]\nallow_unverified_required = true\n' >"$repo/librarian.toml"
    run_disp "$repo" HOME="$SB" -- 7 --level 3
    assert_exit 2 "$RC" "a librarian.toml without the key leaves the YAML file's declaration"
    assert_contains "$ERR" ".claude/ci-wait.yml declares required_checks" "and that file is named"
    command printf 'schema_version = 1\n[ci_wait]\nrequired_checks = "x"\n' >"$repo/librarian.toml"
    run_disp "$repo" HOME="$SB" -- 7 --level 3
    assert_exit 3 "$RC" "an unusable librarian.toml on GitLab is exit 3"
    assert_equals "<not called>" "$(waiter_argv)" "unusable librarian.toml: refused before the waiter runs"
    command rm "${repo:?}/librarian.toml" "${repo:?}/.claude/ci-wait.yml"
    command printf 'schema_version = 1\n[ci_wait]\nrequired_checks = ["Merge gate"]\n' >"$repo/.librarian.toml"
    run_disp "$repo" HOME="$SB" -- 7 --level 3
    assert_exit 3 "$RC" "a .librarian.toml on GitLab is refused, not ignored"
    assert_equals "<not called>" "$(waiter_argv)" ".librarian.toml: refused before the waiter runs"
}

# The layouts that cw_locate_config reads or refuses are read or refused here too — a
# separate, weaker copy failed open on them (#1450 review, cycle 3).
test_repo_config_layouts_on_gitlab() {
    local repo
    repo="$(mk_forge_repo "git@gitlab.example.com:o/r.git")"
    command mkdir -p "$repo/.claude"
    command printf '  required_checks: Merge gate\n' >"$repo/.claude/ci-wait.yml"
    run_disp "$repo" -- 7 --level 3
    assert_exit 2 "$RC" "an INDENTED required_checks on GitLab is still a declaration (exit 2)"
    command printf '# required_checks: Merge gate\n' >"$repo/.claude/ci-wait.yml"
    run_disp "$repo" -- 7 --level 3
    assert_exit 0 "$RC" "a commented-out required_checks is not a declaration"

    command printf 'required_checks: Merge gate\n' >"$repo/.claude/ci-wait.yml"
    run_disp "$repo/.git" -- 7 --level 3
    assert_exit 2 "$RC" "cwd inside .git: the main work tree's declaration is still refused"
    assert_equals "<not called>" "$(waiter_argv)" "cwd inside .git: refused before the waiter runs"

    command rm -f "$repo/.claude/ci-wait.yml"
    command ln -s "$repo/.claude/missing.yml" "$repo/.claude/ci-wait.yml"
    run_disp "$repo" -- 7 --level 3
    assert_exit 3 "$RC" "a dangling ci-wait.yml symlink on GitLab is exit 3, never 'none declared'"
    assert_contains "$ERR" "not a readable file" "the dangling symlink is named"
    assert_equals "<not called>" "$(waiter_argv)" "dangling symlink: refused before the waiter runs"

    # git succeeding with a toplevel that is not a directory.
    local gitstub="$SB/gitstub-top"
    command mkdir -p "$gitstub"
    command printf '#!/usr/bin/env bash\necho "%s/no-such-dir"\n' "$SB" >"$gitstub/git"
    command chmod +x "$gitstub/git"
    run_disp "$repo" PATH="$gitstub:$STUB_BIN:$PATH" -- 7 --level 3 --platform glab
    assert_exit 3 "$RC" "a non-directory toplevel fails closed"
    assert_contains "$ERR" "not a directory" "the error says why"
}

test_flag_shaped_value_is_not_a_flag() {
    local repo
    repo="$(mk_forge_repo "git@gitlab.example.com:o/r.git")"
    run_disp "$repo" -- 7 --level 3 --expect-head --repo
    assert_exit 0 "$RC" "--expect-head's value '--repo' is not read as the --repo flag"
    assert_equals "7 --level 3 --expect-head --repo " "$(waiter_argv)" \
        "the value is forwarded for the GitLab waiter to validate"
}

test_no_origin_falls_back_to_first_remote() {
    local repo
    repo="$(mk_forge_repo "git@gitlab.example.com:o/r.git")"
    command env -uBASH_ENV "${CIW_GIT_SCRUB[@]/#/-u}" git -C "${repo:?}" remote rename origin lab
    run_disp "$repo" -- 7 --level 3
    assert_exit 0 "$RC" "no origin: the first 'git remote -v' line decides"
    assert_equals "7 --level 3 " "$(waiter_argv)" "no origin + a GitLab remote: dispatched to the GitLab waiter"
}

# gitlab. is matched on the HOST: a GitHub repo whose path holds it stays on gh,
# and every URL shape git accepts still finds a GitLab host.
test_detection_matches_the_host_only() {
    local url repo
    for url in "https://github.com/o/gitlab.tools" "git@github.com:o/gitlab.js.git" \
        "ssh://git@github.com/o/my-gitlab.mirror.git"; do
        repo="$(mk_forge_repo "$url")"
        run_disp "$repo" -- 7 --level 3 --require-check build
        assert_equals "<not called>" "$(waiter_argv)" "GitHub host, gitlab. in the path stays on gh: $url"
        assert_not_contains "$ERR" "has no GitLab meaning" "no GitLab refusal for $url"
    done
    for url in "https://gitlab.com/o/r.git" "git@gitlab.example.com:o/r.git" \
        "ssh://git@gitlab.corp.example:2222/o/r.git" "https://user@gitlab.example.com/o/r"; do
        repo="$(mk_forge_repo "$url")"
        run_disp "$repo" -- 7 --level 3
        assert_equals "7 --level 3 " "$(waiter_argv)" "GitLab host dispatches: $url"
    done
}

# End to end: the REAL ci-wait-gitlab.sh behind the real dispatcher accepts every
# argument the recipe forwards. A glab stub that always fails takes the run to
# the waiter's tool-error exit (3); a usage error (2) would mean a forwarded
# flag the real waiter does not know — which the argv-recording stub cannot see.
test_real_gitlab_waiter_accepts_the_recipe() {
    local d="$SB/real-gl"
    command mkdir -p "$d"
    command printf '#!/usr/bin/env bash\necho "glab stub: refused" >&2\nexit 1\n' >"$d/glab"
    command chmod +x "$d/glab"
    RC=0
    OUT="$(CIW_CWD="$SB" cw_env PATH="$d:$STUB_BIN:$PATH" "$CW" 7 --platform glab --level 3 \
        --expect-head "$SHA_A" --interval 0 --elapsed-min 0 --extensions-used 0 2>&1)" || RC=$?
    assert_exit 3 "$RC" "MR recipe: the real GitLab waiter parsed every forwarded flag (tool error, not usage)"
    assert_contains "$OUT" "ci-wait-gitlab:" "MR recipe: the real GitLab waiter ran"
    RC=0
    OUT="$(CIW_CWD="$SB" cw_env PATH="$d:$STUB_BIN:$PATH" "$CW" --platform glab --sha "$SHA_A" --level 3 \
        --interval 0 2>&1)" || RC=$?
    assert_exit 3 "$RC" "--sha mode: the real GitLab waiter parsed every forwarded flag"
    assert_contains "$OUT" "ci-wait-gitlab:" "--sha mode: the real GitLab waiter ran (not a dispatcher exit 3)"
    # A GitHub-only flag spelled --flag=value is classified by the dispatcher
    # too (#1471), so it is refused by name before the real waiter runs.
    RC=0
    OUT="$(CIW_CWD="$SB" cw_env PATH="$d:$STUB_BIN:$PATH" "$CW" 7 --platform glab --level 3 \
        --require-check=build 2>&1)" || RC=$?
    assert_exit 2 "$RC" "--require-check=build on GitLab is still a usage error, never dropped"
    assert_contains "$OUT" "--require-check has no GitLab meaning" "...refused by name by the dispatcher"
}

# A missing or non-executable GitLab waiter is a tool error (3), never the
# 126/127 an exec would return outside the waiter contract.
test_missing_gitlab_waiter_is_exit_3() {
    local repo
    repo="$(mk_forge_repo "git@gitlab.example.com:o/r.git")"
    command chmod 644 "$DISP_DIR/ci-wait-gitlab.sh"
    run_disp "$repo" -- 7 --level 3
    command chmod 755 "$DISP_DIR/ci-wait-gitlab.sh"
    assert_exit 3 "$RC" "a non-executable ci-wait-gitlab.sh -> exit 3"
    assert_contains "$ERR" "missing or not executable" "the missing waiter is named"
    command mv "$DISP_DIR/ci-wait-gitlab.sh" "$DISP_DIR/ci-wait-gitlab.sh.off"
    run_disp "$repo" -- 7 --level 3
    command mv "$DISP_DIR/ci-wait-gitlab.sh.off" "$DISP_DIR/ci-wait-gitlab.sh"
    assert_exit 3 "$RC" "a missing ci-wait-gitlab.sh -> exit 3"
}

# The locator's other two layouts, on the GitLab path: a bare repo has no work
# tree, so nothing is declared and the wait dispatches; a --separate-git-dir
# gitdir cannot name its work tree, so the check fails closed (exit 3) instead
# of guessing "none declared" and handing off.
test_repo_config_bare_and_separate_gitdir_on_gitlab() {
    local g=(command env -uBASH_ENV "${CIW_GIT_SCRUB[@]/#/-u}" git)
    local bare="$SB/gl-bare.git" wt="$SB/gl-sep-wt" gd="$SB/gl-sep-gd"
    "${g[@]}" init -q --bare "$bare" >/dev/null 2>&1
    "${g[@]}" -C "${bare:?}" remote add origin "git@gitlab.example.com:o/r.git"
    assert_file_exists "$bare/HEAD" "a bare GitLab sandbox repo was built"
    run_disp "$bare" -- 7 --level 3
    assert_exit 0 "$RC" "a bare GitLab repo declares nothing: dispatched"
    assert_equals "7 --level 3 " "$(waiter_argv)" "bare repo: the GitLab waiter ran"

    "${g[@]}" init -q --separate-git-dir "$gd" "$wt" >/dev/null 2>&1
    "${g[@]}" -C "${wt:?}" remote add origin "git@gitlab.example.com:o/r.git"
    assert_file_exists "$gd/HEAD" "a --separate-git-dir GitLab sandbox was built"
    command mkdir -p "$wt/.claude"
    command printf 'required_checks: Merge gate\n' >"$wt/.claude/ci-wait.yml"
    run_disp "$gd" -- 7 --level 3
    assert_exit 3 "$RC" "inside a separate gitdir on GitLab: fail closed, never 'none declared'"
    assert_contains "$ERR" "not a <worktree>/.git layout" "the refusal says why"
    assert_equals "<not called>" "$(waiter_argv)" "separate gitdir: refused before the waiter runs"
    run_disp "$wt" -- 7 --level 3
    assert_exit 2 "$RC" "from the separate-gitdir work tree the declaration is refused (exit 2)"
}
