# shellcheck shell=bash
# ci-wait.sh repo config: .claude/ci-wait.yml (#1342).
#
# Sourced, not executed: dispatched by tests/validate-ci-wait.sh, which sources
# the shared stubs/helpers (tests/lib/ci-wait-sandbox.sh) first.
#
# The declaration has to reach the waiter with NO recipe change, from inside a
# linked worktree (where a golem runs), so the fixture commits the file to a
# sandbox repo and runs ci-wait.sh from a `git worktree add` of it.

ONLY_BUILD='[{"bucket":"pass","name":"build"}]'
WITH_GATE='[{"bucket":"pass","name":"build"},{"bucket":"pass","name":"Merge gate"}]'

# mk_config_repo <yml-body> — a sandbox repo with .claude/ci-wait.yml committed,
# plus a linked worktree of it. Sets CFG_MAIN and CFG_WT.
mk_config_repo() {
    CFG_MAIN="$(command mktemp -d "$SB/cfg.XXXXXX")"
    CFG_WT="$CFG_MAIN.wt"
    command mkdir -p "$CFG_MAIN/.claude"
    command printf '%s\n' "$1" >"$CFG_MAIN/.claude/ci-wait.yml"
    cfg_git init -q &&
        cfg_git add .claude/ci-wait.yml &&
        cfg_git -c user.name=t -c user.email=t@t commit -q -m cfg &&
        cfg_git worktree add -q -b wt "$CFG_WT"
}

# mk_cfg <yml-body> — mk_config_repo, asserting it worked: a sandbox that could
# not be built must FAIL the case, never return early as a silent pass.
mk_cfg() {
    local rc=0
    mk_config_repo "$1" || rc=$?
    assert_exit 0 "$rc" "sandbox repo + linked worktree built"
    return "$rc"
}

cfg_git() {
    command env -uBASH_ENV "${CIW_GIT_SCRUB[@]/#/-u}" git -C "$CFG_MAIN" "$@" >/dev/null 2>&1
}

# run_cfg <cwd> <env-assignments>... -- <args>... — run_cw from <cwd>, with the
# opt-in and declaration envs scrubbed so an operator's exports cannot decide.
run_cfg() {
    local cwd="$1" envs=()
    shift
    while [ "$#" -gt 0 ] && [ "$1" != -- ]; do
        envs+=("$1")
        shift
    done
    [ "$#" -gt 0 ] || {
        command printf 'run_cfg: missing the -- separator\n' >&2
        return 2
    }
    shift
    RC=0
    OUT="$(CIW_CWD="$cwd" cw_env env -uLIBRARIAN_CI_WAIT_ALLOW_UNVERIFIED_REQUIRED \
        -uLIBRARIAN_CI_WAIT_REQUIRED_CHECKS -uLIBRARIAN_CI_WAIT_IGNORED_CHECKS \
        ${envs[@]+"${envs[@]}"} "$CW" "$@" --interval 0 2>&1)" || RC=$?
}

# AC3: the committed file reaches the waiter from inside a linked worktree.
test_repo_config_reaches_worktree() {
    need_jq || return 0
    mk_cfg 'required_checks: Merge gate' || return 0
    assert_file_exists "$CFG_WT/.claude/ci-wait.yml" "the worktree carries the committed file"
    reset "$ONLY_BUILD"
    run_cfg "$CFG_WT" -- 7 --level 2
    assert_exit 8 "$RC" "an unlisted file-declared check is pending, never pass"
    assert_equals "pending" "$(val result "$OUT")" "result=pending"
    assert_equals "1" "$(val required_verified "$OUT")" "the checks API judged a declared gate"
    assert_contains "$OUT" ".claude/ci-wait.yml requires: Merge gate" "the declaration is announced"
    reset "$WITH_GATE"
    run_cfg "$CFG_WT" -- 7 --level 3
    assert_exit 0 "$RC" "passes once the declared check is listed green"
    # The primary checkout reads it the same way.
    reset "$ONLY_BUILD"
    run_cfg "$CFG_MAIN" -- 7 --level 2
    assert_exit 8 "$RC" "the primary checkout applies it too"
}

