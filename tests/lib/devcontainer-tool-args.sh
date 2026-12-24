# shellcheck shell=bash
# Readers shared by the two tool-pin gates (#1674):
#
#   tests/lint-devcontainer-tool-args.sh   pin == compose build arg (runs in CI)
#   tests/lint-containers-tool-pins.sh     the pinned Dockerfile declares that arg
#                                          (needs the containers submodule)
#
# Sourced, never executed. bash-3.2 / BSD clean.

# Pinned tools the containers build takes no version for, so no build arg could
# pin them: shellcheck is the distro package there, bats and ruff are absent.
# lint-containers-tool-pins.sh fails if the pinned Dockerfile gains an ARG for
# one of these, so an entry cannot outlive its reason.
# shellcheck disable=SC2034 # read by the sourcing gates
TOOLS_WITHOUT_BUILD_ARG="shellcheck bats ruff"

# The files the pins come from, relative to the templates directory.
TOOL_PIN_SOURCES="core/tools.versions shell/tools.versions python/ruff.toml.tmpl python/uv.toml.tmpl"

# tool_pins_in <templates-dir> <source>: prints `tool version` for each pin in one
# source, a tools.versions file or a `required-version` template (ruff, uv).
tool_pins_in() {
    local tool ver
    case "$2" in
        *.toml.tmpl)
            tool="${2##*/}"
            tool="${tool%.toml.tmpl}"
            ver="$(command sed -n 's/^required-version = "==\(.*\)"$/\1/p' "$1/$2")"
            [ -z "$ver" ] || command printf '%s %s\n' "$tool" "$ver"
            ;;
        *) command awk -F= '/^[a-z]/ { print $1 " " $2 }' "$1/$2" ;;
    esac
}

# unread_pin_rows <templates-dir> <source>: each row of a tools.versions file that
# is not blank, a comment or an exact `tool=version`. tool_pins_in could skip such a
# row, and its tool would leave the comparison unnoticed. Nothing for a .toml.tmpl,
# which holds one pin.
unread_pin_rows() {
    case "$2" in
        *.toml.tmpl) ;;
        *) command awk '!/^[[:space:]]*(#|$)/ && !/^[a-z][a-z0-9-]*=[^[:space:]=]+$/' "$1/$2" ;;
    esac
}

# repo_baseline_tool_pins <templates-dir>: `tool version` for every pinned tool the
# devcontainer could share.
repo_baseline_tool_pins() {
    local src
    for src in $TOOL_PIN_SOURCES; do
        tool_pins_in "$1" "$src"
    done
}

# tool_version_var <tool>: the containers variable for a tool (just -> JUST_VERSION).
tool_version_var() {
    command printf '%s_VERSION\n' "$(command printf '%s' "$1" | command tr '[:lower:]-' '[:upper:]_')"
}

# compose_build_arg <compose-file> <VAR>: VAR's value under a `build.args:`
# mapping, unquoted; nothing when it is not set there. A comment, or the same key
# under `environment:`, is not a build arg. A duplicated key prints two lines,
# which equals no pin.
compose_build_arg() {
    command awk -v key="$2:" '
        /^[[:space:]]*(#|$)/ { next }
        { match($0, /^ */); indent = RLENGTH }
        in_args && indent <= base { in_args = 0 }
        $1 == "args:" && NF == 1 { in_args = 1; base = indent; next }
        in_args && $1 == key { v = $2; gsub(/["\047]/, "", v); print v }
    ' "$1"
}
