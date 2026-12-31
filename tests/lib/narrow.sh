# shellcheck shell=bash
# Pre-push stage narrowing for run-all.sh --changed-files (#1020).
#
# WHAT THIS IS — AND WHAT IT IS NOT. A narrowed run executes only the stages a
# push's changed paths can plausibly affect. The mapping is a TEXT-MATCH
# APPROXIMATION: a stage is selected when its gate file (or a split-suite
# fragment dir the gate names) mentions a changed path or its basename. It
# cannot follow INDIRECT dependencies. Example: a sourced helper `lib/foo.sh`
# whose only consumer `bar.sh` is the one a gate names — the gate that actually
# exercises foo.sh is narrowed out, and if foo.sh's basename happens to appear
# in some UNRELATED gate, the path even reads as "mapped". So a narrowed pass is
# a FAST EARLY SIGNAL, never a coverage guarantee: a FULL shard-matrix run of
# the merge head plus the merge invariant (green CI before any merge) is the
# guarantee. PR CI may itself be narrowed (#1329, behind vars.CI_TIERING); the
# full run then happens once per merge, and the Merge gate refuses without it. Every
# narrowed run says so in its banner, and `LIBRARIAN_PREPUSH_FULL=1` (read by
# bin/prepush-quality-gates.sh) forces the full suite.
#
# NO SECOND MAP. The stage list is NOT restated here: it is derived on every run
# by sourcing the shard manifest (tests/shards/) with a recording run_stage, the
# same technique tests/lib/shards.sh and validate-shards.sh use. A hand-kept
# path->stage table would be exactly the two-lists-that-must-agree duplication
# validate-shards.sh exists to prevent.
#
# THE DECISION, per stage, in order:
#   1. ALWAYS RUN — repo-wide gates no per-area stage owns, derived from
#      PROPERTIES of the gate, never a list: a `lint-*` gate; validate-shards,
#      validate-manifests, probe-bsd-regex; and any gate whose text WALKS the
#      tree (`git ls-files`, a `find` over plugins/REPO_ROOT/.claude/memory, a
#      `plugins/*` glob). The walk test is automatic so a new walking gate starts
#      always-run; the heuristic can only err toward running MORE.
#   2. COVERS — some changed path is the gate file, or a token of it (the path,
#      its basename, or for tests/<dir>/... the <dir>) appears in the gate's text
#      or its fragment files.
#   3. NARROWED OUT — neither.
#
# FAIL OPEN TO THE FULL SUITE (never run less than the mapping can justify)
# when: the change list is missing/empty/unreadable; any path is shared plumbing
# whose blast radius is every stage (tests/lib/**, tests/shards/**,
# tests/run-all.sh, lefthook.yml, bin/**); any path is mapped by NO stage; or
# the stage enumeration itself comes back empty.
#
# Pure bash-3.2: no arrays-of-arrays, no assoc arrays; tables are
# newline-delimited strings matched with quoted `case` patterns (no grep pipes,
# so no pipefail/SIGPIPE inversion — #928).

NARROW_ACTIVE=""
_NARROW_SKIP=""
_NARROW_RUN=""
_NARROW_TOTAL=0
_NARROW_RAN=0
_NARROW_SKIPPED=0

# A gate that covers files by walking a directory rather than naming them. ERE.
_NARROW_WALK_RE='git ls-files|find [^|;]*(plugins|REPO_ROOT|PLUGINS_DIR|PLUGIN_DIR|\.claude/memory|MEMORY_DIR)|plugins/\*'

# Print a full-suite fallback line and leave narrowing OFF.
_narrow_full() {
    NARROW_ACTIVE=""
    command printf 'narrow: FULL SUITE — %s\n' "$1"
}