# AC2: no file, no repo, or --repo -> exactly the pre-#1342 behaviour.
test_repo_config_absent_is_unchanged() {
    need_jq || return 0
    reset "$ONLY_BUILD"
    run_cfg "$SB" -- 7 --level 3
    assert_exit 0 "$RC" "not a git repo: nothing declared"
    assert_equals "-" "$(val required_verified "$OUT")" "required_verified=- outside a repo"
    assert_not_contains "$OUT" "ci-wait.yml" "no announcement outside a repo"
    mk_cfg 'required_checks: Merge gate' || return 0
    command rm -f "$CFG_WT/.claude/ci-wait.yml"
    reset "$ONLY_BUILD"
    run_cfg "$CFG_WT" -- 7 --level 3
    assert_exit 0 "$RC" "a repo with no file: nothing declared"
    assert_equals "-" "$(val required_verified "$OUT")" "required_verified=- with no file"
    reset "$ONLY_BUILD"
    run_cfg "$CFG_MAIN" -- 7 --level 3 --repo o/r
    assert_exit 0 "$RC" "--repo names another repository: the file is not read"
    assert_not_contains "$OUT" "ci-wait.yml" "no announcement under --repo"
}

test_repo_config_comma_list() {
    need_jq || return 0
    mk_cfg 'required_checks: "Merge gate, Deploy"   # both' || return 0
    reset "$WITH_GATE"
    run_cfg "$CFG_WT" -- 7 --level 2
    assert_exit 8 "$RC" "Deploy is unlisted: pending"
    assert_contains "$OUT" "requires: Deploy" "the second name is declared"
    reset '[{"bucket":"pass","name":"Merge gate"},{"bucket":"pass","name":"Deploy"}]'
    run_cfg "$CFG_WT" -- 7 --level 3
    assert_exit 0 "$RC" "both listed: pass"
    # A name also passed as a flag is declared once, not twice.
    reset 'PAT403'
    runs "$SHA_A" "[$(run_json CI 2026-01-01T00:00:00Z completed success)]"
    run_cfg "$CFG_WT" -- 7 --level 3 --require-check "Deploy"
    assert_contains "$OUT" "2 required check(s)" "a flag-and-file name counts once"
}

# A tiered review wait ignores the gate; a file name gives way, a flag name doesn't.
test_repo_config_ignored_name_is_dropped() {
    need_jq || return 0
    mk_cfg 'required_checks: Merge gate' || return 0
    reset "$ONLY_BUILD"
    run_cfg "$CFG_WT" -- 7 --level 3 --ignore-check "Merge gate"
    assert_exit 0 "$RC" "a file name the caller ignores is not a usage error"
    assert_contains "$OUT" "but this wait ignores it" "the drop is announced"
    assert_equals "-" "$(val required_verified "$OUT")" "nothing left declared"
    reset "$ONLY_BUILD"
    run_cfg "$CFG_WT" LIBRARIAN_CI_WAIT_IGNORED_CHECKS='Merge gate' -- 7 --level 3
    assert_exit 0 "$RC" "the env spelling of the ignore drops it too"
    # Dropped means no #1347 refusal under the PAT fallback either.
    reset 'PAT403'
    runs "$SHA_A" "[$(run_json CI 2026-01-01T00:00:00Z completed success)]"
    run_cfg "$CFG_WT" -- 7 --level 3 --ignore-check "Merge gate"
    assert_exit 0 "$RC" "an ignored file name does not fail closed on the fallback"
    # A flag name in the same conflict keeps #1329's usage error.
    reset "$ONLY_BUILD"
    run_cfg "$CFG_WT" -- 7 --level 3 --require-check "Merge gate" --ignore-check "Merge gate"
    assert_exit 2 "$RC" "flag required + ignored stays a usage error"
}

# #1347 interaction: allow_unverified_required covers the FILE's names only.
test_repo_config_pat_fallback() {
    need_jq || return 0
    mk_cfg 'required_checks: Merge gate' || return 0
    reset 'PAT403'
    runs "$SHA_A" "[$(run_json CI 2026-01-01T00:00:00Z completed success)]"
    run_cfg "$CFG_WT" -- 7 --level 3
    assert_refused "file declaration, key absent"
    assert_contains "$OUT" "its allow_unverified_required: true opts in" \
        "a file-only refusal names the file's opt-in too"
    mk_cfg "required_checks: Merge gate
allow_unverified_required: false" || return 0
    reset 'PAT403'
    runs "$SHA_A" "[$(run_json CI 2026-01-01T00:00:00Z completed success)]"
    run_cfg "$CFG_WT" -- 7 --level 3
    assert_refused "file declaration, key false"
    # The flag opt-in still covers a file declaration.
    reset 'PAT403'
    runs "$SHA_A" "[$(run_json CI 2026-01-01T00:00:00Z completed success)]"
    run_cfg "$CFG_WT" -- 7 --level 3 --allow-unverified-required
    assert_exit 0 "$RC" "key false + flag opt-in judges by runs"
    assert_contains "$OUT" "judging by workflow runs only (--allow-unverified-required)" "the notice names the flag"
    assert_equals "0" "$(val required_verified "$OUT")" "and says required_verified=0"
    mk_cfg "required_checks: Merge gate
allow_unverified_required: true" || return 0
    reset 'PAT403'
    runs "$SHA_A" "[$(run_json CI 2026-01-01T00:00:00Z completed success)]"
    run_cfg "$CFG_WT" -- 7 --level 3
    assert_exit 0 "$RC" "key true: the file's own names are judged by runs"
    assert_equals "0" "$(val required_verified "$OUT")" "key true pass is required_verified=0"
    assert_equals "actions" "$(val source "$OUT")" "decided by the Actions fallback"
    assert_contains "$OUT" "judging by workflow runs only (.claude/ci-wait.yml allow_unverified_required: true)" \
        "the notice names the file as the opt-in, not a flag nobody passed"
    # The file's key does not opt in a flag/env name.
    reset 'PAT403'
    runs "$SHA_A" "[$(run_json CI 2026-01-01T00:00:00Z completed success)]"
    run_cfg "$CFG_WT" -- 7 --level 3 --require-check "Deploy"
    assert_refused "key true + a flag name"
    assert_not_contains "$OUT" "every declaration here comes from" \
        "a flag name is not told the file's key would cover it"
    reset 'PAT403'
    runs "$SHA_A" "[$(run_json CI 2026-01-01T00:00:00Z completed success)]"
    run_cfg "$CFG_WT" LIBRARIAN_CI_WAIT_REQUIRED_CHECKS='Deploy' -- 7 --level 3
    assert_refused "key true + an env name"
}

