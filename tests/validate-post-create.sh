#!/usr/bin/env bash
# post-create.sh's `.codegraph` link creation, driven behaviourally (#1173).
#
# #1105 untracked the `.codegraph -> /cache/codegraph` symlink (a tracked copy
# shipped in the release tarball), so .devcontainer/post-create.sh now recreates
# it on every container create. If that breaks, the codegraph MCP server loses
# its index in every fresh devcontainer — and nothing else would notice, because
# the script only runs on a real container create.
#
# The logic lives in `ensure_codegraph_link <project_root> <cache_dir>`, which
# this suite SLICES out of the committed script and runs against a sandbox root
# and a fake cache dir. Slicing rather than reimplementing is the point: a copy
# of the condition would keep passing while the shipped one broke. Same idiom as
# tests/validate-lint-gates.sh's ruff_install_action cases.
#
# Out of scope here: post-create's `codegraph init` branch and all of
# post-start.sh — both tracked by #948.
#
# BASH_ENV is unset for every child: in the devcontainer it points at
# /etc/bash_env, whose /etc/bashrc.d/ scripts would run inside the sliced
# function's shell. Pure bash + coreutils. Uses the shared harness assertions.

set -euo pipefail

SCRIPT_DIR="$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)"
REPO_ROOT="$(cd "$SCRIPT_DIR/.." && pwd)"
POST_CREATE="$REPO_ROOT/.devcontainer/post-create.sh"
REAL_BASH="$(command -v bash)"

# shellcheck source=tests/lib/harness.sh
source "$SCRIPT_DIR/lib/harness.sh"

SANDBOXES=()
cleanup() {
    local d
    for d in ${SANDBOXES[@]+"${SANDBOXES[@]}"}; do
        command rm -rf "$d"
    done
}
trap cleanup EXIT

# new_sandbox <var> — a fresh dir holding root/ (the project) and cache/ (the
# volume), assigned to <var>. The cache dir is created; a case that needs it
# absent removes it.
new_sandbox() {
    local d
    d="$(command mktemp -d "${TMPDIR:-/tmp}/post-create.XXXXXX")" || return 1
    SANDBOXES+=("$d")
    command mkdir -p "$d/root" "$d/cache"
    eval "$1=\$d"
}

slice_helper() {
    command awk '/^ensure_codegraph_link\(\) \{/,/^\}/' "$POST_CREATE"
}

# run_link <root> <cache> — run the REAL sliced helper; prints its output.
run_link() {
    /usr/bin/env -uBASH_ENV "$REAL_BASH" -c '
        set -euo pipefail
        eval "$(command awk "/^ensure_codegraph_link\\(\\) \\{/,/^\\}/" "$1")"
        ensure_codegraph_link "$2" "$3"
    ' _ "$POST_CREATE" "$1" "$2" 2>&1
}

# NON-VACUITY FLOOR. If the helper is renamed or loses its column-0 braces, the
# awk slice is EMPTY, the eval defines nothing, and the call dies with "command
# not found" — every case below would fail, but for a reason that reads like a
# regression in the link logic. Name the real cause first.
test_helper_slices_out() {
    local body
    body="$(slice_helper)"
    assert_contains "$body" "ensure_codegraph_link() {" \
        "the helper slices out of post-create.sh by its column-0 anchor"
    assert_contains "$body" "ln -s" \
        "the sliced body is the link-creating one, not an empty match"
}

# The extraction must not leave the helper defined but uncalled — every
# behavioural case below would stay green while no container ever got a link.
# The cache path is pinned too: it is the volume docker-compose.yml mounts.
# Anchored at both ends (BRE) so a comment quoting the call cannot satisfy it.
test_script_calls_helper_with_the_volume_path() {
    assert_file_contains "$POST_CREATE" '^ensure_codegraph_link "\$PROJECT_ROOT" /cache/codegraph$' \
        "post-create.sh invokes the helper against the /cache/codegraph volume"
}

test_creates_link_when_absent_and_cache_present() {
    local sb out
    new_sandbox sb || return 1
    out="$(run_link "$sb/root" "$sb/cache")"
    assert_true "[ -L '$sb/root/.codegraph' ]" ".codegraph is created as a symlink"
    assert_equals "$sb/cache" "$(command readlink "$sb/root/.codegraph" 2>/dev/null || true)" \
        "…pointing at the cache dir"
    assert_contains "$out" "Linked .codegraph -> $sb/cache" "the creation is reported"
}