# narrow_failopen_reason <repo-relative path> — prints why the path forces the
# full suite, or nothing.
narrow_failopen_reason() {
    case "$1" in
        tests/lib/*) command printf 'shared test plumbing (tests/lib/**)' ;;
        tests/shards/*) command printf 'the shard manifest itself' ;;
        tests/run-all.sh) command printf 'the suite runner itself' ;;
        lefthook.yml) command printf 'the hook definition' ;;
        bin/*) command printf 'repo tooling (bin/**) used across gates' ;;
        .github/*) command printf 'CI/forge definitions (.github/**) decide what runs' ;;
    esac
}

# narrow_always_reason <gate abs path> <footprint files...> — prints the
# always-run reason, or nothing.
narrow_always_reason() {
    local gate="$1" base="${1##*/}"
    shift
    case "$base" in
        lint-*)
            command printf 'always-run: lint-* gate (repo-wide)'
            return 0
            ;;
        validate-shards.sh | validate-manifests.mjs | probe-bsd-regex.sh)
            command printf 'always-run: repo-wide gate'
            return 0
            ;;
        validate-pytest.sh)
            # tests/python/ modules load plugin tools that import their own
            # siblings (prose_spec -> loc_engine); a text match of changed paths
            # cannot follow that, so any .py change must run the whole set (#1409).
            command printf 'always-run: pytest over plugin tools (sibling imports)'
            return 0
            ;;
    esac
    if command grep -Eq "$_NARROW_WALK_RE" "$gate" "$@" 2>/dev/null; then
        command printf 'always-run: walks the tree'
    fi
}

# narrow_tokens <repo-relative path> — the strings whose appearance in a gate's
# text selects it:
#   - the path and its basename;
#   - for tests/<dir>/... the <dir> (tests/fixtures/<sub>/... yields
#     fixtures/<sub>, since "fixtures" alone is named by too many gates);
#   - for plugins/<p>/<kind>/<name>/... every ancestor directory from depth 4
#     down (plugins/dev-core/skills/repo-baseline, .../templates, ...) and the
#     `<kind>/<name>` pair (skills/repo-baseline). A gate that walks a skill's
#     own directory through a variable (`find "$TEMPLATES"`) names that
#     directory somewhere — the walk-idiom test cannot see a variable's value.
#     Depth 4 is the floor because plugins/<p>/skills is named by most gates;
#   - for a handoff record, its directory with the trailing slash (#1896). Every
#     record has a unique name, so no gate can name one, but
#     validate-handoff-r.sh reads them all. This is one directory with a known
#     reader, not a rule that docs are safe: only the *.tsv files that
#     `handoff-r.sh print` reads get the token, and if that gate stops naming the
#     directory, a record is unmapped again and forces the full suite.
narrow_tokens() {
    local p="$1" rest d acc depth comp
    command printf '%s\n%s\n' "$p" "${p##*/}"
    case "$p" in
        docs/verification/handoff-r-tally-1058/*/*) ;; # print does not recurse
        docs/verification/handoff-r-tally-1058/*.tsv) command printf '%s/\n' "${p%/*}" ;;
        tests/*/*)
            rest="${p#tests/}"
            d="${rest%%/*}"
            if [ "$d" = fixtures ]; then
                rest="${rest#fixtures/}"
                case "$rest" in */*) command printf 'fixtures/%s\n' "${rest%%/*}" ;; esac
            else
                command printf '%s\n' "$d"
            fi
            ;;
        plugins/*/*/*/*)
            rest="$p"
            acc=""
            depth=0
            while :; do
                case "$rest" in */*) ;; *) break ;; esac
                comp="${rest%%/*}"
                rest="${rest#*/}"
                acc="${acc:+$acc/}$comp"
                depth=$((depth + 1))
                [ "$depth" -ge 4 ] && command printf '%s\n' "$acc"
                if [ "$depth" -eq 4 ]; then
                    d="${acc#*/}"
                    d="${d#*/}"
                    command printf '%s\n' "$d"
                fi
            done
            ;;
    esac
}

