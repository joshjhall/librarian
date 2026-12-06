# Merge queue / rebase-retry — issue #1277

Evidence for
[#1277](https://github.com/joshjhall/librarian/issues/1277)
("merge queue for L3–L4 ship — parallel golems keep invalidating each other's
fast-forward merges") and the folded-in
[#1291](https://github.com/joshjhall/librarian/issues/1291) (pin every L3–L4
merge with `--match-head-commit`).

The mechanics live in `plugins/workflow/scripts/merge-queue.sh` and are pinned
offline by `tests/validate-merge-queue.sh`. Tests run against real git in
throwaway repos, with `gh`/`glab` stubbed. What they cannot show is the forge
side of a real race. That half was run live under
[#1316](https://github.com/joshjhall/librarian/issues/1316). It found two
GitHub defects the stubs hid; both are fixed and recorded below.

## VERIFIED — offline, in-session

| AC | Evidence |
| -- | -------- |
| Rebase + re-push + re-arm with no operator input, capped | `rebase: moved base -> rebased + leased push`; `classify` carries `max_attempts=` (default 3, `MERGE_QUEUE_MAX_ATTEMPTS`) |
| Re-arm is read back | `arm (GitHub): read-back + one re-arm`, `arm (GitLab): merge_when_pipeline_succeeds read-back` |
| Concurrent golems serialize | `lock: second acquire is busy`, `lock: worktrees share one lock`, `lock: survives the acquire process exiting (owner pid)` |
| Native queue / train preferred | `native: queue/train detection, failed probe -> none` |
| Signatures survive (no server-side rebase) | `rebase: signature loss pushes nothing` (an SSH-signed branch; an unsigned rebase result is refused and nothing is pushed); `no server-side rebase anywhere (AC5)` |

**Owner-pid mutation check.** The operator flagged one defect in the original
plan: the lock recorded `acquire`'s own `$$`. To check the fix, the recorded pid
was mutated to `owner_pid=$$`. That mutation turned four lock cases red,
including the child-exits-then-second-acquire case. With the fix restored, all
22 cases pass.

**Measured while building it: `%G?` is blind to SSH signatures.** With
`gpg.ssh.allowedSignersFile` unset, `git log --format=%G?` prints `N` for an
SSH-signed commit. A guard built on `%G?` would therefore have read every signed
branch as unsigned and never fired. The script reads the commit object's
`gpgsig` header instead.

## VERIFIED — live, GitHub (2026-12-06, #1316)

Sandbox: `joshjhall/merge-queue-sandbox`, a throwaway public repo. Branch
protection on `main` required the status check `check` (an Actions job running
`sleep 30`) with `strict: true` ("require branches to be up to date").
Auto-merge and squash merges were allowed. All commits were SSH-signed. `gh`
was 2.106.0. Every command ran bare from B's checkout, and the output below is
verbatim.

### Run 1: the #1277 script as shipped (PRs #1 and #2)

Both PRs were green and `CLEAN`. Merging #1 made #2 read
`mergeStateStatus: BEHIND`, observed on the first poll.

```text
$ merge-queue.sh classify 2
platform=github
max_attempts=3
raw=OPEN/UNKNOWN/UNKNOWN
state=unknown
```

**Defect 1.** GitHub computes `mergeStateStatus` lazily, so the first read
after the base moved answered `UNKNOWN`. Three re-reads over the next ~9s all
answered `raw=OPEN/BEHIND/MERGEABLE state=behind`. `merge-step.md` sends
`unknown` to the dead-end, so a golem could stop on exactly the mechanical
event #1277 exists to absorb.

```text
$ merge-queue.sh native main
native=none
probe=ok
$ merge-queue.sh acquire 1316
lock=acquired
issue=1316
owner_pid=2972571
pid_source=claude-ancestor
$ merge-queue.sh rebase main
branch=pr-b
pre=418c1d7bf542961e56e9ee0ecf6c9796624adbf7
base_head=7ed408054713f1d95f8d64ca38b9b023e2a5f163
signed_before=yes
signed_after=yes
result=rebased
head=e5c8e7af97dd9f24ab02359da3d888c14fd7b06e
overlap=no
overlap_files=0
$ merge-queue.sh arm 2 --head e5c8e7af97dd9f24ab02359da3d888c14fd7b06e
armed=false
read_back=unreadable
attempts=2
```

**Defect 2.** The GitHub read-back asked
`gh pr view --json state,autoMergeRequest,isInMergeQueue`. gh has no
merge-queue field and fails with `Unknown JSON field: "isInMergeQueue"`, so
**every** GitHub arm read back `unreadable`. Auto-merge **was** armed: a direct
read showed `autoMergeRequest.enabledAt=2026-12-06T17:52:30Z`,
`mergeMethod=SQUASH`. `merge-step.md` treats `armed=false` as a fall-through to
the pinned merge, not a dead-end, so the damage was the lost signal rather than
a stop. The offline stub answered the invented field, which is why
`tests/validate-merge-queue.sh` passed.

```text
$ ci-wait.sh 2 --level 3 --expect-head e5c8e7af97dd9f24ab02359da3d888c14fd7b06e --repo joshjhall/merge-queue-sandbox
result=pass
verdict=continue
elapsed_min=0
extensions_used=0
ceiling_min=45
source=checks
head=e5c8e7af97dd9f24ab02359da3d888c14fd7b06e
$ merge-queue.sh classify 2
raw=MERGED/UNKNOWN/UNKNOWN
state=merged
$ merge-queue.sh release 1316
released=true
```

PR #2 ended `state=MERGED headRefOid=e5c8e7af97dd9f24ab02359da3d888c14fd7b06e`.
The head that merged is the head that was pinned and judged. Note that a
**merged** PR also reports `UNKNOWN`, which is why the fix below re-reads only
`OPEN` + `UNKNOWN`.

### Fixes (this PR)

- `classify_github` re-reads an `OPEN` + `UNKNOWN` answer up to
  `MERGE_QUEUE_UNKNOWN_POLLS` times (default 3), `MERGE_QUEUE_UNKNOWN_SLEEP`
  seconds apart (default 3), and prints `unknown_polls=`. Exhausted polls still
  answer `unknown`, never `behind`.
- `armed_github` reads back via GraphQL `PullRequest.isInMergeQueue` /
  `autoMergeRequest`, resolving owner/name the same way `cmd_native` does.
  Probed live against PR #2 first:
  `{"autoMergeRequest":{"enabledAt":"2026-12-06T17:52:30Z"},"isInMergeQueue":false,"state":"MERGED"}`.
- The test stub's `gh pr view` now **rejects any `--json` field** missing from
  gh 2.106's own list, the way real gh does. That is the guard whose absence
  hid defect 2.

Mutation check: reverting `armed_github` to the `gh pr view` read-back turns
`arm (GitHub): read-back + one re-arm` red, and removing the re-read loop turns
both classify cases red. With both fixes in place the suite is 35/35.

### Every other `gh --json` field, checked live once

The stub hid an invented field, so every `gh … --json` field list under
`plugins/` was run once against the real gh 2.106.0. The targets were read-only:
`joshjhall/librarian` PR #1321, its CI run, and issue #1316.

| Command | Fields | Result |
| ------- | ------ | ------ |
| `pr view` | `headRefName,state,mergeStateStatus,mergeable,headRefOid` | OK |
| `pr view` | `reviews,comments` / `files,reviewDecision,url` | OK |
| `repo view` | `nameWithOwner` | OK |
| `pr checks` | `bucket` (ci-wait.sh) | OK |
| `pr checks` | `name,state,conclusion,link` (ci-monitor-protocol.md) | **FAIL** `Unknown JSON field: "conclusion"` |
| `run list` | `workflowName,workflowDatabaseId,createdAt,status,conclusion` | OK |
| `run view` | `jobs` | OK |
| `issue view` | `number,title,state,labels` / `title,body,labels` / `blockedBy` | OK |
| `issue list` / `pr list` | `number,title,state,url` / `number,headRefName,body,title,state` | OK |

`gh pr checks` has `bucket` (`pass`/`fail`/`pending`/`skipping`/`cancel`) and no
`conclusion`. The ci-monitor recipe that collects failing checks for
`ci-fixer` therefore died before `jq` ran. It now reads
`--json name,state,bucket,link | jq '[.[] | select(.bucket == "fail")]'`. That
form was run live against PR #1321: it parsed, its buckets were `["pass"]`, and
it selected 0 checks.

### Run 2: the fixed script (PRs #3 and #4)

```text
$ merge-queue.sh classify 4
platform=github
max_attempts=3
raw=OPEN/BEHIND/MERGEABLE
unknown_polls=0
state=behind
$ merge-queue.sh native main
native=none
probe=ok
$ merge-queue.sh acquire 1316
lock=acquired
pid_source=claude-ancestor
$ merge-queue.sh rebase main
branch=pr-d
pre=e094ab8cd556384aedae95accb1dc005665e6bc4
base_head=f3ec44a19a85d76d4785703a9188c4d2064c2ffd
signed_before=yes
signed_after=yes
result=rebased
head=8e62fc9f6ae22b88ff266fb4f8af9be7e926bc0d
overlap=no
overlap_files=0
$ merge-queue.sh arm 4 --head 8e62fc9f6ae22b88ff266fb4f8af9be7e926bc0d
armed=true
mode=armed
attempts=2
$ ci-wait.sh 4 --level 3 --expect-head 8e62fc9f6ae22b88ff266fb4f8af9be7e926bc0d --repo joshjhall/merge-queue-sandbox
result=pass
verdict=continue
elapsed_min=0
extensions_used=0
ceiling_min=45
source=checks
head=8e62fc9f6ae22b88ff266fb4f8af9be7e926bc0d
$ merge-queue.sh classify 4
raw=MERGED/UNKNOWN/UNKNOWN
unknown_polls=0
state=merged
$ merge-queue.sh release 1316
released=true
```

PR #4 ended `state=MERGED headRefOid=8e62fc9f6ae22b88ff266fb4f8af9be7e926bc0d`.
That is the GitHub behind → merged path end to end, with no operator input.

`attempts=2` is the re-arm firing for real: the first `gh pr merge --auto`,
made seconds after the leased push, did not take, and the read-back caught it.
The script discards gh's stderr, so *why* the first arm missed was not
observed. This run did not hit the lazy `UNKNOWN` window
(`unknown_polls=0`), so that branch remains pinned offline only.

## VERIFIED — live, GitLab (2026-12-06, #1316)

Sandbox: `josh/merge-queue-sandbox` (project 67), private, on a self-hosted
GitLab 19.6.1 (free plan). Settings: `merge_method=ff`,
`only_allow_merge_if_pipeline_succeeds=true`, and a one-job `.gitlab-ci.yml`
(`sleep 30`). Commits were SSH-signed.

**Environment note, not a script defect.** In this devcontainer, `BASH_ENV`
re-prepends a credential-broker shim directory to `PATH` in every child bash.
So `PATH=/usr/bin:$PATH merge-queue.sh …` still reached a tokenless `glab` shim,
and the first `classify` died `exit=3` (`glab api merge_requests/2 failed`)
while `native` answered `native=none probe=failed`. Both are fail-loud and
fail-safe as designed. The runs below scrub it with
`env -u BASH_ENV PATH=/usr/bin:$PATH`.

MRs !1 and !2 were both green and `mergeable`. Merging !1 left !2 at
`need_rebase`.

```text
$ merge-queue.sh classify 2
platform=gitlab
max_attempts=3
raw=opened/need_rebase
state=behind
$ merge-queue.sh native main
native=none
probe=ok
$ merge-queue.sh acquire 1316
lock=acquired
pid_source=claude-ancestor
$ merge-queue.sh rebase main
branch=mr-b
pre=629f8550798e73d0b9611334fec9209c590418df
base_head=537dbdb28c57dbb7b388588c62cc80f9158f8c17
signed_before=yes
signed_after=yes
result=rebased
head=784a3e5121dcd2e145c3314ed96fc24bfc3247a9
overlap=no
overlap_files=0
$ merge-queue.sh arm 2 --head 784a3e5121dcd2e145c3314ed96fc24bfc3247a9
armed=true
mode=armed
attempts=1
$ merge-queue.sh classify 2
platform=gitlab
max_attempts=3
raw=merged/not_open
state=merged
$ merge-queue.sh release 1316
released=true
```

A direct read right after `arm` showed `merge_when_pipeline_succeeds=true`,
`detailed_merge_status=ci_still_running`, and pipeline `running`. !2 merged at
`sha=784a3e5121dcd2e145c3314ed96fc24bfc3247a9`, and `origin/main` fast-forwarded
to exactly that signed commit (`merge_commit_sha` null). So no server-side
rewrite touched the signatures.

**The silent re-arm.** The read-back worked, but the #1277 no-op **did not
reproduce** here: the first arm took (`attempts=1`). The re-arm path is
exercised live only on GitHub (run 2 above). On GitLab it is pinned offline
only.

**`ci-wait.sh` on GitLab.** `merge-step.md`'s "re-check, then wait" step tells
every platform to run `ci-wait.sh --expect-head`, but `ci-wait.sh` calls `gh`
only and has no GitLab path. This run therefore waited by polling `classify`
until `state=merged`. That is a gap in the GitLab merge step, and this PR does
not fix it.

## Native queue / train — none available, probes recorded live

- **GitHub merge queue.** It is only available on org-owned repositories, and
  the account here belongs to no org. The live probe against the sandbox's
  `main` answered `native=none probe=ok` in both runs. The read-back's `queued`
  branch now rides on GraphQL `isInMergeQueue`, which answered `false` live.
- **GitLab merge train.** This is a Premium feature, and the instance is on the
  free plan. The project JSON carries no `merge_trains_enabled` key at all.
  `native` answered `native=none probe=ok`.

So `native=github-merge-queue`, `native=gitlab-merge-train`, and `mode=queued`
remain verified offline only. A live run needs an org repo with a merge queue,
or a Premium GitLab project. Recipe: run `merge-queue.sh native main` there,
then `arm {pr} --head {head}`, and expect `mode=queued` (GitHub) or `armed`
(train).
