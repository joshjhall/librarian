# shellcheck shell=bash
# okf-migrate — the move-concept transform, bash fallback (issue #934, slice J).
#
# Sourced by migrate.sh, never executed. The bash twin of moves.py: the two must
# agree on output BYTE FOR BYTE, which is the language boundary CLAUDE.md
# § Runtime policy defines and tests/okf-migrate/60-parity.sh pins.
#
# Split into its own file for the same reason moves.py is: transforms.sh is the
# bash twin of transforms.py, and a transform that lives in one file on the
# python side and a different one on the bash side makes the parity contract
# harder to check by eye than it needs to be.
#
# WHAT THIS TRANSFORM IS FOR. OKF concept IDs are the bundle path minus `.md`
# (§3), so nesting is native to the format and a flat bundle throws away the one
# addressing mechanism OKF provides. Moving a file is trivial; rewriting every
# INBOUND link and every INDEX POINTER to follow it is not, and is what nobody
# does correctly by hand across 225 files.
#
# THE INDEX POINTER IS THE WHOLE RISK. A memory's index line is the only thing
# that makes it recallable, so a move that leaves the pointer behind breaks
# nothing visibly — the file still exists, the bundle still passes a file-level
# check, and the memory is simply never found again (#632's recorded shape).
#
# bash-3.2 clean and BSD-regex safe: no declare -A / mapfile / namerefs /
# ${v,,} / ;;&, and no \s \w \b or grep -P. Association is done with sorted
# TAB-delimited temp files, which is what bash 3.2 has instead of a hash.

# --- link scanning -----------------------------------------------------------

