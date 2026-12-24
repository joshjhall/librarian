# shellcheck shell=bash
# Readers shared by the two tool-pin gates (#1674):
#
#   tests/lint-devcontainer-tool-args.sh   pin == compose build arg (runs in CI)
#   tests/lint-containers-tool-pins.sh     pin == what the image really installs
#                                          (needs the containers submodule)
#
# Sourced, never executed. bash-3.2 / BSD clean.

# Pinned tools the containers build takes no version for, so no build arg could
# pin them: shellcheck is the distro package there, bats and ruff are absent.
# lint-containers-tool-pins.sh fails if the pinned Dockerfile gains an ARG for
# one of these, so an entry cannot outlive its reason.
# shellcheck disable=SC2034 # read by the sourcing gates
TOOLS_WITHOUT_BUILD_ARG="shellcheck bats ruff"

# repo_baseline_tool_pins <templates-dir>: prints `tool version` for every
# pinned tool the devcontainer could share: core/ + shell/ tools.versions, and
# the python slice's ruff/uv required-version.
repo_baseline_tool_pins() {
    local f t v
    for f in "$1/core/tools.versions" "$1/shell/tools.versions"; do
        command awk -F= '/^[a-z]/ { print $1 " " $2 }' "$f"
    done
    for t in ruff uv; do
        v="$(command sed -n 's/^required-version = "==\(.*\)"$/\1/p' "$1/python/$t.toml.tmpl")"
        [ -z "$v" ] || command printf '%s %s\n' "$t" "$v"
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
