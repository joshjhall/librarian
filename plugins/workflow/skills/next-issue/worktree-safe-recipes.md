# Worktree-Safe Recipes

On-demand companion for `next-issue/`, `ship-issue/`, and `golem/`: how to spell a
command so an isolated session accepts it. **Before adding or editing a `bash`
recipe in any of those three skills, load `worktree-recipe-authoring.md` too.**

It exists because the Claude Code Bash tool **refuses** a command it cannot
statically verify stays inside the worktree, once the session is
`EnterWorktree`-isolated. The refusal reads:

```text
This session is isolated in the worktree /…/.worktrees/issue-N, but this
command is too complex to verify that it stays inside the worktree.
```

A refused command is easy to miss: it looks like one stray denial line and the
run continues. That is the failure mode this file exists to prevent.

## Who is affected — isolation, not cwd

The trigger is the harness's **worktree-isolation state**, which
`EnterWorktree` sets. It is *not* keyed to the working directory.

| run shape | isolated? | affected |
| --- | --- | --- |
| `/workflow:golem`, Phase C onward | yes — Phase B calls `EnterWorktree` | **yes** |
| everything `/workflow:next-issue` runs inside that golem | yes — inherits the session | **yes** |
| everything `/workflow:ship-issue` runs when chained in-turn at L3–L4 | yes — same session | **yes** |
| detached tmux / container golem (`golem-launch.sh`) | no — cwd set by `tmux -c "$wt"` at launch | no |
| `/workflow:orchestrate` in the main checkout | no | no |
| `/workflow:golem` Phase A/B/D | no — run from the main checkout | no |

**This is the correction #815 made to #809.** #809 fixed `golem/SKILL.md` § Phase
C and recorded that it was "the only recipe that runs post-`EnterWorktree`". That
was false: Phase C *delegates* to `/workflow:next-issue`, which chains
`/workflow:ship-issue` in-turn, and all of it runs in the same isolated session.
The claim was asserted rather than measured — which is precisely why the row
above for the **detached** golem is stated with its mechanism (`tmux -c`), so the
next reader can check it instead of trusting it.

## What is refused — evaluability, not the presence of a `$`

Measured in an isolated session, deterministic across repeats:

| spelling | result |
| --- | --- |
| `echo hello` — pure literal | allowed |
| `/literal/path/script.sh --flag value` | allowed |
| `cycle=1; /literal/path/script.sh --arg "$cycle"` — inline-assigned | allowed |
| `echo "$HOME"` / `echo "$HOME/x.sh"` — unbraced `$HOME` | allowed |
| `echo "${HOME}"` — braced | **refused** |
| `echo "$PWD"`, `echo "$USER"`, `echo "$CLAUDE_PLUGIN_ROOT"` | **refused** |
| `${CLAUDE_PLUGIN_ROOT}/scripts/foo.sh` | **refused** |
| `X=$(cmd); echo "$X"` — command substitution anywhere | **refused** |
| `/literal/path/script.sh --arg "$UNSET_VAR"` | **refused** |
| `mkdir -p d && cat > d/f <<'EOF' … EOF` — compound + heredoc | **refused** |
| `bash tests/x.sh > /tmp/x.log 2>&1; echo $?` — interpreter, then `$?` | **refused** <!-- lint-allow-shared-tmp: measured spelling, not a recipe --> |
| `bash tests/x.sh; echo $?` / `bash tests/x.sh > l 2>&1 \|\| echo $?` | **refused** |
| `bash tests/x.sh > /tmp/x.log 2>&1` — alone, or `&& echo ok` | allowed <!-- lint-allow-shared-tmp: measured spelling, not a recipe --> |
| `tests/x.sh > /tmp/x.log 2>&1; echo $?` — no `bash` prefix | allowed <!-- lint-allow-shared-tmp: measured spelling, not a recipe --> |
| `python3 - <<'EOF' … EOF` — stdin heredoc, body names no git | allowed |
| `python3 - <<'EOF' … EOF` — body runs `git` | **refused** |
| `golem-work.sh register bash "git push (pre-push suite)"` | **refused** |
| `golem-work.sh register bash "pre-push suite"` | allowed |
| `golem-work.sh complete work-0-none` | **refused** |

The operative property is whether the harness can **statically evaluate** the
command. A value it can see (a literal, a variable assigned in the same command,
`$HOME`) is fine; a value it cannot (a subshell's output, an env var it does not
model, a braced expansion) is not.

> **This table is harness-internal behavior, not a contract.** It was measured,
> not read off a spec, and a Claude Code release may change it. Treat it as the
> reason the two patterns below are shaped as they are — and if a recipe is
> refused despite matching an "allowed" row, trust the refusal and re-measure.

