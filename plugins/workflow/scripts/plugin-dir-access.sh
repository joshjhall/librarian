#!/usr/bin/env bash
# plugin-dir-access.sh — does the session's settings let a golem READ the
# plugin's own files without an "Allow this read outside the working
# directories?" prompt? Sourced by golem-launch.sh, never executed:
#
#     SCRIPT_DIR="$(cd "$(command dirname "${BASH_SOURCE[0]}")" && pwd)"
#     # shellcheck source=./plugin-dir-access.sh
#     . "$SCRIPT_DIR/plugin-dir-access.sh"
#
# Why (#1281): a golem reads its skill docs from the plugin root, which lies
# outside its working directory. A `Read(<root>/**)` allow rule does NOT lift
# that prompt (observed on Claude Code 2.1.336) — only
# `permissions.additionalDirectories` does, and an L3/L4 golem parks on the
# prompt until a human answers it. This file only REPORTS and RECOMMENDS; it
# never writes a settings file ("suggest + ask", same as the tmux preflight).
# The one file it writes is its own per-user decline record.
#
# The recommended path is the STABLE install root, never the versioned folder:
# a cache install lives at …/plugins/cache/<mkt>/<plugin>/<version>, and a path
# naming <version> stops matching after the next `claude plugin update`.

# _pda_physical <dir> — print <dir> with symlinks resolved (`pwd -P`; GNU
# `realpath -m` is banned, #932). Prints nothing if <dir> is not a directory.
_pda_physical() {
    (cd "$1" 2>/dev/null && command pwd -P) || true
}