test_leaves_existing_directory_alone() {
    local sb out
    new_sandbox sb || return 1
    command mkdir "$sb/root/.codegraph"
    command touch "$sb/root/.codegraph/keep"
    out="$(run_link "$sb/root" "$sb/cache")"
    assert_true "[ -d '$sb/root/.codegraph' ] && [ ! -L '$sb/root/.codegraph' ]" \
        "an existing .codegraph directory is not replaced by a link"
    assert_file_exists "$sb/root/.codegraph/keep" "…and its contents survive"
    assert_equals "" "$out" "nothing is reported when nothing is linked"
}

# A link whose target does not exist fails `-e` but must still count as present:
# without the `! -L` clause, `ln -s` onto it fails with "File exists" and aborts
# post-create under `set -e`.
test_leaves_dangling_link_alone() {
    local sb out
    new_sandbox sb || return 1
    command ln -s "$sb/nowhere" "$sb/root/.codegraph"
    out="$(run_link "$sb/root" "$sb/cache")"
    assert_equals "$sb/nowhere" "$(command readlink "$sb/root/.codegraph" 2>/dev/null || true)" \
        "a dangling .codegraph link is left pointing where it pointed"
    assert_equals "" "$out" "the dangling link is treated as present, not re-created"
}

test_leaves_existing_link_alone() {
    local sb out
    new_sandbox sb || return 1
    command mkdir "$sb/elsewhere"
    command ln -s "$sb/elsewhere" "$sb/root/.codegraph"
    out="$(run_link "$sb/root" "$sb/cache")"
    assert_equals "$sb/elsewhere" "$(command readlink "$sb/root/.codegraph" 2>/dev/null || true)" \
        "an existing .codegraph link keeps its target"
    assert_true "[ ! -e '$sb/elsewhere/cache' ]" \
        "…and no link is nested inside the directory it points at"
    assert_equals "" "$out" "nothing is reported when nothing is linked"
}

test_no_link_when_cache_absent() {
    local sb out
    new_sandbox sb || return 1
    command rmdir "$sb/cache"
    out="$(run_link "$sb/root" "$sb/cache")"
    assert_true "[ ! -e '$sb/root/.codegraph' ] && [ ! -L '$sb/root/.codegraph' ]" \
        "no .codegraph is created when the cache volume is not mounted"
    assert_equals "" "$out" "nothing is reported when nothing is linked"
}

# run_uv <pip-copy version> <image-copy version> <pin> [PATH dirs] [uninstall cmd]:
# the REAL sliced uv helper against two fake uv copies, the pip one first on PATH
# unless the dirs (relative to UV_SB) say otherwise. The fake `python -m pip
# uninstall` runs the command (default rm) on the pip copy. Sets UV_RC and UV_SB.
run_uv() {
    local d path=""
    new_sandbox UV_SB || return 1
    for d in ${4:-.local/bin image}; do path="$path$UV_SB/$d:"; done
    command mkdir -p "$UV_SB/.local/bin" "$UV_SB/image"
    command printf '#!/usr/bin/env bash\necho "uv %s (x)"\n' "$1" >"$UV_SB/.local/bin/uv"
    command printf '#!/usr/bin/env bash\necho "uv %s (x)"\n' "$2" >"$UV_SB/image/uv"
    command printf '#!/usr/bin/env bash\n[ "$*" = "-m pip uninstall -y uv" ] && %s "%s/.local/bin/uv"\n' "${5:-rm}" "$UV_SB" >"$UV_SB/image/python"
    for d in .local/bin/uv image/uv image/python; do command chmod +x "$UV_SB/$d"; done
    UV_RC=0
    HOME="$UV_SB" PATH="$path$PATH" /usr/bin/env -uBASH_ENV "$REAL_BASH" -c '
        set -euo pipefail
        eval "$(command awk "/^drop_unpinned_pip_uv\\(\\) \\{/,/^\\}/" "$1")"
        drop_unpinned_pip_uv "$2"
    ' _ "$POST_CREATE" "$3" >/dev/null 2>&1 || UV_RC=$?
}

test_uv_wrong_pip_copy_is_removed() {
    run_uv 0.14.0 0.13.10 0.13.10
    assert_equals "0" "$UV_RC" "the pinned image copy is what PATH now finds"
    assert_true "[ ! -e '$UV_SB/.local/bin/uv' ]" "the unpinned pip copy is gone"
}

