#!/usr/bin/env bash
# handoff-r.sh — record and print the handoff re-orientation rows (#1058, #1662).
#
# Each handoff is ONE FILE in docs/verification/handoff-r-tally-1058/, so two
# open PRs that each record one never touch the same path. The rows used to
# share one table, and every merge put the other open PRs into conflict there.
#
# Usage:
#   handoff-r.sh record <state-file>   write the row for the state file's
#                                      checkpoint.handoff_marker; prints its path
#   handoff-r.sh print                 print every row as one markdown table
#
# Row file: <issue>-<at>.tsv (<issue>-<date>-<NN>.tsv if migrated from the old
# table), one line of six tab-separated fields:
#   date, issue, context_tokens, pct_of_threshold, R, note
# `at` is the marker's timestamp without its colons. A null R is written `null`;
# a missing reading is written `—`. No field is ever empty.
#
# HANDOFF_R_DIR overrides the row directory (tests).
#
# Exit status: 0 done; 1 usage error, unusable marker, row already recorded, or
# a malformed or absent row set; 2 jq is missing. This fails LOUD, unlike
# handoff-marker.sh: it runs once the work is done, so it cannot block a resume,
# and a silent failure would lose the row when ship deletes the state file.
#
# Portability: bash-3.2 clean; coreutils via the `command` builtin.
set -euo pipefail
# bash 3.2: without this, a failed `command x || ...` ends the script (#1950).
[ "${BASH_VERSINFO[0]}" -ge 5 ] || command() { if [[ " cd echo printf read " == *" ${1-} "* ]]; then builtin "$@"; else (builtin command "$@"); fi; }

ROOT="$(cd "$(dirname "${BASH_SOURCE[0]}")/.." && pwd)"
ROWS_DIR="${HANDOFF_R_DIR:-$ROOT/docs/verification/handoff-r-tally-1058}"

die() {
    command printf 'handoff-r.sh: %s\n' "$1" >&2
    exit "${2:-1}"
}

record() {
    local state="$1" row file
    command -v jq >/dev/null 2>&1 || die "jq is required to read the marker" 2
    [ -r "$state" ] || die "cannot read state file: $state"

    # First line: the file name's stem. Second line: the row. The note is free
    # text, so runs of whitespace and control characters become single spaces
    # and `|` becomes `/`. `at` has one accepted form, so name order is time order.
    # Slurped, so an empty file is an error rather than no output at exit 0.
    # A reading that is not a number could add or empty a field, so it is refused.
    row="$(command jq -rs '
        if length != 1 then error("want one JSON document") else .[0] end
        | .issue as $issue
        | .checkpoint.handoff_marker as $m
        | if ($issue | type) != "number" then error("no issue number") else . end
        | if ($m | type) != "object" then error("no handoff_marker") else . end
        | if [$m.context_tokens, $m.pct_of_threshold, $m.r_measured]
            | all(type == "number" or type == "null") then .
          else error("a handoff_marker reading is not a number or null") end
        | ($m.at // "" | tostring) as $at
        | if ($at | test("\\A[0-9]{4}-[0-9]{2}-[0-9]{2}T[0-9]{2}:[0-9]{2}:[0-9]{2}Z\\z")) then .
          else error("handoff_marker.at is not UTC, as YYYY-MM-DDTHH:MM:SSZ") end
        | ($m.r_measured_note // "" | tostring | gsub("[[:space:][:cntrl:]]+"; " ") | gsub("\\|"; "/")
            | sub("^ "; "") | sub(" $"; "")) as $note
        | "\($issue)-\($at | gsub(":"; ""))",
          ([$at[0:10], $issue, ($m.context_tokens // "—"), ($m.pct_of_threshold // "—"),
            (if $m.r_measured == null then "null" else $m.r_measured end),
            (if $note == "" then "—" else $note end)] | map(tostring) | join("\t"))
        ' "$state")" || die "no usable handoff marker in $state"

    file="$ROWS_DIR/${row%%$'\n'*}.tsv"
    command mkdir -p "$ROWS_DIR"
    [ ! -e "$file" ] || die "already recorded: $file"
    # noclobber, so a second writer that got here first keeps its row. A write
    # that fails after the create removes its partial file, so a retry works.
    (set -C && : >"$file") || die "could not create $file"
    command printf '%s\n' "${row#*$'\n'}" >"$file" || {
        command rm -f "$file"
        die "could not write $file"
    }
    command printf '%s\n' "$file"
}

print_rows() {
    # C collation for the glob too: its order breaks ties within a day and issue.
    local f LC_ALL=C
    for f in "$ROWS_DIR"/*.tsv; do
        [ -f "$f" ] || die "no rows in $ROWS_DIR"
        command awk -F'\t' '
            NF != 6 { bad = 1 }
            { for (i = 1; i <= NF; i++) if ($i == "") bad = 1 }
            END { exit (bad || NR != 1) }' "$f" ||
            die "malformed row (want one line of six non-empty fields): $f"
    done
    command printf '| Date | Issue | `context_tokens` at handoff | %% of threshold | `R` | What the re-orientation was |\n'
    command printf '| --- | --- | --- | --- | --- | --- |\n'
    # The glob is in name order, which is time order within a day and issue (a
    # migrated `-NN` sorts before a recorded `T`); the stable sort keeps it.
    # awk, not cat: it ends every row, so a file with no trailing newline
    # cannot swallow the next one.
    command awk '{ print }' "$ROWS_DIR"/*.tsv |
        LC_ALL=C command sort -s -t "$(command printf '\t')" -k1,1 -k2,2n |
        command awk -F'\t' '{ printf "| %s | #%s | %s | %s | %s | %s |\n", $1, $2, $3, $4, $5, $6 }'
}

case "${1:-}:$#" in
    record:2) record "$2" ;;
    print:1) print_rows ;;
    *)
        command printf 'usage: handoff-r.sh record <state-file> | print\n' >&2
        exit 1
        ;;
esac
