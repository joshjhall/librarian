# shellcheck shell=bash
# How the scripts pick up librarian.toml (#1388): the `env` subcommand,
# librarian-config-env.sh and its callers. Sourced by tests/validate-librarian-config.sh.

# --- the env subcommand ----------------------------------------------------------

test_env_command() {
    fresh
    expect "no files, nothing to add" 0 "" env
    toml "$SYS" '[worktree]\ndir = "wt"\nlocal_files = ["a", "b*"]\n[golem]\nlevel = 3\nmodel = "s"\n[repo]\ntrusted_roots = ["/t"]\n'
    toml "$REPO" '[golem]\nlevel = 2\nmodel = "r"\n[branch]\nprefix = "x-y/"\n'
    # An empty variable is unset. repo.trusted_roots is the loader's own.
    ENVS=("HOME=$H" "GOLEM_WORKTREE_DIR=" "GOLEM_MODEL=e")
    expect "what the files add" 0 "GOLEM_WORKTREE_DIR${TAB}wt
GOLEM_WORKTREE_LOCAL_FILES${TAB}a b*
GOLEM_LEVEL${TAB}2
GOLEM_BRANCH_PREFIX${TAB}x-y/" env
    # The script that reads a variable judges its value, as it did before.
    ENVS=("HOME=$H" "GOLEM_LEVEL=high" "GOLEM_WORKTREE_DIR=e" "GOLEM_MODEL=e" "GOLEM_WORKTREE_LOCAL_FILES=e")
    expect "a variable that is set is not checked" 0 "GOLEM_BRANCH_PREFIX${TAB}x-y/" env
    toml "$SYS" '[worktree]\nlocal_files = []\n'
    command rm "$REPO"
    ENVS=("HOME=$H")
    expect "an empty list" 0 "GOLEM_WORKTREE_LOCAL_FILES${TAB}" env
}

# env_refuses LABEL TEXT — exit 4, no rows, and TEXT on stderr.
env_refuses() {
    local rt
    for rt in $RUNTIMES; do
        load "$rt" env
        assert_exit 4 "$RC" "$rt: $1: exit code"
        assert_equals "" "$OUT" "$rt: $1: prints no rows"
        assert_contains "$ERR" "$2" "$rt: $1: says why"
    done
}

test_env_command_refuses() {
    fresh
    toml "$REPO" '[golem]\nlevel = 2\n[branch]\nbase_ref = "--upload-pack=x"\n'
    env_refuses "a leading dash" "repo-level librarian.toml: branch.base_ref: must not start with \`-\`"
    ENVS=("HOME=$H" "GOLEM_BASE_REF=main")
    expect "a refused value that the environment replaces" 0 "GOLEM_LEVEL${TAB}2" env
    fresh
    toml "$SYS" '[worktree]\ndir = "wt"\nlocal_files = ["a", "b c"]\n'
    env_refuses "an item with a space" "system-level librarian.toml: worktree.local_files: an item must not contain a space"
}

# A repo's file is written by whoever can commit to it. Its strings reach git and
# printed commands, so only plain names pass. The operator's own file is not limited.
test_env_command_limits_repo_strings() {
    local text
    # shellcheck disable=SC2016  # literal shell syntax
    for text in 'x$(id)-' 'x;id' 'x|id' 'x`id`' 'a b' "a'b" 'main~1' 'main^' 'x@{1}' 'x*' 'é'; do
        fresh
        toml "$REPO" "[golem]\\nmodel = \"$text\"\\n"
        env_refuses "[$text]" "repo-level librarian.toml: golem.model: may hold only letters, digits"
        fresh
        toml "$SYS" "[golem]\\nmodel = \"$text\"\\n"
        expect "[$text] in the system file" 0 "GOLEM_MODEL${TAB}$text" env
    done
    fresh
    toml "$REPO" '[branch]\nbase_ref = ":/x y"\n'
    env_refuses "a revision expression" "repo-level librarian.toml: branch.base_ref: may hold only"
    # These hold only allowed characters, and git still reads them as more than a name.
    for text in ':/wip' ':wip' 'main...topic' 'main..topic' '../main'; do
        fresh
        toml "$REPO" "[branch]\\nbase_ref = \"$text\"\\n"
        env_refuses "[$text]" "repo-level librarian.toml: branch.base_ref: must not start with \`:\` or contain \`..\`"
        fresh
        toml "$SYS" "[golem]\\nmodel = \"$text\"\\n"
        expect "[$text] in the system file" 0 "GOLEM_MODEL${TAB}$text" env
    done
    for text in 'claude-opus-4-8[1m]' 'us.anthropic.x:0' 'a/b_c@d+e'; do
        fresh
        toml "$REPO" "[golem]\\nmodel = \"$text\"\\n"
        expect "[$text] in the repo file" 0 "GOLEM_MODEL${TAB}$text" env
    done
}

