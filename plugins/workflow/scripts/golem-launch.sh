#!/usr/bin/env bash
# golem-launch.sh — portable golem dispatch helper: permission preflight +
# ONE standalone `tmux new-session` per golem.
#
# Replaces ad-hoc `tmux new-session` golem launches so the dispatch path runs
# WITHOUT `just`, on host / bare Linux / inside a devcontainer — and so the
# launch shape always MATCHES the `Bash(tmux new-session:*)` auto-mode allow
# rule (see #29). Two responsibilities:
#
#   1. preflight   — detect whether the launch permission rules are authorized
#                    in the effective Claude Code settings (BOTH the project
#                    `.claude/settings.local.json` AND global
#                    `~/.claude/settings.json`). If absent, print a clear,
#                    copy-pasteable remediation and the exact rules to add, plus
#                    the scope choice. It NEVER writes settings itself —
#                    "suggest + ask, never write silently" (adding settings is
#                    correctly gated by auto mode; the human authorizes it).
#                    NOTE (#282): the allow-list is NECESSARY, not SUFFICIENT.
#                    The auto-mode safety classifier ([Create Unsafe Agents]) is
#                    a SEPARATE gate that re-evaluates each launch on its own
#                    judgment and is non-deterministic on this launch shape — so
#                    preflight passing does NOT guarantee a launch clears the
#                    classifier. The success message says so; the remedy for a
#                    classifier denial is to RETRY the identical command (it
#                    typically passes), not fall back to a manual `!` paste.
#
#   2. launch <N>  — emit + run exactly ONE bare `tmux new-session` for golem N.
#                    A bare `tmux new-session …` matches `Bash(tmux new-session:*)`;
#                    wrapping N launches in a shell `for` loop makes the whole
#                    command a for-loop STRING that does NOT match the rule and
#                    is re-denied (#29). To dispatch a batch, call `launch <N>`
#                    once per issue — never loop inside one Bash invocation.
#                    It also stamps the golem's OWNER (#1360): `-e
#                    GOLEM_ORCHESTRATOR=<id>` plus the session options
#                    @golem_orchestrator / @golem_status_dir (golem-owner.sh).
#                    `print` chains the same stamps as `&& tmux set-option …`, so
#                    a pasted line records the owner; that chained line is no
#                    longer bare, so an agent dispatches with `launch`.
#
#   3. auth inject — before dispatch, resolve ANTHROPIC_AUTH_TOKEN (plus any
#                    ANTHROPIC_BASE_URL, launcher's over cache's) and hand it to the
#                    golem through a 0600 file its session command sources and
#                    then deletes (#244, #1153) — never `tmux -e`, which puts the
#                    token in the tmux server's argv for its lifetime. A
#                    `tmux`-spawned login shell does NOT re-source the container
#                    startup cache /dev/shm/op-secrets-cache, so without this the
#                    golem starts tokenless and dies at its first network call
#                    (often its own /ship-issue), stranding work in the worktree.
#                    This is an OPTIONAL accelerator, never a dependency: on a
#                    bare host / macOS / OAuth setup (no cache, no `op`, no
#                    OP_*_REF) resolution falls through SILENTLY and dispatches
#                    exactly as before. Every probe is non-interactive and
#                    time-bounded (`op read` is wrapped in bounded-run.sh's
#                    coreutils-free watchdog so a locked op session can never
#                    wedge the launch, on any host); the token is only
#                    injected when actually resolved (never an empty value that
#                    could override what the golem's own shell init would supply)
#                    and is NEVER echoed to a pane or log. A launcher base URL
#                    with no token still gets a URL-only file (#1170), whose
#                    write failure warns rather than refuses.
#
#   4. plugin-dir  — report whether the plugin's STABLE install root is in
#                    permissions.additionalDirectories (#1281). Golems read their
#                    skill docs from there, and only additionalDirectories (not a
#                    Read(...) allow rule) lifts the outside-the-working-directory
#                    read prompt. Recommends the exact JSON per scope, remembers
#                    a decline, NEVER writes settings. See plugin-dir-access.sh.
#
#   5. session <N> — print the tmux session of this repo's golem N (#1357). The
#                    name is repo-scoped, `golem-<repo-key>-<N>`, because tmux
#                    sessions are host-global while issue numbers are per repo.
#
# Required launch permission rules (all three — dispatch, list, teardown):
#   Bash(tmux new-session:*)   Bash(tmux ls:*)   Bash(tmux kill-session:*)
#
# Version-skew guard (#230): before dispatching, verify the version of the
# plugin THIS running helper belongs to matches the ACTIVE installed `workflow`
# plugin. A stale cached skill can drag a stale `golem-launch.sh` along via
# ${CLAUDE_PLUGIN_ROOT}; the old helper emitted pre-namespace commands
# (`/next-issue`) that the active plugin rejects as `Unknown command`, wedging
# every golem SILENTLY. On a detectable mismatch, `launch` refuses (exit 3) with
# an actionable message naming both versions rather than letting the golem idle.
# When either version is undeterminable (no install record / no jq — the common
# host / bare-linux case) the check SKIPS silently, never breaking a valid run.
#
# Plugin-resolvability guard (#946): the skew guard above catches a STALE plugin;
# this one catches an ABSENT one. The `librarian` marketplace registration has
# been seen to vanish from known_marketplaces.json MID-SESSION, taking every
# plugin with it. Running golems are unaffected, so nothing surfaces the loss
# until the next dispatch — where the new golem dies on `Unknown command:
# /workflow:next-issue` and idles, which the watcher reads as a QUIET lane rather
# than a broken one. Before dispatching, `launch` probes CAPABILITY (`claude
# plugin details <name>@<marketplace>` exiting 0 AND reporting a non-zero skill
# count) and refuses (exit 3) with a remediation naming the exact re-register
# commands. Deliberately a capability probe and not a grep of the registration
# file: a file that still names the marketplace while the plugins are gone is
# precisely the false-pass this guard exists to catch. When `claude` is not on
# PATH the check SKIPS silently (undeterminable), never breaking a valid run.
#
# Autonomy level: the launch line carries `/workflow:next-issue <N> --level M`,
# which is what persists `autonomy_level` into the next-issue state file (and
# from there drives /ship-issue's merge disposition). The level is resolved per
# dispatch with precedence: a `--level M` flag > $GOLEM_LEVEL env > the built-in
# default 4. A bare `launch <N>` / `print <N>` therefore behaves exactly as
# before (L4). `--permission-mode auto` is the orthogonal HARNESS flag and is
# unaffected (#301).
#
# Config (env-overridable; defaults in config.sh):
#   GOLEM_WORKTREE_DIR (.worktrees)   GOLEM_BRANCH_PREFIX (feature/issue-)
#   GOLEM_LEVEL (4)  — autonomy level baked into the launch line when no
#                      per-call --level is given.
#   GOLEM_MODEL (unset) — model passed via --model to every `claude` call in the
#                      launch line; unset emits no --model (inherits the operator
#                      default). Shell-escaped by config.sh's golem_model_flag.
# Preflight scope overrides (env-overridable):
#   CLAUDE_PROJECT_SETTINGS  (.claude/settings.local.json, repo-root-relative)
#   CLAUDE_GLOBAL_SETTINGS   ($HOME/.claude/settings.json)
# Auth-injection overrides (env-overridable; all optional — absence = skip):
#   OP_SECRETS_CACHE         (/dev/shm/op-secrets-cache) — the container startup
#                            cache sourced for ANTHROPIC_AUTH_TOKEN/BASE_URL.
#   OP_ANTHROPIC_AUTH_TOKEN_REF (unset) — an `op://…` ref read (time-bounded) as
#                            the last-resort token source when `op` is on PATH.
# Plugin-resolvability overrides (env-overridable):
#   GOLEM_MARKETPLACE        (librarian) — the marketplace the plugin is probed
#                            under; set it when installed under another name.
#   GOLEM_PLUGIN_PROBE       (claude) — the probe binary. Absent from PATH → the
#                            check skips silently.
#   GOLEM_PLUGIN_PROBE_TIMEOUT (15) — wall-clock bound on the probe; a timeout is
#                            a REFUSAL, not a skip (an unresponsive CLI is not
#                            evidence of a healthy plugin).
#   GOLEM_SKIP_PLUGIN_CHECK  (unset) — set to 1 to downgrade a detected
#                            unresolvable plugin from a fatal refusal to a warning.
#
# Version-skew overrides (env-overridable):
#   CLAUDE_INSTALLED_PLUGINS ($HOME/.claude/plugins/installed_plugins.json) —
#                            the active-install registry the guard reads.
#   GOLEM_SKIP_VERSION_CHECK (unset) — set to 1 to downgrade a detected skew from
#                            a fatal refusal to a non-fatal warning (legitimate
#                            mid-release / worktree dispatch).
#
# Usage:
#   golem-launch.sh preflight                       # check both scopes; print remediation
#   golem-launch.sh launch <issue-number> [--level M]  # one standalone tmux new-session
#   golem-launch.sh print  <issue-number> [--level M]  # print the launch line only (no run)
#   golem-launch.sh print-worktree <issue-number>   # print the worktree step `launch` requires (#1356)
#   golem-launch.sh print-preflight                 # print a pasteable preflight command (#1356)
#   golem-launch.sh plugin-dir [check|decline|undecline] # plugin-root read access (#1281)
#
# Exit codes:
#   0  success (preflight: rules present in at least one scope; launch: started)
#   1  launch: `tmux new-session` itself failed (any token file is removed)
#      any subcommand that needs the repo root: git is older than 2.31 (#1551)
#   2  usage error, or an unusable librarian.toml
#   3  preflight: launch rules MISSING in both scopes (actionable, not opaque);
#      launch: plugin version skew detected (running helper != active install),
#      or the plugin is not resolvable / reports zero skills (#946), or a
#      token resolved but its 0600 token file could not be written (#1160),
#      or `tmux -V` reports a version below 3.2 (#1177);
#      plugin-dir check: root missing from additionalDirectories (not declined),
#      or unverifiable because jq is absent (loud, never a silent pass)
set -uo pipefail

