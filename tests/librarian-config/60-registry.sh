# shellcheck shell=bash
# The key registry against the docs and the scripts. Sourced by tests/validate-librarian-config.sh.

# --- one source of truth --------------------------------------------------------

# rows — the registry as `key|type|scope|env|default`.
rows() {
    command awk -F '\t' '/^#/ { next } { print $1 "|" $2 "|" $3 "|" $4 "|" ($5 == "-" ? "none" : $5) }' "$REGISTRY"
}

# generator_refuses COPY LABEL TEXT [ARG] — exit 2, TEXT on stderr, no README change.
generator_refuses() {
    local copy="$1" label="$2" text="$3" rc=0 out before
    shift 3
    before="$(command cat "$copy/plugins/workflow/README.md")"
    out="$(node "$copy/bin/generate-config-docs.mjs" "$@" 2>&1)" || rc=$?
    assert_exit 2 "$rc" "$label"
    assert_contains "$out" "$text" "$label: says why"
    assert_equals "$before" "$(command cat "$copy/plugins/workflow/README.md")" "$label: writes nothing"
}

test_docs_are_generated() {
    local copy="$WORK/docs" f rc=0 out
    if ! command -v node >/dev/null 2>&1; then
        skip_test "node not available (needed by bin/generate-config-docs.mjs)"
        return 0
    fi
    out="$(node "$REPO_ROOT/bin/generate-config-docs.mjs" --check 2>&1)" || rc=$?
    assert_exit 0 "$rc" "the tables are up to date: $out"
    assert_contains "$out" "ok  plugins/workflow/README.md" "the README was checked"
    assert_contains "$out" "ok  plugins/workflow/docs/librarian-config.md" "the reference was checked"

    # A changed registry must be noticed, and regenerating must settle it.
    for f in bin/generate-config-docs.mjs plugins/workflow/README.md \
        plugins/workflow/docs/librarian-config.md plugins/workflow/scripts/librarian-config.keys.tsv; do
        command mkdir -p "$copy/${f%/*}"
        command cp "$REPO_ROOT/$f" "$copy/$f"
    done
    command printf 'x.y\tstring\tsystem\tX_Y\t-\tNew key\n' >>"$copy/$f"
    rc=0
    out="$(node "$copy/bin/generate-config-docs.mjs" --check 2>&1)" || rc=$?
    assert_exit 1 "$rc" "a new key makes the tables stale"
    assert_contains "$out" "STALE table in plugins/workflow/README.md" "the README is named"
    assert_contains "$out" "STALE table in plugins/workflow/docs/librarian-config.md" "the reference is named"
    node "$copy/bin/generate-config-docs.mjs" >/dev/null
    rc=0
    node "$copy/bin/generate-config-docs.mjs" --check >/dev/null 2>&1 || rc=$?
    assert_exit 0 "$rc" "regenerating brings them up to date"
    # shellcheck disable=SC2016
    assert_file_contains "$copy/plugins/workflow/README.md" '| `X_Y` | `x.y` | none | New key |' "with the new row"

    command printf 'x.w\tlist\trepo\t-\t-\tNo variable\n' >>"$copy/$f"
    node "$copy/bin/generate-config-docs.mjs" >/dev/null
    assert_file_contains "$copy/plugins/workflow/docs/librarian-config.md" 'No variable' "a key without a variable is in the reference"
    assert_equals "" "$(command grep 'No variable' "$copy/plugins/workflow/README.md" || true)" "and not in the table of variables"

    # What it cannot generate from is exit 2, and both files stay as they were.
    local readme="$copy/plugins/workflow/README.md" keys="$copy/$f"
    generator_refuses "$copy" "an unknown argument" "usage:" --bogus
    command cp "$keys" "$WORK/keys"
    command printf 'x.z\tstring\tsystem\tX_Z\t-\tOne | two\n' >>"$keys"
    generator_refuses "$copy" "a pipe in a row" "may not contain"
    command cp "$WORK/keys" "$keys"
    command printf 'x.z\tstring\n' >>"$keys"
    generator_refuses "$copy" "a short row" "malformed row"
    command cp "$WORK/keys" "$keys"
    command grep -v 'END GENERATED config keys' "$readme" >"$WORK/readme"
    command cp "$WORK/readme" "$readme"
    generator_refuses "$copy" "a missing marker" "README.md: needs exactly one pair"
}