# --- config.sh -------------------------------------------------------------------

# in_config FORCE_BASH SCRIPT ARGS… — run SCRIPT in $CWD after sourcing config.sh,
# with only PATH and ENVS in the environment. Sets OUT, ERR and RC.
in_config() {
    local force="$1" body="$2"
    shift 2
    RC=0
    OUT="$(cd "$CWD" && command env -i "PATH=$PATH" "PATTERNS_FORCE_BASH=$force" "${ENVS[@]}" \
        "$REAL_BASH" -c '. "$0" || exit 9; '"$body" "$SCRIPTS/config.sh" "$@" 2>"$WORK/err")" || RC=$?
    ERR="$(command cat "$WORK/err")"
}

# Every key in the registry, so that a new one is covered without an edit here.
test_every_setting_from_a_file() {
    local key type scope env default value file table last="" names=() want="" n=0 force
    # shellcheck disable=SC2016  # expanded by the child shell
    local show='for v in "$@"; do printf "%s=%s\n" "$v" "${!v-UNDEFINED}"; done'
    fresh
    toml "$SYS" ""
    toml "$REPO" ""
    while IFS='|' read -r key type scope env default; do
        [ "$key" != repo.trusted_roots ] && [ "$env" != - ] || continue
        file="$SYS"
        [ "$scope" != repo ] || file="$REPO"
        table="${key%%.*}"
        [ "$table" = "$last" ] || command printf '[%s]\n' "$table" >>"$file"
        last="$table"
        case "$type" in
            string) value="v-$key" ;;
            list) value="v-$key w" ;;
            int:*) # any value in range but the default
                value="${type#int:}"
                value="${value%-*}"
                [ "$value" != "$default" ] || value=$((value + 1))
                ;;
        esac
        case "$type" in
            string) command printf '%s = "%s"\n' "${key#*.}" "$value" ;;
            list) command printf '%s = ["%s", "w"]\n' "${key#*.}" "${value% w}" ;;
            *) command printf '%s = %s\n' "${key#*.}" "$value" ;;
        esac >>"$file"
        names=("${names[@]+"${names[@]}"}" "$env")
        want="$want$env=$value
"
        n=$((n + 1))
    done <<<"$(rows)"
    assert_true "[ $n -ge 40 ]" "the registry was read ($n keys)"
    for force in 1 0; do
        in_config "$force" "$show" "${names[@]}"
        assert_equals "${want%?}" "$OUT" "force=$force: each value reaches its variable: $ERR"
    done
    # The environment wins over both files, for every variable.
    ENVS=("HOME=$H")
    want=""
    for env in "${names[@]}"; do
        ENVS=("${ENVS[@]}" "$env=from-env")
        want="$want$env=from-env
"
    done
    in_config 1 "$show" "${names[@]}"
    assert_equals "${want%?}" "$OUT" "the environment outranks each file value"
}

# config.sh exports its defaults, which used to hide both files from a later call.
test_defaults_do_not_mask_the_files() {
    fresh
    toml "$SYS" '[golem]\nlevel = 3\n'
    toml "$REPO" '[golem]\nlevel = 2\n'
    # shellcheck disable=SC2016
    in_config 1 'echo "$GOLEM_LEVEL $("$1" get golem.level)"' "$LOADER"
    assert_equals "2 2" "$OUT" "the lower file value, in config.sh and in a loader call after it"
}