# A declaration that cannot be read must not read as "nothing declared".
test_repo_config_malformed_is_usage_error() {
    local body
    for body in 'required_checks:' 'required_checks:   # none' "required_checks:
  - Merge gate" 'required_checks: Merge gate,' "required_checks: Merge gate
allow_unverified_required: maybe" 'required_check: Merge gate' \
        'required_checks : Merge gate' '  required_checks: Merge gate' "ci:
  required_checks: Deploy" "$(command printf '\357\273\277required_checks: Merge gate')" \
        "required_checks: Merge gate
required_checks: Deploy" 'required_checks: "Merge gate' \
        'required_checks: "Merge gate" junk' 'allow_unverified_required: "true" x'; do
        mk_cfg "$body" || return 0
        reset "$ONLY_BUILD"
        run_cfg "$CFG_WT" -- 7 --level 3
        assert_exit 2 "$RC" "malformed ci-wait.yml is a usage error: $(command printf '%s' "$body" | command tr '\n' '|')"
        assert_contains "$OUT" "ci-wait: .claude/ci-wait.yml:" "the error names the file to fix"
        assert_equals "0" "$(polls)" "and stops before polling"
    done
    # The list form gets the hint that names its fix, not just "empty".
    mk_cfg "required_checks:
  - Merge gate" || return 0
    run_cfg "$CFG_WT" -- 7 --level 3
    assert_contains "$OUT" "a YAML list is not read" "the list form is told how to fix it"
}