# normalize_rel PATH — collapse `a/../b` and `./` to a plain relative path.
#
# The python twin gets this from os.path.normpath. Written out here because BSD
# has no portable equivalent (`realpath` is GNU-only for the `-m` form this would
# need, and a non-existent path must still normalize — the whole point is
# resolving a link target that may not exist yet).
normalize_rel() {
    local p="$1" out="" seg rest
    case "$p" in /*) out="" ;; esac
    rest="$p"
    while [ -n "$rest" ]; do
        seg="${rest%%/*}"
        if [ "$seg" = "$rest" ]; then
            rest=""
        else
            rest="${rest#*/}"
        fi
        case "$seg" in
            "" | ".") continue ;;
            "..")
                case "$out" in
                    "" | ".." | */..) out="${out:+$out/}.." ;;
                    */*) out="${out%/*}" ;;
                    *) out="" ;;
                esac
                ;;
            *) out="${out:+$out/}$seg" ;;
        esac
    done
    command printf '%s' "$out"
}

# LINK_SEP separates the fields of a scan_links row. NOT a tab: `read` treats a tab
# in IFS as whitespace, so an empty label shifted the target into its place and a
# tab beside a field was dropped, and the rebuilt `[label](target)` then matched
# nothing on the line.
LINK_SEP="$(command printf '\037')"

# quoted_target TEXT — true when TEXT, which follows a link's `(`, starts with a
# target whose quoted title closes right before a `)`. Sets QUOTED_TARGET to that
# target, title included.
#
# A title may hold a `)`, so the link cannot end at the first one (#1762). The title
# starts at the first blank before a quote, and a backslash escapes the quote that
# would close it. Same rule as the first alternative in python's LINK_RE.
quoted_target() {
    local rest quote plain
    case "$1" in *[[:blank:]][\"\']*) ;; *) return 1 ;; esac
    plain="${1%%[[:blank:]][\"\']*}"
    case "$plain" in *')'*) return 1 ;; esac
    rest="${1#"$plain"?}"
    quote="${rest%"${rest#?}"}"
    rest="${rest#?}"
    while :; do
        plain="${rest%%["$quote"\\]*}"
        [ "$plain" != "$rest" ] || return 1
        rest="${rest#"$plain"}"
        case "$rest" in
            "$quote"*) break ;;
            \\) return 1 ;;
        esac
        rest="${rest#??}"
    done
    rest="${rest#?}"
    rest="${rest#"${rest%%[![:blank:]]*}"}"
    case "$rest" in ')'*) ;; *) return 1 ;; esac
    QUOTED_TARGET="${1%"$rest"}"
}

# scan_links LINE — print one `label<LINK_SEP>target` row per markdown link on LINE.
#
# The shared link parser for both passes below, so the two cannot disagree about
# what a link IS. Pure parameter expansion rather than sed: BSD sed has no
# non-greedy quantifier, and a greedy `\(.*\)` swallows every link on a line but
# the last — silently dropping the first of two, which is precisely the
# two-inbound-links case AC3 exists to pin.
#
# THE `]` MUST IMMEDIATELY FOLLOW THE LABEL, and a failed start RESTARTS from the
# next `[` rather than skipping ahead to the next `](`. Python's `\[([^\]]*)\]\(`
# cannot let a label span a `]`, so on `- [see [1]](thing.md) — hook` it finds NO
# link at all (it fails from the outer `[` because `]]` is not `](`, and from the
# inner `[1` for the same reason). Committing to the outer `[` and then hunting
# forward for the next `](` instead produced label `see [1` AND a target — not
# merely a parity gap but corruption: bash moved the concept and wrote a mangled,
# duplicated line into both indexes while python planned nothing.
scan_links() {
    local rest="$1" label target after
    while :; do
        case "$rest" in *'['*) ;; *) break ;; esac
        # Each pass consumes at least this `[`, so the loop always terminates.
        rest="${rest#*[}"
        case "$rest" in *']'*) ;; *) break ;; esac
        label="${rest%%]*}"
        after="${rest#*]}"
        # `](` only — a `]` followed by anything else is not a link here, so
        # retry from the next `[` (python's next match attempt), never from a
        # later `](` that belongs to a different construct.
        case "$after" in '('*) ;; *) continue ;; esac
        after="${after#(}"
        case "$after" in *')'*) ;; *) continue ;; esac
        if quoted_target "$after"; then
            target="$QUOTED_TARGET"
        else
            target="${after%%)*}"
        fi
        # `([^)]+)` requires at least one character; `[a]()` is not a link.
        [ -n "$target" ] || continue
        command printf '%s%s%s\n' "$label" "$LINK_SEP" "$target"
        rest="${after#"$target")}"
    done
}

# trim_spaces TEXT — TEXT without leading or trailing whitespace, matching the
# `.strip()` python applies to a link target.
trim_spaces() {
    local text="$1"
    text="${text#"${text%%[![:space:]]*}"}"
    command printf '%s' "${text%"${text##*[![:space:]]}"}"
}

# --- index membership --------------------------------------------------------

# is_index_name BASE — true when BASE names an index, per $OKF_MIGRATE_INDEX_NAMES
# (space-separated, set by migrate.sh from the toolset's single source).
#
# CONFIG, NOT CONVENTION, and this is portability rather than polish: the epic's
# premise is running against SOMEONE ELSE'S bundle, and check-okf-conformance
# already reads `index_names` from thresholds.yml. A hardcoded `MEMORY.md`/
# `index*` test meant a repo whose index is called `catalog.md` got "nothing to
# move" from the `index:` rule source — measured, silently, at exit 0.
#
# LITERAL EQUALITY FIRST, then glob — the same ordering (and reason) the
# validator's is_index documents: a configured name is operator input, not a
# pattern language they opted into, so `notes[1].md` must match the file
# literally called that rather than being read as a character class.
is_index_name() {
    local base="$1" name
    for name in ${OKF_MIGRATE_INDEX_NAMES:-MEMORY.md index.md index-*.md}; do
        [ "$base" = "$name" ] && return 0
    done
    for name in ${OKF_MIGRATE_INDEX_NAMES:-MEMORY.md index.md index-*.md}; do
        # shellcheck disable=SC2254  # pattern is config, glob intended
        case "$base" in $name) return 0 ;; esac
    done
    return 1
}

# index_members ROOT FILE_LIST — print `concept_rel<TAB>index_rel` rows.
#
# ALL NAMING INDEXES, NOT THE FIRST. A concept listed in both a root MEMORY.md
# and a topic index is ordinary, and picking one by path sort would decide the
# destination by an alphabetical accident: measured on this transform's first
# fixture, `MEMORY.md` sorted ahead of `index-golem.md` and an
# `index:index-golem.md` rule silently matched nothing. Emitting every index
# lets RULE ORDER arbitrate, which is the first-match-wins semantics the rest of
# this grammar already has — stated by the operator, not by the filesystem.
#
# A SUBDIRECTORY'S index.md IS READ EVEN WHEN index_names OMITS IT, but only for
# the concepts beside it. The move writes that file whatever the config says, and
# resolve_destination needs it to recognise a concept already placed.
index_members() {
    local root="$1" list="$2" own_dir siblings_only path base rel_index here line label target resolved _fence _t
    while IFS= read -r path || [ -n "$path" ]; do
        [ -n "$path" ] || continue
        base="${path##*/}"
        rel_index="${path#"$root"/}"
        siblings_only=0
        own_dir=""
        if ! is_index_name "$base"; then
            [ "$base" = "index.md" ] && [ "$rel_index" != "$base" ] || continue
            siblings_only=1
            own_dir="${rel_index%/*}"
        fi
        here="${path%/*}"
        _fence=0
        while IFS= read -r line || [ -n "$line" ]; do
            # FENCED CODE IS SKIPPED, matching this file's other link scanners:
            # an index documenting link syntax in a fence would otherwise have
            # its EXAMPLE read as a live pointer.
            _t="${line#"${line%%[![:space:]]*}"}"
            case "$_t" in
                '```'* | '~~~'*)
                    _fence=$((1 - _fence))
                    continue
                    ;;
            esac
            [ "$_fence" -eq 0 ] || continue
            case "$line" in *']('*) ;; *) continue ;; esac
            while IFS="$LINK_SEP" read -r label target || [ -n "$label" ]; do
                [ -n "$target" ] || continue
                target="$(trim_spaces "$target")"
                case "$target" in
                    *.md) ;;
                    *) continue ;;
                esac
                case "$target" in *://*) continue ;; esac
                if [ "${target#/}" != "$target" ]; then
                    resolved="$(normalize_rel "${target#/}")"
                elif [ "$here" = "$root" ]; then
                    resolved="$(normalize_rel "$target")"
                else
                    resolved="$(normalize_rel "${here#"$root"/}/$target")"
                fi
                if [ "$siblings_only" -eq 1 ]; then
                    case "$resolved" in */*) ;; *) continue ;; esac
                    [ "${resolved%/*}" = "$own_dir" ] || continue
                fi
                command printf '%s\t%s\n' "$resolved" "$rel_index"
            done <<EOF
$(scan_links "$line")
EOF
        done <"$path"
    done <"$list" | LC_ALL=C command sort -u
}

# --- destination resolution --------------------------------------------------

# resolve_destination REL RULES_FILE MEMBERS_FILE — the target directory, or
# empty when no rule matches.
#
# Ordered, first-match-wins — the same determinism rule infer_type holds, for the
# same reason: two runtimes must reach the same answer.
#
# A file matching NO rule STAYS PUT, which is why this transform needs no
# ambiguity channel: not matching is a complete answer ("not part of the
# taxonomy"), unlike backfill-type where it leaves a required key unfilled.
#
# AN `index` RULE MUST STILL RECOGNISE A CONCEPT IT ALREADY PLACED. The move
# repoints the matched index line at the new directory's index.md, so on the next
# run the index names the concept only through that file. Without following that
# hop the rule stops matching and a later fallback moves the concept again
# (#1725). Three limits, all about the concept's OWN directory index:
#
#   * that index must name the concept. A file merely sitting in the directory
#     was not routed there by anyone;
#   * the hop counts only when the rule's target is the directory the concept is
#     already in, so it can hold a concept in place but never relocate one;
#   * the directory's index.md is written by the move, so it says where the
#     concept IS. It never routes the concept somewhere else.
resolve_destination() {
    local rel="$1" rules="$2" members="$3"
    local base dir rule source pattern target idx_rel idx_base own_index listed placed
    base="${rel##*/}"
    case "$rel" in
        */*) dir="${rel%/*}" ;;
        *) dir="" ;;
    esac
    own_index="${dir:+$dir/index.md}"
    listed=0
    if [ -n "$dir" ] &&
        command grep -Fx -e "$(command printf '%s\t%s' "$rel" "$own_index")" "$members" >/dev/null; then
        listed=1
    fi

    while IFS= read -r rule || [ -n "$rule" ]; do
        [ -n "$rule" ] || continue
        case "$rule" in *=*) ;; *) continue ;; esac
        source="${rule%%=*}"
        target="${rule#*=}"
        source="${source%"${source##*[![:space:]]}"}"
        target="${target#"${target%%[![:space:]]*}"}"
        target="${target%"${target##*[![:space:]]}"}"
        target="${target%/}"
        [ -n "$target" ] || continue
        case "$source" in *:*) ;; *) continue ;; esac
        pattern="${source#*:}"
        source="${source%%:*}"

        case "$source" in
            index)
                placed=0
                if [ "$listed" -eq 1 ] && [ "$(normalize_rel "$target")" = "$dir" ]; then
                    placed=1
                fi
                while IFS="$(command printf '\t')" read -r _c idx_rel || [ -n "$_c" ]; do
                    if [ "$_c" = "$rel" ]; then
                        [ "$placed" -eq 1 ] || [ "$idx_rel" != "$own_index" ] || continue
                    else
                        [ "$placed" -eq 1 ] && [ "$_c" = "$own_index" ] || continue
                    fi
                    idx_base="${idx_rel##*/}"
                    # shellcheck disable=SC2254  # pattern is config, glob intended
                    case "$idx_base" in $pattern)
                        command printf '%s' "$target"
                        return 0
                        ;;
                    esac
                done <"$members"
                ;;
            file)
                # shellcheck disable=SC2254
                case "$base" in $pattern)
                    command printf '%s' "$target"
                    return 0
                    ;;
                esac
                ;;
            dir)
                [ -n "$dir" ] || continue
                # shellcheck disable=SC2254
                case "$dir/" in $pattern)
                    command printf '%s' "$target"
                    return 0
                    ;;
                esac
                # shellcheck disable=SC2254
                case "$dir" in $pattern)
                    command printf '%s' "$target"
                    return 0
                    ;;
                esac
                ;;
        esac
    done <"$rules"
    return 0
}