SCRIPT_DIR="$(cd "$(command dirname "${BASH_SOURCE[0]}")" && pwd)"
# Snapshot the exported names BEFORE config.sh, so `launch` can tell the knobs
# config.sh merely DEFAULTED, or read from librarian.toml (#1388), apart from ones
# the operator exported (#1125). An empty one counts as unset, as it does there.
_pre_config_exports=" "
for _name in $(compgen -e); do
    _pre_config_exports="$_pre_config_exports$_name${!_name:+=set} "
done
# shellcheck source=./config.sh
. "$SCRIPT_DIR/config.sh" || exit 2
CONFIG_DEFAULT_EXPORTS=""
for _name in $(compgen -e); do
    case "$_pre_config_exports" in
        *" $_name=set "*) continue ;;
        *" $_name "*) [ -n "${!_name}" ] || continue ;; # empty then, empty now
    esac
    CONFIG_DEFAULT_EXPORTS="$CONFIG_DEFAULT_EXPORTS $_name"
done
unset _pre_config_exports _name

# What Claude Code exports into a Bash tool call to say which session it is.
SESSION_IDENTITY_VARS="CLAUDECODE CLAUDE_PID CLAUDE_EFFORT CLAUDE_CODE_ENTRYPOINT
    CLAUDE_CODE_EXECPATH CLAUDE_CODE_SESSION_ID CLAUDE_CODE_SESSION_ATTENDED
    CLAUDE_CODE_CHILD_SESSION CLAUDE_CODE_CHILD_NOTES_DIR
    CLAUDE_CODE_MESSAGING_SOCKET CLAUDE_CODE_MESSAGING_TOKEN
    CLAUDE_CODE_STARTER_READS_FOLDER_SETTINGS"
# shellcheck source=./bounded-run.sh
. "$SCRIPT_DIR/bounded-run.sh"
# shellcheck source=./golem-auth.sh
. "$SCRIPT_DIR/golem-auth.sh"
# shellcheck source=./plugin-dir-access.sh
. "$SCRIPT_DIR/plugin-dir-access.sh"
# shellcheck source=./golem-owner.sh
. "$SCRIPT_DIR/golem-owner.sh"

# The three rules the documented golem launch path needs under auto mode.
REQUIRED_RULES=(
    'Bash(tmux new-session:*)'
    'Bash(tmux ls:*)'
    'Bash(tmux kill-session:*)'
)

# settings_has_rules <file> — return 0 if the settings JSON's
# permissions.allow array contains EVERY required rule, else 1. Missing file or
# missing jq → treated as "not present" (return 1) so preflight stays loud.
settings_has_rules() {
    local file="$1"
    [ -f "$file" ] || return 1
    command -v jq >/dev/null 2>&1 || return 1
    local rule
    for rule in "${REQUIRED_RULES[@]}"; do
        if ! jq -e --arg r "$rule" \
            '((.permissions.allow // []) | index($r)) != null' \
            "$file" >/dev/null 2>&1; then
            return 1
        fi
    done
    return 0
}

# resolve_settings_paths — set SETTINGS_ROOT / PROJ_SETTINGS / GLOBAL_SETTINGS,
# the two scopes BOTH preflight checks read, so they can never drift apart. Exits
# on a git too old to name the root (#1551): `launch` runs preflight `|| true`.
resolve_settings_paths() {
    SETTINGS_ROOT="$(repo_root_or_cwd)" || exit 1
    PROJ_SETTINGS="$SETTINGS_ROOT/${CLAUDE_PROJECT_SETTINGS:-.claude/settings.local.json}"
    GLOBAL_SETTINGS="${CLAUDE_GLOBAL_SETTINGS:-${HOME:-}/.claude/settings.json}"
}

# plugin_dir_cmd <check|decline|undecline> — the `plugin-dir` subcommand.
plugin_dir_cmd() {
    resolve_settings_paths
    case "${1:-check}" in
        check)
            plugin_dir_check "$SCRIPT_DIR/.." "$PROJ_SETTINGS" "$GLOBAL_SETTINGS"
            ;;
        decline)
            local root
            root="$(plugin_stable_root "$SCRIPT_DIR/..")"
            plugin_dir_decline "$root" || {
                command echo "golem-launch: could not write the decline record $(plugin_dir_decline_file)" >&2
                return 1
            }
            command echo "golem-launch: declined $root — preflight stops recommending it (undo: plugin-dir undecline)"
            ;;
        undecline)
            local root
            root="$(plugin_stable_root "$SCRIPT_DIR/..")"
            plugin_dir_undecline "$root" || {
                command echo "golem-launch: could not rewrite the decline record $(plugin_dir_decline_file)" >&2
                return 1
            }
            command echo "golem-launch: un-declined $root — preflight recommends it again while uncovered"
            ;;
        *)
            command echo "golem-launch: plugin-dir takes check | decline | undecline, got '$1'" >&2
            return 2
            ;;
    esac
}