test_uv_pinned_pip_copy_is_kept() {
    run_uv 0.13.10 0.13.10 0.13.10
    assert_equals "0" "$UV_RC" "a pinned uv passes"
    assert_true "[ -e '$UV_SB/.local/bin/uv' ]" "nothing is uninstalled when the version already matches"
}

test_uv_fails_when_no_copy_is_pinned() {
    run_uv 0.14.0 0.12.0 0.13.10
    assert_equals "1" "$UV_RC" "an image with no pinned uv fails rather than passing"
    assert_true "[ -e '$UV_SB/.local/bin/uv' ]" "and the uv it does have is not uninstalled"
}

# Uninstalling here would delete the only pinned copy and leave the wrong one.
test_uv_pinned_pip_copy_survives_behind_a_wrong_one() {
    run_uv 0.13.10 0.14.0 0.13.10 "image .local/bin"
    assert_equals "1" "$UV_RC" "a wrong uv that is not pip's fails"
    assert_true "[ -e '$UV_SB/.local/bin/uv' ]" "and the pinned pip copy is not uninstalled"
}

test_uv_path_listing_the_pip_dir_twice() {
    run_uv 0.14.0 0.13.10 0.13.10 ".local/bin .local/bin image"
    assert_equals "0" "$UV_RC" "a repeated PATH entry does not hide the pinned image copy"
    assert_true "[ ! -e '$UV_SB/.local/bin/uv' ]" "the unpinned pip copy is gone"
}

test_uv_failed_uninstall_fails() {
    run_uv 0.14.0 0.13.10 0.13.10 "" false
    assert_equals "1" "$UV_RC" "a pip copy that could not be removed fails"
}

test_script_calls_uv_helper_with_the_pin() {
    assert_file_contains "$POST_CREATE" '^drop_unpinned_pip_uv "\$UV_PIN" || {$' \
        "post-create.sh runs the helper against the pin and acts on a failure"
}

# The REAL call site and its failure block, with the helper stubbed to fail.
test_script_stops_when_uv_helper_fails() {
    local out rc=0
    out="$(/usr/bin/env -uBASH_ENV "$REAL_BASH" -c '
        set -euo pipefail
        UV_PIN=0.13.10
        drop_unpinned_pip_uv() { return 1; }
        eval "$(command awk "/^drop_unpinned_pip_uv \"/,/^\}/" "$1")"
        echo "KEPT GOING"
    ' _ "$POST_CREATE" 2>&1)" || rc=$?
    assert_equals "1" "$rc" "post-create stops on an unpinned uv: $out"
    assert_contains "$out" "not the pinned 0.13.10" "and names the pin"
    assert_not_contains "$out" "KEPT GOING" "nothing after the block runs"
}

test_suite "devcontainer post-create .codegraph link + uv pin (#1173, #1674)"

run_test test_helper_slices_out "the link helper slices out of post-create.sh"
run_test test_script_calls_helper_with_the_volume_path "post-create.sh calls the helper with /cache/codegraph"
run_test test_creates_link_when_absent_and_cache_present "absent link + mounted cache creates the link"
run_test test_leaves_existing_directory_alone "an existing .codegraph directory is left alone"
run_test test_leaves_dangling_link_alone "a dangling .codegraph link is left alone"
run_test test_leaves_existing_link_alone "an existing .codegraph link is left alone"
run_test test_no_link_when_cache_absent "no link when the cache dir is absent"
run_test test_uv_wrong_pip_copy_is_removed "a wrong pip uv is removed, exposing the pinned one"
run_test test_uv_pinned_pip_copy_is_kept "a pinned pip uv is kept"
run_test test_uv_fails_when_no_copy_is_pinned "no pinned uv anywhere -> 1"
run_test test_uv_pinned_pip_copy_survives_behind_a_wrong_one "wrong non-pip uv first -> 1, pip copy kept"
run_test test_uv_path_listing_the_pip_dir_twice "pip dir twice on PATH -> 0"
run_test test_uv_failed_uninstall_fails "failed uninstall -> 1"
run_test test_script_calls_uv_helper_with_the_pin "post-create.sh calls the uv helper with the pin"
run_test test_script_stops_when_uv_helper_fails "post-create.sh stops when the uv helper fails"

generate_report