### A second family — text that names git, or a string evaluator

The last five rows (measured for #1247, 2026-10-27) probe a refusal with a
different cause than evaluability: the harness refuses a command whose
**argument or fed body names a git operation**
(*"runs golem-work.sh with the text git push … cannot be shown not to be git"*,
*"feeds python text naming git"*), and one it reads as a **string evaluator** —
`complete` is bash's builtin (*"runs a string through complete"*). A heredoc
is not itself the trigger: `python3 - <<'EOF'` with a plain body is allowed,
and so is `cd .worktrees/issue-N && python3 - <<'EOF'`, while the `mkdir … && cat >
… <<'EOF'` row above stays refused on re-measure. So judge a heredoc by its
body and its whole command, not by the `<<`. Fix these by **renaming**, never by
obfuscating the word past the check: describe the work (`"pre-push suite"`)
rather than the command, and spell the verb `finish` — `background-work.md`
carries both rules for `golem-work.sh`. Note the installed copy can lag the
tree here: a `finish`-less install answers `unknown subcommand 'finish'`, so
re-measure against the copy you are actually running.

### Capturing a gate's exit code

The interpreter rows are the ones a golem hits first, because `CLAUDE.md`'s
capture-don't-pipe rule (#854) used to put a `bash` prefix on
`tests/run-all.sh > <log> 2>&1; echo $?`. The redirect is not the trigger — a `bash tests/x.sh`
call **followed by a `$?` read** is. Drop the prefix — `run-all.sh` is
executable, so

```bash
tests/run-all.sh > .claude/tmp/run.log 2>&1; echo $?
```

keeps the log and the exit code in an isolated session and outside one alike.
Run `mkdir -p .claude/tmp` first. A log in host `/tmp` is shared by every golem,
so you can read another run's verdict (#1426).

Not every gate is executable (14 of the 132 top-level `tests/*.sh` are mode
`100644` — check with `git ls-files -s`); a bare call to one exits `126`,
"Permission denied", having run nothing. For those, run
`bash tests/x.sh > .claude/tmp/x.log 2>&1` with **no** `$?` read and take the
verdict from the gate's own `Summary`/`FAIL` lines in the log. Never trust a
background task's exit code instead: it is the wrapper's, and reports `0` over
a gate that never ran.

`CLAUDE_PLUGIN_ROOT` additionally is **not exported into the Bash environment**
at all (`env | grep -c CLAUDE_PLUGIN_ROOT` → 0), so that spelling has two
independent reasons to fail.

## Pattern 1 — run the script bare, read its `key=value` output

**Use this whenever the recipe's purpose is to get values back.** It is the fix
for the worst shape in the corpus, `eval "$(script …)"`:

```bash
# worktree-safe-exempt: this is the ANTI-EXAMPLE the section exists to show
# WRONG inside a worktree — the command substitution is refused, `eval` of a
# refused substitution yields an EMPTY STRING, and the variable silently stays
# unset. No error surfaces; the run just proceeds on a default.
eval "$(${CLAUDE_PLUGIN_ROOT}/scripts/autonomy-resolve.sh level --chosen-level 3)"
```

Instead, run it with a literal path and **read** the output:

```bash
<skill-base-dir>/../../scripts/autonomy-resolve.sh level --chosen-level 3
```

It prints `key=value` lines (`autonomy_level=3`, `plan_gated=true`, …); take the
values from the output. This is the same division of labour `context-budget.sh`
already documents — the script owns the arithmetic, the model runtime performs
the action — and it is worktree-safe **by construction**, because no command
substitution remains to refuse.

Prefer this pattern over Pattern 2. Removing the `$(...)` requirement is more
robust than respelling a path, since it does not depend on the matrix above
staying true.

## Pattern 2 — substitute `<skill-base-dir>` with a literal

**Use this when the recipe genuinely needs a path to a bundled script.** Replace
`<skill-base-dir>` with the literal path from **this skill's own invocation
header** (`Base directory for this skill: …`), so the command contains only
literal text:

```bash
<skill-base-dir>/../../scripts/context-budget.sh check .
```

The invocation header is the only runtime-portable literal source: the install
root differs per host, so no path hardcoded in a file would be portable, and
`CLAUDE_PLUGIN_ROOT` is unavailable for the two reasons above.

`.` is safe as an argument — the isolated session's cwd is already the worktree,
and `context-budget.sh` normalizes a trailing `/.` before deriving its transcript
slug (#809).

> If a bundled script misbehaves under a literal `/opt/…` path but works from the
> repo copy, suspect a **stale install** before suspecting the script: an
> installed plugin can predate a fix in the tree.