preflight() {
    local proj_settings global_settings
    resolve_settings_paths
    proj_settings="$PROJ_SETTINGS"
    global_settings="$GLOBAL_SETTINGS"

    local in_project=1 in_global=1
    settings_has_rules "$proj_settings" && in_project=0
    settings_has_rules "$global_settings" && in_global=0

    if [ "$in_project" -eq 0 ] || [ "$in_global" -eq 0 ]; then
        local where="project ($proj_settings)"
        [ "$in_global" -eq 0 ] && where="global ($global_settings)"
        command echo "golem-launch: tmux launch allow-list rules present in $where (necessary, not sufficient). The auto-mode classifier is a SEPARATE gate that re-evaluates each launch on its own judgment — a [Create Unsafe Agents] denial is non-deterministic; retry the identical command (it typically passes)."
        return 0
    fi

    # Missing in BOTH scopes — emit an ACTIONABLE suggestion, never an opaque
    # classifier denial, and never write settings silently. The operator picks
    # the scope and authorizes the add.
    command cat >&2 <<EOF
golem-launch: REQUIRED tmux launch permissions are NOT authorized in either scope.

Without them, a golem dispatch (\`tmux new-session …\`) is DENIED by the
Claude Code auto-mode classifier ([Create Unsafe Agents]) — an opaque hard wall
on the first \`/workflow:orchestrate dispatch\`.

Add these rules to ONE scope's "permissions.allow":

  ${REQUIRED_RULES[0]}
  ${REQUIRED_RULES[1]}
  ${REQUIRED_RULES[2]}

  Scope choices (pick one — this script does NOT write settings for you):
    project-local : $proj_settings   (this repo only)
    global        : $global_settings (all repos on this host)

Suggest + ask: surface this to the operator and let them authorize the add
(always-allow -> write the rule; allow-once -> proceed this run). Do not write
the rule silently — adding settings is itself permission-gated by design.
EOF
    return 3
}

# running_plugin_name / running_plugin_version — read `.name` / `.version` from
# the plugin.json of the plugin THIS running helper belongs to (the sibling
# `<scripts>/../.claude-plugin/plugin.json`). Print the value on stdout, or
# nothing when the file or jq is absent (→ the skew check skips). jq errors are
# swallowed so a malformed manifest degrades to "undeterminable", never a crash.
plugin_manifest() {
    command echo "$SCRIPT_DIR/../.claude-plugin/plugin.json"
}
running_plugin_name() {
    local mf
    mf="$(plugin_manifest)"
    [ -f "$mf" ] || return 0
    command -v jq >/dev/null 2>&1 || return 0
    jq -r '.name // empty' "$mf" 2>/dev/null || true
}
# The literal string "unknown" is the registry's in-band sentinel for "no semver
# could be introspected" (Claude Code writes it for plugins it can't version-pin).
# Treat it exactly like an absent/empty version so the skew check stays in its
# "undeterminable → skip silently" contract instead of firing a false positive.
running_plugin_version() {
    local mf ver
    mf="$(plugin_manifest)"
    [ -f "$mf" ] || return 0
    command -v jq >/dev/null 2>&1 || return 0
    ver="$(jq -r '.version // empty' "$mf" 2>/dev/null || true)"
    [ "$ver" = "unknown" ] && ver=""
    command echo "$ver"
}

# active_plugin_version <name> — read the version of the ACTIVE installed plugin
# named <name> from the installed-plugins registry
# (CLAUDE_INSTALLED_PLUGINS, default $HOME/.claude/plugins/installed_plugins.json).
# The registry keys plugins as "<name>@<marketplace>", so match the FIRST key
# whose part before `@` equals <name> (a marketplace rename still resolves).
# Each value is an array of install records; take the first record's `.version`.
# Prints nothing when the file, jq, or a matching record is absent (→ skip).
active_plugin_version() {
    local name="$1" reg ver
    [ -n "$name" ] || return 0
    # ${HOME:-} so an unset HOME under `set -u` yields an unreadable path
    # (→ skip), never a fatal "unbound variable" abort of the whole launch.
    reg="${CLAUDE_INSTALLED_PLUGINS:-${HOME:-}/.claude/plugins/installed_plugins.json}"
    [ -f "$reg" ] || return 0
    command -v jq >/dev/null 2>&1 || return 0
    ver="$(jq -r --arg n "$name" '
        (.plugins // {}) | to_entries
        | map(select((.key | split("@")[0]) == $n))
        | (.[0].value[0].version // empty)
    ' "$reg" 2>/dev/null || true)"
    # "unknown" is the registry sentinel for "unversioned" — treat as skip.
    [ "$ver" = "unknown" ] && ver=""
    command echo "$ver"
}

# check_version_skew <mode> — compare the running helper's plugin version against
# the active install and act per <mode> ("launch" or "print"). Silent when either
# side is undeterminable or the two agree. On a real mismatch:
#   launch → fatal (exit 3) unless GOLEM_SKIP_VERSION_CHECK=1 downgrades to a warn
#   print  → always a warning only (print has no side effect worth blocking)
check_version_skew() {
    local mode="$1" name running active
    name="$(running_plugin_name)"
    running="$(running_plugin_version)"
    active="$(active_plugin_version "$name")"

    # Undeterminable on either side, or in agreement → nothing to do.
    [ -n "$running" ] && [ -n "$active" ] || return 0
    [ "$running" != "$active" ] || return 0

    if [ "$mode" = "print" ]; then
        command echo "golem-launch: WARNING version skew — this helper is ${name:-workflow} $running but the active install is $active; the emitted line may target the wrong command namespace." >&2
        return 0
    fi

    # mode = launch. Escape hatch downgrades the refusal to a warning.
    if [ "${GOLEM_SKIP_VERSION_CHECK:-}" = "1" ]; then
        command echo "golem-launch: WARNING version skew — running ${name:-workflow} $running != active $active (GOLEM_SKIP_VERSION_CHECK=1, proceeding anyway)." >&2
        return 0
    fi

    command cat >&2 <<EOF
golem-launch: REFUSING to dispatch — plugin version skew detected.

  running helper : ${name:-workflow} $running  (this ${BASH_SOURCE[0]##*/} under \$CLAUDE_PLUGIN_ROOT)
  active install : ${name:-workflow} $active  (installed_plugins.json)

A stale cached skill can load an OLD golem-launch.sh whose launch line targets a
command namespace the ACTIVE plugin no longer resolves — every golem would die on
\`Unknown command\` and idle silently (#230). Refusing so the skew is visible.

Remediation (any one):
  - Re-run /workflow:orchestrate after updating the plugin so the loaded skill and its
    helper are the SAME version (claude plugin update workflow@librarian).
  - Dispatch from the active install's helper directly.
  - If this skew is intentional (mid-release / worktree testing), re-run with
    GOLEM_SKIP_VERSION_CHECK=1 to downgrade this refusal to a warning.
EOF
    exit 3
}

# --- plugin-resolvability guard (#946) --------------------------------------
#
# The version-skew guard above catches a STALE plugin. This one catches an
# ABSENT one. The `librarian` marketplace registration has been observed to
# vanish from ~/.claude/plugins/known_marketplaces.json MID-SESSION, taking all
# three plugins with it. Golems already running are unaffected (they loaded
# their skills at startup), so the loss is INVISIBLE until the next dispatch —
# at which point each new golem dies at its first prompt with
# `Unknown command: /workflow:next-issue` and then sits there. golem-gate-watch
# classifies that pane as `idle`, so the orchestrator sees a quiet lane rather
# than a broken one and a four-lane run silently becomes a three-lane run.
#
# Probe CAPABILITY, never a file. The container-side guard this mirrors greps
# known_marketplaces.json for the marketplace name and prints a checkmark on the
# strength of that grep — so a file that still names `librarian` while the
# plugins are gone reports success and installs nothing. That is this repo's
# recurring "a gate that reports pass while doing nothing" class (#538/#571),
# and repeating it one level up would buy nothing.
#
# Hence BOTH halves are asserted: `claude plugin details <name>@<marketplace>`
# must exit 0 AND report a non-zero skill count. Exit 0 alone accepts a plugin
# that resolves but discovers no components — exactly the false-pass shape
# CLAUDE.md already prescribes this probe to catch, since manifest validation
# does not exercise component discovery.
#
# Fail-loud vs skip-silently, matching the version-skew contract above:
#   claude absent from PATH  → skip silently (undeterminable) HERE. A detached
#                              session's own `claude` would die unseen, so the
#                              PATH half is check_session_claude_path's (#1176).
#   probe fails / times out  → REFUSE. An unresponsive CLI is not evidence of a
#                              healthy plugin, so 124 is a refusal, not a skip.

# plugin_skill_count <name> <marketplace> — echo the skill count `claude plugin
# details` reports, or nothing when the plugin does not resolve / the probe
# fails or times out. Bounded via bounded-run.sh so a wedged CLI can never hang
# dispatch (same treatment as the `op read` probe above).
#
# The count is parsed with a POSIX bracket expression rather than \d or \s —
# macOS ships BSD sed, which reads those as literals (CLAUDE.md § Runtime
# policy). GOLEM_PLUGIN_PROBE (default `claude`) is the probe binary, overridable
# so the tests can stub it without a PATH shim.
#
# The probe's stdout goes to a TEMP FILE, never a command substitution. This is
# load-bearing, not style: bounded_run kills the process it launched, but an
# orphaned GRANDCHILD (a `claude` that spawned a helper) keeps the substitution's
# pipe write end open, so `out="$(bounded_run …)"` blocks for the grandchild's
# full lifetime even though the bound fired and returned 124. Measured: a 3s
# bound over a 60s hang returned 124 after 60s through a substitution, and after
# 3s through a file. Capturing to a file holds no pipe, so the bound is real.
plugin_skill_count() {
    local name="$1" mp="$2" probe tmp count _d
    probe="${GOLEM_PLUGIN_PROBE:-claude}"
    [ -n "$name" ] || return 0
    command -v "$probe" >/dev/null 2>&1 || return 0
    # A scratch file we cannot create teaches us nothing about the plugin, so it
    # is "unverified", NOT "absent" — the same distinction the unparsed branch
    # below draws. Returning empty here would make a read-only /tmp refuse every
    # dispatch on the host.
    tmp="$(command mktemp 2>/dev/null)" || {
        command printf 'noscratch\n'
        return 0
    }
    # bounded_run creates its OWN marker DIRECTORY and returns 2 when that fails —
    # a return this function cannot tell apart from a probe that genuinely exited
    # 2, so it would collapse straight back into the "absent" bucket. The two
    # mktemp modes are not equivalent: a host can permit file creation while
    # refusing mkdir (a directory-entry quota, some FUSE/overlay mounts, an ACL
    # granting write but not mkdir), so the file above succeeding does not prove
    # the directory will. Probe the mode bounded_run actually needs and report a
    # failure as unverified. Third instance of this same fail-closed class in one
    # function — which is the argument for checking every early return, not one.
    #
    # Covered by test_launch_scratch_dir_failure_is_unverified_not_absent, which
    # needs a PATH stub failing ONLY on `-d` — an unwritable TMPDIR fails the
    # plain-file mktemp above first and never reaches here. That test must unset
    # BASH_ENV: it points at a profile that RESTORES PATH, silently discarding
    # the stub (the same reason run_launch_auth unsets it).
    if ! _d="$(command mktemp -d 2>/dev/null)"; then
        command rm -f "$tmp"
        command printf 'noscratchdir\n'
        return 0
    fi
    command rmdir "$_d" 2>/dev/null || true
    # Three OUTCOMES, not two — the distinction is what keeps a CLI wording
    # change from becoming an outage (see the fail-closed note in the caller):
    #   ""           the probe failed / timed out → the plugin is gone
    #   <digits>     a parsed count (0 = resolves but discovers nothing)
    #   "unparsed"   the probe SUCCEEDED but printed no recognizable count
    #   "noscratch"  no temp FILE could be created → nothing was learned
    #   "noscratchdir" no temp DIRECTORY could be created → nothing was learned
    if bounded_run "${GOLEM_PLUGIN_PROBE_TIMEOUT:-15}" \
        "$probe" plugin details "$name@$mp" >"$tmp" 2>/dev/null; then
        count="$(command sed -n 's/.*Skills (\([0-9][0-9]*\)).*/\1/p' "$tmp" |
            command head -1)"
        # Exit 0 with nothing matched: the plugin resolved, but this scraper no
        # longer understands the output. Say so rather than reporting an absence.
        [ -n "$count" ] || count="unparsed"
    fi
    command rm -f "$tmp"
    command printf '%s\n' "${count:-}"
}

# check_plugin_resolvable <mode> — verify the running helper's own plugin still
# resolves with a non-zero skill count, and act per <mode>:
#   launch → fatal (exit 3) unless GOLEM_SKIP_PLUGIN_CHECK=1 downgrades to a warn
#   print  → always a warning only (print has no side effect worth blocking)
# Silent when the probe is undeterminable (no `claude` on PATH, no plugin name)
# or when the plugin is healthy.
check_plugin_resolvable() {
    local mode="$1" name mp count probe_name
    name="$(running_plugin_name)"
    # No manifest / no jq → undeterminable, same skip contract as the skew guard.
    [ -n "$name" ] || return 0
    probe_name="${GOLEM_PLUGIN_PROBE:-claude}"
    command -v "$probe_name" >/dev/null 2>&1 || return 0
    mp="${GOLEM_MARKETPLACE:-librarian}"

    count="$(plugin_skill_count "$name" "$mp")"
    # Healthy: resolved AND discovered at least one skill.
    [ -n "$count" ] && [ "$count" -gt 0 ] 2>/dev/null && return 0

    # UNPARSEABLE OUTPUT IS NOT AN ABSENT PLUGIN. The count is scraped from the
    # CLI's human-readable text, because `plugin details` has no structured
    # output mode (probed: no --json). So a future rewording, an added ANSI
    # sequence, or a localized string would make every probe return nothing —
    # and treating that as "gone" would refuse EVERY dispatch on EVERY host: an
    # outage in the exact opposite direction from the false pass this guard
    # exists to catch. A scraper that no longer understands its input has
    # learned nothing about the plugin, so it warns and proceeds at every level;
    # the two outcomes it CAN read (absent, zero-skills) keep refusing.
    if [ "$count" = "unparsed" ]; then
        command echo "golem-launch: WARNING cannot read a skill count from \`$probe_name plugin details $name@$mp\` — it resolved but printed no recognizable count, so resolvability is UNVERIFIED (proceeding; the scraper likely needs updating for a new CLI format)." >&2
        return 0
    fi
    if [ "$count" = "noscratch" ]; then
        command echo "golem-launch: WARNING could not create a temp FILE to probe $name@$mp, so resolvability is UNVERIFIED (proceeding; check TMPDIR)." >&2
        return 0
    fi
    # Reported separately from the file case on purpose: the two have different
    # causes and different fixes. A `mktemp -d` failure where plain `mktemp`
    # succeeded is a directory-entry quota, a FUSE/overlay mount, or an ACL
    # granting write but not mkdir — telling that operator to "check TMPDIR" for
    # a temp FILE points at the one thing already known to work.
    if [ "$count" = "noscratchdir" ]; then
        command echo "golem-launch: WARNING could not create a temp DIRECTORY to probe $name@$mp (a temp file succeeded), so resolvability is UNVERIFIED (proceeding; TMPDIR permits file creation but not mkdir)." >&2
        return 0
    fi

    local detail="not resolvable"
    [ "${count:-0}" = "0" ] && [ -n "$count" ] && detail="resolvable but reports 0 skills"

    if [ "$mode" = "print" ]; then
        command echo "golem-launch: WARNING $name@$mp is $detail — a golem launched now would die on \`Unknown command: /workflow:next-issue\` (#946). Re-register before dispatching." >&2
        return 0
    fi

    # mode = launch. Escape hatch downgrades the refusal to a warning.
    if [ "${GOLEM_SKIP_PLUGIN_CHECK:-}" = "1" ]; then
        command echo "golem-launch: WARNING $name@$mp is $detail (GOLEM_SKIP_PLUGIN_CHECK=1, proceeding anyway)." >&2
        return 0
    fi

    command cat >&2 <<EOF
golem-launch: REFUSING to dispatch — $name@$mp is $detail.

A golem launched now would die at its FIRST prompt with
\`Unknown command: /workflow:next-issue\` and then idle SILENTLY (#946) — the
watcher reads that pane as idle, so the lane looks quiet rather than broken.

The marketplace registration can disappear mid-session; already-running golems
keep working, so nothing surfaces the loss until the next dispatch.

Remediation (host / bare Linux):
  claude plugin marketplace add joshjhall/librarian
  claude plugin install $name@$mp
  claude plugin details $name@$mp        # verify: a NON-ZERO Skills (N) count

In a container the baked marketplace is a local directory — register that path
instead of the GitHub slug:
  claude plugin marketplace add /opt/librarian

If this refusal is wrong (probing a plugin installed under another marketplace),
set GOLEM_MARKETPLACE=<name>, or re-run with GOLEM_SKIP_PLUGIN_CHECK=1 to
downgrade this refusal to a warning.
EOF
    exit 3
}

# check_session_claude_path — WARN (never refuse) when `claude` will not resolve
# on the PATH the golem session actually gets (#1176). The payload runs as argv
# `sh -c` (#1159), and a non-interactive sh sources NO init file, so a PATH entry
# added only in ~/.zshenv or config.fish never reaches the golem: the session
# inherits the tmux server's GLOBAL env. A running server answers
# `show-environment -g PATH` with the PATH it was started under, possibly from
# another environment; with no server, the new-session that starts one copies
# this launcher's env. If `claude` is missing there, both chained calls fail with
# `command not found` and the detached pane closes with nothing on screen.
#
# Warn-only because this is a prediction: a refusal over a wrong guess would block
# every dispatch, and CI hosts have no `claude` at all. GOLEM_SKIP_CLAUDE_PATH_CHECK=1
# silences it. The probe is bounded so a wedged server cannot hang dispatch.
# `launch` only: `print` stays tmux-free, since tracks-runbook.sh promises never
# to touch tmux and shells out to `print` per lane.
check_session_claude_path() {
    local eff src line
    [ "${GOLEM_SKIP_CLAUDE_PATH_CHECK:-}" = "1" ] && return 0
    src="the launcher's env (no tmux server answered, so a new one inherits it)"
    eff="$PATH"
    # A server whose global env has no PATH answers `-PATH` (unset): the session
    # gets no server PATH, so the launcher's decides.
    if line="$(bounded_run 5 tmux show-environment -g PATH 2>/dev/null)"; then
        case "$line" in
            PATH=*)
                eff="${line#PATH=}"
                src="the running tmux server's global env"
                ;;
            *) src="the launcher's env (the running tmux server has no global PATH)" ;;
        esac
    fi
    (
        PATH="$eff"
        command -v claude >/dev/null 2>&1
    ) && return 0
    command echo "golem-launch: WARNING \`claude\` is not on the PATH golem-$N will inherit from $src, so the session would exit with \`command not found\` and close unseen (#1176). The payload runs under \`sh -c\`, which reads no shell init file (~/.zshenv, config.fish). Fix: \`tmux set-environment -g PATH \"<dir-of-claude>:\$PATH\"\`, or restart the tmux server (once no golem is running) from a shell whose PATH has claude. GOLEM_SKIP_CLAUDE_PATH_CHECK=1 silences this. Dispatching anyway." >&2
    return 0
}

# check_tmux_version — REFUSE (exit 3) when `tmux -V` reports a version below
# 3.2 (#1177). The floor is set by `new-session -e`, which `launch` always passes
# (`-e GOLEM_ID=…`) and tmux added in 3.2 — NOT by the argv `sh -c` payload
# (#1159), which tmux has exec'd directly since 2.0. Measured
# on tmux built from source: 2.9a and 3.1c both run argv `sh -c` but die on the
# launch line with `unknown option -- e`, which names neither the version nor a
# fix; 3.2 runs it. Refusing here turns that into an actionable message, before
# any token file exists.
#
# Fails OPEN on a `tmux -V` that errors or prints no MAJOR.MINOR (an OpenBSD
# base tmux reports `openbsd-7.4`, a source build `master`): a guard that could
# not read the version learned nothing, and a tmux that is truly absent still
# fails loudly at new-session (exit 1). Pure-bash parse: no sed, no GNU regex.
check_tmux_version() {
    local line ver major minor
    line="$(bounded_run 5 tmux -V 2>/dev/null)" || return 0
    ver="${line#tmux }"
    ver="${ver#next-}"
    [[ "$ver" =~ ^([0-9]+)\.([0-9]+) ]] || return 0
    major="${BASH_REMATCH[1]}"
    minor="${BASH_REMATCH[2]}"
    if [ "$major" -gt 3 ] || { [ "$major" -eq 3 ] && [ "$minor" -ge 2 ]; }; then
        return 0
    fi
    command echo "golem-launch: REFUSING golem-$N — \`tmux -V\` reports '$line', but the launch line needs tmux >= 3.2: it passes \`new-session -e\`, which older tmux rejects with \`unknown option -- e\` (#1177). Upgrade tmux to 3.2 or later (e.g. \`brew install tmux\`, a distro backport, or a source build) and retry." >&2
    exit 3
}

# resolve_level [flag-level] — echo the effective autonomy level (1-4) with
# precedence: an explicit --level value > $GOLEM_LEVEL env > the built-in
# default 4. Validates the result as a single digit 1-4; on an out-of-range or
# non-numeric value it prints an actionable message and exits 2 (mirroring the
# issue-number guard). Kept as a function so `launch` and `print` resolve the
# level identically (one source of truth).
resolve_level() {
    local level="${1:-${GOLEM_LEVEL:-4}}"
    if ! [[ "$level" =~ ^[1-4]$ ]]; then
        command echo "golem-launch: --level must be 1, 2, 3, or 4, got '$level'" >&2
        exit 2
    fi
    command echo "$level"
}

# parse_level_flag <arg3> <arg4> — echo the raw level to hand resolve_level for
# the optional trailing `--level M`. Prints nothing when no `--level` was given
# (→ resolve_level falls to $GOLEM_LEVEL/4). A bare `--level` with no value is
# malformed: exit 2 rather than silently defaulting (fail loud — the whole point
# of #301 is that a wrong/absent level must not pass unnoticed).
parse_level_flag() {
    [ "${1:-}" = "--level" ] || return 0
    if [ -z "${2:-}" ]; then
        command echo "golem-launch: --level needs a value (1-4)" >&2
        exit 2
    fi
    command echo "$2"
}

# _tmux_literal_path <path> — print <path> escaped so tmux's `-c` opens exactly it
# (#1893). tmux expands formats in the start directory, so `#S` or `#{…}` in a repo
# path names another directory, whatever the shell quoting. `##` is a literal `#`,
# except directly before `[`: there tmux keeps the whole run as it is (a style), so
# doubling that run would add a `#` to the path. Measured on tmux 3.5a.
_tmux_literal_path() {
    local rest="$1" out="" run
    while :; do
        case "$rest" in
            *'#'*) ;;
            *) break ;;
        esac
        out="$out${rest%%#*}"
        rest="#${rest#*#}"
        run="${rest%%[!#]*}"
        rest="${rest#"$run"}"
        case "$rest" in
            '['*) out="$out$run" ;;
            *) out="$out$run$run" ;;
        esac
    done
    command printf '%s' "$out$rest"
}