# _narrow_record <tests dir> <shard dir> <shard...> — prints `label<TAB>gate`
# per stage by sourcing the shards with a recording run_stage in a subshell.
# Records go to fd 3; the shards' own chatter (the node-absent [SKIP] branch)
# goes to /dev/null.
_narrow_record() {
    local tests="$1" shards="$2"
    shift 2
    {
        (
            # shellcheck disable=SC2034  # read by the sourced shards
            SCRIPT_DIR="$tests"
            run_stage() {
                local label="$1" a gate=""
                shift
                for a in "$@"; do
                    case "$a" in
                        *.sh | *.mjs | *.py)
                            if [ -f "$a" ]; then
                                gate="$a"
                                break
                            fi
                            ;;
                    esac
                done
                command printf '%s\t%s\n' "$label" "$gate" >&3
            }
            note_skip_in_step_summary() { :; }
            for s in "$@"; do
                # shellcheck disable=SC1090
                . "$shards/$s"
            done
        )
    } 3>&1 1>/dev/null 2>/dev/null
}

# narrow_init <changed-list file> <repo root> <tests dir> <shard dir> <shard...>
# Decides whether this run narrows. Sets NARROW_ACTIVE=1 and the selection
# tables only when every fail-open check passes.
narrow_init() {
    local list="$1" root="$2" tests="$3" shards="$4"
    shift 4
    local changed p r stages label gate rel line d f
    local footprint tok hit first nhits reason anymatch alltokens
    local mapped="
"

    NARROW_ACTIVE=""
    _NARROW_SKIP=""
    _NARROW_RUN=""
    _NARROW_TOTAL=0

    if [ ! -r "$list" ]; then
        _narrow_full "changed-file list unreadable: $list"
        return 0
    fi
    changed=""
    while IFS= read -r p || [ -n "$p" ]; do
        p="${p#./}"
        [ -n "$p" ] || continue
        changed="$changed$p
"
    done <"$list"
    if [ -z "$changed" ]; then
        _narrow_full "empty change list (nothing to map, so nothing may be narrowed)"
        return 0
    fi
    while IFS= read -r p; do
        [ -n "$p" ] || continue
        r="$(narrow_failopen_reason "$p")"
        if [ -n "$r" ]; then
            _narrow_full "$p is $r"
            return 0
        fi
    done <<<"$changed"

    alltokens=""
    while IFS= read -r p; do
        [ -n "$p" ] || continue
        alltokens="$alltokens$(narrow_tokens "$p")
"
    done <<<"$changed"
    alltokens="${alltokens%
}"

    stages="$(_narrow_record "$tests" "$shards" "$@")"
    if [ -z "$stages" ]; then
        _narrow_full "could not enumerate any stage from the shard manifest"
        return 0
    fi

    while IFS="$(command printf '\t')" read -r label gate; do
        [ -n "$label" ] || continue
        _NARROW_TOTAL=$((_NARROW_TOTAL + 1))
        if [ -z "$gate" ]; then
            # Unknown command shape: cannot reason about it, so run it.
            _NARROW_RUN="$_NARROW_RUN$label	always-run: gate file not identifiable
"
            continue
        fi
        rel="${gate#"$root"/}"

        # Footprint: the gate plus every file in a split-suite dir it names.
        # lib/shards are fail-open paths; fixtures is matched per-subdir by
        # narrow_tokens instead, since nearly every gate names it.
        footprint="$gate"
        for d in "$tests"/*/; do
            d="${d%/}"
            d="${d##*/}"
            case "$d" in lib | shards | fixtures) continue ;; esac
            # A PATH-SHAPED reference only (`$SCRIPT_DIR/golem-scripts"`,
            # `tests/release/`): a bare dir name like "release" is an English
            # word half the gates contain, and matching it dragged unrelated
            # fragment dirs (and their tree walks) into every footprint.
            if command grep -qF -e "/$d\"" -e "/$d/" -e "tests/$d" "$gate" 2>/dev/null; then
                while IFS= read -r f; do
                    [ -n "$f" ] && footprint="$footprint