# --- plan_moves --------------------------------------------------------------

# plan_moves ROOT CONCEPT_LIST FILE_LIST RULES_FILE MAPPING_OUT
#
# Emits move edit records on stdout AND writes `old_rel<TAB>new_rel` rows to
# MAPPING_OUT, which rewrite_inbound_links consumes. One mapping, two consumers:
# recomputing it in the rewriter would be a second chance to disagree with this.
#
# NO RULES MEANS NO MOVES, silently. An unconfigured repo — every repo on the day
# it installs this — must get "nothing to move" rather than a taxonomy the engine
# invented (AC10).
#
# IDEMPOTENT BY CONSTRUCTION: a file already at its destination emits no edit, so
# a second run against the tool's own output plans nothing (AC5).
plan_moves() {
    local root="$1" concepts="$2" every="$3" rules="$4" mapping="$5"
    local members taken path rel target_dir new_rel
    : >"$mapping"
    [ -s "$rules" ] || return 0

    members="$(command mktemp)"
    taken="$(command mktemp)"
    index_members "$root" "$every" >"$members"
    # Every existing concept occupies its own path; a move into one would
    # overwrite it. Seeded here so the collision check below is one lookup.
    while IFS= read -r path || [ -n "$path" ]; do
        [ -n "$path" ] || continue
        command printf '%s\n' "${path#"$root"/}" >>"$taken"
    done <"$concepts"

    while IFS= read -r path || [ -n "$path" ]; do
        [ -n "$path" ] || continue
        rel="${path#"$root"/}"
        # AN INDEX IS NEVER RELOCATED AS A CONCEPT. The bundle collector excludes
        # only §3.1's reserved names (`index.md`, `log.md`); the CONFIGURED index
        # names — `MEMORY.md`, `index-*.md` — arrive here as ordinary concepts.
        # So one index merely LINKING to another made the target a "member" of it
        # and moved it: measured on this repo's own bundle, a sentence in
        # index-runtime.md reading "live in the root [MEMORY.md](MEMORY.md)"
        # relocated MEMORY.md into runtime/ and all five index-*.md into core/.
        # The validator then read each one as a malformed concept, because an
        # index is only an index at the bundle ROOT.
        #
        # Routing files are the bundle's structure, not its contents.
        is_index_name "${rel##*/}" && continue
        target_dir="$(resolve_destination "$rel" "$rules" "$members")"
        [ -n "$target_dir" ] || continue
        # NORMALIZED, so every later comparison and relative link sees one spelling
        # of a directory the rule may write as `./golem`.
        new_rel="$(normalize_rel "$target_dir/${rel##*/}")"
        [ "$new_rel" != "$rel" ] || continue
        # A DESTINATION COLLISION IS SKIPPED, NEVER OVERWRITTEN. Two concepts
        # with the same basename routed to one directory would otherwise have
        # the second silently destroy the first — an unrecoverable loss of a
        # memory, from a tool whose premise is running against someone else's
        # bundle. Leaving it put is visible in the next check run.
        #
        # `-e` ALONE MISSES A DANGLING SYMLINK, and the `taken` list cannot see
        # a symlink at all: it is seeded from the concept walk, whose
        # `find -type f` excludes type `l` by construction. So a destination
        # symlink planned as an ordinary move, and this runtime's rename falls
        # back to plain `mv` whenever the VCS rename fails — which an existing
        # destination is exactly what causes. POSIX `mv` resolves its
        # destination with stat(2) and DEREFERENCES, so a destination linked to
        # an external directory carried the concept out of the bundle at exit 0
        # while the plan displayed the in-bundle path.
        #
        # Planned away here rather than refused at apply time, so the answer is
        # the established collision policy (skip this move, exit 0) and so both
        # runtimes still agree on the exit code.
        if command grep -Fx -e "$new_rel" "$taken" >/dev/null 2>&1; then
            continue
        fi
        if [ -e "$root/$new_rel" ] || [ -L "$root/$new_rel" ]; then
            continue
        fi
        command printf '%s\n' "$new_rel" >>"$taken"
        command printf '%s\t%s\n' "$rel" "$new_rel" >>"$mapping"
        emit_edit "move-concept" "$path" "move" "0" "$rel" "$new_rel" \
            "relocate into $target_dir/ per the taxonomy"
    done <"$concepts"

    command rm -f "$members" "$taken"
}

# --- plan_directory_indexes --------------------------------------------------

# next_run TEXT [RUN] — find the first run of backticks in TEXT, or the first one
# exactly as long as RUN. Sets RUN_FOUND to it and RUN_REST to what follows it.
next_run() {
    local rest="$1" tick='`'
    while :; do
        case "$rest" in *"$tick"*) ;; *) return 1 ;; esac
        RUN_FOUND="${rest#"${rest%%"$tick"*}"}"
        RUN_FOUND="${RUN_FOUND%%[!"$tick"]*}"
        rest="${rest#*"$RUN_FOUND"}"
        [ "$RUN_FOUND" != "${2:-$RUN_FOUND}" ] || break
    done
    RUN_REST="$rest"
}

