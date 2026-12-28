# shellcheck shell=bash
# The key registry against the doc and config.sh. Sourced by tests/validate-librarian-config.sh.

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