$f"
                done <<<"$(command find "$tests/$d" -type f 2>/dev/null)"
            fi
        done

        # PREFILTER: does ANY token of ANY changed path appear in the footprint?
        # One grep per stage, with every token as a newline-separated -F
        # pattern list (POSIX: a newline in the pattern separates patterns).
        # Most stages match nothing and stop here.
        #
        # Only a stage that matched gets the PER-TOKEN check below — never
        # `grep -o` over the pattern list: -o reports only the leftmost-LONGEST
        # match at each position, so a long token (plugins/p/scripts/alpha.sh)
        # swallows a shorter one sharing its text (alpha.sh, the basename of a
        # SECOND changed path), so that second path read as covered by no stage:
        # a spurious full-suite fallback and a miscounted selection (review
        # #1020). The STAGE was never wrongly skipped — the longer token that
        # matched belongs to a changed path too — but the per-path map was wrong.
        # shellcheck disable=SC2086  # footprint is newline-split
        anymatch=""
        if (
            IFS='
'
            command grep -qF -- "$alltokens" $footprint 2>/dev/null
        ); then
            anymatch=1
        fi
        first=""
        nhits=0
        while IFS= read -r p; do
            [ -n "$p" ] || continue
            hit=""
            if [ "$p" = "$rel" ]; then
                hit=1
            elif [ -n "$anymatch" ]; then
                while IFS= read -r tok; do
                    [ -n "$tok" ] || continue
                    # A FILE read with -q (no pipe), so no SIGPIPE inversion.
                    # shellcheck disable=SC2086  # footprint is newline-split
                    if (
                        IFS='
'
                        command grep -qF -- "$tok" $footprint 2>/dev/null
                    ); then
                        hit=1
                        break
                    fi
                done <<<"$(narrow_tokens "$p")"
            fi
            if [ -n "$hit" ]; then
                nhits=$((nhits + 1))
                [ -n "$first" ] || first="$p"
                case "$mapped" in
                    *"
$p
"*) ;;
                    *) mapped="$mapped$p
" ;;
                esac
            fi
        done <<<"$changed"

        # shellcheck disable=SC2086
        reason="$(
            IFS='
'
            narrow_always_reason "$gate" $footprint
        )"
        if [ -n "$reason" ]; then
            _NARROW_RUN="$_NARROW_RUN$label	$reason
"
        elif [ "$nhits" -gt 0 ]; then
            line="covers: $first"
            [ "$nhits" -le 1 ] || line="$line (+$((nhits - 1)) more)"
            _NARROW_RUN="$_NARROW_RUN$label	$line
"
        else
            _NARROW_SKIP="$_NARROW_SKIP$label
"
        fi
    done <<<"$stages"

    while IFS= read -r p; do
        [ -n "$p" ] || continue
        case "$mapped" in
            *"
$p
"*) ;;
            *)
                _narrow_full "$p is mapped by no stage (unknown blast radius)"
                _NARROW_SKIP=""
                _NARROW_RUN=""
                return 0
                ;;
        esac
    done <<<"$changed"

    NARROW_ACTIVE=1
    command printf 'narrow: NARROWED selection for %s changed path(s):\n' \
        "$(command printf '%s' "$changed" | command awk 'NF' | command wc -l | command tr -d ' ')"
    while IFS= read -r p; do
        [ -n "$p" ] && command printf '  - %s\n' "$p"
    done <<<"$changed"
}

# narrow_reason_for <label> — the run reason recorded for a selected stage.
narrow_reason_for() {
    local label="$1" l r
    while IFS="$(command printf '\t')" read -r l r; do
        if [ "$l" = "$label" ]; then
            command printf '%s' "$r"
            return 0
        fi
    done <<<"$_NARROW_RUN"
    # Not in the table (e.g. the partition stage run-all.sh dispatches itself):
    # unknown to the selection, so it runs.
    command printf 'always-run: not in the shard selection table'
}

# narrow_gate <label> — 0 = run it (prints why), 1 = narrowed out (prints so).
# Called from run_stage only while NARROW_ACTIVE is set.
narrow_gate() {
    case "$_NARROW_SKIP" in
        "$1
"* | *"
$1
"*)
            _NARROW_SKIPPED=$((_NARROW_SKIPPED + 1))
            command printf '[NARROWED] %s — no changed path maps to it (not run)\n' "$1"
            narrow_step_summary_skip "$1"
            return 1
            ;;
    esac
    _NARROW_RAN=$((_NARROW_RAN + 1))
    command printf '[narrow] %s — runs (%s)\n' "$1" "$(narrow_reason_for "$1")"
    return 0
}