test_empty_list_is_not_the_default() {
    fresh
    toml "$SYS" '[worktree]\nlocal_files = []\n'
    # shellcheck disable=SC2016
    in_config 1 'echo "[$GOLEM_WORKTREE_LOCAL_FILES]"; . "$0"; echo "[$GOLEM_WORKTREE_LOCAL_FILES]"'
    assert_equals "[]
[]" "$OUT" "config.sh keeps an empty list, also when sourced again"
    command rm "$SYS"
    ENVS=("HOME=$H" "_LIBRARIAN_CONFIG_EMPTY= GOLEM_WORKTREE_LOCAL_FILES ")
    # shellcheck disable=SC2016
    in_config 1 'echo "$GOLEM_WORKTREE_LOCAL_FILES"'
    assert_equals ".env .claude/settings.local.json" "$OUT" "the marker is not taken from the environment"
}

# librarian-config-env.sh looks for the files itself before it starts the loader. A
# place that it forgets would be ignored without a word.
test_every_file_location_is_found() {
    fresh
    toml "$SYS" '[golem]\nlevel = 3\n'
    command mkdir "$WORK/config-dir"
    command mv "$SYS" "$WORK/config-dir/librarian.toml"
    ENVS=("HOME=$H" "CLAUDE_CONFIG_DIR=$WORK/config-dir")
    # shellcheck disable=SC2016
    in_config 1 'echo "$GOLEM_LEVEL"'
    assert_equals "3" "$OUT" "a system file in CLAUDE_CONFIG_DIR: $ERR"
    ENVS=("HOME=$H")
    # shellcheck disable=SC2016
    in_config 1 'echo "$GOLEM_LEVEL"'
    assert_equals "4" "$OUT" "control: nothing else sets the level"

    command touch "$R/.librarian.toml"
    in_config 1 'echo ran'
    assert_exit 9 "$RC" "a hidden repo file is refused, as the loader does"
    assert_contains "$ERR" "rename it to librarian.toml" "and says why"

    # A dangling link is a broken config, not an absent one.
    command rm "$R/.librarian.toml"
    command ln -s "$WORK/nowhere" "$REPO"
    in_config 1 'echo ran'
    assert_exit 9 "$RC" "a dangling repo file is refused"
    assert_contains "$ERR" "$REPO" "and is named"
    command rm "$REPO"
    command ln -s "$WORK/nowhere" "$SYS"
    in_config 1 'echo ran'
    assert_exit 9 "$RC" "a dangling system file is refused"
    assert_contains "$ERR" "$SYS" "and is named"

    # A bare name leaves no path to find the loader by.
    RC=0
    OUT="$(cd "$SCRIPTS" && command env -i "PATH=$PATH" "HOME=$H" \
        "CLAUDE_CONFIG_DIR=$WORK/config-dir" "$REAL_BASH" -c \
        '. librarian-config-env.sh || exit 9; echo ran' 2>&1)" || RC=$?
    assert_exit 9 "$RC" "sourced by its bare name"
    assert_contains "$OUT" "source it by a path" "says why"
}

# Without a librarian.toml nothing may change: no loader run, no new failure.
test_no_file_starts_no_loader() {
    local bare="$WORK/bare"
    fresh
    command mkdir "$bare"
    command cp "$SCRIPTS/config.sh" "$SCRIPTS/librarian-config-env.sh" "$bare/"
    # shellcheck disable=SC2016
    local SCRIPTS="$bare" show='echo "$GOLEM_LEVEL $GOLEM_STATUS_DIR"'
    in_config 1 "$show"
    assert_equals "4 .worktrees/.status" "$OUT" "defaults, with no loader present"
    CWD="$R/sub/dir"
    in_config 1 "$show"
    assert_equals "4 .worktrees/.status" "$OUT" "the same from a subdirectory"
    ENVS=("X=1")
    in_config 1 "$show"
    assert_equals "4 .worktrees/.status" "$OUT" "the same with HOME unset"
    # Control: with a file, the missing loader is an error and not the defaults.
    ENVS=("HOME=$H")
    toml "$REPO" ""
    in_config 1 "$show"
    assert_exit 9 "$RC" "a file that cannot be loaded makes config.sh return non-zero"
    assert_equals "" "$OUT" "and nothing runs on the defaults"
}

