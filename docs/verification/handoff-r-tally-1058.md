# Handoff re-orientation cost `R` — running tally (#1058)

**Status:** open. This doc collects rows while handoffs happen, and closes with a
verdict once enough exist to re-derive from.

`R` is the number of re-orientation requests a resumed session spends before its
first file-modifying request (`handoff-protocol.md` § Recording `R` at a
handoff). #784 had to **sweep** it (R=3–50), and that sweep is why the 175k
threshold had to be picked by minimax regret instead of as a point optimum. Every
row here narrows the sweep the next re-derivation has to run.

## Where the rows live

Each handoff is one file in [`handoff-r-tally-1058/`](handoff-r-tally-1058/). The
rows used to share a table in this doc, and every golem PR that added one
conflicted with the others whenever a PR merged (#1662). Separate files never
touch the same path.

The rows cannot be read from the original source. `checkpoint.handoff_marker`
lives in `next-issue-{N}.json`, and `/workflow:ship-issue` deletes that file when
it ships, so each session copies its row out first.

## How to read all rows together

```bash
bin/handoff-r.sh print
```

This prints every row as one markdown table, ordered by date and issue, and
fails on a malformed row. For analysis, read the files directly: each holds one
line of six tab-separated fields (date, issue, `context_tokens` at handoff,
percent of threshold, `R`, and what the re-orientation was).

## How to add a row

The resumed session counts `R` when `next-issue`'s Phase 0 tells it to
(`scripts/handoff-marker.sh status` prints the directive on an open marker). It
writes the count to `r_measured`, then records the row in the same PR, before
ship deletes the state file:

```bash
bin/handoff-r.sh record .claude/memory/tmp/next-issue-{N}.json
```

Commit the new file it names, `<issue>-<at>.tsv`. The name comes from the
marker's own timestamp, so two sessions cannot pick the same one, and recording
the same handoff twice is refused. Leave `r_measured` as `null` if the count was
lost, and never reconstruct it afterwards; the row then says `null`.

## Notes on the older rows

Rows named `<issue>-<date>-<NN>.tsv` were migrated from the old table, which kept
no timestamps. `NN` is the row's order within its issue.

Four rows from late December 2026 (`1221-…-04`, `1411-…-06`, `1591-…-05` and
`1743-…-05`) use the same form. They were copied from issue and PR comments that
did not give the marker's timestamp. `print` lists each of them before the
timestamped rows of its issue, although it was that issue's last handoff.

The #1056 row predates this doc. The per-request figures were withheld under
that verification doc's normalization policy
(`context-threshold-rederivation-1056.md` § Limits), so they show as `—`.
