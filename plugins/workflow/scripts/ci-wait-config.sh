#!/usr/bin/env bash
# ci-wait-config — the check settings a repo declares for ci-wait.sh. Sourced, not
# executed: ci-wait.sh calls cw_load_config once it can call gh.
#
# Two files can hold them (#1342, #1870), both read from the PR's BASE branch:
#   librarian.toml       [ci_wait] required_checks = ["A", "B"]
#                                  allow_unverified_required = true | false
#   .claude/ci-wait.yml  required_checks: A, B
#                        allow_unverified_required: true | false
#                        (deprecated: read, with a notice on stderr)
# The checkout is the PR author's, so a file read there would let a PR drop its own
# gate. That holds for the YAML file too: a PR could add one that opts in to unverified
# results. A PR that edits either file therefore changes nothing until it merges.
#
# Rules, the same for both files:
#   - For each key, librarian.toml wins over the YAML file. An empty list counts as set.
#   - The names are ADDED to those of the flags and variables, and announced on stderr.
#     A name the caller ignores is DROPPED with a note (a tiered review wait, #1329),
#     not the usage error a flag/env name gets.
#   - allow_unverified_required (default false) is the #1347 opt-in for the files' OWN
#     names only; a flag/env name still needs the flag/env opt-in.
#   - --repo skips both: they describe this checkout's repository, not that one.
#
# The base is the PR's baseRefName, read as this clone last fetched it from `origin`, or
# from the first remote if there is no `origin`. A base that is not in the clone is
# fetched once. What cannot be read is exit 3, because it could hide a declaration: a
# git or gh failure, a failed fetch, an unusable librarian.toml, a YAML file that is a
# symlink. A YAML file that was read and is wrong is exit 2. Outside a repo, in a bare one, or with no remote and no
# settings file, nothing is declared. Everywhere else the base is looked up even if
# nothing is declared, because only the base can say so.
#
# Needs ci-wait.sh's helpers (die_usage, excerpt, add_required, gh_bounded, gh_diag),
# ci-wait-platform.sh and bounded-run.sh. bash-3.2 clean; coreutils via `command`.

# shellcheck disable=SC2154,SC2034 # set by, or read by, the scripts named above
# shellcheck source=./librarian-config-ref.sh
. "$SCRIPT_DIR/librarian-config-ref.sh"

CW_YAML=.claude/ci-wait.yml

# What ci-wait.sh reads after cw_load_config.
file_required_n=0
file_allow_unverified=0
# The file that declared the names, and the setting that opts in for them.
file_required_by=""
file_opt_in=""

# cw_git ARGS… — git with untranslated messages: some are matched below.
cw_git() { command env LC_ALL=C git "$@"; }

# cw_base_ref — set BASE_REF to the full remote-tracking ref of the PR's base, or to ""
# when there is no repo to declare anything.
cw_base_ref() {
    local bare err remotes remote base rc=0
    BASE_REF=""
    bare="$(cw_git rev-parse --is-bare-repository 2>/dev/null)" || {
        # stderr is re-read only on failure: a warning git prints on success is not one.
        err="$(cw_git rev-parse --is-bare-repository 2>&1 >/dev/null)" || :
        case "$err" in *"not a git repository"*) return 0 ;; esac
        die_config "cannot read the repo's settings (git rev-parse: $(excerpt "$err"))"
    }
    [ "$bare" != true ] || return 0
    remotes="$(cw_git remote 2>/dev/null)" || die_config "cannot list the repo's remotes to read its settings"
    if [ -z "$remotes" ]; then
        # No base to read. A file in the checkout shows that something is declared.
        cw_locate_config
        [ -z "$config_file" ] || die_config "$config_file is read from the PR's base branch, and this repo has no remote"
        ! cw_has_toml || die_config "$config_root/$CR_TOML is read from the PR's base branch, and this repo has no remote"
        return 0
    fi
    case $'\n'"$remotes"$'\n' in
        *$'\n'origin$'\n'*) remote=origin ;;
        *) remote="${remotes%%$'\n'*}" ;;
    esac
    gh_bounded pr view "$pr" --json baseRefName --jq .baseRefName || rc=$?
    [ "$rc" -ne 124 ] ||
        die_config "gh pr view $pr did not answer within ${POLL_TIMEOUT_SECS}s, so the PR's base branch is unknown"
    [ "$rc" -eq 0 ] ||
        die_config "cannot read the base branch of PR $pr (gh exit $rc: $(excerpt "$(gh_diag)"))"
    base="$GH_OUT"
    BASE_REF="refs/remotes/$remote/$base"
    [ -n "$base" ] && cw_git check-ref-format "$BASE_REF" 2>/dev/null ||
        die_config "gh pr view $pr returned no usable base branch: '$(excerpt "$(gh_diag)")'"
    # show-ref takes the exact ref only. rev-parse alone would also accept a tag named
    # refs/remotes/origin/main.
    if cw_git show-ref --verify --quiet "$BASE_REF" 2>/dev/null &&
        cw_git rev-parse --verify --quiet "$BASE_REF^{commit}" >/dev/null 2>&1; then
        return 0
    fi
    # A single-branch clone, or a base created since the last fetch. No --depth: it
    # would make a full clone shallow.
    err="$(bounded_run "$POLL_TIMEOUT_SECS" env GIT_TERMINAL_PROMPT=0 LC_ALL=C \
        git fetch --quiet --no-tags "$remote" "+refs/heads/$base:$BASE_REF" 2>&1 >/dev/null </dev/null)" || rc=$?
    [ "$rc" -eq 0 ] ||
        die_config "the PR's base $remote/$(excerpt "$base") is not in this clone, and fetching it failed (exit $rc: $(excerpt "$err")); git fetch it and re-run"
}

