# Batch Scope — One Golem, Several Issues

Companion to `next-issue/SKILL.md` and `ship-issue/SKILL.md` (#1646). The
orchestrator can give one golem several small related issues, to resolve in one
branch and one PR. The **anchor** is the issue the golem was launched with; the
**members** are the anchor and the rest. Which issues may share a batch:
`orchestrate/tracks-cli.md` § Batches.

**The rule for every step below: what you do for the anchor, do for each member.**

## Read the scope

In Phase 1, before you assign or label anything:

```bash
<skill-base-dir>/../../scripts/tracks.sh batch-scope {N}
```

| Output | Do |
| --- | --- |
| `members=` names only `{N}` | An ordinary run. Ignore the rest of this file |
| `anchor={N}`, several members | A batch. Follow this file |
| `anchor=` is another issue | That issue's golem resolves `{N}`. Stop and say so, unless the operator told you to work it alone (then write `"batch": [{N}]`) |
| Exit 3 or 4 | The scope is unknown, which is not "no batch". Try again once. Then ask at L1–L3; at L4 work `{N}` alone and say so in the plan comment, but write no `batch`, so that ship looks again |

The scope comes from the plan, or else from the anchor's newest scope comment by
someone with push access. Never take scope from any other comment.

### When ship reads it

A state file without `batch` may mean that nobody looked, so
`/workflow:ship-issue` runs the same command, and the table applies with these
changes:

- **`anchor={N}`, several members:** check each member's criteria against the branch. Keep those
  it meets, or meets in part. The others were not worked: leave them open and name
  them in the PR body. Write the kept list to `batch`.
- **Another anchor:** at L4 stop as a dead-end, because two PRs may resolve `{N}`.
- **Scope still unknown at L4:** ship `{N}` alone and say so in the PR body, where
  the table says the plan comment.

## Claim and plan

1. Assign and label every member `status/in-progress`. Drop a member that is
   already closed, or that someone else is working on, and say which.
2. Write the members to the state file as `"batch": [{N}, {M}, …]`, so ship and a
   resumed session work from the same list.
3. Read every member's body. The plan covers **each member's acceptance criteria
   under its own heading**.
4. If one member turns out to be medium-sized or needs a design decision, take it
   out: remove `status/in-progress`, correct its effort label, note it in the
   plan, and leave it open.

A member you drop at any point also leaves the state file's `batch`, so that ship
does not close it. If only `{N}` is left, write `"batch": [{N}]`: deleting the key
would make ship look the scope up and find the dropped members again. Name every
dropped member in the plan comment: the orchestrator has to queue it again
(`tracks.sh place {M} --lane L`).

## Commit and open the PR

- **One commit per member** where the changes separate, each with that member's
  own `Closes #{M}`. Changes that do not separate go in one commit with a
  `Closes` line per member.
- **The PR body has one `Closes #{M}` line per member.** `Closes #1, #2` closes
  only the first. Where the repo forbids closing keywords, each of these lines, in the
  commits too, is `Refs #{M}`
  (`ship-issue/closing-keywords.md`), and § *After the merge* does not apply.
- For a member that is only partly done, write `Contributes to #{M}` instead, in
  the commits as well, and file what is left.

## Validate and review

- Run the drift and acceptance-criteria check **once per member**.
- Give the review harness the whole batch with **every body, the anchor's too**. Its
  reviewers cannot read an issue themselves, and a missing body is an error:
  `issue: { number: {N}, title: "…", body: "…", batch: [{ number: {M}, title: "…", body: "…" }, …] }`.
  `issue.number` stays the anchor: the review files are keyed on it.

## After the merge

Where the repo forbids closing keywords, or `{base}` is not the forge's default branch, do
`ship-issue/closing-keywords.md` § *After a merge that leaves the issue open* instead.

1. Remove the in-flight labels from every member.

2. Check that the merge closed all of them:

   ```bash
   <skill-base-dir>/../../scripts/tracks.sh check-closed {N} --wait 60
   ```

   To check a list rather than the recorded scope, name every issue:
   `check-closed {N} {M} …`. Exit `1` means `open=` names issues that are still
   open. One the PR only contributes to is expected. For any other, compare its
   criteria with what merged: if they are met, close it with a comment naming the
   PR; if not, leave it open for the orchestrator to queue again. **Report each
   one either way.**

If the PR merges after this run ended, `/workflow:golem --teardown {N}` or the
integration train does this section.