# launch_line <N> <level> — print the single bare `tmux new-session` command for
# golem N at autonomy <level>. Kept as a function so `launch` and `print` share
# one definition (one source of truth for the launch shape).
launch_line() {
    local n="$1" level="$2" root wt
    root="$(repo_root_or_cwd)" || return 1
    wt="$root/$GOLEM_WORKTREE_DIR/issue-$n"
    # ONE standalone new-session, matching Bash(tmux new-session:*). The chained
    # `;` second prompt is the resume backstop (NOT `&&`); see orchestrate
    # SKILL.md Phase D / mode-protocol.md § Supervised launch. `sh -c` as its
    # own argv words: tmux execs a multi-word command directly but hands a
    # single string to the operator's default-shell, which may be fish/csh (#1159).
    local model_flag payload id orch_env="" stamps="" opt val sess repo
    # Repo-scoped session name (#1357): `golem-N` alone collided across repos.
    sess="$(golem_session_name "$n" "$root")" || return 1
    # The same key rides GOLEM_REPO into every event the golem emits (#1467).
    # golem_repo_id's alphabet is [A-Za-z0-9_-], so it is unquoted.
    repo="$(golem_repo_id "$root")" || return 1
    model_flag="$(golem_model_flag)"
    # Owner stamps (#1360): the same -e and session options `launch` sets,
    # chained after the new-session so a pasted runbook line records the owner
    # too. `id` is owner_sanitize'd to a shell-safe alphabet, so it is unquoted.
    id="$(owner_self)"
    [ -n "$id" ] && orch_env=" -e GOLEM_ORCHESTRATOR=$id"
    while IFS="$_TAB" read -r opt val; do
        # _sh_quote, not literal "…": the status dir is a repo PATH, which may
        # carry `$`, a backtick or `"` that a pasted line would expand. The target
        # is quoted because zsh expands an unquoted `=word` as a command path (#1356).
        [ -n "$opt" ] && stamps="$stamps && tmux set-option -t '=$sess:' $opt $(_sh_quote "$val")"
    done < <(golem_stamps "$id" "$root")
    payload="claude$model_flag --permission-mode auto '/workflow:next-issue $n --level $level' ; claude$model_flag --permission-mode auto '/workflow:ship-issue'"
    # model_flag is quoted for ONE shell, the `sh -c`. The pasting shell is a second
    # one, and inside plain double quotes the flag's own `"` would end the word and
    # leave the model bare, so its text could add a command (#1388).
    if [ -n "$model_flag" ]; then
        payload="$(_sh_quote "$payload")"
    else
        payload="\"$payload\""
    fi
    # The worktree is a repo path too, so it is quoted like the status dir (#1850),
    # after the escaping tmux itself needs (#1893).
    command printf '%s' \
        "tmux new-session -d -s $sess -c $(_sh_quote "$(_tmux_literal_path "$wt")") -e GOLEM_ID=golem-$n -e GOLEM_REPO=$repo$orch_env sh -c $payload$stamps"
}