# in_code_span BEFORE LINK AFTER — true when LINK, standing between BEFORE and
# AFTER on its line, lies inside one inline code span.
#
# A span opens at a run of backticks and closes at the next run of the SAME
# length; a run that never closes is ordinary text.
in_code_span() {
    local before="$1" open
    while next_run "$before"; do
        open="$RUN_FOUND"
        before="$RUN_REST"
        if next_run "$before" "$open"; then
            before="$RUN_REST"
        elif next_run "$2" "$open"; then
            return 1
        elif next_run "$3" "$open"; then
            return 0
        fi
    done
    return 1
}

# split_target TARGET — set LINK_PATH to TARGET's path and LINK_SUFFIX to its
# `#section` and quoted title (`t.md#x "Title"`), empty when there is neither.
#
# The split is at the first `.md#`, so a `#` inside a filename stays in the path.
split_target() {
    local bare="${1%%[[:blank:]][\"\']*}"
    [ "$bare" = "$1" ] || bare="${bare%"${bare##*[![:blank:]]}"}"
    case "$bare" in
        *.md'#'*) LINK_PATH="${bare%%.md#*}.md" ;;
        *.md) LINK_PATH="$bare" ;;
        *) LINK_PATH="${bare%%#*}" ;;
    esac
    LINK_SUFFIX="${1#"$LINK_PATH"}"
}

# titled_claim TARGET HERE_REL MAPPING_FILE — set CLAIM_REL to the concept that
# TARGET, a titled link in the index HERE_REL, may claim an entry for, and LINK_PATH
# to TARGET without its title. CLAIM_REL is empty when it claims nothing.
#
# The caller drops the title from the entry: check-okf-conformance does not read a
# titled link, so an entry that kept it would leave its concept a memory-orphan
# (#1755). A link with a `#section` claims nothing, and neither does one in the
# destination index itself, whose line is already there.
titled_claim() {
    local dir="" title
    CLAIM_REL=""
    split_target "$1"
    title="${LINK_SUFFIX#"${LINK_SUFFIX%%[![:blank:]]*}"}"
    case "$title" in \"*\" | \'*\') ;; *) return 0 ;; esac
    CLAIM_REL="$(moved_to "$LINK_PATH" "$2" "$3")"
    case "$CLAIM_REL" in */*) dir="${CLAIM_REL%/*}/" ;; esac
    [ "$2" != "${dir}index.md" ] || CLAIM_REL=""
}

# entry_line LINE HERE_REL NEW_REL MAPPING_FILE ROOT — LINE, read from the index
# HERE_REL, as NEW_REL's entry in its new directory's index.
#
# The line keeps its prose, but it names ONE concept there. Its link to NEW_REL
# becomes the sibling filename, and a link to any other `.md` file becomes its
# label text: copied unchanged it would resolve from the wrong directory
# (memory-dangling-index), and made relative it would name that concept in a
# second index (memory-multi-index) (#1741). A relative link to anything else, such
# as a directory or an image, is recomputed from the new index's directory (#1755).
#
# TESTED TRIMMED, REPLACED RAW — python tests `group(2).strip()` while replacing
# the untrimmed `group(0)`. The WHOLE `[label](target)` construct is replaced, not
# the bare `(target)`, which would hit a parenthetical like `see (thing.md)`.
entry_line() {
    local rest="$1" out="" before="" label target whole new new_index="index.md"
    case "$3" in */*) new_index="${3%/*}/index.md" ;; esac
    while IFS="$LINK_SEP" read -r label target || [ -n "$label" ]; do
        [ -n "$target" ] || continue
        whole="[$label]($target)"
        # A miss would splice the whole line in twice, so leave the link alone.
        case "$rest" in *"$whole"*) ;; *) continue ;; esac
        before="$before${rest%%"$whole"*}"
        out="$out${rest%%"$whole"*}"
        rest="${rest#*"$whole"}"
        target="$(trim_spaces "$target")"
        split_target "$target"
        new="$label"
        case "$LINK_PATH" in
            *://*) new="$whole" ;;
            *.md)
                # A link inside an inline code span is SAMPLE TEXT, like a fenced one.
                # NEW_REL's own link is rewritten even there: it may be the one that
                # claimed this line, and an entry that never names its concept
                # would orphan it.
                if [ "$(moved_to "$LINK_PATH" "$2" "$4")" = "$3" ]; then
                    new="[$label](${3##*/}$LINK_SUFFIX)"
                elif in_code_span "$before" "$whole" "$rest"; then
                    new="$whole"
                fi
                ;;
            *)
                new="$(rewritten_target "$target" "$2" "$4" "$5" "$new_index")"
                if [ -z "$new" ] || in_code_span "$before" "$whole" "$rest"; then
                    new="$whole"
                else
                    new="[$label]($new)"
                fi
                ;;
        esac
        out="$out$new"
        before="$before$whole"
    done <<EOF
$(scan_links "$1")
EOF
    command printf '%s' "$out$rest"
}

