# Waiting on something: use a waiter, don't hand-roll a loop

Companion to `ship-issue` (#1433, part of #1246). Load it whenever you are about
to write `until …; do sleep N; done`, `while ! curl …`, or a `gh`/`glab`/`docker`
poll. Every hand-rolled loop got the same two things wrong. First, it read an
answer it **could not read** as "not ready yet": a CLI error, garbage output, a
missing field, or an auth refusal. Second, nothing bounded the wait. The waiters
below share one loop (`scripts/wait-loop.sh`), so they cannot get either wrong.

## Pick the waiter

| Waiting on | Waiter |
| --- | --- |
| PR / MR checks | `ci-wait.sh` (see `ci-monitor-protocol.md`) |
| The merge commit's pipelines (the deploy) | `wait-merged.sh` |
| Named containers to be healthy | `wait-container.sh` |
| A URL to answer an expected status | `wait-http.sh` |
| Anything else that a command can test | `wait-cmd.sh` |

Substitute `<skill-base-dir>` per `next-issue/worktree-safe-recipes.md` (#815),
run the recipe **bare**, and read its `key=value` lines. Never wrap it in
`eval "$(…)"`. Keep the single quotes when you substitute: an unquoted `&` in a
URL backgrounds the waiter, and `;` or `$(…)` in a value would run. Refuse a
value that itself contains a single quote.

```bash
<skill-base-dir>/../../scripts/wait-merged.sh --sha {merge_sha} --level {N}
<skill-base-dir>/../../scripts/wait-container.sh '{name}' --timeout 300
<skill-base-dir>/../../scripts/wait-http.sh '{url}' --status 200,204 --timeout 120
<skill-base-dir>/../../scripts/wait-cmd.sh --done 0 --pending 1 --timeout 60 --cmd '{prog}' '{arg}'
```

**Run every waiter as a `run_in_background` Bash task**, registered with
`golem-work.sh register monitor` before it and `finish` after
(`golem/background-work.md`). A foreground call is killed at 120 s by default and
600 s at most, before the waiter prints a verdict.

## The shared contract

| Exit | Meaning |
| --- | --- |
| `0` | done: every thing waited on passed |
| `1` | failed: a red run, an `unhealthy`/`exited` container, a `--fail-status` |
| `2` | usage error, including an empty value from a failed substitution |
| `3` | **tool error, never pending**: CLI non-zero, unparseable output, missing field, auth error, a probe hang (`LIBRARIAN_WAIT_PROBE_TIMEOUT`, default 30 s) |
| `8` | checkpoint, `wait-merged.sh` at L1–L2: ask the human whether to extend |
| `9` | still pending at the ceiling |

Exit 3 is never a green and never a reason to keep waiting. Report it.

The waiters bound the wait in one of two ways:

- **Ceiling.** `wait-merged.sh` is a CI wait, so `--level` and
  `ci-wait-timeout.sh` bound it, the same way they bound `ci-wait.sh`. The other
  three take `--timeout SECS` (default 300) and never checkpoint.
- **Polling.** `--interval SECS` sets the gap between polls.

Stdout carries `result`, `polls` and `detail`, plus the elapsed time and the
ceiling. Stderr gets one line per change of `detail`. **On GitLab,
`wait-merged.sh` prints `ci-wait-gitlab.sh`'s keys instead** (`pipelines` and
`head`, no `polls` or `detail`), and `LIBRARIAN_CI_WAIT_POLL_TIMEOUT` (default
60 s) bounds each call.

## Per waiter

- **`wait-merged.sh --sha SHA --level L [--workflow NAME]…`**: on GitHub, every
  Actions run on the sha, where a workflow's latest run that did work decides
  it (a skipped run never clears an earlier failure). If no run exists yet,
  or a named `--workflow` has none yet, the result is pending. On GitLab it
  `exec`s `ci-wait-gitlab.sh --sha`, so every pipeline for the sha counts.
  `--workflow` is a usage error there. **Name the deploy workflow when you know
  it**: a run that starts only after another finishes (`on: workflow_run`) does
  not exist yet when CI goes green, so an unnamed wait can pass before it. Give
  the file (`deploy.yml`), not the display name: `run-name` hides a workflow's
  name, and another workflow's `run-name` can spell it.
  An unnamed wait passes only once a `push` run has done work, and a named one
  once every named workflow has: a skipped run alone stays pending until the
  ceiling, so a deploy skipped on purpose ends as exit 9. **Limit:** a newer run
  replaces an older one of the same workflow, event and branch. If you dispatch
  one workflow twice on a sha (production, then staging), the second's success
  hides the first's failure. Check those runs yourself.
- **`wait-container.sh NAME… [--incus INSTANCE] [--allow-no-healthcheck]`**:
  `docker inspect`, or the same command through `incus exec`. "No such
  container" is pending, and so are `starting`, `created` and `restarting`.
  `unhealthy`, `exited`, `dead` and `paused` fail. A container with no
  healthcheck is exit 3 unless `--allow-no-healthcheck`, which then accepts
  `running`.
- **`wait-http.sh URL [--status CODES] [--fail-status CODES] [--request-timeout S]`**:
  any other status is pending, and so are refused, timed-out, empty and reset
  connections, including one dropped during the TLS handshake. Any other TLS error, a DNS
  error or a bad URL is exit 3, and so is a 401, 403 or 407 you did not list. Keep `--request-timeout`
  (default 10) below the probe bound.
- **`wait-cmd.sh --done CODES --pending CODES [--fail CODES] --cmd PROG ARG…`**:
  runs the argv directly, never through a shell, and refuses the common `sh -c`
  spelling (a nudge, not a security boundary: it runs any program you give it).
  Any exit code you did not map is exit 3.

Something none of these covers is a new waiter on `wait-loop.sh`, not a loop in
a skill body.