# plugin_stable_root <plugin_root> — print the stable root that covers this
# plugin across updates:
#   1. cache install  …/plugins/cache/<mkt>/<plugin>/<ver>  → …/plugins/cache/<mkt>
#   2. directory marketplace source — the nearest ancestor holding
#      .claude-plugin/marketplace.json (e.g. /opt/librarian)
#   3. otherwise the plugin root itself (a --plugin-dir style dev install)
plugin_stable_root() {
    local root dir
    root="$(_pda_physical "$1")"
    [ -n "$root" ] || root="$1"
    local plugin_parent="${root%/*}"    # …/cache/<mkt>/<plugin>
    local mkt_dir="${plugin_parent%/*}" # …/cache/<mkt>
    local cache_dir="${mkt_dir%/*}"     # …/cache
    if [ "${cache_dir##*/}" = "cache" ] && [ "${cache_dir%/*}" != "$cache_dir" ] &&
        [ "$(command basename "${cache_dir%/*}")" = "plugins" ]; then
        command printf '%s\n' "$mkt_dir"
        return 0
    fi
    dir="$root"
    while [ -n "$dir" ]; do
        if [ -f "$dir/.claude-plugin/marketplace.json" ]; then
            command printf '%s\n' "$dir"
            return 0
        fi
        [ "$dir" = "${dir%/*}" ] && break
        dir="${dir%/*}"
    done
    command printf '%s\n' "$root"
}

# _pda_normalize <path> — expand a leading `~` to $HOME and strip trailing `/`
# so a settings entry compares against a physical root. With HOME unset or
# empty the `~` is left as-is — expanding it would turn `~/x` into `/x`, which
# could "cover" an unrelated root — and the caller skips it as non-absolute.
_pda_normalize() {
    local p="$1"
    if [ -n "${HOME:-}" ]; then
        case "$p" in
            \~) p="$HOME" ;;
            \~/*) p="$HOME/${p#\~/}" ;;
        esac
    fi
    while [ "${#p}" -gt 1 ] && [ "${p%/}" != "$p" ]; do p="${p%/}"; done
    command printf '%s\n' "$p"
}

# _pda_path_under <path> <dir> — 0 when <path> equals <dir> or lies beneath it.
# An entry of "/" therefore covers every root. That is accurate, not lax: this
# file only REPORTS what the operator's settings already grant, it grants nothing.
_pda_path_under() {
    local path="$1" dir="$2"
    [ -n "$dir" ] || return 1
    [ "$path" = "$dir" ] && return 0
    [ "$dir" = "/" ] && return 0
    case "$path" in "$dir"/*) return 0 ;; esac
    return 1
}

# plugin_dir_covered <settings_file> <root> — 0 when the file's
# permissions.additionalDirectories lists <root> or an ancestor of it; 1 when it
# does not (or the file is absent); 2 when jq cannot read it (malformed JSON, a
# non-array value) — the caller reports that loudly rather than as "missing",
# which would recommend adding what may already be listed. The caller checks
# for jq first (absent jq is a loud `unverifiable` too).
plugin_dir_covered() {
    local file="$1" root="$2" entry resolved list
    [ -f "$file" ] || return 1
    # The type guard matters: `.[]` also iterates an OBJECT's values, so without
    # it {"a": "/root"} would read as a list that covers /root.
    list="$(jq -r '(.permissions.additionalDirectories // [])
        | if type == "array" then .[] | strings else error("not an array") end' \
        "$file" 2>/dev/null)" || return 2
    while IFS= read -r entry; do
        [ -n "$entry" ] || continue
        entry="$(_pda_normalize "$entry")"
        # A relative entry is never counted as covering: resolving it here would
        # be against the LAUNCHER's cwd, which need not be what Claude Code
        # resolves it against — a false `covered` would skip the recommendation.
        case "$entry" in /*) ;; *) continue ;; esac
        # Resolve an entry that exists the same way the root was resolved
        # (`pwd -P`), so a symlink to the root covers it; an entry that does not
        # exist keeps its raw (~-expanded) string.
        resolved="$(_pda_physical "$entry")"
        [ -n "$resolved" ] && entry="$resolved"
        _pda_path_under "$root" "$entry" && return 0
    done <<EOF
$list
EOF
    return 1
}

# plugin_dir_decline_file — the per-user decline record: one root per line.
# Under ~/.claude on purpose: an image rebuild clears it together with the
# settings it stands in for, so the operator is asked once more (#1281).
plugin_dir_decline_file() {
    command printf '%s\n' "${GOLEM_PLUGIN_DIR_DECLINES:-${HOME:-}/.claude/librarian/plugin-dir-declined}"
}

# plugin_dir_declined <root> — 0 when <root> is recorded as declined.
plugin_dir_declined() {
    local f
    f="$(plugin_dir_decline_file)"
    [ -f "$f" ] || return 1
    command grep -Fxq -- "$1" "$f"
}

# plugin_dir_decline <root> — record a decline (idempotent).
plugin_dir_decline() {
    local root="$1" f
    f="$(plugin_dir_decline_file)"
    plugin_dir_declined "$root" && return 0
    command mkdir -p "$(command dirname "$f")" || return 1
    command printf '%s\n' "$root" >>"$f"
}

# plugin_dir_undecline <root> — remove a decline so preflight recommends again.
plugin_dir_undecline() {
    local root="$1" f tmp rc
    f="$(plugin_dir_decline_file)"
    [ -f "$f" ] || return 0
    tmp="$(command mktemp "$f.XXXXXX")" || return 1
    # grep exits 1 when no line survives (this root was the only one) — that is
    # a valid empty record. Exit 2 is an ERROR (e.g. unreadable file): keep the
    # record intact rather than replacing it with a partial copy.
    rc=0
    command grep -Fxv -- "$root" "$f" >"$tmp" || rc=$?
    if [ "$rc" -gt 1 ]; then
        command rm -f "$tmp"
        return 1
    fi
    command mv -f "$tmp" "$f"
}

# plugin_dir_check <plugin_root> <proj_settings> <global_settings> —
# print key=value lines (plugin_dir_root, plugin_dir_status, and on `missing`
# one plugin_dir_add_<scope> JSON line per scope); human guidance on stderr.
# Returns 0 for covered / declined, 3 for missing / unverifiable.
#
# There is deliberately NO "inside the working directory" short-circuit: the
# reader is a GOLEM, whose working directory is its own worktree
# (.worktrees/issue-N), not the checkout this runs from. A plugin root inside
# the repo (a directory-marketplace dev install) is still outside every golem's
# worktree, so it is checked like any other root.
plugin_dir_check() {
    local root proj="$2" global="$3"
    root="$(plugin_stable_root "$1")"
    command printf 'plugin_dir_root=%s\n' "$root"

    if ! command -v jq >/dev/null 2>&1; then
        command printf 'plugin_dir_status=unverifiable\n'
        command cat >&2 <<EOF
golem-launch: WARNING — cannot check permissions.additionalDirectories: jq is not installed.
  Golems may stop at "Allow this read outside the working directories?" each time
  they read their skill docs. Install jq and re-run preflight, or add the plugin
  root to "permissions.additionalDirectories" by hand:
    $root
EOF
        return 3
    fi
    local f rc unreadable=""
    for f in "$proj" "$global"; do
        rc=0
        plugin_dir_covered "$f" "$root" || rc=$?
        if [ "$rc" -eq 0 ]; then
            command printf 'plugin_dir_status=covered\n'
            return 0
        fi
        [ "$rc" -eq 2 ] && unreadable="$unreadable $f"
    done
    if [ -n "$unreadable" ]; then
        command printf 'plugin_dir_status=unverifiable\n'
        command cat >&2 <<EOF
golem-launch: WARNING — cannot read permissions.additionalDirectories (malformed JSON?) in:
 $unreadable
  Fix the file, then re-run preflight. Until then whether the plugin root
    $root
  is covered is unknown — golems may stop at an outside-read prompt.
EOF
        return 3
    fi
    if plugin_dir_declined "$root"; then
        command printf 'plugin_dir_status=declined\n'
        return 0
    fi
    # jq builds the snippet so a root with a quote or backslash stays valid JSON.
    local json
    json="$(jq -cn --arg r "$root" '{permissions: {additionalDirectories: [$r]}}')"
    command printf 'plugin_dir_status=missing\n'
    command printf 'plugin_dir_add_global=%s\n' "$json"
    command printf 'plugin_dir_add_project=%s\n' "$json"
    command cat >&2 <<EOF
golem-launch: the plugin root is NOT in permissions.additionalDirectories:
  $root
Golems read their skill docs from there and will stop at "Allow this read
outside the working directories?" (a Read(...) allow rule does not lift it).
Note: an additionalDirectories entry widens the session's WORKING-directory
scope, which covers edits under the active permission mode, not only reads.

Add it to ONE scope's settings (this script does NOT write settings for you):
  global        : $global   (all repos on this host)
  project-local : $proj   (this repo only)
    $json

Or decline and stop being asked:  golem-launch.sh plugin-dir decline
Undo a decline later:             golem-launch.sh plugin-dir undecline
EOF
    return 3
}