# arrivals_in DIR MAPPING_FILE — the new paths landing directly in DIR, sorted.
#
# The EXACT parent, as python's os.path.dirname: `"$dir"/*` also matches a path in
# a subdirectory. A path with no slash lands at the root, which gets no index.
# Bytewise, as python's sorted(): the mapping is in source order, which differs
# when arrivals come from different directories.
arrivals_in() {
    local old new
    while IFS="$(command printf '\t')" read -r old new || [ -n "$old" ]; do
        case "$new" in */*) ;; *) continue ;; esac
        [ "${new%/*}" = "$1" ] || continue
        command printf '%s\n' "$new"
    done <"$2" | LC_ALL=C command sort
}

# plan_directory_indexes ROOT FILE_LIST MAPPING_FILE CLAIMED_OUT
#
# Emits `create` edits for each new directory's index.md AND writes
# `new_rel<TAB>entry_line` rows to CLAIMED_OUT.
#
# OKF §8 GIVES EACH DIRECTORY ITS OWN index.md, and that is what makes a nested
# concept reachable: `golem/thing.md` is routed by `golem/index.md`, never by
# the bundle root's index. Repointing the ROOT line at `golem/thing.md` instead
# — the obvious-looking move — produces a bundle the validator faults as
# memory-dangling-index, because the root index is not what routes a nested file.
#
# So a move RELOCATES an index line rather than repointing it: the line leaves
# the root index and lands in the new directory's index, and the root keeps one
# line naming the sub-index. The claimed lines are published so the caller knows
# not to also repoint them — a concept named in both places is
# memory-multi-index, itself a HIGH finding.
#
# An EXISTING directory index is APPENDED TO, never regenerated — both halves
# required. Not regenerating follows adopt_bundle's rule for the bundle root
# (the file is the operator's); appending matters because the arriving concept's
# old index line is being repointed at this very index, so skipping it leaves the
# concept named by NO index. Measured: a memory-orphan on a clean apply.
plan_directory_indexes() {
    local root="$1" list="$2" mapping="$3" claimed="$4"
    local dirs path line new_rel dir base body count target label
    local titled sampled claims entry whole lead before rest _pdi_fence _pdi_t _named _nf _nl _nt _nlbl _ntgt
    : >"$claimed"
    [ -s "$mapping" ] || return 0

    # Which line named each moved concept, keyed by its NEW path.
    #
    # A link inside a code span is usually a SAMPLE of the syntax, so it claims a
    # concept only when no live link does, whatever the order (#1749). A live link
    # with a title ranks between the two (#1755).
    titled="$(command mktemp)"
    sampled="$(command mktemp)"
    while IFS= read -r path || [ -n "$path" ]; do
        [ -n "$path" ] || continue
        # ONLY AN INDEX CAN CLAIM A CONCEPT. This loop used to read EVERY file,
        # so a BODY file's prose that happened to link the moved concept — "See
        # [Thing](golem-thing.md) for background.", ordinary cross-referencing —
        # won the claim whenever its path sorted first, and that sentence was
        # written into the new directory index as the concept's entry while the
        # real index hook was discarded. Measured on `aaa-body.md` vs
        # `index-golem.md`: 'a' < 'i', so the body won.
        #
        # The same `is_index_name` gate index_members and rewrite_inbound_links
        # already apply; this was the one link scanner in the file without it.
        is_index_name "${path##*/}" || continue
        _pdi_fence=0
        while IFS= read -r line || [ -n "$line" ]; do
            # FENCED CODE IS SKIPPED — the guard `index_members` and
            # `rewrite_inbound_links` already apply, and the python twin applies
            # at this third site too. Without it a fenced EXAMPLE of an index
            # line is read as the concept's real claiming line.
            #
            # It bites here because only the FIRST claim per new_rel is kept and
            # the walk is alphabetical, so a documentation file sorting ahead of
            # the real index displaces it. Measured on a fixture: bash seeded
            # `golem/index.md` with the fenced example text where python used the
            # real line.
            #
            # And it is not only cosmetic. `rewrite_inbound_links` keys off this
            # same claimed text to decide whether the genuine index line is being
            # RELOCATED; seeded wrong, that line is instead rewritten to point
            # straight at the moved concept, so the concept ends up named by two
            # indexes — the memory-multi-index state the validator flags.
            _pdi_t="${line#"${line%%[![:space:]]*}"}"
            case "$_pdi_t" in
                '```'* | '~~~'*)
                    _pdi_fence=$((1 - _pdi_fence))
                    continue
                    ;;
            esac
            [ "$_pdi_fence" -eq 0 ] || continue
            case "$line" in *']('*) ;; *) continue ;; esac
            before=""
            rest="$line"
            while IFS="$LINK_SEP" read -r label target || [ -n "$label" ]; do
                [ -n "$target" ] || continue
                whole="[$label]($target)"
                lead="$before${rest%%"$whole"*}"
                before="$lead$whole"
                rest="${rest#*"$whole"}"
                target="$(trim_spaces "$target")"
                new_rel="$(moved_to "$target" "${path#"$root"/}" "$mapping")"
                claims="$claimed"
                entry="$line"
                if [ -z "$new_rel" ]; then
                    titled_claim "$target" "${path#"$root"/}" "$mapping"
                    [ -n "$CLAIM_REL" ] || continue
                    in_code_span "$lead" "$whole" "$rest" && continue
                    new_rel="$CLAIM_REL"
                    claims="$titled"
                    entry="${lead}[$label]($LINK_PATH)$rest"
                elif in_code_span "$lead" "$whole" "$rest"; then
                    claims="$sampled"
                fi
                # EXACT FIELD EQUALITY, not a regex. Python's twin is a dict —
                # `claimed.setdefault(mapping[old_rel], line)` — so the key is
                # compared literally. A BRE `^$new_rel\t` reads every `.` in a
                # path as "any character", so two concepts whose new paths differ
                # only at a dot (`a.b/x.md` vs `axb/x.md`) collide and the second
                # claim is silently dropped. Same ENVIRON-fed awk the two readers
                # below use, so writer and readers agree on what a key IS.
                if OKF_K="$new_rel" command awk -F"$(command printf '\t')" \
                    '$1 == ENVIRON["OKF_K"] { found = 1; exit } END { exit !found }' \
                    "$claims" 2>/dev/null; then
                    continue
                fi
                command printf '%s\t%s\n' "$new_rel" \
                    "$(entry_line "$entry" "${path#"$root"/}" "$new_rel" "$mapping" "$root")" >>"$claims"
            done <<EOF
$(scan_links "$line")
EOF
        done <"$path"
    done <"$list"
    # Appended, because every reader takes the FIRST row for a concept.
    command cat "$titled" "$sampled" >>"$claimed"
    command rm -f "$titled" "$sampled"

    # One index per NEW directory.
    dirs="$(command cut -f2 "$mapping" | command sed -e 's|/[^/]*$||' |
        command grep -v '^$' | LC_ALL=C command sort -u)"
    while IFS= read -r dir || [ -n "$dir" ]; do
        [ -n "$dir" ] || continue
        # A SYMLINKED directory index is NOT "existing". The read path
        # (bundle-graph.sh) already refuses to trust one; trusting it HERE is
        # worse, because planning an append against it makes the apply write
        # THROUGH it to wherever it points. Measured: an `index.md` symlinked
        # outside the bundle had the arriving concept's line appended to the
        # OUTSIDE file, at exit 0, with the plan displaying only the in-bundle
        # path — the reviewed plan and the actual write target were different
        # files, which is exactly what "the plan is the write allowlist" denies.
        if [ -e "$root/$dir/index.md" ] && [ ! -L "$root/$dir/index.md" ]; then
            # AN EXISTING DIRECTORY INDEX IS APPENDED TO, NEVER REGENERATED. The
            # file is the operator's and may hold hand-written lines — but it
            # MUST gain a line for each arriving concept or that concept is named
            # by no index at all. Measured: moving into a directory that already
            # had an index left the moved file a memory-orphan, because the line
            # naming it was repointed at the sub-index while the sub-index never
            # learned about it.
            # ONE EDIT FOR THE WHOLE BLOCK, not one per arriving concept, and
            # that is correctness rather than tidiness: edits to a file apply
            # HIGHEST LINE FIRST and each insert clamps against the GROWING
            # buffer, so N separate appends at len+1, len+2, len+3 land OUT OF
            # ORDER — measured with three concepts, `c1, c2, c3` was written as
            # `c1, c3, c2`. Both runtimes did it identically, so a byte-parity
            # check could not catch it.
            # `awk END{print NR}`, NEVER `wc -l`. The insert lands after line
            # $_at, and python computes that position as `len(read_lines())` —
            # `splitlines()`, which counts a final line with NO trailing newline.
            # `wc -l` counts NEWLINES, so on an index whose last line is
            # unterminated (POSIX permits it; hand-edited files have it) it
            # returned one less and the block was inserted BEFORE that last
            # line. Measured: bash wrote the arriving concept above the
            # incumbent while python wrote it below — a live parity break.
            # awk agrees with splitlines on all three cases: unterminated,
            # terminated, and empty.
            _at="$(command awk 'END { print NR }' "$root/$dir/index.md")"
            # THE ALREADY-NAMED SET, built ONCE and FENCE-AWARE, through
            # scan_links — the same parser every other pass in this file uses.
            # A grep over the raw file cannot skip a fence, so an index that
            # DOCUMENTS the index-line format ("```markdown / - [Thing](t.md)")
            # read its own EXAMPLE as a live pointer and suppressed the append,
            # leaving the concept named by nothing outside a code block. That is
            # the same fenced-example-as-a-live-claim defect index_members,
            # plan_directory_indexes and rewrite_inbound_links each already
            # guard against — measured here identically in both runtimes, so
            # byte-parity was blind to it.
            _named="$(command mktemp)"
            _nf=0
            while IFS= read -r _nl || [ -n "$_nl" ]; do
                _nt="${_nl#"${_nl%%[![:space:]]*}"}"
                case "$_nt" in
                    '```'* | '~~~'*)
                        _nf=$((1 - _nf))
                        continue
                        ;;
                esac
                [ "$_nf" -eq 0 ] || continue
                case "$_nl" in *']('*) ;; *) continue ;; esac
                while IFS="$LINK_SEP" read -r _nlbl _ntgt || [ -n "$_nlbl" ]; do
                    [ -n "$_ntgt" ] || continue
                    _ntgt="$(trim_spaces "$_ntgt")"
                    # A link to the concept's OLD path follows it here in this
                    # same run, so it names the concept too.
                    command printf '%s\n%s\n' "$_ntgt" \
                        "$(rewritten_target "$_ntgt" "$dir/index.md" "$mapping" "$root")" >>"$_named"
                done <<EOF
