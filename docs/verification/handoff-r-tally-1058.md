# Handoff re-orientation cost `R` — running tally (#1058)

**Status:** open. This doc collects rows while handoffs happen, and closes with a
verdict once enough exist to re-derive from.

`R` is the number of re-orientation requests a resumed session spends before its
first file-modifying request (`handoff-protocol.md` § Recording `R` at a
handoff). #784 had to **sweep** it (R=3–50), and that sweep is why the 175k
threshold had to be picked by minimax regret instead of as a point optimum. Every
row here narrows the sweep the next re-derivation has to run.

## Why this is a hand-kept table, not code (#1058 AC3)

- **The source is deleted.** `checkpoint.handoff_marker` lives in
  `next-issue-{N}.json`, and `/workflow:ship-issue` deletes that file when it
  ships. A `context-budget.sh aggregate` subcommand would have nothing durable to
  read: by the time a second marker exists, the first is gone.
- **The volume is tiny.** The table below is a handful of rows at most. Reading it
  by hand costs nothing, and code that aggregates so few has little to test against.
- **When to revisit:** at ~5 rows, or as soon as one re-derivation wants these
  numbers by machine. At that point, persist the marker somewhere ship does not
  delete, and aggregate that instead.

## How to add a row

The resumed session counts `R` when `next-issue`'s Phase 0 tells it to
(`scripts/handoff-marker.sh status` prints the directive on an open marker). It
writes the count to `r_measured`, then appends a row here in the same PR, before
ship deletes the state file. Leave `R` as `null` if the count was lost, and never
reconstruct it afterwards.

## Rows