# A quoted ci-wait.yml line or git error reaches a terminal: control bytes are
# shown as `?`, never emitted, and the excerpt is bounded (#1404).
test_repo_config_excerpts_are_sanitized() {
    local esc c1 rlo long flag gitstub
    esc="$(command printf '\033')"
    c1="$(command printf '\302\233')"
    rlo="$(command printf '\342\200\256')"
    # An unknown-key line carrying a colour escape.
    mk_cfg "$(command printf 'evil: \033[31mred\033[0m')" || return 0
    reset "$ONLY_BUILD"
    run_cfg "$CFG_WT" -- 7 --level 3
    assert_exit 2 "$RC" "an escape-bearing unknown line is still a usage error"
    assert_not_contains "$OUT" "$esc" "no ESC byte reaches the output"
    assert_contains "$OUT" "'evil: ?[31mred?[0m'" "the escape is shown as '?'"
    # An indented line carrying a UTF-8 C1 CSI and a bidi override.
    mk_cfg "$(command printf '  x\302\233y\342\200\256z')" || return 0
    reset "$ONLY_BUILD"
    run_cfg "$CFG_WT" -- 7 --level 3
    assert_exit 2 "$RC" "an indented C1/bidi line is a usage error"
    assert_not_contains "$OUT" "$c1" "no C1 control reaches the output"
    assert_not_contains "$OUT" "$rlo" "no bidi override reaches the output"
    assert_contains "$OUT" "x?y?z" "each is shown as '?'"
    # Every EXCERPT_CTL entry (#1024), written out here rather than read from the
    # script. A dot follows each, so a survivor breaks the run of `?.` pairs.
    local o c line="  x" want="x"
    for o in 001 002 003 004 005 006 007 010 013 014 016 017 020 021 022 023 \
        024 025 026 027 030 031 032 033 034 035 036 037 177 \
        302\\2{0,1,2,3}{0,1,2,3,4,5,6,7} \
        342\\200\\{213,214,215,216,217,252,253,254,255,256} \
        342\\201\\{240,246,247,250,251} 330\\234 357\\273\\277; do
        # shellcheck disable=SC2059 # the format IS the octal escape
        command printf -v c "\\$o"
        line="${line}${c}."
        want="${want}?."
    done
    assert_equals "157" "${#want}" "the fixture holds all 78 entries (x, then two characters each)"
    mk_cfg "$line" || return 0
    reset "$ONLY_BUILD"
    run_cfg "$CFG_WT" -- 7 --level 3
    assert_exit 2 "$RC" "a line holding every entry is a usage error"
    assert_contains "$OUT" "$want'" "every entry is shown as '?', one for one"
    # The invisible Cf characters of #1807, the same way. Three lines, because a
    # quoted line is cut at 200 characters: the tag block fills the last two.
    local group n
    for group in 0 200 201; do
        line="  x" want="x" n=64
        if [ "$group" = 0 ]; then
            n=27
            set -- 302\\255 341\\240\\216 \
                342\\201\\{241,242,243,244,252,253,254,255,256,257} \
                357\\277\\{271,272,273} 360\\233\\262\\{240,241,242,243} \
                360\\235\\205\\{263,264,265,266,267,270,271,272}
        else
            set -- 363\\240\\"$group"\\2{0,1,2,3,4,5,6,7}{0,1,2,3,4,5,6,7}
        fi
        assert_equals "$n" "$#" "group $group holds $n characters"
        for o in "$@"; do
            # shellcheck disable=SC2059 # the format IS the octal escape
            command printf -v c "\\$o"
            line="${line}${c}."
            want="${want}?."
        done
        mk_cfg "$line" || return 0
        reset "$ONLY_BUILD"
        run_cfg "$CFG_WT" -- 7 --level 3
        assert_exit 2 "$RC" "a line of invisible characters (group $group) is a usage error"
        assert_contains "$OUT" "$want'" "every character of group $group is shown as '?'"
    done
    # The variation selectors (#1828): U+E0100-E01EF and every member of a run
    # become `?`, and so does U+FE0F after a space or a replaced character. One
    # after a visible character is kept, because it can change how that is drawn.
    local fe0f
    fe0f="$(command printf '\357\270\217')"
    mk_cfg "$(command printf '  x\363\240\204\200.\363\240\207\257.a\357\270\217\357\270\216.b\357\270\217\363\240\204\200.c \357\270\217.d\342\200\213\357\270\217.e\357\270\217.')" || return 0
    reset "$ONLY_BUILD"
    run_cfg "$CFG_WT" -- 7 --level 3
    assert_exit 2 "$RC" "a line of variation selectors is a usage error"
    assert_contains "$OUT" "x?.?.a??.b??.c ?.d??.e${fe0f}.'" "hidden selectors are shown as '?', a single one after a visible character is kept"
    # The fillers (#1837): a run becomes `?`, in any mix with the selectors, and
    # one alone is kept, because it occurs in real text.
    local filler
    filler="$(command printf '\342\240\200')"
    mk_cfg "$(command printf '  x\315\217\342\240\200.a\342\240\200\357\270\217\343\205\244.b\342\240\200\363\240\204\200.c\342\240\200.')" || return 0
    reset "$ONLY_BUILD"
    run_cfg "$CFG_WT" -- 7 --level 3
    assert_exit 2 "$RC" "a line of fillers is a usage error"
    assert_contains "$OUT" "x??.a???.b??.c${filler}.'" "a run of fillers is shown as '?', a single one is kept"
    # A bad value in a known key: the `got '...'` quote is sanitized too.
    mk_cfg "$(command printf 'allow_unverified_required: t\033rue')" || return 0
    reset "$ONLY_BUILD"
    run_cfg "$CFG_WT" -- 7 --level 3
    assert_exit 2 "$RC" "an escape in a value is a usage error"
    assert_not_contains "$OUT" "$esc" "no ESC byte from a quoted value"
    # A 1000-character line is quoted to the bound, not whole.
    long="$(command printf 'x%.0s' $(command seq 1 1000))"
    mk_cfg "unknown_$long" || return 0
    reset "$ONLY_BUILD"
    run_cfg "$CFG_WT" -- 7 --level 3
    assert_exit 2 "$RC" "a long unknown line is a usage error"
    # The exact cut: 200 characters, then `...`, then the closing quote. USAGE
    # holds `NAME]...` too, so a bare "..." would pass with no truncation at all.
    long="unknown_$long"
    assert_contains "$OUT" "'${long:0:200}...'" "the excerpt is cut at 200 chars and marked"
    assert_not_contains "$OUT" "'${long:0:201}" "and not one character later"
    # A C locale counts bytes, so the cut made before the clean-up must leave room
    # for 4-byte characters, each of which becomes one `?` (#1828).
    mk_cfg "$(command printf '%250s' '' | command sed "s/ /$(command printf '\363\240\204\200')/g")" || return 0
    reset "$ONLY_BUILD"
    run_cfg "$CFG_WT" LC_ALL=C -- 7 --level 3
    long="$(command printf '%200s' '')"
    assert_contains "$OUT" "'${long// /?}...'" "250 hidden characters are cut at 200 in a C locale"
    # DEL and a BOM mid-line, and an ESC inside a declared check name: refused
    # (it can match no real check, and required_jq is printed raw later).
    mk_cfg "$(command printf 'odd: a\177b\357\273\277c')" || return 0
    reset "$ONLY_BUILD"
    run_cfg "$CFG_WT" -- 7 --level 3
    assert_contains "$OUT" "'odd: a?b?c'" "DEL and a BOM are shown as '?'"
    mk_cfg "$(command printf 'required_checks: Bu\033ild')" || return 0
    reset "$ONLY_BUILD"
    run_cfg "$CFG_WT" -- 7 --level 3
    assert_exit 2 "$RC" "a file check name with an ESC is a usage error"
    assert_contains "$OUT" "control or invisible character: 'Bu?ild'" "the refusal names it, neutralised"
    assert_not_contains "$OUT" "$esc" "no ESC byte from a declared check name"
    assert_equals "0" "$(polls)" "and stops before polling"
    # The same rule for the flag forms, required and ignored (a TAB included).
    reset "$ONLY_BUILD"
    run_cfg "$SB" -- 7 --level 3 --require-check "$(command printf 'a\033b')"
    assert_exit 2 "$RC" "a --require-check name with an ESC is a usage error"
    assert_not_contains "$OUT" "$esc" "no ESC byte from a --require-check name"
    reset "$ONLY_BUILD"
    run_cfg "$SB" -- 7 --level 3 --ignore-check "$(command printf 'a\tb')"
    assert_exit 2 "$RC" "an --ignore-check name with a TAB is a usage error"
    assert_contains "$OUT" "ignored check name may not contain a control" "the ignored rule fires"
    # A name holding one U+FE0F after a visible character (an emoji) is legal, and
    # one holding a run of selectors is not (#1828).
    reset "$ONLY_BUILD"
    run_cfg "$SB" -- 7 --level 3 --ignore-check "$(command printf '\342\232\240\357\270\217 lint')"
    assert_exit 0 "$RC" "an emoji check name is accepted"
    assert_not_contains "$OUT" "may not contain a control" "and not refused"
    reset "$ONLY_BUILD"
    run_cfg "$SB" -- 7 --level 3 --ignore-check "$(command printf 'a\357\270\217\357\270\217')"
    assert_exit 2 "$RC" "a check name with a run of variation selectors is a usage error"
    assert_contains "$OUT" "invisible character: 'a??'" "the refusal shows the run"
    # The same for the fillers (#1837): one is legal, a run is not.
    reset "$ONLY_BUILD"
    run_cfg "$SB" -- 7 --level 3 --ignore-check "$(command printf 'a\343\205\244b')"
    assert_exit 0 "$RC" "a check name with one filler is accepted"
    for flag in --require-check --ignore-check; do
        reset "$ONLY_BUILD"
        run_cfg "$SB" -- 7 --level 3 "$flag" "$(command printf 'a\343\205\244\342\240\200')"
        assert_exit 2 "$RC" "$flag: a check name with a run of fillers is a usage error"
        assert_contains "$OUT" "invisible character: 'a??'" "$flag: the refusal shows the run"
    done
    # An oversized name is refused before anything reads all of it: 80 KB of
    # selectors took minutes when each one was judged in a loop.
    long="$(command printf '%20000s' '')"
    long="${long// /$(command printf 'a\357\270\217')}"
    for flag in --require-check --ignore-check; do
        reset "$ONLY_BUILD"
        run_cfg "$SB" -- 7 --level 3 "$flag" "$long"
        assert_exit 2 "$RC" "$flag: an oversized name is a usage error"
        assert_contains "$OUT" "check name is over 1000 characters: 'a" "$flag: the refusal says why"
    done
    # The limit itself: 1000 characters is a name, 1001 is not.
    long="$(command printf '%1000s' '')"
    long="${long// /x}"
    reset "$ONLY_BUILD"
    run_cfg "$SB" -- 7 --level 3 --ignore-check "$long"
    assert_exit 0 "$RC" "a check name of 1000 characters is accepted"
    reset "$ONLY_BUILD"
    run_cfg "$SB" -- 7 --level 3 --ignore-check "${long}x"
    assert_exit 2 "$RC" "a check name of 1001 characters is a usage error"
    # Required has its own copy of the limit. Naming the check both ways stops the
    # run right after both names are accepted, instead of waiting for the check.
    reset "$ONLY_BUILD"
    run_cfg "$SB" -- 7 --level 3 --require-check "$long" --ignore-check "$long"
    assert_exit 2 "$RC" "a name both required and ignored is a usage error"
    assert_not_contains "$OUT" "over 1000 characters" "a required name of 1000 characters is not too long"
    reset "$ONLY_BUILD"
    run_cfg "$SB" -- 7 --level 3 --require-check "${long}x"
    assert_exit 2 "$RC" "a required name of 1001 characters is a usage error"
    assert_contains "$OUT" "required check name is over 1000 characters" "and the refusal says why"
    # git stderr quoted by die_config: an ESC there is neutralised as well.
    mk_cfg 'required_checks: Merge gate' || return 0
    gitstub="$SB/gitstub-esc"
    command mkdir -p "$gitstub"
    command cat >"$gitstub/git" <<'STUB'
#!/usr/bin/env bash
printf 'fatal: refused \033]0;pwned\007 here\n' >&2
exit 128
STUB
    command chmod +x "$gitstub/git"
    reset "$ONLY_BUILD"
    run_cfg "$CFG_WT" PATH="$gitstub:$STUB_BIN:$PATH" -- 7 --level 3
    assert_exit 3 "$RC" "a git failure still fails closed"
    assert_not_contains "$OUT" "$esc" "no ESC byte from git's stderr"
    assert_contains "$OUT" "fatal: refused ?]0;pwned? here" "git's error is quoted, neutralised"
}