$(scan_links "$_nl")
EOF
            done <"$root/$dir/index.md"
            _block=""
            _n=0
            while IFS= read -r new_rel; do
                [ -n "$new_rel" ] || continue
                base="${new_rel##*/}"
                # ALREADY-NAMED MEANS A REAL LINK, not a substring. This tested
                # `($base)` anywhere in the file, so an index whose PROSE
                # mentions a filename in parentheses — "the concept file is
                # called (golem-thing.md) by convention", ordinary in a bundle
                # that documents its own naming — read as already present and
                # the arriving concept was appended nowhere. It is then named by
                # no index at all: the memory-orphan this file's header calls
                # THE WHOLE RISK, reached by the code meant to prevent it.
                # Measured, and IDENTICALLY in both runtimes, so byte-parity was
                # blind to it — same shape as the append-ordering bug above.
                # An exact match against a PARSED target settles it: prose is
                # not a link, and neither is a fenced example.
                command grep -Fx -e "$base" -e "/$new_rel" "$_named" >/dev/null 2>&1 && continue
                line="$(OKF_K="$new_rel" command awk -F"$(command printf '\t')" \
                    '$1 == ENVIRON["OKF_K"] { sub(/^[^\t]*\t/, ""); print; exit }' "$claimed")"
                [ -n "$line" ] || line="- [${base%.md}]($base)"
                # EACH LINE IS ESCAPED FIRST, THEN joined with a literal `\n`.
                # The order is the whole contract, exactly as esc_field/unpad
                # already document it: escaping per line turns a content
                # backslash into `\\`, so a hook legitimately containing the two
                # characters `\n` — ordinary in a repo that documents regexes —
                # survives as those two characters instead of becoming a real
                # newline. Joining first and escaping after would make the
                # separator and the content indistinguishable. Measured: without
                # this, `matches \n and \t literally` was written as two lines.
                line="$(esc_field "$line")"
                if [ -n "$_block" ]; then
                    _block="$_block\\n$line"
                else
                    _block="$line"
                fi
                _n=$((_n + 1))
            done <<EOF