# cw_yaml_check_keys FILE — the file holds ONLY the two known keys, unindented,
# each at most once (blank and `#` lines aside). A typo'd, indented, ` :`-spaced
# or BOM-prefixed key would otherwise read as absent: a present declaration
# silently treated as "none" (cycle-3 review, #1342). Sets YAML_KEYS to the keys it
# has, space-separated, so that a value that cannot be read is told from no key.
cw_yaml_check_keys() {
    local line t key
    YAML_KEYS=" "
    while IFS= read -r line || [ -n "$line" ]; do
        t="${line#"${line%%[![:space:]]*}"}"
        case "$t" in
            '' | '#'*) continue ;;
        esac
        case "$line" in
            required_checks:*) key=required_checks ;;
            allow_unverified_required:*) key=allow_unverified_required ;;
            [[:space:]]*)
                case "$t" in
                    -*) die_usage "$CW_YAML: required_checks needs a comma-separated value on the same line (a YAML list is not read)" ;;
                esac
                die_usage "$CW_YAML: indented line '$(excerpt "$line")' — keys are read only at column 0"
                ;;
            *) die_usage "$CW_YAML: unrecognised line '$(excerpt "$line")' — the known keys are required_checks and allow_unverified_required, written 'key: value'" ;;
        esac
        case "$YAML_KEYS" in
            *" $key "*) die_usage "$CW_YAML: $key is set more than once" ;;
        esac
        YAML_KEYS="$YAML_KEYS$key "
    done <"$1"
}

# cw_add_file_name NAME — declare one name of file_required_by, already trimmed.
cw_add_file_name() {
    case "$ignored_names" in
        *$'\n'"$1"$'\n'*)
            # The full run, not this wait, proves that gate. Flag/env names in the
            # same conflict stay a usage error in ci-wait.sh.
            command printf "ci-wait: %s requires '%s', but this wait ignores it — not required here\n" \
                "$file_required_by" "$(excerpt "$1")" >&2
            return 0
            ;;
    esac
    case "$required_names" in *$'\n'"$1"$'\n'*) return 0 ;; esac
    add_required "$1"
    file_required_n=$((file_required_n + 1))
    command printf 'ci-wait: %s requires: %s\n' "$file_required_by" "$(excerpt "$1")" >&2
}