# has_default FILE VAR — whether FILE assigns VAR a `:=` default.
has_default() { command grep -E "^[[:space:]]*(\*\) )?: \"\\\$\{$2:=" "$1" >/dev/null; }

test_defaults_match_config_sh() {
    local key env default names=() want="" got
    while IFS='|' read -r key _ _ env default; do
        has_default "$SCRIPTS/config.sh" "$env" || continue
        [ "$default" != none ] || default=""
        # Derived from another setting, so the registry cannot state it.
        [ "$key" != worktree.status_dir ] || default=".worktrees/.status"
        names=("${names[@]+"${names[@]}"}" "$env")
        want="$want$env=$default
"
    done <<<"$(rows)"
    assert_true "[ ${#names[@]} -ge 30 ]" "the defaults were found (${#names[@]})"
    # shellcheck disable=SC2016  # expanded by the child shell
    got="$(command env -i "PATH=$PATH" "$REAL_BASH" -c \
        '. "$0"; for v in "$@"; do printf "%s=%s\n" "$v" "${!v-UNDEFINED}"; done' "$SCRIPTS/config.sh" "${names[@]}")"
    assert_equals "${want%?}" "$got" "each default is config.sh's"
}

test_every_default_has_a_key() {
    local names var key env default readers file vars
    names="$(rows | command cut -d '|' -f 4)"
    for file in "$SCRIPTS/config.sh" "$SCRIPTS/context-budget.sh" "$SCRIPTS/../hooks/golem-notify.sh"; do
        vars="$(command sed -nE 's/^[[:space:]]*(\*\) )?: "\$\{([A-Z_]+):=.*/\2/p' "$file")"
        assert_not_empty "$vars" "defaults were found in ${file##*/}"
        for var in $vars; do
            assert_contains "$names
" "$var
" "$var has a registry row"
        done
    done
    # A default that config.sh does not hold stands in the script that reads it, as
    # `${VAR:-default}`, or as `"VAR" default` for threshold-check.sh.
    while IFS='|' read -r key _ _ env default; do
        [ "$key" != repo.trusted_roots ] && [ "$env" != - ] || continue
        ! has_default "$SCRIPTS/config.sh" "$env" || continue
        [ "$default" != none ] || default=""
        readers="$(command grep -rhE "\\$\{$env:-|\"$env\" [0-9]" "$SCRIPTS" --include='*.sh' || true)"
        assert_not_empty "$readers" "$key: a script reads $env"
        [ -n "$default" ] || continue
        readers="$(command printf '%s\n' "$readers" | command grep -vE "\\$\{$env:-$default\}|\"$env\" $default( |\$)" || true)"
        assert_equals "" "$readers" "$key: every reader of $env has the default $default"
    done <<<"$(rows)"
}

# The ship-issue table keeps its longer, hand-written rows.
test_readme_defaults() {
    local key env default row n=0
    while IFS='|' read -r key _ _ env default; do
        [ "$default" != none ] && [ "$env" != - ] || continue
        row="$(command sed '/BEGIN GENERATED/,/END GENERATED/d' "$README" | command grep -F "| \`$env\` |" || true)"
        [ -n "$row" ] || continue
        n=$((n + 1))
        # The default may carry a unit: `15 min`.
        case "$row" in
            "| \`$env\` | \`$default\` |"* | "| \`$env\` | \`$default "*) ;;
            *) assert_equals "$default" "$row" "$key: the README row for $env has another default" ;;
        esac
    done <<<"$(rows)"
    assert_true "[ $n -ge 6 ]" "the rows were found ($n)"
}