# require_relative_worktree_dir — refuse an absolute GOLEM_WORKTREE_DIR (#1356).
# config.sh defines it as repo-root-relative and every path here is built that way,
# but worktree-new.sh would create the worktree at the absolute path, so the printed
# lines would open tmux in a directory that does not exist.
require_relative_worktree_dir() {
    case "$GOLEM_WORKTREE_DIR" in
        /*)
            command echo "golem-launch: GOLEM_WORKTREE_DIR='$GOLEM_WORKTREE_DIR' is an absolute path; it must be relative to the repo root (see config.sh). Set a relative path and retry." >&2
            return 1
            ;;
    esac
}

# worktree_line <N> — print the pasteable command that creates golem N's worktree
# (#1356), the step `launch` refuses to run without. Skipped when the worktree is
# finished, because worktree-new.sh exits 1 then, so a repeated paste is safe. The
# guard tests the marker worktree-new.sh writes last, not `.git`, which exists as
# soon as setup starts. In a leftover plain directory git answers with the main
# checkout's git dir, which never has one. It unsets git's own variables first: an
# exported GIT_DIR beats `-C` and could answer with another, finished worktree. The
# subshell `cd` makes it work from any cwd, and the
# GOLEM_* values that place and fill the worktree are written into the line: the
# pasting shell may lack an override this one has, and the launch line's `-c` is
# already fixed to this one's.
worktree_line() {
    local n="$1" root var vars=""
    root="$(repo_root_or_cwd)" || return 1
    for var in GOLEM_WORKTREE_DIR GOLEM_BRANCH_PREFIX GOLEM_BASE_REF GOLEM_WORKTREE_LOCAL_FILES; do
        vars="$vars$var=$(_sh_quote "${!var}") "
    done
    # shellcheck disable=SC2016  # the $( ) is for the pasting shell to run
    command printf '[ -e "$(unset $(git rev-parse --local-env-vars) && git -C %s rev-parse --absolute-git-dir 2>/dev/null)/golem-ready" ] || (cd %s && %s%s %s)' \
        "$(_sh_quote "$root/$GOLEM_WORKTREE_DIR/issue-$n")" "$(_sh_quote "$root")" \
        "$vars" "$(_sh_quote "$SCRIPT_DIR/worktree-new.sh")" "$n"
}

# preflight_line — print the pasteable `preflight` command (#1356). It reads the
# project's settings, hence the same `cd`.
preflight_line() {
    local root
    root="$(repo_root_or_cwd)" || return 1
    command printf '(cd %s && %s preflight)' \
        "$(_sh_quote "$root")" "$(_sh_quote "$SCRIPT_DIR/golem-launch.sh")"
}

# golem_stamps <id> <root> — the tmux session options a golem is stamped with
# right after its new-session (#1360), one `<option><TAB><value>` per line. ONE
# list for `launch` (runs them) and `print` (chains them), so the two agree.
# @golem_orchestrator is golem-owner.sh's source of truth for the owner, omitted
# with no identity (the golem then reads as `unknown`); @golem_status_dir is the
# absolute status dir a cross-owner override is logged into.
_TAB="$(command printf '\t')"
golem_stamps() {
    local sd
    [ -n "$1" ] && command printf '@golem_orchestrator%s%s\n' "$_TAB" "$1"
    if sd="$(golem_join_status_dir "$2")" && [ -n "$sd" ]; then
        command printf '@golem_status_dir%s%s\n' "$_TAB" "$sd"
    fi
    return 0
}

cmd="${1:-}"
# require_valid_owner — refuse to stamp a golem with an identity that is set but
# malformed (#1360): owner_self returns OWNER_INVALID_ID for it, which must never
# reach a tmux option, an -e, or a printed runbook line.
require_valid_owner() {
    if [ "$(owner_self)" = "$OWNER_INVALID_ID" ]; then
        command echo "golem-launch: GOLEM_ORCHESTRATOR/CLAUDE_CODE_SESSION_ID is set but holds no valid id characters [A-Za-z0-9_.:-] — refusing to stamp an owner" >&2
        exit 2
    fi
}

case "$cmd" in
    preflight)
        # Report plugin resolvability first, warn-only, so the operator sees BOTH
        # findings in one run. Warn-only here because preflight is a report:
        # `launch` is where the same condition is fatal (#946), and it calls the
        # guard itself rather than relying on this arm.
        check_plugin_resolvable print
        # Plugin-root read access (#1281): a report only — `|| true` keeps
        # preflight's exit code meaning "tmux rules missing" and nothing else.
        # Callers read the plugin_dir_status= line. Kept out of preflight() so
        # `launch` does not repeat it on every dispatch.
        plugin_dir_cmd check || true
        preflight
        ;;
    session)
        # The ONE CLI spelling of a golem's tmux session (#1357), for prose and
        # agents: prints the live session of this repo's golem N (the scoped
        # name, or a legacy `golem-N` proven ours). Address it as `={SESSION}`
        # (session commands) or `={SESSION}:` (pane commands).
        N="${2:-}"
        if ! [[ "$N" =~ ^[0-9]+$ ]]; then
            command echo "golem-launch: session needs an issue number, got '$N'" >&2
            exit 2
        fi
        golem_session_for "$N"
        exit $?
        ;;
    plugin-dir)
        plugin_dir_cmd "${2:-check}"
        exit $?
        ;;
    print)
        require_valid_owner
        N="${2:-}"
        if ! [[ "$N" =~ ^[0-9]+$ ]]; then
            command echo "golem-launch: print needs an issue number, got '$N'" >&2
            exit 2
        fi
        require_relative_worktree_dir || exit 2
        # Optional `--level M` after the issue number; else $GOLEM_LEVEL / 4.
        LEVEL_FLAG="$(parse_level_flag "${3:-}" "${4:-}")" || exit $?
        LEVEL="$(resolve_level "$LEVEL_FLAG")" || exit $?
        # Warn (never block) if the emitted line's namespace may be stale, or
        # if the plugin the line invokes is not resolvable at all (#946).
        check_version_skew print
        check_plugin_resolvable print
        if ! launch_line "$N" "$LEVEL"; then
            command echo "golem-launch: could not build golem-$N's launch line (repo root or tmux session name underivable, #1357)" >&2
            exit 1
        fi
        command echo ""
        ;;
    print-worktree)
        N="${2:-}"
        if ! [[ "$N" =~ ^[0-9]+$ ]]; then
            command echo "golem-launch: print-worktree needs an issue number, got '$N'" >&2
            exit 2
        fi
        require_relative_worktree_dir || exit 2
        worktree_line "$N" || exit 1
        command echo ""
        ;;
    print-preflight)
        preflight_line || exit 1
        command echo ""
        ;;
    launch)
        require_valid_owner
        N="${2:-}"
        if ! [[ "$N" =~ ^[0-9]+$ ]]; then
            command echo "golem-launch: launch needs an issue number, got '$N'" >&2
            exit 2
        fi
        require_relative_worktree_dir || exit 2
        # Optional `--level M` after the issue number; else $GOLEM_LEVEL / 4.
        # Resolve (and validate) BEFORE the version-skew/preflight side effects
        # so a bad level fails fast with exit 2.
        LEVEL_FLAG="$(parse_level_flag "${3:-}" "${4:-}")" || exit $?
        LEVEL="$(resolve_level "$LEVEL_FLAG")" || exit $?
        # Version-skew guard FIRST — refuse (exit 3) before any tmux side effect
        # if this stale helper would emit commands the active plugin can't resolve
        # (#230). Skips silently when versions match or are undeterminable.
        check_version_skew launch
        # Then refuse if the plugin whose commands the launch line invokes is
        # gone or component-less (#946). Deliberately NOT inside preflight(),
        # which is called `|| true` just below so an allow-once host can still
        # proceed — a fatal check placed there would be silently swallowed,
        # which is the very failure mode this guard exists to end.
        check_plugin_resolvable launch
        # Preflight next so a missing rule surfaces as guidance, not an opaque
        # classifier denial. Continue on exit 3 so a host that authorizes
        # allow-once (without persisting the rule) can still proceed this run.
        preflight || true
        root="$(repo_root_or_cwd)" || exit 1
        wt="$root/$GOLEM_WORKTREE_DIR/issue-$N"
        if [ ! -d "$wt" ]; then
            command echo "golem-launch: worktree $wt missing — run worktree-new.sh $N first" >&2
            exit 2
        fi
        # Repo-scoped session name (#1357). A pre-#1357 `golem-N` that is live
        # AND proven ours is this same golem still running: refuse rather than
        # start a second one under the new name. Another repo's legacy session
        # resolves to the scoped name here, so it no longer blocks this launch.
        if ! SESS="$(golem_session_name "$N" "$root")"; then
            command echo "golem-launch: could not derive golem-$N's tmux session name from $root (#1357)" >&2
            exit 2
        fi
        live_sess="$(golem_session_for "$N" "$root")" || live_sess="$SESS"
        if [ "$live_sess" != "$SESS" ]; then
            command echo "golem-launch: REFUSING golem-$N — this worktree's golem is already running in legacy tmux session $live_sess (#1357); attach to it with golem-attach.sh $N, or let it finish" >&2
            exit 2
        fi
        # Resolve the auth token (#244) and write it to a private file the
        # session sources (#1153). Only deliver ANTHROPIC_AUTH_TOKEN when it
        # actually resolved — an empty value is NEVER passed (it could override a
        # token the golem's own shell init would otherwise supply on a host).
        # ANTHROPIC_BASE_URL rides along in the same file whenever one is known,
        # the launcher's winning over the cache's (#244, #1163) — and a launcher
        # URL with NO token still gets a URL-only file (#1170), else it would
        # ride the server env exactly as #1163 fixed for the token path. That
        # file deliberately decouples the two: the golem pairs the launcher's
        # URL with whatever token its session env holds (OAuth, shell init, a
        # server-env token from outside this launcher, which never freezes one
        # since #1153). An operator-set URL is the explicit intent; a URL and
        # token frozen together by some earlier launch is the stale state #1163
        # exists to beat, not a pairing worth preserving.
        #
        # Never argv: `tmux -e VAR=…` lands in the server's argv for its whole
        # lifetime, readable by every local user via ps. Never inherited env
        # either: the new-session that starts the server freezes the client env
        # into its GLOBAL env (#1125), and an already-running server ignores the
        # client env anyway. Only the file's PATH reaches argv; the session's
        # `sh` sources it and deletes it before `claude` starts.
        # A token that resolved but cannot be written REFUSES the launch (exit
        # 3, #1160); a URL-only file that cannot be written only warns, since
        # that golem merely falls back to the server env, as before #1170.
        # Predict a session that cannot find `claude` (#1176), warn-only. After
        # the worktree refusal, and BEFORE the token file exists so the bounded
        # probe never widens its on-disk window. A later auth refusal (exit 3)
        # has then only run a read-only show-environment, which starts no server.
        # Refuse a tmux too old for `new-session -e` (#1177) — after the
        # worktree refusal (a refused launch never touches tmux) and before the
        # token file exists, so a refusal leaves nothing on disk.
        check_tmux_version
        check_session_claude_path
        resolve_auth_token
        auth_url="${ANTHROPIC_BASE_URL:-$RESOLVED_BASE_URL}"
        env_args=(-e "GOLEM_ID=golem-$N")
        # GOLEM_ID stays repo-local; GOLEM_REPO is the cross-repo half of the
        # golem's identity, stamped as `repo` on every event it emits (#1467).
        # The SAME constructor as the session name, so the two always agree.
        if GOLEM_REPO_ID="$(golem_repo_id "$root")"; then
            env_args+=(-e "GOLEM_REPO=$GOLEM_REPO_ID")
        fi
        # The owning orchestrator (#1360, golem-owner.sh) rides an explicit -e so
        # the golem's own feed events carry it. No identity (a human) ⇒ no var.
        orch_id="$(owner_self)"
        [ -n "$orch_id" ] && env_args+=(-e "GOLEM_ORCHESTRATOR=$orch_id")
        auth_file=""
        auth_prefix=""
        if [ -n "$RESOLVED_AUTH_TOKEN" ] || [ -n "$auth_url" ]; then
            if auth_file="$(write_auth_file)"; then
                # Guard the `.`: a POSIX sh (dash, bash --posix) EXITS the whole
                # command when `.` cannot read its file, so a token file gone
                # before the session starts would skip both `claude` calls.
                # Guarded, a missing file degrades to a tokenless start.
                auth_prefix="[ -r $(_sh_quote "$auth_file") ] && . $(_sh_quote "$auth_file"); rm -f $(_sh_quote "$auth_file"); "
            elif [ -n "$RESOLVED_AUTH_TOKEN" ]; then
                # Refuse rather than dispatch a golem KNOWN to lack auth (#1160):
                # it would die at its first network call, the #244 failure. Before
                # tmux runs, so no session starts and no server env is frozen. The
                # token is never echoed, and never falls back to argv.
                command echo "golem-launch: REFUSING golem-$N — an ANTHROPIC_AUTH_TOKEN resolved but no private 0600 token file could be written under ${TMPDIR:-/tmp}; a golem started now would have no auth (#244). Point TMPDIR at a writable directory and retry." >&2
                exit 3
            else
                command echo "golem-launch: WARNING no private 0600 file could be written under ${TMPDIR:-/tmp} for golem-$N's ANTHROPIC_BASE_URL; it will use whatever base URL the tmux server env carries (#1170). Dispatching anyway." >&2
            fi
        fi
        if [ -z "$RESOLVED_AUTH_TOKEN" ] && [ -e "${OP_SECRETS_CACHE:-/dev/shm/op-secrets-cache}" ]; then
            # A cache marker exists but nothing resolved — this env looks like it
            # NEEDS a token, so warn (don't fail) rather than silently dispatch a
            # golem that will die at ship time. Bare host / no cache falls through
            # to no warning at all.
            command echo "golem-launch: WARNING no ANTHROPIC_AUTH_TOKEN resolvable though an op-secrets cache is present; golem-$N may start unauthenticated. Dispatching anyway." >&2
        fi
        # Bare, standalone new-session — matches Bash(tmux new-session:*). The
        # payload goes to tmux as the three words `sh` `-c` `<payload>`, never as
        # one string: tmux runs a one-string command through its default-shell
        # (from $SHELL), and under fish or csh the `.`/`export`/`;` syntax fails,
        # so the golem would start tokenless with no warning (#1159). A multi-word
        # command is exec'd directly, so the payload always runs under POSIX sh.
        # The trade-off: that sh sources no shell init, so the golem's PATH is the
        # tmux server's global env only (#1176, check_session_claude_path).
        # Argv commands work since tmux 2.0; `-e` is what needs 3.2 (#1177,
        # check_tmux_version).
        # The token lives only inside the 0600 file (never echoed, never in argv) so
        # it can't leak to a pane, log, or ps. $(golem_model_flag) splices ` --model "…"` after each
        # `claude` when GOLEM_MODEL is set, and expands to nothing (byte-identical
        # launch line) when unset.
        MODEL_FLAG="$(golem_model_flag)"
        # Un-export config.sh's DEFAULTS before tmux sees them (#1125). The
        # `new-session` that starts the server copies this env into the server's
        # GLOBAL env, which every later session inherits and no plugin update can
        # reach — that froze the pre-#1056 CONTEXT_BUDGET_FLOOR=91000 into golems
        # and the orchestrator alike, winning over the scripts' own `:=` defaults.
        # Operator-EXPORTED values were snapshotted above and still propagate; an
        # unexported shell var config.sh then exports is treated as a default.
        # shellcheck disable=SC2086,SC2163 # a word-split list of NAMES, deliberately
        [ -n "$CONFIG_DEFAULT_EXPORTS" ] && export -n $CONFIG_DEFAULT_EXPORTS
        # The same freeze applies to a token the launcher INHERITED (resolution
        # arm 1): un-export it so it never reaches the server's global env
        # (#1153). The golem gets it from the file above instead.
        export -n ANTHROPIC_AUTH_TOKEN 2>/dev/null || true
        # Likewise the owner pin (#1360): it rides -e above, and frozen into the
        # server's global env it would mis-attribute a later human-launched golem.
        export -n GOLEM_ORCHESTRATOR 2>/dev/null || true
        # And what identifies the LAUNCHING Claude Code session (#1777): a golem
        # that inherits it reads as a child of a session it is not part of.
        # Configuration (CLAUDE_CONFIG_DIR, CLAUDE_CODE_USE_*) still propagates.
        # shellcheck disable=SC2086,SC2163 # a word-split list of NAMES, deliberately
        export -n $SESSION_IDENTITY_VARS 2>/dev/null || true
        # A server that already runs gives a session ITS environment, not ours, so
        # the session drops them itself too. Unquoted echo puts the list on one line.
        # shellcheck disable=SC2086 # a word-split list of NAMES, deliberately
        forget="unset $(command echo $SESSION_IDENTITY_VARS); "
        if ! tmux new-session -d -s "$SESS" -c "$(_tmux_literal_path "$wt")" "${env_args[@]}" sh -c \
            "${forget}${auth_prefix}claude$MODEL_FLAG --permission-mode auto '/workflow:next-issue $N --level $LEVEL' ; claude$MODEL_FLAG --permission-mode auto '/workflow:ship-issue'"; then
            # The session never ran, so nothing will source-and-delete the file.
            [ -n "$auth_file" ] && command rm -f "$auth_file"
            command echo "golem-launch: tmux new-session failed for golem-$N" >&2
            exit 1
        fi
        # `=<session>:` (#1416): set-option resolves -t as a PANE target, where a
        # bare `=<session>` fails "no such session"; the colon keeps exact matching.
        # Stamp the owner on the session (#1360). Warn-only: the golem is already
        # running, and an unstamped golem reads as `owner: unknown`, which every
        # write still guards — failing a live dispatch over a label would be worse.
        while IFS="$_TAB" read -r opt val; do
            [ -n "$opt" ] || continue
            if ! tmux set-option -t "=$SESS:" "$opt" "$val" >/dev/null 2>&1; then
                command echo "golem-launch: WARNING could not set $opt on golem-$N (#1360); without @golem_orchestrator it reads as owner: unknown" >&2
            fi
        done < <(golem_stamps "$orch_id" "$root")
        command echo "golem-launch: started golem-$N (tmux session $SESS) in $wt"
        ;;
    *)
        command echo "Usage: golem-launch.sh {preflight | launch <N> [--level M] | print <N> [--level M] | print-worktree <N> | print-preflight | session <N> | plugin-dir [check|decline|undecline]}" >&2
        exit 2
        ;;
esac
