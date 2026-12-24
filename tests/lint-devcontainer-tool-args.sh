#!/usr/bin/env bash
# Gate: every pinned tool the containers build can override is passed to it as a
# build arg, at the pinned version (#1674).
#
# WHY. The image installs each dev tool at the containers default unless
# .devcontainer/docker-compose.yml passes `<TOOL>_VERSION`. Without the arg, a
# submodule bump moves the tool with no deliberate change here, and the
# devcontainer then disagrees with CI, which installs from the pins.
#
# Reads tracked files only, so it runs in CI. lint-containers-tool-pins.sh asks
# the other half (does the Dockerfile declare the arg?), needs the submodule, and exits
# 77 there. Negative fixtures: tests/validate-containers-tool-pins.sh.
#
# bash-3.2 / BSD clean per CLAUDE.md § Runtime policy.
set -uo pipefail

SCRIPT_DIR="$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)"
REPO_ROOT="${CONTAINERS_PINS_REPO_ROOT:-$(cd "$SCRIPT_DIR/.." && pwd)}"

# shellcheck source=tests/lib/harness.sh
source "$SCRIPT_DIR/lib/harness.sh"
# shellcheck source=tests/lib/devcontainer-tool-args.sh
source "$SCRIPT_DIR/lib/devcontainer-tool-args.sh"

T="$REPO_ROOT/plugins/dev-core/skills/repo-baseline/templates"
COMPOSE="$REPO_ROOT/.devcontainer/docker-compose.yml"

test_suite "devcontainer build args match the repo-baseline tool pins"

test_every_pin_has_an_equal_build_arg() {
    local pins tool ver var got problems=""
    pins="$(repo_baseline_tool_pins "$T")"
    while read -r tool ver; do
        [ -n "$tool" ] || continue
        case " $TOOLS_WITHOUT_BUILD_ARG " in *" $tool "*) continue ;; esac
        var="$(tool_version_var "$tool")"
        got="$(compose_build_arg "$COMPOSE" "$var")"
        [ "$got" = "$ver" ] || problems="$problems
  $tool: pinned $ver, build arg $var is ${got:-not set}"
    done <<<"$pins"
    assert_equals "" "$problems" \
        "each pin has an equal build arg in .devcontainer/docker-compose.yml"
}

# A source, or one row of it, that stops parsing drops its tools from the
# comparison above, which would then pass on the rest.
test_every_pin_source_parses() {
    local src empty="" unread=""
    for src in $TOOL_PIN_SOURCES; do
        [ -n "$(tool_pins_in "$T" "$src")" ] || empty="$empty $src"
        unread="$unread$(unread_pin_rows "$T" "$src" | command sed "s|^|$src: |")"
    done
    assert_equals "" "$empty" "every pin source yields at least one pin"
    assert_equals "" "$unread" "every row of a pin source is a comment or tool=version"
}

run_test test_every_pin_has_an_equal_build_arg "every overridable pin has an equal build arg"
run_test test_every_pin_source_parses "every pin source still parses"

generate_report