# A declaration that exists but cannot be READ fails closed at exit 3 (#1342
# review): a git that cannot locate the checkout, or a file that is not a
# readable regular file, must not read as "nothing declared".
test_repo_config_unreadable_fails_closed() {
    need_jq || return 0
    local gitstub
    mk_cfg 'required_checks: Merge gate' || return 0
    # git refusing the checkout for a reason other than "not a repo".
    gitstub="$SB/gitstub"
    command mkdir -p "$gitstub"
    command cat >"$gitstub/git" <<'STUB'
#!/usr/bin/env bash
echo "fatal: detected dubious ownership in repository" >&2
exit 128
STUB
    command chmod +x "$gitstub/git"
    reset "$ONLY_BUILD"
    run_cfg "$CFG_WT" PATH="$gitstub:$STUB_BIN:$PATH" -- 7 --level 3
    assert_exit 3 "$RC" "a git failure other than 'not a repo' fails closed"
    assert_contains "$OUT" "dubious ownership" "the git error is quoted"
    assert_not_contains "$OUT" "result=" "no verdict reaches stdout"
    assert_equals "0" "$(polls)" "and stops before polling"
    # git succeeding with a toplevel that is not a directory.
    command cat >"$gitstub/git" <<STUB
#!/usr/bin/env bash
echo "$SB/no-such-dir"
STUB
    reset "$ONLY_BUILD"
    run_cfg "$CFG_WT" PATH="$gitstub:$STUB_BIN:$PATH" -- 7 --level 3
    assert_exit 3 "$RC" "a non-directory toplevel fails closed"
    assert_contains "$OUT" "not a directory" "the error says why"
    # A directory where the file should be.
    command rm -f "$CFG_WT/.claude/ci-wait.yml"
    command mkdir "$CFG_WT/.claude/ci-wait.yml"
    reset "$ONLY_BUILD"
    run_cfg "$CFG_WT" -- 7 --level 3
    assert_exit 3 "$RC" "a non-file ci-wait.yml fails closed"
    assert_contains "$OUT" "is not a readable file" "the error names the problem"
    # A dangling symlink is still a declaration gone wrong.
    command rmdir "$CFG_WT/.claude/ci-wait.yml"
    command ln -s "$SB/no-such-file" "$CFG_WT/.claude/ci-wait.yml"
    reset "$ONLY_BUILD"
    run_cfg "$CFG_WT" -- 7 --level 3
    assert_exit 3 "$RC" "a dangling ci-wait.yml symlink fails closed"
    # An unreadable file — only meaningful when not root (root reads anything).
    command rm -f "$CFG_WT/.claude/ci-wait.yml"
    command printf 'required_checks: Merge gate\n' >"$CFG_WT/.claude/ci-wait.yml"
    command chmod 000 "$CFG_WT/.claude/ci-wait.yml"
    if [ -r "$CFG_WT/.claude/ci-wait.yml" ]; then
        command chmod 644 "$CFG_WT/.claude/ci-wait.yml"
        skip_test "chmod 000 case: running as root, every file is readable"
        return 0
    fi
    reset "$ONLY_BUILD"
    run_cfg "$CFG_WT" -- 7 --level 3
    command chmod 644 "$CFG_WT/.claude/ci-wait.yml"
    assert_exit 3 "$RC" "an unreadable ci-wait.yml fails closed"
}