# `. config.sh` from its own directory has no slash in its path.
test_config_sh_by_its_bare_name() {
    local out rc=0
    fresh
    # shellcheck disable=SC2016
    local body='. config.sh && echo "$GOLEM_WORKTREE_DIR"'
    out="$(cd "$SCRIPTS" && command env -i "PATH=$PATH" "HOME=$H" "$REAL_BASH" -c "$body" 2>&1)" || rc=$?
    assert_exit 0 "$rc" "with no file"
    assert_equals ".worktrees" "$out" "the default"
    toml "$SYS" '[worktree]\ndir = "wt"\n'
    out="$(cd "$SCRIPTS" && command env -i "PATH=$PATH" "HOME=$H" "$REAL_BASH" -c "$body" 2>&1)" || rc=$?
    assert_equals "wt" "$out" "the file's value"
}

test_unreachable_file_is_not_absent() {
    if [ "$(command id -u)" = 0 ]; then
        skip_test "root can search every directory"
        return 0
    fi
    fresh
    command chmod 000 "$H/.claude"
    in_config 1 'echo ran'
    command chmod 700 "$H/.claude"
    assert_exit 9 "$RC" "an unsearchable config directory"
    assert_contains "$ERR" "cannot tell whether it exists" "says why"
}

# A caller that polls marks its children, so they do not load again.
test_loaded_marker() {
    fresh
    toml "$SYS" '[golem]\nlevel = "bad"\n'
    ENVS=("HOME=$H" "_LIBRARIAN_CONFIG_LOADED=1")
    # shellcheck disable=SC2016
    in_config 1 'echo "$GOLEM_LEVEL [${_LIBRARIAN_CONFIG_LOADED-}]"'
    assert_equals "4 []" "$OUT" "the files are not read, and the marker goes no further"
    ENVS=("HOME=$H")
    in_config 1 'echo ran'
    assert_exit 9 "$RC" "control: without the marker the bad file stops it"
}

# Each poll of a watch would otherwise start the loader once per golem.
test_polling_callers_set_the_marker() {
    local calls
    calls="$(command awk '
        sub(/\\$/, "") { held = held $0; next }
        { line = held $0; held = "" }
        line !~ /^ *#/ && line !~ /-x "/ &&
            line ~ /\$SCRIPT_DIR\/(golem-work|golem-transcript-liveness)\.sh/ { print line }
    ' "$SCRIPTS/golem-gate-watch.sh" "$SCRIPTS/golem-gate-watch-classifiers.sh" \
        "$SCRIPTS/golem-transcript-liveness.sh")"
    assert_equals 5 "$(($(command printf '%s\n' "$calls" | command wc -l)))" "the calls were found"
    assert_equals "" "$(command printf '%s\n' "$calls" | command grep -vF '_LIBRARIAN_CONFIG_LOADED=1' || true)" \
        "each one says that the files are loaded"
}

# --- the scripts -------------------------------------------------------------------