$(arrivals_in "$dir" "$mapping")
EOF
            command rm -f "$_named"
            if [ "$_n" -gt 0 ]; then
                emit_edit "move-concept" "$root/$dir/index.md" "insert-block" \
                    "$((_at + 1))" "" "$_block" \
                    "name $_n arriving concept(s) in the existing $dir/ index"
            fi
            continue
        fi
        body="# $dir\n"
        count=0
        while IFS= read -r new_rel; do
            [ -n "$new_rel" ] || continue
            base="${new_rel##*/}"
            # ENVIRON, NEVER `awk -v`: a `-v` assignment is escape-processed, so
            # a path legitimately containing a backslash is mangled and the
            # lookup silently misses. Same rule as the moved_new lookup and as
            # migrate.sh's apply path.
            line="$(OKF_K="$new_rel" command awk -F"$(command printf '\t')" \
                '$1 == ENVIRON["OKF_K"] { sub(/^[^\t]*\t/, ""); print; exit }' "$claimed")"
            # The ORIGINAL index line, localized to this directory — its hook text
            # is the operator's prose and is what makes the entry useful to recall
            # against. A bare regenerated link would silently discard it. A line
            # claimed from a CRLF index carries `\r`; this new file is LF
            # throughout (#1727).
            line="${line%"$(command printf '\r')"}"
            [ -n "$line" ] || line="- [${base%.md}]($base)"
            # Escaped first, so a literal `\n` in the hook is not read as a separator.
            body="$body\n$(esc_field "$line")"
            count=$((count + 1))
        done <<EOF
$(arrivals_in "$dir" "$mapping")
EOF
        [ "$count" -gt 0 ] || continue
        emit_edit "move-concept" "$root/$dir/index.md" "create" "0" "" "$body" \
            "create the §8 directory index for $dir/ naming $count moved concept(s)"
    done <<EOF
$dirs
EOF
}

# --- rewrite_inbound_links ---------------------------------------------------

# lookup_mapping REL MAPPING_FILE — the new path for REL, or empty.
lookup_mapping() {
    local rel="$1" mapping="$2" old new
    while IFS="$(command printf '\t')" read -r old new || [ -n "$old" ]; do
        if [ "$old" = "$rel" ]; then
            command printf '%s' "$new"
            return 0
        fi
    done <"$mapping"
    return 0
}

# relative_to DEST FROM_DIR — DEST expressed relative to FROM_DIR.
#
# Both runtimes write this out. BSD has no `realpath --relative-to`, and the
# python twin's docstring says why it does not use os.path.relpath.
relative_to() {
    local dest="$1" from="$2" d_head f_head up=""
    # Strip the shared leading segments.
    while [ -n "$from" ]; do
        d_head="${dest%%/*}"
        f_head="${from%%/*}"
        [ "$d_head" = "$f_head" ] || break
        case "$dest" in */*) dest="${dest#*/}" ;; *) dest="" ;; esac
        case "$from" in */*) from="${from#*/}" ;; *) from="" ;; esac
    done
    while [ -n "$from" ]; do
        up="$up../"
        case "$from" in */*) from="${from#*/}" ;; *) from="" ;; esac
    done
    dest="$up$dest"
    dest="${dest%/}"
    command printf '%s' "${dest:-.}"
}

# moved_to TARGET HERE_REL MAPPING_FILE — where the file TARGET names, read from
# HERE_REL, is moving; empty if it stays.
#
# A `#section` link names a part of a file, so it gets empty too. That keeps it
# from claiming an index entry or being sent to a directory's index.md, which has
# no such heading (#1743). A titled link gets empty as well. Split the suffix off
# first to follow either.
moved_to() {
    local target="$1" here_dir=""
    case "$target" in *://*) return 0 ;; esac
    case "$target" in
        /*.md) ;;
        *.md) case "$2" in */*) here_dir="${2%/*}/" ;; esac ;;
        *) return 0 ;;
    esac
    lookup_mapping "$(normalize_rel "$here_dir${target#/}")" "$3"
}

# rewritten_target TARGET HERE_REL MAPPING_FILE ROOT [NEW_HERE] — TARGET rewritten
# for the move set, or empty when it needs no change. NEW_HERE is the file the link
# will be read from, when that is not HERE_REL: the index a line is being copied
# into, or by default where HERE_REL itself moves.
#
# HANDLES BOTH LIVE LINK FORMS, which is not a nicety: wikilink-convert emits the
# `/`-rooted bundle-relative form, while a hand-written MEMORY.md / index-*.md
# uses plain relative targets. A rewriter that understood only one would leave
# every pointer in the other form dangling — the silent un-recall this transform
# exists to prevent.
#
# The OUTPUT form always matches the INPUT form, `#section` and title included.
# Restyling links is wikilink-convert's job (§6.1); doing it here would make this
# diff unreviewable.
rewritten_target() {
    local here_rel="$2" mapping="$3" root="$4"
    local new_rel new_here here_dir="" new_here_dir="" slash=""
    split_target "$1"
    new_rel="$(moved_to "$LINK_PATH" "$here_rel" "$mapping")"
    case "$LINK_PATH" in
        /*)
            [ -z "$new_rel" ] || command printf '/%s%s' "$new_rel" "$LINK_SUFFIX"
            return 0
            ;;
        */) slash="/" ;;
    esac
    new_here="${5:-$(lookup_mapping "$here_rel" "$mapping")}"
    if [ -z "$new_rel" ]; then
        # The target stays. Its relative link still breaks when the file HOLDING it
        # moves (#1744). Only a target that exists is recomputed: a link that was
        # already broken, a URL and link-shaped prose keep their text.
        [ -n "$new_here" ] && [ -n "$LINK_PATH" ] || return 0
        case "$here_rel" in */*) here_dir="${here_rel%/*}/" ;; esac
        new_rel="$(normalize_rel "$here_dir$LINK_PATH")"
        [ -e "$root/$new_rel" ] || return 0
    fi
    # The REFERRING file may itself be moving, so the relative link is recomputed
    # from where that file will LAND, not where it sits now. Missing this breaks
    # exactly the links between two files that move together — the common case
    # when a whole bucket relocates at once.
    [ -n "$new_here" ] || new_here="$here_rel"
    case "$new_here" in */*) new_here_dir="${new_here%/*}" ;; esac
    command printf '%s%s%s' "$(relative_to "$new_rel" "$new_here_dir")" "$slash" "$LINK_SUFFIX"
}