# The GitHub job summary half of the narrowed-run statement (#1329). A narrowed
# CI run must say so where a reviewer looks, not only in a log nobody opens: the
# header is written lazily on the first narrowed-out stage, one bullet per stage,
# and narrow_banner closes it with the counts. A no-op off CI (the variable is
# unset), and a write failure never fails the run — the log still carries every
# [NARROWED] line, so the summary is a second channel, not the only one.
_narrow_summary_header_written=""
narrow_step_summary_skip() {
    [ -n "${GITHUB_STEP_SUMMARY:-}" ] || return 0
    if [ -z "$_narrow_summary_header_written" ]; then
        command printf '\n### NARROWED — not a full pass\n\nStages narrowed out (no changed path maps to them):\n\n' \
            >>"$GITHUB_STEP_SUMMARY" 2>/dev/null || return 0
        _narrow_summary_header_written=1
    fi
    command printf -- '- %s\n' "$1" >>"$GITHUB_STEP_SUMMARY" 2>/dev/null || return 0
}

# narrow_banner — the end-of-run statement that this was NOT a full pass.
narrow_banner() {
    [ -n "${NARROW_ACTIVE:-}" ] || return 0
    if [ -n "${GITHUB_STEP_SUMMARY:-}" ]; then
        command printf '\n**NARROWED RUN** — %s stage(s) ran, %s narrowed out. This is NOT a full pass; the full matrix runs once per merge, as the merge-queue step.\n' \
            "$_NARROW_RAN" "$_NARROW_SKIPPED" >>"$GITHUB_STEP_SUMMARY" 2>/dev/null || :
    fi
    command printf '\n========================================\n'
    command printf '  NARROWED RUN — %s stage(s) ran, %s narrowed out\n' \
        "$_NARROW_RAN" "$_NARROW_SKIPPED"
    command printf '  This is NOT a full pass. Narrowing is a text-match\n'
    command printf '  approximation that cannot follow indirect dependencies\n'
    command printf '  (a sourced helper whose consumer is what a gate names).\n'
    command printf '  A full run of the merge head plus the merge invariant is\n'
    command printf '  the coverage guarantee. LIBRARIAN_PREPUSH_FULL=1 forces it here.\n'
    command printf '========================================\n'
}

# narrow_scope_scripts <repo root> <newline-separated absolute paths> — for the
# per-file lints (lint-shell-portability, lint-shellcheck). With
# PREPUSH_CHANGED_FILES naming a readable list (exported by a narrowed
# run-all.sh), prints only the corpus entries whose repo-relative path is on it;
# otherwise prints the corpus unchanged. The lints run their corpus-non-empty
# guard against the FULL list first, so a scoped-to-nothing scan is not vacuous:
# discovery was proven, and nothing changed needed scanning. An unreadable list
# falls back to the full corpus (scan MORE, never less).
narrow_scope_scripts() {
    local root="$1" corpus="$2" f
    if [ -z "${PREPUSH_CHANGED_FILES:-}" ] || [ ! -r "$PREPUSH_CHANGED_FILES" ]; then
        command printf '%s' "$corpus"
        return 0
    fi
    while IFS= read -r f; do
        [ -n "$f" ] || continue
        if command grep -qxF -- "${f#"$root"/}" "$PREPUSH_CHANGED_FILES" 2>/dev/null; then
            command printf '%s\n' "$f"
        fi
    done <<<"$corpus"
}

# narrow_scope_note <full list> <scoped list> — one line saying the lint was
# scoped, so a narrowed lint is never mistaken for a full-corpus pass.
narrow_scope_note() {
    [ -n "${PREPUSH_CHANGED_FILES:-}" ] || return 0
    local full=0 scoped=0
    [ -z "$1" ] || full="$(command printf '%s\n' "$1" | command awk 'NF' | command wc -l | command tr -d ' ')"
    [ -z "$2" ] || scoped="$(command printf '%s\n' "$2" | command awk 'NF' | command wc -l | command tr -d ' ')"
    command printf 'NARROWED: scoped to %s changed script(s) of %s (PREPUSH_CHANGED_FILES; a full run scans all)\n' \
        "$scoped" "$full"
}