# The pure-bash parser's other branches: CRLF, single quotes, column-0 keys,
# and an opt-in with nothing declared.
test_repo_config_parser_shapes() {
    need_jq || return 0
    mk_cfg "$(command printf 'required_checks: Merge gate\r\nallow_unverified_required: false\r')" || return 0
    reset "$WITH_GATE"
    run_cfg "$CFG_WT" -- 7 --level 3
    assert_exit 0 "$RC" "a CRLF file declares 'Merge gate', not 'Merge gate<CR>'"
    assert_equals "1" "$(val required_verified "$OUT")" "and the gate was verified"
    mk_cfg "required_checks: 'Deploy'" || return 0
    reset "$WITH_GATE"
    run_cfg "$CFG_WT" -- 7 --level 2
    assert_exit 8 "$RC" "a single-quoted name is declared (Deploy unlisted: pending)"
    assert_contains "$OUT" "requires: Deploy" "the quotes are stripped"
    # A '#' inside quotes is part of the value (PR #1403 review).
    mk_cfg 'required_checks: "Build #1, Deploy"   # two names' || return 0
    reset '[{"bucket":"pass","name":"Build #1"},{"bucket":"pass","name":"Deploy"}]'
    run_cfg "$CFG_WT" -- 7 --level 3
    assert_exit 0 "$RC" "a quoted value keeps its ' #' and the comment after it is dropped"
    assert_contains "$OUT" "requires: Build #1" "the quoted '#' survives"
    mk_cfg "required_checks: 'Build #1'" || return 0
    reset "$ONLY_BUILD"
    run_cfg "$CFG_WT" -- 7 --level 2
    assert_exit 8 "$RC" "single quotes keep '#' too (Build #1 unlisted: pending)"
    assert_contains "$OUT" "requires: Build #1" "the single-quoted '#' survives"
    mk_cfg 'allow_unverified_required: true' || return 0
    reset "$ONLY_BUILD"
    run_cfg "$CFG_WT" -- 7 --level 3
    assert_exit 0 "$RC" "an opt-in alone declares nothing"
    assert_equals "-" "$(val required_verified "$OUT")" "required_verified=- with no names"
}