# has_sub_index DIR CLAIMED_FILE — true when an index line was relocated into
# DIR's index.md. CLAIMED's first field carries the new paths.
has_sub_index() {
    [ -n "$1" ] && [ -n "$2" ] && [ -s "$2" ] || return 1
    OKF_D="$1" command awk -F"$(command printf '\t')" \
        'index($1, "/") { d = $1; sub(/\/[^\/]*$/, "", d)
           if (d == ENVIRON["OKF_D"]) { found = 1; exit } }
         END { exit !found }' "$2" 2>/dev/null
}

# rewrite_inbound_links ROOT FILE_LIST MAPPING_FILE [CLAIMED_FILE]
#
# "EVERY inbound reference" is the acceptance criterion (AC3) and the reason this
# is a whole-bundle pass: a file linked from two different directories must have
# BOTH rewritten, and a rewriter stopping at the first hit leaves the second
# dangling while a fixture checking only one still passes.
#
# Indexes are not special-cased (AC4) — an index is a file containing links, so
# one pass satisfies both criteria and there is no second code path to drift.
rewrite_inbound_links() {
    local root="$1" list="$2" mapping="$3" claimed="${4:-}"
    local path here_rel here_dir line n in_fence changed rest label target
    local new_target t sub_dir used note before _isidx _rw_trim _rw_old _rw_lead
    [ -s "$mapping" ] || return 0

    while IFS= read -r path || [ -n "$path" ]; do
        [ -n "$path" ] || continue
        here_rel="${path#"$root"/}"
        case "$here_rel" in
            */*) here_dir="${here_rel%/*}" ;;
            *) here_dir="" ;;
        esac
        # ONLY AN INDEX RELOCATES A LINE, and that is a property of WHERE the line
        # lives, not of what it says. Keying on the claimed TEXT was wrong both
        # ways: a body line equal to an index line was repointed at the bucket's
        # `index.md`, and a second index naming the concept with a DIFFERENT hook
        # was not.
        _isidx=0
        is_index_name "${here_rel##*/}" && _isidx=1
        n=0
        in_fence=0
        while IFS= read -r line || [ -n "$line" ]; do
            n=$((n + 1))
            t="${line#"${line%%[![:space:]]*}"}"
            case "$t" in
                '```'* | '~~~'*)
                    in_fence=$((1 - in_fence))
                    continue
                    ;;
            esac
            [ "$in_fence" -eq 0 ] || continue
            case "$line" in *']('*) ;; *) continue ;; esac

            # EACH LINK IS DECIDED ON ITS OWN. Deciding once per line repointed
            # only the first mover and left the others dangling (#1737).
            #
            # BUILT ON scan_links, NOT A SECOND HAND-ROLLED WALK: a private parser
            # here once missed scan_links' bracketed-label fix and corrupted
            # `See [see [1]](golem-thing.md) for detail.`
            #
            # CHANGED accumulates the rewritten text and REST holds what is still
            # to scan, so a replacement can never land on an earlier link that was
            # just rewritten to the same text.
            #
            # BEFORE holds the original text already scanned, for in_code_span.
            changed=""
            before=""
            rest="$line"
            used=""
            while IFS="$LINK_SEP" read -r label target || [ -n "$label" ]; do
                [ -n "$target" ] || continue
                _rw_old="[$label]($target)"
                # A miss would splice the whole line in twice, so leave it alone.
                case "$rest" in *"$_rw_old"*) ;; *) continue ;; esac
                # TESTED TRIMMED, REPLACED RAW, as in entry_line.
                _rw_trim="$(trim_spaces "$target")"
                sub_dir=""
                if [ "$_isidx" -eq 1 ]; then
                    t="$(moved_to "$_rw_trim" "$here_rel" "$mapping")"
                    case "$t" in */*) sub_dir="${t%/*}" ;; esac
                fi
                # A link to a concept in a relocated directory names that
                # SUB-INDEX (§8's routing: the root names the bucket, the bucket
                # names its concepts), because the validator reports an index
                # naming a nested concept directly as memory-dangling-index. The
                # sub-index itself names the arriving concept, never itself.
                if [ "$here_rel" != "$sub_dir/index.md" ] &&
                    has_sub_index "$sub_dir" "$claimed"; then
                    case ", $used, " in
                        *", $sub_dir/, "*) ;;
                        *) used="${used:+$used, }$sub_dir/" ;;
                    esac
                    # Resolved from the index holding the link, not the bundle
                    # root (#1729).
                    new_target="$(relative_to "$sub_dir/index.md" "$here_dir")"
                else
                    new_target="$(rewritten_target "$_rw_trim" "$here_rel" "$mapping" "$root")"
                fi
                # The quotes inside the expansions make the needle LITERAL — a
                # label containing `[` or `*` would otherwise be read as a glob.
                _rw_lead="${rest%%"$_rw_old"*}"
                rest="${rest#*"$_rw_old"}"
                # A code sample follows a concept that moves, but one naming a file
                # that stays is only an example of the syntax, so it keeps its text.
                split_target "$_rw_trim"
                if [ -z "$(moved_to "$LINK_PATH" "$here_rel" "$mapping")" ] &&
                    in_code_span "$before$_rw_lead" "$_rw_old" "$rest"; then
                    new_target=""
                fi
                before="$before$_rw_lead$_rw_old"
                # An unchanged link is copied too: left in REST, a later link with
                # the same text would match it instead.
                if [ -n "$new_target" ]; then
                    changed="$changed${_rw_lead}[$label]($new_target)"
                else
                    changed="$changed$_rw_lead$_rw_old"
                fi
            done <<EOF
$(scan_links "$line")
EOF
            changed="$changed$rest"

            if [ "$changed" != "$line" ]; then
                note="follow moved concept(s) to their new path"
                [ -z "$(lookup_mapping "$here_rel" "$mapping")" ] ||
                    note="keep links valid from this file's new directory"
                [ -z "$used" ] || note="point at the §8 directory index for $used"
                emit_edit "move-concept" "$path" "replace-line" "$n" \
                    "$line" "$changed" "$note"
            fi
        done <"$path"
    done <"$list"
}