# cw_trim TEXT — set TRIMMED to TEXT without the whitespace around it.
cw_trim() {
    TRIMMED="${1#"${1%%[![:space:]]*}"}"
    TRIMMED="${TRIMMED%"${TRIMMED##*[![:space:]]}"}"
}

# cw_toml_names ARRAY — declare the names of a list as `librarian-config.sh list`
# prints it: ["a", "b"].
cw_toml_names() {
    local rest="${1#\[}" name
    rest="${rest%]}"
    # The loader escapes only a quote and a backslash, and no check name may hold
    # either, so without a backslash every quote delimits an item.
    case "$rest" in
        *'\'*) die_usage "$CR_TOML: ci_wait.required_checks: a check name may not contain a quote or a backslash" ;;
    esac
    while [ -n "$rest" ]; do
        rest="${rest#\"}"
        name="${rest%%\"*}"
        rest="${rest#*\"}"
        rest="${rest#, }"
        cw_trim "$name"
        [ -n "$TRIMMED" ] || die_usage "$CR_TOML: ci_wait.required_checks has a blank name"
        cw_add_file_name "$TRIMMED"
    done
}

# cw_yaml_names VALUE — declare the names of the YAML file's comma-separated value.
cw_yaml_names() {
    local rest="$1,"
    [ -n "$1" ] ||
        die_usage "$CW_YAML: required_checks needs a comma-separated value on the same line (a YAML list is not read)"
    while [ -n "$rest" ]; do
        cw_trim "${rest%%,*}"
        rest="${rest#*,}"
        [ -n "$TRIMMED" ] ||
            die_usage "$CW_YAML: required_checks has an empty name in '$(excerpt "$1")'"
        case "$TRIMMED" in
            *\"* | *\'*) die_usage "$CW_YAML: required_checks has an unbalanced or stray quote in '$(excerpt "$1")' — quote the whole value, not each name" ;;
        esac
        cw_add_file_name "$TRIMMED"
    done
}

# cw_load_config — read both files from the PR's base branch and declare what they say.
cw_load_config() {
    local rc=0 names="" allow="" has_names=false names_yaml=false
    cw_base_ref
    [ -n "$BASE_REF" ] || return 0
    CR_TIMEOUT_SECS="$POLL_TIMEOUT_SECS"
    cr_read "$BASE_REF" "$CW_YAML" || rc=$?
    [ "$rc" -eq 0 ] || die_config "$CR_WHY"
    [ -z "$CR_NOTE" ] || command printf 'ci-wait: %s\n' "$CR_NOTE" >&2

    if cr_repo_value ci_wait.required_checks "$CR_ROWS"; then
        has_names=true
        names="$CR_VALUE"
        file_required_by="$CR_TOML"
    fi
    if cr_repo_value ci_wait.allow_unverified_required "$CR_ROWS"; then
        allow="$CR_VALUE"
        file_opt_in="$CR_TOML [ci_wait] allow_unverified_required = true"
    fi
    if [ "$CR_HAS_YAML" = true ]; then
        command printf 'ci-wait: %s is deprecated; move required_checks and allow_unverified_required to the [ci_wait] table of %s\n' \
            "$CW_YAML" "$CR_TOML" >&2
        # Its lines are checked even when librarian.toml sets both keys. A value that
        # librarian.toml overrides is not.
        cw_yaml_check_keys /dev/stdin <<<"$CR_YAML" || die_config "cannot read $CW_YAML"
        if [ -z "$allow" ] && [[ "$YAML_KEYS" == *" allow_unverified_required "* ]]; then
            allow="$(yaml_scalar allow_unverified_required /dev/stdin <<<"$CR_YAML")" || die_config "cannot read $CW_YAML"
            case "$allow" in
                true | false) ;;
                *) die_usage "$CW_YAML: allow_unverified_required must be true or false, got '$(excerpt "$allow")'" ;;
            esac
            file_opt_in="$CW_YAML allow_unverified_required: true"
        fi
        if [ "$has_names" = false ] && [[ "$YAML_KEYS" == *" required_checks "* ]]; then
            names="$(yaml_scalar required_checks /dev/stdin <<<"$CR_YAML")" || die_config "cannot read $CW_YAML"
            names_yaml=true
            file_required_by="$CW_YAML"
        fi
    fi
    [ "$allow" != true ] || file_allow_unverified=1
    # Where to opt in when nothing does yet: beside the names.
    if [ -z "$file_opt_in" ]; then
        case "$file_required_by" in
            "$CR_TOML") file_opt_in="$CR_TOML [ci_wait] allow_unverified_required = true" ;;
            *) file_opt_in="$CW_YAML allow_unverified_required: true" ;;
        esac
    fi
    if [ "$has_names" = true ]; then
        cw_toml_names "$names"
    elif [ "$names_yaml" = true ]; then
        cw_yaml_names "$names"
    fi
}