| Date       | Issue | `context_tokens` at handoff | % of threshold | `R` | What the re-orientation was         |
| ---------- | ----- | --------------------------- | -------------- | --- | ----------------------------------- |
| 2026-09-16 | #1056 | —                           | —              | 3   | read state file, plan, and corpus   |
| 2026-12-21 | #1552 | 185541                      | 106            | 4   | skills, state file, PR and CI state |
| 2026-12-21 | #1551 | 187471                      | 107            | 3   | issue, state file, skill companions |
| 2026-12-21 | #1551 | 276524                      | 158            | 4   | state file, ship protocols, re-read |
| 2026-12-21 | #1551 | 178389                      | 101            | 4   | state file, findings, call sites    |
| 2026-12-22 | #1551 | 180768                      | 103            | 3   | state file, tally, review protocol  |
| 2026-12-22 | #1332 | 193724                      | 110            | 3   | skills, state, plan, diff, CI data  |
| 2026-12-22 | #1332 | 258456                      | 147            | 4   | skills, state, plan, diff, reviews  |
| 2026-12-22 | #1332 | 203371                      | 116            | 4   | state, ship protocols, tally, diff  |
| 2026-12-22 | #1554 | 180587                      | 103            | 4   | state file, plan, diff, test files  |
| 2026-12-22 | #1554 | 278218                      | 158            | 2   | issue, state file, ship protocols   |
| 2026-12-21 | #1537 | 229942                      | 131            | 7   | skills, state file, diff, cycle 1   |
| 2026-12-21 | #1537 | 176196                      | 100            | 3   | state file, skills, PR, protocols   |
| 2026-12-22 | #1537 | 225858                      | 129            | 4   | state file, tally, ship protocols   |
| 2026-12-22 | #1537 | 187473                      | 107            | 3   | state file, delta, review protocol  |
| 2026-12-22 | #1561 | 220583                      | 126            | 5   | skills, state file, PR diff, tally  |
| 2026-12-22 | #1561 | 175384                      | 100            | 3   | issue, state file, ship protocols   |
| 2026-12-22 | #1558 | 202901                      | 115            | 4   | issue, state file, diff, protocols  |
| 2026-12-22 | #1558 | 182224                      | 104            | 2   | issue, state file, PR, merge step   |
| 2026-12-22 | #1434 | 228332                      | 130            | 3   | state, issue, ship protocols, diff  |
| 2026-12-22 | #1434 | 274036                      | 156            | 7   | state, ship and review docs, args   |
| 2026-12-22 | #1434 | 189723                      | 108            | 4   | state, ship and review docs, args   |
| 2026-12-22 | #1434 | 186880                      | 106            | 6   | state, ship and review docs, args   |
| 2026-12-22 | #1434 | 197612                      | 112            | 5   | state, ship and review docs, args   |
| 2026-12-22 | #1539 | 243234                      | 138            | 4   | state, issue, ship docs, delta      |
| 2026-12-22 | #1539 | 179373                      | 102            | 2   | issue, state file, tally, PR state  |
| 2026-12-22 | #1560 | 221733                      | 126            | 3   | state file, ship protocols, delta   |
| 2026-12-22 | #1560 | 184917                      | 105            | 2   | state file, PR state, tally, skills |
| 2026-12-22 | #1529 | 186002                      | 106            | 4   | issue, state, diff, ship protocols  |
| 2026-12-22 | #1413 | 200473                      | 114            | 3   | state, issue, ship docs, diff       |
| 2026-12-22 | #1413 | 241918                      | 138            | 4   | state, issue, review docs, cycle 3  |
| 2026-12-22 | #1413 | 231301                      | 132            | 3   | state, issue, PR, ship protocols    |
| 2026-12-22 | #1413 | 182806                      | 104            | 2   | issue, state file, tally, PR state  |
| 2026-12-22 | #1563 | 208685                      | 119            | 8   | state, issue, PR, ship protocols    |
| 2026-12-22 | #1575 | 237584                      | 135            | 4   | state, issue, PR, ship protocols    |
| 2026-12-22 | #1575 | 178796                      | 102            | 2   | issue, state file, tally, PR state  |
| 2026-12-22 | #1575 | 179260                      | 102            | 2   | state, issue, PR, ship protocols    |
| 2026-12-22 | #1472 | 177601                      | 101            | 3   | state, issue, diff, ship skill      |
| 2026-12-22 | #1472 | 186755                      | 106            | 3   | state, ship skill, review, diff     |
| 2026-12-22 | #1472 | 189009                      | 108            | 3   | state, ship docs, delta, reviews    |
| 2026-12-22 | #1472 | 176489                      | 100            | 3   | state, ship docs, PR state, merge   |
| 2026-12-22 | #1472 | 184103                      | 105            | 4   | state, issue, script, last review   |
| 2026-12-22 | #1472 | 183972                      | 105            | 3   | state, review docs, script, merge   |
| 2026-12-22 | #1218 | 183809                      | 105            | 7   | state, plan, spec, scanner gates    |
| 2026-12-22 | #1218 | 260164                      | 148            | 3   | state, issue, ship protocols, tally |
| 2026-12-22 | #1511 | 186689                      | 106            | 4   | issue, state, ship protocols, diff  |
| 2026-12-22 | #1511 | 201145                      | 114            | 5   | issue, state, review docs, diff     |
| 2026-12-22 | #1511 | 207259                      | 118            | 5   | issue, state, review docs, delta    |
| 2026-12-22 | #1511 | 209886                      | 119            | 5   | state, review docs, last fix diff   |
| 2026-12-22 | #1585 | 221132                      | 126            | 2   | state, issue, ship skill, diff      |
| 2026-12-22 | #1585 | 242461                      | 138            | 4   | state, issue, ship docs, tally      |
| 2026-12-22 | #1585 | 202881                      | 115            | 4   | state, issue, ship and merge docs   |
| 2026-12-22 | #1585 | 179469                      | 102            | 3   | state, issue, review docs, tally    |
| 2026-12-22 | #1414 | 273511                      | 156            | 3   | state, issue, tool source and suite |
| 2026-12-22 | #1414 | 326226                      | 186            | 3   | state, issue, ship protocols, tally |
| 2026-12-22 | #1414 | 185133                      | 105            | 3   | state, issue, review docs, cycle 1  |
| 2026-12-22 | #1414 | 173348                      | 99             | 4   | state, issue, ship docs, reviews    |
| 2026-12-22 | #1414 | 187934                      | 107            | 2   | state, issue, main commit, suite    |
| 2026-12-22 | #1606 | 225018                      | 128            | 3   | state, issue, ship docs, diff       |
| 2026-12-22 | #1606 | 244322                      | 139            | 4   | state, issue, review docs, delta    |
| 2026-12-22 | #1606 | 177867                      | 101            | 2   | state, issue, ship docs, tally      |
| 2026-12-22 | #1606 | 175439                      | 100            | 3   | state, issue, ship docs, PR state   |
| 2026-12-22 | #1606 | 176636                      | 100            | 4   | state, issue, ship docs, conflict   |
| 2026-12-22 | #1606 | 199025                      | 113            | 4   | state, issue, review docs, delta    |
| 2026-12-22 | #1611 | 247530                      | 141            | 4   | state, issue, ship docs, tally      |
| 2026-12-22 | #1611 | 179777                      | 102            | 2   | state file, tally, PR, merge step   |
| 2026-12-22 | #1603 | 227881                      | 130            | 2   | state, issue, diff, ship skill      |
| 2026-12-22 | #1603 | 338349                      | 193            | 2   | state, issue, tally, review docs    |
| 2026-12-22 | #1627 | 238939                      | 136            | 6   | state, issue, ship docs, diff       |
| 2026-12-22 | #1627 | 201752                      | 115            | 6   | state, issue, ship docs, diff       |
| 2026-12-22 | #1627 | 220189                      | 125            | 3   | state, issue, ship docs, diff       |
| 2026-12-22 | #1616 | 198162                      | 113            | 5   | state, issue, plan targets, tests   |
| 2026-12-22 | #1616 | 210566                      | 120            | 3   | state, issue, diff, ship protocols  |
| 2026-12-22 | #1616 | 211281                      | 120            | 3   | state, issue, tally, review docs    |
| 2026-12-22 | #1616 | 194674                      | 111            | 3   | state, tally, ship docs, PR and CI  |
| 2026-12-22 | #1616 | 186094                      | 106            | 3   | state, PR, review docs, last delta  |
| 2026-12-22 | #1612 | 213709                      | 122            | 3   | state, issue, ship skill, diff      |
| 2026-12-22 | #1612 | 207007                      | 118            | 3   | state, issue, review docs, delta    |
| 2026-12-22 | #1612 | 183076                      | 104            | 3   | state, issue, review docs, delta    |
| 2026-12-22 | #1612 | 203279                      | 116            | 5   | state, issue, review docs, tests    |
| 2026-12-22 | #1612 | 222615                      | 127            | 4   | state, issue, ship docs, reviews    |
| 2026-12-22 | #1612 | 226799                      | 129            | 3   | state, issue, ship docs, delta      |
| 2026-12-22 | #1612 | 176495                      | 100            | 3   | state, issue, code, fixtures        |
| 2026-12-22 | #1612 | 178785                      | 102            | 3   | state, issue, review docs, delta    |
| 2026-12-22 | #1618 | 240202                      | 137            | 5   | state, issue, ship docs, diff       |
| 2026-12-22 | #1618 | 248185                      | 141            | 5   | state, issue, review docs, delta    |
| 2026-12-22 | #1618 | 196462                      | 112            | 2   | state, issue, tally, ship skill     |
| 2026-12-22 | #1618 | 212517                      | 121            | 3   | state, PR, review docs, merge step  |
| 2026-12-22 | #1618 | 176279                      | 100            | 2   | state, issue, PR, tally, review doc |
| 2026-12-22 | #1614 | 250949                      | 143            | 4   | state, issue, ship docs, delta      |
| 2026-12-22 | #1638 | 228772                      | 130            | 4   | state, issue, ship docs, diff       |
| 2026-12-22 | #1638 | 189961                      | 108            | 3   | state, issue, review docs, delta    |
| 2026-12-23 | #1638 | 179767                      | 102            | 2   | state, issue, ship docs, diff       |
| 2026-12-22 | #1639 | 177860                      | 101            | 3   | state, issue, ship docs, diff       |
| 2026-12-22 | #1639 | 186950                      | 106            | 4   | state, issue, ship docs, diff       |
| 2026-12-23 | #1639 | 191512                      | 109            | 5   | state, issue, ship docs, PR and CI  |
| 2026-12-23 | #1639 | 186646                      | 106            | 3   | state, issue, ship docs, delta      |
| 2026-12-23 | #1647 | 267115                      | 152            | 5   | state, issue, ship docs, delta      |
| 2026-12-23 | #1647 | 262011                      | 149            | 5   | state, issue, ship docs, delta      |
| 2026-12-23 | #1647 | 343013                      | 196            | 3   | state, issue, tally, ship docs      |
| 2026-12-23 | #1647 | 218364                      | 124            | 2   | state, issue, tally, review docs    |
| 2026-12-23 | #1647 | 178493                      | 101            | 4   | state, issue, ship and review docs  |
| 2026-12-23 | #1647 | 207857                      | 118            | 3   | state, issue, review docs, delta    |
| 2026-12-23 | #1642 | 190187                      | 108            | 2   | state, issue, tally, diff           |
| 2026-12-23 | #1642 | 236191                      | 134            | 3   | state, issue, review docs, diff     |
| 2026-12-23 | #1642 | 190757                      | 109            | 3   | state, issue, PR, review docs       |
| 2026-12-23 | #1651 | 179462                      | 102            | 2   | state, issue, ship docs, diff       |
| 2026-12-23 | #1651 | 176798                      | 101            | 5   | state, issue, ship docs, reviews    |
| 2026-12-23 | #1661 | 188101                      | 107            | 5   | state, issues, skill docs, code     |
| 2026-12-23 | #1645 | 185357                      | 105            | 5   | skills, state, issue, code, tests   |
| 2026-12-23 | #1645 | 214019                      | 122            | 2   | state, issue, tally, diff           |

The #1056 row predates this doc. The per-request figures were withheld under
that verification doc's normalization policy
(`context-threshold-rederivation-1056.md` § Limits), so they show as `—`.