# A script has to load the files before it reads a setting, directly or through a file
# that loads them.
test_scripts_load_before_they_read() {
    local file at env early names n=0 libs=0
    local loads='^[[:space:]]*\. ".*/(librarian-config-env|config|wait-loop)\.sh"'
    for file in $(command grep -lE "$loads" "$SCRIPTS"/*.sh); do
        [ "$file" != "$SCRIPTS/config.sh" ] || continue
        n=$((n + 1))
        at="$(command grep -nE "$loads" "$file" | command cut -d: -f1 | command sed -n 1p)"
        while IFS='|' read -r _ _ _ env _; do
            early="$(command awk -v at="$at" -v var="$env" \
                'NR < at && !/^[[:space:]]*#/ && $0 ~ ("[$][{]?" var "([^A-Z0-9_]|$)") { print NR }' "$file")"
            assert_equals "" "$early" "${file##*/} reads $env only after line $at"
        done <<<"$(rows)"
    done
    assert_true "[ $n -ge 30 ]" "the scripts were found ($n)"

    # A script that reads a setting and loads nothing has to be a library, whose
    # caller loads the files.
    names="$(rows | command cut -d '|' -f 4 | command grep -vx -e - | command paste -s -d '|' -)"
    for file in "$SCRIPTS"/*.sh; do
        [ "$file" != "$SCRIPTS/config.sh" ] || continue
        ! command grep -qE "$loads" "$file" || continue
        command grep -qE "^[^#]*[$][{]?($names)([^A-Z0-9_]|$)" "$file" || continue
        libs=$((libs + 1))
        assert_true "command grep -qE '^[[:space:]]*(\\.|source) \".*/${file##*/}\"' '$SCRIPTS'/*.sh" \
            "${file##*/} reads a setting: it loads the files, or a script sources it"
    done
    assert_true "[ $libs -ge 1 ]" "the libraries were found ($libs)"
}

# answers SCRIPT ARGS… — sets OUT to what SCRIPT prints with the files of this case.
answers() {
    local script="$1"
    shift
    OUT="$(cd "$R" && command env -i "PATH=$PATH" "HOME=$H" PATTERNS_FORCE_BASH=1 \
        "$REAL_BASH" "$SCRIPTS/$script" "$@" 2>&1 </dev/null)" || true
}

test_scripts_use_the_file_values() {
    fresh
    command printf 'docs/a.md\n' >"$WORK/changed"
    answers review-route.sh check --files "$WORK/changed" --diff-lines 5
    assert_contains "$OUT" "route=cheap" "control: the default route"
    toml "$SYS" '[ci_wait]\ntimeout = 7\nmax_extensions = 0\n[workflow]\nwall_timeout = 9\nwall_max_extensions = 0\n[review]\nroute_max_lines = 4\n'
    answers ci-wait-timeout.sh check --elapsed-min 1 --level 3
    assert_contains "$OUT" "ceiling_min=7" "ci-wait-timeout.sh"
    answers workflow-wall-timeout.sh check --elapsed-min 1 --level 3
    assert_contains "$OUT" "ceiling_min=9" "workflow-wall-timeout.sh"
    answers review-route.sh check --files "$WORK/changed" --diff-lines 5
    assert_contains "$OUT" "route=full" "review-route.sh"
}

# stops CODE SCRIPT ARGS… — with a broken file, SCRIPT exits CODE and names the file.
# Leaves the output in STOPS_OUT.
stops() {
    local want="$1" script="$2" rc=0
    shift 2
    STOPS_OUT="$(cd "$R" && command env -i "PATH=$PATH" "HOME=$H" PATTERNS_FORCE_BASH=1 \
        "$REAL_BASH" "$SCRIPTS/$script" "$@" 2>&1 </dev/null)" || rc=$?
    assert_exit "$want" "$rc" "$script with a broken file"
    assert_contains "$STOPS_OUT" "$REPO: unknown key: golem.lvl" "$script names the file and the key"
}

test_scripts_stop_on_a_broken_file() {
    local jq=1
    fresh
    command rm -r "$R/.git"
    command env -uGIT_DIR -uGIT_WORK_TREE git init -q "$R"
    toml "$REPO" '[golem]\nlvl = 2\n'
    command -v jq >/dev/null 2>&1 || jq=0
    stops 2 golem-launch.sh print 7
    stops 2 golem-status.sh
    stops 2 golem-gate-watch.sh --once
    stops 2 golem-attach.sh 7
    stops 2 golem-inbox.sh peek golem-7
    stops 2 golem-mode-check.sh
    stops 2 golem-handoff-relaunch.sh check 7
    stops 2 golem-work.sh list
    stops 2 golem-event-listener.sh
    stops 2 token-report.sh
    stops 2 tracks-runbook.sh render
    stops 2 review-scratch.sh path --issue 7
    stops 2 worktree-new.sh 7
    stops 2 worktree-rm.sh 7
    stops 4 seed-worktree-trust.sh "$R/.worktrees/issue-7"
    stops 3 merge-queue.sh classify 7
    stops 3 lane.sh check 7
    stops 3 tracks.sh status
    stops 0 main-index-lock-check.sh
    assert_contains "$STOPS_OUT" "reason=cannot source config.sh" "it reports the failed load, not a later symptom"
    stops 2 ci-wait-timeout.sh check --elapsed-min 1 --level 3
    stops 2 workflow-wall-timeout.sh check --elapsed-min 1 --level 3
    stops 3 ci-wait.sh 7 --level 3
    stops 3 ci-wait-gitlab.sh 7 --level 3
    stops 3 ci-full-run.sh 7 --head x --base origin/main
    stops 3 wait-cmd.sh -- true
    stops 3 merge-when-green.sh --file /dev/null --level 3
    stops 2 review-route.sh check --files /dev/null
    stops 2 review-convergence.sh check --cycle 1 --max-cycles 5 --result /dev/null --delta-lines 1
    stops 2 golem-transcript-liveness.sh "$R"
    [ "$jq" = 0 ] || stops 2 context-budget.sh check "$R"
    assert_true "[ ! -e '$R/.worktrees' ]" "nothing was written to the default location"
}

# A source line with no `||` lets a script without `set -e` go on with the defaults.
test_no_script_ignores_a_failed_load() {
    local lines bad
    lines="$(command grep -rnE '^[[:space:]]*\. ".*/(config|librarian-config-env)\.sh"' "$SCRIPTS" --include='*.sh')"
    assert_true "[ $(command printf '%s\n' "$lines" | command wc -l) -ge 25 ]" "the source lines were found"
    bad="$(command printf '%s\n' "$lines" | command grep -vF '||' || true)"
    assert_equals "" "$bad" "each one handles a failure"
}

# notify — send one event to the hook from $R; sets RC and ERR.
notify() {
    RC=0
    (cd "$R" && command printf '{"message":"Claude needs your permission"}' |
        command env -i "PATH=$PATH" "HOME=$H" GOLEM_ID=golem-7 PATTERNS_FORCE_BASH=1 \
            "$REAL_BASH" "$SCRIPTS/../hooks/golem-notify.sh") >"$WORK/hook-out" 2>"$WORK/err" || RC=$?
    ERR="$(command cat "$WORK/err")"
}

test_hook_and_watcher_share_the_feed() {
    fresh
    command rm -r "$R/.git"
    command env -uGIT_DIR -uGIT_WORK_TREE git init -q "$R"
    toml "$SYS" '[worktree]\ndir = "wt"\n'
    notify
    assert_exit 0 "$RC" "the hook exits 0"
    # shellcheck disable=SC2016
    in_config 1 'golem_join_status_dir "$(repo_root)"'
    assert_equals "$R/wt/.status" "$OUT" "where the watchers look"
    assert_file_exists "$OUT/feed.jsonl" "the hook wrote there"
    assert_true "[ ! -e '$R/.worktrees' ]" "and not to the default location"

    toml "$SYS" '[worktree]\ndri = "wt"\n'
    command rm -r "$R/wt"
    notify
    assert_exit 0 "$RC" "a broken file does not block the session"
    assert_equals "" "$(command cat "$WORK/hook-out")" "stdout stays empty"
    assert_contains "$ERR" "unknown key: worktree.dri" "stderr says what is wrong"
    assert_contains "$ERR" "this event was not recorded" "and what it cost"
    assert_true "[ ! -e '$R/.worktrees' ] && [ ! -e '$R/wt' ]" "no feed was written"
}

# The watchers read the main checkout's file, so a broken copy on the branch of one
# golem must not silence that golem.
test_hook_ignores_a_broken_file_on_the_golems_branch() {
    local main feed
    fresh
    main="$R"
    feed="$main/.worktrees/.status/feed.jsonl"
    command rm -r "$R/.git"
    command env -uGIT_DIR -uGIT_WORK_TREE git init -q "$R"
    command env -uGIT_DIR -uGIT_WORK_TREE git -C "${R:?}" -c user.name=t -c user.email=t@example.invalid \
        -c commit.gpgsign=false commit -q --allow-empty -m init
    command env -uGIT_DIR -uGIT_WORK_TREE git -C "${R:?}" worktree add -q "$WORK/golem" -b golem
    toml "$WORK/golem/librarian.toml" '[golem]\nlvl = 2\n'
    local R="$WORK/golem"
    notify
    assert_exit 0 "$RC" "the hook exits 0"
    assert_file_exists "$feed" "the event is recorded: $ERR"
    # Control: the same mistake in the main checkout stops the watchers, and the hook.
    toml "$main/librarian.toml" '[golem]\nlvl = 2\n'
    command rm "$feed"
    notify
    assert_contains "$ERR" "this event was not recorded" "the main checkout's file does count"
    assert_true "[ ! -e '$feed' ]" "and no event is written"
}