# A git that SUCCEEDS but warns on stderr must not corrupt the toplevel path
# (cycle-2 review): the declaration is still read.
test_repo_config_git_warning_on_success() {
    need_jq || return 0
    local gitstub
    mk_cfg 'required_checks: Merge gate' || return 0
    gitstub="$SB/gitwarn"
    command mkdir -p "$gitstub"
    command cat >"$gitstub/git" <<STUB
#!/usr/bin/env bash
echo "warning: some advisory" >&2
echo "$CFG_WT"
STUB
    command chmod +x "$gitstub/git"
    reset "$ONLY_BUILD"
    run_cfg "$CFG_WT" PATH="$gitstub:$STUB_BIN:$PATH" -- 7 --level 2
    assert_exit 8 "$RC" "a warning on success still reads the declaration (pending)"
    assert_contains "$OUT" "requires: Merge gate" "the declaration is announced"
}

# AC1: librarian's OWN committed file declares the gate — every other case here
# uses a synthetic fixture, so this is what fails if the real file regresses.
test_repo_config_librarian_declares_merge_gate() {
    need_jq || return 0
    assert_file_exists "$REPO_ROOT/.claude/ci-wait.yml" "librarian commits .claude/ci-wait.yml"
    reset "$ONLY_BUILD"
    run_cfg "$REPO_ROOT" -- 7 --level 2
    assert_exit 8 "$RC" "with only 'build' listed, librarian's wait is pending"
    assert_contains "$OUT" ".claude/ci-wait.yml requires: Merge gate" "it declares Merge gate"
    assert_equals "1" "$(val required_verified "$OUT")" "judged by the checks API"
}

# A bare repo or a cwd inside .git: git says "must be run in a work tree", but
# gh still resolves the PR there (measured on PR #1403), so the waiter must not
# newly refuse (AC2). A bare repo has no file; inside .git, the main work tree's
# declaration applies — including from a linked worktree's gitdir.
test_repo_config_bare_and_git_dir() {
    need_jq || return 0
    local bare="$SB/bare.git"
    command env -uBASH_ENV "${CIW_GIT_SCRUB[@]/#/-u}" git init -q --bare "$bare" >/dev/null 2>&1
    assert_file_exists "$bare/HEAD" "a bare sandbox repo was built"
    reset "$ONLY_BUILD"
    run_cfg "$bare" -- 7 --level 3
    assert_exit 0 "$RC" "a bare repo declares nothing: unchanged, not exit 3"
    assert_equals "-" "$(val required_verified "$OUT")" "required_verified=- in a bare repo"
    mk_cfg 'required_checks: Merge gate' || return 0
    reset "$ONLY_BUILD"
    run_cfg "$CFG_MAIN/.git" -- 7 --level 2
    assert_exit 8 "$RC" "inside a non-bare .git, the main work tree's declaration applies"
    assert_contains "$OUT" "requires: Merge gate" "the declaration is announced"
    reset "$ONLY_BUILD"
    run_cfg "$CFG_MAIN/.git/worktrees/$(command basename "$CFG_WT")" -- 7 --level 2
    assert_exit 8 "$RC" "a linked worktree's gitdir reads the main work tree's declaration"
    # Inside a plain .git with NO declaration: unchanged (AC2).
    command rm -f "$CFG_MAIN/.claude/ci-wait.yml"
    reset "$ONLY_BUILD"
    run_cfg "$CFG_MAIN/.git" -- 7 --level 3
    assert_exit 0 "$RC" "inside a .git whose work tree declares nothing: unchanged"
    assert_equals "-" "$(val required_verified "$OUT")" "required_verified=- there"
}

# A gitdir that is NOT a plain <worktree>/.git (here --separate-git-dir) does not
# name its work tree by position: refuse rather than guess (PR #1403 review).
test_repo_config_unusual_gitdir_fails_closed() {
    need_jq || return 0
    local wt="$SB/sep-wt" gd="$SB/sep-gd"
    command env -uBASH_ENV "${CIW_GIT_SCRUB[@]/#/-u}" git init -q --separate-git-dir "$gd" "$wt" >/dev/null 2>&1
    assert_file_exists "$gd/HEAD" "a --separate-git-dir sandbox was built"
    command mkdir -p "$wt/.claude"
    command printf 'required_checks: Merge gate\n' >"$wt/.claude/ci-wait.yml"
    reset "$ONLY_BUILD"
    run_cfg "$gd" -- 7 --level 3
    assert_exit 3 "$RC" "inside a separate gitdir the work tree is unknown: fail closed"
    assert_contains "$OUT" "not a <worktree>/.git layout" "the refusal says why"
    assert_not_contains "$OUT" "result=" "no verdict reaches stdout"
    # From the work tree itself the declaration is read normally.
    reset "$ONLY_BUILD"
    run_cfg "$wt" -- 7 --level 2
    assert_exit 8 "$RC" "from the separate-gitdir work tree the declaration applies"
}

# core.worktree: from inside the .git, `git rev-parse --show-toplevel` SUCCEEDS
# and names the configured work tree (measured on PR #1403), so the waiter reads
# THAT tree's declaration, not the .git's parent. Pins the path cycle 6 asked
# about: a guess at the parent here would read the wrong file.
test_repo_config_core_worktree_reads_configured_tree() {
    need_jq || return 0
    local repo="$SB/cwt-repo" elsewhere="$SB/cwt-elsewhere"
    command mkdir -p "$repo" "$elsewhere/.claude"
    command env -uBASH_ENV "${CIW_GIT_SCRUB[@]/#/-u}" git init -q "$repo" >/dev/null 2>&1
    command env -uBASH_ENV "${CIW_GIT_SCRUB[@]/#/-u}" git -C "$repo" config core.worktree "$elsewhere" >/dev/null 2>&1
    assert_file_exists "$repo/.git/HEAD" "a core.worktree sandbox repo was built"
    command printf 'required_checks: Deploy\n' >"$elsewhere/.claude/ci-wait.yml"
    reset "$ONLY_BUILD"
    run_cfg "$repo/.git" -- 7 --level 2
    assert_exit 8 "$RC" "the configured work tree's declaration applies (Deploy unlisted: pending)"
    assert_contains "$OUT" "requires: Deploy" "it is the configured tree's file that was read"
    # A declaration beside the .git, outside the configured tree, is NOT git's
    # work tree and is not read.
    command rm -f "$elsewhere/.claude/ci-wait.yml"
    command mkdir -p "$repo/.claude"
    command printf 'required_checks: Merge gate\n' >"$repo/.claude/ci-wait.yml"
    reset "$ONLY_BUILD"
    run_cfg "$repo/.git" -- 7 --level 3
    assert_exit 0 "$RC" "the .git's parent is not the work tree here: nothing declared"
    assert_not_contains "$OUT" "requires:" "the parent's file is not read"
}
