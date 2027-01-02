#!/usr/bin/env bash
# PreToolUse Bash-guard hook for read-only review/analysis subagents (issue #448).
#
# #426 showed a nominally read-only reviewer subagent can run destructive shell
# (`rm -rf`) against the LIVE working tree and be technically compliant: the
# harness READONLY prompt banned file/VCS mutation but not destructive shell
# exec, and every review agent holds `Bash`. #426 shipped the belt (strengthened
# prose + a regression lint) and scope-locked the ONE origin agent
# (code-reviewer) at the tool level. This hook is the deferred remainder: it
# enforces the destructive-shell ban at the TOOL level for EVERY Bash-capable
# review/analysis subagent (checker, audit-*, the default orchestrate poll agent)
# that still holds unscoped `Bash` and is guarded only by prose.
#
# Mechanism: Claude Code fires PreToolUse before every Bash call, session-wide,
# and pipes the call's JSON on stdin. A plugin hook cannot be scoped to
# subagents-only at the matcher level, so this script does the branching. The
# stdin schema (verified empirically against the running CLI, 2.1.215, by
# capturing a live subagent Bash call) is:
#   { session_id, transcript_path, cwd, prompt_id, permission_mode, effort,
#     hook_event_name, tool_name, tool_input:{command}, tool_use_id,
#     agent_id, agent_type }
# where `agent_id` + `agent_type` are present ONLY for a subagent call — a
# main-session Bash call carries NO agent_id. That presence is the caller signal.
#
# GATING — TWO independent deny rules, evaluated against the SAME deny-set match.
#
# RULE A (#448) — SUBAGENT destructive shell. DENY iff ALL of:
#   1. Positive subagent: stdin `agent_id` (or camelCase `agentId`) is non-empty.
#   2. Destructive head: the command (normalized, split on ; && || | ( $( )
#      matches the deny-set — the file-removing/renaming/truncating tokens and
#      the working-tree-resetting git verbs (clean, reset-hard, checkout-dashdash)
#      plus `>`/`>>` redirection — lifted from the READONLY_POLL / READONLY /
#      checker.md prose constants.
#   3. Not scratch-confined: allow when the command stages a mktemp sandbox or the
#      destructive target resolves under /tmp, $TMPDIR, or /var/tmp (the
#      sandbox carve-out those same prose constants grant).
#      (#1912) The scratch path must also be spelled with plain characters: letters,
#      digits, `/`, `_`, `-`, `.` and `*`, after an optional `$TMPDIR` or mktemp
#      variable. Anything else can hide a `..` or a second word. The accepted cost is
#      that some harmless commands are denied too. A plain path on its own, as in
#      `rm /tmp/a`, always works. In a scratch path:
#        - any other character: `rm /tmp/{a,b}`, `> /tmp/$name.log`, `> /tmp/out.$$`,
#          `rm /tmp/a+b`, `rm /tmp/a~`, `> /tmp/$(date).log`;
#        - a `*` in a name that starts with a dot: `rm /tmp/.cache*`;
#        - an unquoted `$TMPDIR/f` or `$d/f` when the command mentions IFS anywhere,
#          even in `while IFS= read`; write `"$TMPDIR"/f`;
#        - a redirect into the mktemp variable (`> $d/f`). It was denied before #1912
#          and still is: only an operand may use it.
#      In the rest of an rm, mv, truncate or git clean:
#        - a flag, or a truncate size or reference, with a character other than
#          letters, digits and `/_.,%+:=-`: `truncate -s "0"`, `truncate -s $n`,
#          `mv --suffix=~`, `git clean --exclude=*.log`;
#        - `mv -tDIR` and `mv --target-directory=DIR` for any DIR; write `mv -t DIR`.
#          Any short mv flag with a `t` and more after it reads the same: `mv -S.txt`;
#        - a command substitution or a `(` after it: `rm /tmp/a $(cat list)`;
#        - a control character other than a newline or a tab anywhere in the command,
#          such as the carriage return of a CRLF line;
#        - an `&>` anywhere in the command that has an oddly spelled target, is quoted
#          (`grep '&>' f; rm /tmp/a`), or is followed by an argument, a comment or
#          another redirect: `rm /tmp/a &>/dev/null 2>&1`, where `&>/dev/null` alone
#          does the same and passes.
#        - an mv flag right after `-t` or `--target-directory`, or after a short flag
#          that ends in `t`: that word is the directory, as in `mv -t -x /tmp/a`.
#      (#1923) An unquoted `>` before a single digit writes a file with that name, so
#      `(( n > 1 ))`, `[[ a > 1 ]]` and a `> 1` in a comment or a heredoc are denied;
#      use `-gt`, or `$(( ))`.
#      (#1933) `$TMPDIR` and the mktemp variable are not trusted when the command also
#      sets or unsets that name, before or after the use, even in text that only looks
#      like it: `TMPDIR=/tmp/x; rm $TMPDIR/f`, `local d; d=$(mktemp -d); rm $d/f`,
#      `rm $d/f; unset d`, or a line `d=…` in a Python heredoc: use another name there.
#      Its own `NAME=$(mktemp …)` and `NAME=$NAME` are fine, but only as a whole word:
#      `echo "d=$d done"` and `echo "in d=$d"` are denied, since `d="$d /live"` and
#      `d=$d" /live"` look the same. So is a `d=$d` that ends at a closing backtick.
#      Write `echo "d: $d"`.
#      And for all of these, a write or an rm that ends right at a closing backtick, and a
#      redirect to a descriptor in a variable after a blank (`>& $fd`).
#      (#1945) `cp`, `install`, `ln`, `tee` and `dd` are checked too, but only for what
#      they write: the last operand, the value of `-t`, every operand of `tee` and
#      `install -d`, `of=` of `dd`. A source may be any path. Agents that may write
#      files (rule 4) are exempt. The target follows the rules for a scratch path
#      above, except that `"$d/x"`, `d="$(mktemp -d)"` and `f=$(mktemp)` also work, and
#      a comment after the command is not read. Refused though
#      harmless:
#        - a target in another variable, or relative to a scratch directory:
#          `cp a "$out"`, `cd /tmp/x && cp a .`, `ln -s /tmp/a`, and a second mktemp
#          variable, since only the first is known;
#        - a `$(`, a backtick, a `(` or a quoted `;`, `&` or `|` in any argument:
#          `cp "$(pwd)/a" /tmp/x`, `cp "a;b" /tmp/x`, `tee >(wc)`;
#        - an odd number of `"` or of `'`: `cp "it's" /tmp/x`; and a here-string or a redirect file with a
#          blank, `tee /tmp/x <<< "a b"`, `tee /tmp/x < "my file"`;
#        - a device, other than `/dev/null` for `cp`, `tee` and `dd`, `/dev/stdout` and
#          `/dev/stderr` for `tee` and `dd`, and `/dev/tty` for `tee`;
#        - `"$d/x"` or `"$TMPDIR/x"` when the command mentions IFS; write `"$d"/x`;
#        - a flag that is quoted or has a character other than letters, digits and
#          `/_.,%+:=-`: `cp -S~ a /tmp/x`, `install -m"$m" a /tmp/x`. A separate value,
#          as in `install -m "$m" a /tmp/x`, is fine;
#        - a comment after a quote or a blank with a backslash before it:
#          `cp a\"b /tmp/x # note`, or after a quoted ` #`: `cp "a #1" /tmp/x # note`;
#        - a target that ends in an escaped backslash, when another line follows;
#        - a redirect with no blank before it, `cp a /tmp/x>/dev/null`, and a line that
#          goes on after `2>&1 \`;
#        - text where one of the names starts a line or follows a separator: a
#          heredoc line `install the hook`, `grep "x|cp a b" f`. `ln -s` or `cp` with
#          nothing after it, as in `grep 'x|ln -s' f`, is fine, but not with a flag
#          that takes a value, as in `grep 'x|cp -t' f`.
#      (#1959) `sed -i` is checked the same way: every file it edits must be scratch, and
#      agents that may write files are exempt. Its script may hold any character. Also
#      refused: a single `cp` or `install` operand that bash can turn into several words
#      (`cp live{,.bak}`, `cp *.md`, `cp $a`, `cp "$@"`), and `git restore`, which
#      discards work like `git checkout --`, unless it has only `--staged`.
#      Refused though harmless:
#        - a `sed -i` file in another variable, or relative to a scratch directory:
#          `sed -i s/a/b/ "$s"`, `cd "$d" && sed -i s/a/b/ f`;
#        - a `$(` or a `(` in a `sed -i` outside quotes, a redirect with no blank before
#          it, and a backup suffix with a `/`;
#        - `xargs sed -i s/a/b/`, whose files are not in the command;
#        - text where `sed -i` starts a line or follows a separator, such as a heredoc
#          line `sed -i edits the file`. `grep 'x|sed -i' f` is fine;
#        - `git restore` inside a scratch repo, as for `git checkout --`, and
#          `git restore --staged` with a `;` or a ` #` in quotes, with a variable, a
#          brace or a `$(` (`git restore --staged "$f"`; after a `--` the first two are
#          fine), on a line that goes on, in a command that has a `-W` or `--worktree`
#          anywhere (`git restore --staged f; grep -W x f`), or at the end of a quoted
#          text: `grep 'x|git restore --staged' f`.
#   4. (#720) Not a WRITER subagent redirecting: a subagent whose agent_type is on
#      the Edit/Write allowlist is exempt from the REDIRECTION match, and from the
#      `cp`/`install`/`ln`/`tee`/`dd`/`sed -i` match (#1945, #1959), only. See
#      the carve-out near the end of this file for why it is that narrow and
#      allowlist-keyed; the deny-set verbs still apply to it in full.
#      (#1889) issue-filer and issue-writer are NOT exempt: they hold Write only
#      for their scratch files, which issue-text-guard.sh enforces.
#
# Two #720 corrections underpin Rule A, both narrowing FALSE POSITIVES rather
# than the deny set: (a) only an UNQUOTED `>` is a redirect — a `>` inside a
# quoted string, an escape, or an arithmetic expansion is neutralized before the
# redirect scan (see "Quoted-`>` neutralization"); (b) an agent holding
# Edit/Write is not "read-only review/analysis" and is neither denied its
# redirects nor told it is read-only. Together they addressed 296 denials
# measured across 110 agents in a single run, 90 of them against Edit/Write
# holders. The motivating harm was not the noise: an agent that cannot run its
# own read-only verification can report success on a file it never changed.
#
# RULE B (#662) — MAIN-SESSION destructive git aimed at ANOTHER tree's worktree.
# The main session (no agent_id) was historically an UNCONDITIONAL allow, on the
# reasoning that it is the human's own session and its worktree-teardown deletes
# must never be at risk. #662 showed that blanket exemption is too wide in one
# specific direction: an ORCHESTRATOR is the main session, it routinely runs
# `git -C <worktree> …` for status polling and rebase resolution, and a
# `git reset --hard` slipped into that routine destroyed a golem's uncommitted
# work. A golem worktree is BY DESIGN the densest concentration of uncommitted
# work in the topology — no reflog entry, no stash, no PR — so the blast radius
# there is strictly LARGER than the same command in the main checkout, while
# being the less-guarded of the two. DENY iff ALL of:
#   1. Main session: NO agent_id (a subagent is Rule A's business).
#   2. The deny-set match is one of the four GIT verbs (`git reset --hard`,
#      `git clean`, `git checkout --`, `git worktree remove --force`).
#      Deliberately NOT the whole deny-set:
#      `rm`/`mv`/`truncate`/redirection keep their unconditional main-session
#      allow, so `rm -rf .worktrees/issue-N` teardown still works and
#      worktree-rm.sh (which does its own dirty check) stays the owner of
#      deliberate teardown.
#
#      `git worktree remove --force` was added by #665, which #662 deferred
#      BECAUSE the verb is itself a teardown verb — the one shape that sits
#      against, rather than merely extending, the git-verbs-only scope decision.
#      DECISION: DENY, on two grounds.
#      (a) The objection does not hold. It was that denying would break the
#          sanctioned `scripts/worktree-rm.sh`, which runs `git worktree remove
#          --force` internally. It cannot: this is a PreToolUse hook on the BASH
#          TOOL, so it only ever sees the command string the model submits.
#          worktree-rm.sh is invoked as `bash .../worktree-rm.sh N`; the forced
#          remove inside it is a SUBPROCESS OF THE SCRIPT and never reaches this
#          hook. Verified by piping that exact payload in — allow, no output —
#          and pinned by test_worktree_rm_still_works. So the sanctioned path is
#          unaffected BY CONSTRUCTION, not by a carve-out that could rot.
#      (b) `--force` is precisely the case with something to lose. The PLAIN form
#          already refuses a dirty worktree, so an operator reaches for `--force`
#          exactly WHEN the tree is dirty — Rule B's stated rationale verbatim.
#      Corollary, and the reason the scope is `--force`-only: plain `git worktree
#      remove` stays ALLOWED. It has its own dirty-refusal and thus no
#      unrecoverable work to destroy; denying it would block a safe verb and push
#      operators toward the forced form, which is the opposite of the goal.
#      (#1922) Each git verb in the command is judged, whatever comes before it. The
#      last literal `cd` counts as its directory, even one from a subshell, so
#      `rm x; (cd <peer> && ls); git reset --hard` is denied; name the tree with `-C`.
#   3. CROSS-TREE into a linked worktree: the command's resolved TARGET tree is a
#      linked worktree (its git-dir != its git-common-dir) AND is not the calling
#      session's OWN tree. The second half is load-bearing, not a nicety — it is
#      what lets a golem reset ITS OWN worktree, and what keeps a bare-repo
#      worktree host's own work unblocked. A rule of merely "target is a
#      worktree" would break both.
#
# To DENY (either rule): exit 0 with the JSON permissionDecision:"deny" envelope
# + a reason the model can act on. Everything else exits 0 silently (allow).
#
# FAILURE MODE — fail-open for the session, fail-LOUD on parse trouble (operator
# decision, #448). On any parse failure (empty stdin, non-JSON, no agent_id
# resolvable) emit a loud stderr diagnostic then ALLOW. Rationale: fail-closed
# would, if the input shape ever regresses, deny the MAIN session's teardown rm —
# breaking the happy path for every session, the worse outcome. This guard is a
# SECOND layer behind #426's shipped prose+lint belt, so a *detectable* degraded-
# allow (loud on stderr, and validate-bash-guard.sh asserts the positive-block
# path so a permanent no-op fails CI) is tolerable where a false main-session
# block is not. Note the exit contract is INVERTED from the sibling golem-notify
# hook (which always exits 0 / never blocks) — this one must be able to deny.
#
# Rule B keeps that posture and inherits an extra class of it: every way the
# TARGET-TREE resolution can fail — no `cwd` in the payload, `git` not on PATH,
# the target not inside a git repo, a `rev-parse` that errors — ALLOWS, which is
# exactly the main session's historical behavior. Combined with Rule B's
# git-verbs-only scope, the #662 change can therefore only ever ADD a denial and
# can never remove one; that property is what makes it safe on a hook that fires
# before EVERY Bash call in the session. Rule B's resolution is also LAZY: it runs
# only after a destructive git verb has already matched (see _rule_b_check), so an
# ordinary main-session command pays no `git` cost at all.
#
# DETECTION SCOPE — a pragmatic tokenizer, NOT a shell parser or a sandbox. It is
# the second enforcement layer behind #426's shipped prose+lint belt, and it
# biases toward blocking with a clear reason (a false negative silently defeats a
# safety control; a false positive costs one denial the agent can react to by
# re-running under `mktemp -d`). It catches the common, non-adversarial shapes:
# separators (`;` `&&` `||` `&` `|` newline), pipes and subshells, quoted/escaped
# heads (`"rm"`/`\rm`), wrapper prefixes with their options (`env -i`/`sudo -u x`/`nice`/
# `time`/`exec`/`xargs -n1`/`timeout 5`), a leading redirect (`2>/dev/null rm x`, #1959),
# compound-command keywords (`if…then rm…fi`, `case`, `while…do`, brace groups),
# per-operand scratch checks, and full redirect-target scanning.
#
# ACCEPTED OUT-OF-SCOPE GAPS (documented, deliberately not covered — matching
# #426's literal-token prose; a real shell would be needed to close these, which
# is a non-goal for a defense-in-depth layer):
#   - command INDIRECTION: `b=rm; $b -rf x`, `$(which rm) -rf x`, `eval`.
#   - argument INDIRECTION: `xargs rm`, `find … -delete`, `find … -exec rm`.
#   - obfuscation/encoding: `base64 -d | sh`, char-by-char reconstruction.
#   - other commands that write a file (#1945, #1959): `perl -i`, `rsync`, `touch`,
#     `patch`, `tar`, `unzip`, `curl -o`, `sort -o`, `git apply`, the `w` command of a sed
#     script, and a script or interpreter that opens one. Also `git checkout .` and
#     `git checkout FILE` without `--`: the guard can't tell a file from a branch name.
#   - another wrapper (`stdbuf`, `setsid`, `ionice`, `doas`), a wrapper spelled as a path
#     (`/usr/bin/env`), a `timeout` whose duration holds a `$(`, and a leading `>&` or
#     `>|` with a file name after it, or `{fd}>f`.
#   - a `cp`, `install` or `ln` option in a variable or a brace expansion
#     (`o="-t live"; cp $o /tmp/a /tmp/b`) or spelled `$'-t'`, an `of=` of `dd` with a
#     quote or a backslash in or before it (`o"f="live`, `\of=live`), an abbreviated long
#     option with a separate value other than the target directory
#     (`cp a live --suff /tmp/x`), and a scratch path that is a symlink to a live one.
#   - a `sed` flag with a quote or a backslash in an odd place: `sed -"i"`, `sed \-i`,
#     `sed -n"i"`, `sed -i\.bak`, `sed -i' bak'`, `sed -i';'`, `sed $'-i'`. `"-i"`
#     and `-i'.bak'` are read. Also a flag in a variable or a brace expansion
#     (`o=-i; sed $o s/a/b/ live`, `sed {-i,s/a/b/} live`), and an `-i` after a `$(` whose
#     quotes are nested in other quotes (`sed "s/$(echo "a;b")/c/" -i live`), or after
#     unquoted backticks with a `;`, `&` or `|` in them (``sed s/`echo a;`/b/ -i live``).
#   - a `git restore --staged` option in a variable or a brace expansion after a `2>&1`
#     or a `&>` (`git restore --staged live 2>&1 {--worktree,live}`).
#   - a `cp`, `install`, `ln`, `tee` or `dd` with a ` #` inside `${…}`, which is read as a
#     comment (`cp ${x:- #} live`), a continued copy with a line that is itself one of
#     the five names, and a `-t` inside a quoted word with blanks
#     (`cp "x -t /tmp y" live`).
#   - non-standard binaries: `busybox rm`, `gsed -i`, `/usr/local/bin/rm`, `perl -e unlink`.
#   - statement-ORDER edge: the contrived reverse `d=src; rm -rf $d;
#     d=$(mktemp -d)` (delete a live var BEFORE its name is reassigned to a
#     scratch dir) — the natural `mktemp-then-delete` forms ARE covered. Since
#     #1933 this form is denied, because the command also assigns `d=src`.
#   - a scratch variable set in a way var_reassigned does not read: `eval`, a sourced
#     file, a nameref, arithmetic (`((d = 5))`), `exec {d}>f`, or a path added to the
#     mktemp assignment itself (`d=$(mktemp -d)/../../repo`), a name after a separator
#     that is quoted or in a substitution (`read -d ';' d`), or a name that bash builds
#     (`unset {TMPDIR,x}`, `unset $'TMPDIR'`).
#   - a command behind an assignment or a wrapper's `--option=value` with a quoted or
#     escaped blank in it: `FOO="a b" rm -rf x`, `FOO=a\ b rm -rf x`,
#     `sudo --prompt="a b" rm -rf x`. `sudo -p "a b" rm -rf x` is read.
#     Also a command in one word with the option: `env -S"rm x"`,
#     `env --split-string="rm x"`. `env -S "rm x"` is read.
# Rule B (#662) adds three of its own, same spirit:
#   - TARGETING forms other than `-C <path>` and a preceding `cd <path>`:
#     `git --git-dir=<wt>/.git --work-tree=<wt> reset --hard` in EITHER the
#     attached (`--git-dir=<p>`) or separated (`--git-dir <p>`) form, and `$GIT_DIR`
#     set in the environment. Both `--git-dir` forms are consumed as global options
#     by the subcommand scanner so the verb is still detected, but neither is
#     re-parsed as a target — only `-C`'s operand is captured. `-C` is what an
#     orchestrator actually types (it is the form the polling and rebase paths
#     use) and `cd` is the natural hand-typed alternative.
#   - an operand that is a VARIABLE or command substitution (`cd "$wt" && git
#     reset --hard`, `git -C "$wt" …`): the target is not knowable without
#     evaluating the shell, so it resolves to the payload `cwd` like a bare
#     command would. `~/…` is NOT in this class — it is expanded from $HOME
#     below, because leaving it unexpanded was a live silent bypass.
#   - `~user/...` (another user's home): expanding it needs a passwd lookup this
#     hook has no business doing, so it falls through to the fail-open path.
#     (REPEATED `-C a -C b` is NOT in this gap list — it is implemented, chaining
#     each relative operand onto the previous exactly as git's successive chdirs
#     do. It was briefly documented here as an accepted gap "that fails toward
#     allow"; that claim was FALSE and the review caught it — resolving only the
#     last operand points at `<cwd>/b` rather than `<cwd>/a/b`, so an unrelated
#     linked worktree at that path is denied by NAME, a wrong-deny rather than a
#     missed one. Kept as a note because "we simplified X and it is safe" is the
#     shape of comment worth distrusting.)
# #665 adds one more, from the fourth verb's different targeting shape:
#   - `git worktree remove` takes its target POSITIONALLY, not via `-C` — the
#     path names the tree being deleted, whereas `-C` only says where git runs.
#     So that arm scans operands for the first non-flag token instead of reusing
#     `_rule_b_target` ALONE — it JOINS the two, because git resolves a relative
#     operand against the `-C`/`cd` cwd (see the arm's own comment). A
#     `$var`/backtick operand is unresolvable: it falls back to the `-C`/`cd`/cwd
#     chain, i.e. fail-open, same as everywhere else.
#   - a worktree path whose basename starts with `-` (`git worktree remove
#     --force -mytree`) is read as a FLAG by the operand scanner, so the target
#     falls back to the `-C`/`cd`/cwd base. Accepted, not fixed: `-`-led
#     directory names are pathological, git itself needs `--` to accept one, and
#     the fallback lands on the fail-open side. Recorded here so it is a decision
#     rather than an oversight (#677 review). The `--`-separated spelling of the
#     same command IS handled — `--` is skipped as a flag and the path after it
#     resolves normally.
#   - a worktree path containing a SPACE (`git worktree remove --force "my wt"`)
#     splits on IFS like every other operand in this file, so the scanner takes
#     the first fragment (`my`) as the target; it resolves nowhere and the `-d`
#     check fail-opens. Accepted for the same reason the whole DETECTION SCOPE
#     section gives — this is a pragmatic tokenizer, not a shell parser, and
#     honoring quotes properly means implementing quote-aware word splitting for
#     every operand path here, not just this one. Called out explicitly (#677
#     review cycle 2) because a space in a path is far more ORDINARY than the
#     `-`-led case above, so its absence from this list would read as coverage.
#     Note the guard still denies a spaceless path that is merely QUOTED — the
#     quote-stripping covers that, and it is the common spelling.
#   - the operand scan is an unquoted `for … in $_wt_rest`, so it inherits this
#     file's existing word-splitting AND pathname expansion (no `set -f` is in
#     effect anywhere here; the same is true of the `for tok in $seg` scan that
#     predates it). A glob operand can therefore expand against whatever cwd the
#     hook happens to run in. Accepted rather than special-cased: `git worktree
#     remove` takes ONE worktree, a glob is not a spelling anyone uses for it,
#     and the expansion cannot silently target a DIFFERENT tree than the shell
#     would — the shell expands the same glob in the same cwd before git ever
#     runs, so the guard and the command see the same operand. Recorded because
#     this is a NEW use of that pattern driving a destructive verb's target
#     resolution, which is exactly the kind of inheritance worth stating.
# These are logged nowhere and pass silently BY DESIGN; the belt (#426 prose) and
# human PR review remain the backstop for them.
#
# PARTS (#1939). The functions live in six files next to this one. They are sourced
# below, and nothing else uses them:
#   bash-guard-scratch.sh   is the target of an rm, mv, truncate, git clean or redirect
#                           a scratch path?
#   bash-guard-redirect.sh  which `>` is a redirect, and what word does it write to?
#   bash-guard-copy.sh      what do cp, install, ln, tee and dd write?
#   bash-guard-worktree.sh  Rule B: does a git verb hit another tree's worktree?
#   bash-guard-prefix.sh    the redirect or wrapper options before the command word
#   bash-guard-sed.sh       which files does a `sed -i` edit?
# This file keeps what runs in order: reading the input, the redirect scan, the walk
# over the command's segments, and the verdict. A new command that writes a file gets
# its target check in bash-guard-copy.sh or a new part, and a new wrapper (`env`,
# `sudo`) goes in the walk, with its options in bash-guard-prefix.sh.
#
# A part that is missing, incomplete or does not load turns the guard OFF for that call, like the
# parse failures above, for the same reason. It names the file on stderr and in a
# `systemMessage`, which Claude Code shows to the user. That field carries no permission
# decision, so a command that needs approval still asks for it.
#
# jq is used when present; a pure-bash fallback still enforces when jq is absent
# (base macOS ships no jq), so the guard never silently weakens for lack of jq.
#
# Input  (stdin):  PreToolUse hook JSON (see schema above).
# Output (stdout): nothing (allow) OR the permissionDecision:"deny" JSON envelope, OR a
#                  systemMessage (allow) when a part is missing.
# Exit:            always 0 — the decision travels in the JSON, not the code.
# shellcheck disable=SC2034,SC2154  # variables shared with the sourced parts
set -uo pipefail

DIAG_TAG="librarian-bash-guard"

# --- Portable tool resolution (#443) ----------------------------------------
# Claude Code invokes PreToolUse hooks with a potentially minimal environment, so
# this hook historically hardcoded /usr/bin/<tool> to survive a stripped PATH.
# Those absolute paths are WRONG on macOS (core utils in /bin) and hard-crash the
# hook there. `_bin <tool>` honors PATH first (the `command -v` builtin needs no
# external binary), then falls back to scanning the standard bin dirs so it still
# resolves under a stripped PATH, then yields the bare name. The candidate list is
# bare DIRECTORIES, not /usr/bin/<tool> literals, so the #443 lint does not flag
# them. NOTE: the deny-set `case` patterns below (e.g. `rm | /bin/rm |
# /usr/bin/rm`) are match DATA — the absolute-path command forms this guard must
# DETECT in a scanned subagent command — NOT invocations, so they stay literal.
_BIN_CANDIDATE_DIRS="/usr/bin /bin /usr/local/bin /opt/homebrew/bin /sbin /usr/sbin"
_bin() {
    _br="$(command -v "$1" 2>/dev/null || true)"
    if [ -z "$_br" ]; then
        for _bd in $_BIN_CANDIDATE_DIRS; do
            [ -x "$_bd/$1" ] && {
                _br="$_bd/$1"
                break
            }
        done
    fi
    printf '%s' "${_br:-$1}"
}
CAT="$(_bin cat)"
SED="$(_bin sed)"
HEAD="$(_bin head)"
TR="$(_bin tr)"
AWK="$(_bin awk)"

# `_emit_deny_reason <reason>` writes the PreToolUse deny envelope (jq when
# present, a sanitized hand-roll otherwise) and exits 0 — the decision travels in
# the JSON, not the exit code. Shared by BOTH deny rules (#448's subagent rule and
# #662's main-session worktree rule) so the jq/no-jq emission logic lives once;
# the sibling worktree-guard.sh factors its `_emit_deny` the same way.
_emit_deny_reason() {
    _edr_reason="$1"
    if command -v jq >/dev/null 2>&1; then
        jq -cn --arg reason "$_edr_reason" \
            '{hookSpecificOutput: {hookEventName: "PreToolUse", permissionDecision: "deny", permissionDecisionReason: $reason}}' \
            2>/dev/null && exit 0
    fi
    # No jq: hand-roll the deny envelope. Sanitize the reason (drop backslashes and
    # control chars that can't be JSON-escaped without a real encoder, then escape
    # double quotes) so the output stays valid JSON.
    _edr_safe="$(printf '%s' "${_edr_reason//\\/}" | "$TR" -d '[:cntrl:]')"
    printf '{"hookSpecificOutput":{"hookEventName":"PreToolUse","permissionDecision":"deny","permissionDecisionReason":"%s"}}\n' \
        "${_edr_safe//\"/\\\"}"
    exit 0
}

# --- Read stdin -------------------------------------------------------------
payload="$("$CAT" 2>/dev/null || true)"
if [ -z "$payload" ]; then
    printf '%s: empty PreToolUse input; NOT enforcing (fail-open)\n' "$DIAG_TAG" >&2
    exit 0
fi

# --- Extract agent_id + command + cwd ---------------------------------------
# Prefer jq; fall back to a pure-bash extractor so the guard enforces without jq.
# `cwd` (the session's working directory) is read for Rule B (#662) only: it is
# both the fallback target tree for a command that names none, and the base a
# relative `git -C <path>` / `cd <path>` resolves against. Rule A ignores it, so
# an absent cwd costs Rule A nothing and merely fails Rule B open.
agent_id=""
agent_type=""
command_str=""
cwd=""
have_fields=0
if command -v jq >/dev/null 2>&1; then
    # `have_fields` gates on whether jq successfully PARSED the payload as JSON —
    # not on the presence of any particular field. Once the bytes parse, jq's
    # extraction of agent_id/command is authoritative and MORE robust than the sed
    # fallback, so we must not discard it and re-derive via the weaker scraper just
    # because some unrelated field is absent (#448 review). `jq empty` succeeds iff
    # the input is valid JSON.
    if printf '%s' "$payload" | jq empty >/dev/null 2>&1; then
        have_fields=1
        # `// empty` yields "" for absent/null. agentId is read as a defensive
        # alternate spelling (the verified field is snake_case agent_id).
        agent_id="$(printf '%s' "$payload" | jq -r '(.agent_id // .agentId) // empty' 2>/dev/null || true)"
        # agent_type (#720): same snake/camel alternates as agent_id. Read for
        # the writer-agent carve-out below; absent for a main-session call.
        agent_type="$(printf '%s' "$payload" | jq -r '(.agent_type // .agentType) // empty' 2>/dev/null || true)"
        command_str="$(printf '%s' "$payload" | jq -r '.tool_input.command // empty' 2>/dev/null || true)"
        cwd="$(printf '%s' "$payload" | jq -r '.cwd // empty' 2>/dev/null || true)"
        # A parsed payload with no command is not a Bash call we can evaluate —
        # nothing to enforce against, so allow (no destructive command present).
        if [ -z "$command_str" ]; then
            exit 0
        fi
    fi
fi

if [ "$have_fields" -eq 0 ]; then
    # jq absent or parse failed — hand-roll extraction. These are deliberately
    # simple string scrapes over the raw JSON: they can only ADD enforcement
    # (find an agent_id / command that jq would have found), never relax it, and
    # any miss lands in the fail-open+loud branch below.
    #
    # agent_id: capture the value after "agent_id"|"agentId" : "..." — a sed
    # regex tolerating whitespace around the colon. Empty if absent.
    agent_id="$(printf '%s' "$payload" |
        "$SED" -n 's/.*"agent_id"[[:space:]]*:[[:space:]]*"\([^"]*\)".*/\1/p' |
        "$HEAD" -n1)"
    if [ -z "$agent_id" ]; then
        agent_id="$(printf '%s' "$payload" |
            "$SED" -n 's/.*"agentId"[[:space:]]*:[[:space:]]*"\([^"]*\)".*/\1/p' |
            "$HEAD" -n1)"
    fi
    # agent_type (#720), both spellings — mirrors the agent_id scrape above. A
    # miss only costs the writer carve-out (the agent keeps today's stricter
    # enforcement), so this scrape can never relax the guard.
    agent_type="$(printf '%s' "$payload" |
        "$SED" -n 's/.*"agent_type"[[:space:]]*:[[:space:]]*"\([^"]*\)".*/\1/p' |
        "$HEAD" -n1)"
    if [ -z "$agent_type" ]; then
        agent_type="$(printf '%s' "$payload" |
            "$SED" -n 's/.*"agentType"[[:space:]]*:[[:space:]]*"\([^"]*\)".*/\1/p' |
            "$HEAD" -n1)"
    fi
    # command: value of "command":"..." inside tool_input. A command string may
    # contain escaped quotes; the scrape takes the shortest span to the first
    # unescaped closing quote, which is conservative — a truncated command can
    # only DROP trailing deny-tokens (fail toward allow), and the primary jq path
    # handles the exact bytes whenever jq is present.
    command_str="$(printf '%s' "$payload" |
        "$SED" -n 's/.*"command"[[:space:]]*:[[:space:]]*"\([^"]*\)".*/\1/p' |
        "$HEAD" -n1)"
    # cwd for Rule B (#662). Same shortest-span caveat as the scrape above; an
    # empty or truncated result only fails Rule B OPEN (allow), never closed.
    cwd="$(printf '%s' "$payload" |
        "$SED" -n 's/.*"cwd"[[:space:]]*:[[:space:]]*"\([^"]*\)".*/\1/p' |
        "$HEAD" -n1)"
    if [ -z "$command_str" ]; then
        printf '%s: could not parse PreToolUse input; NOT enforcing (fail-open)\n' "$DIAG_TAG" >&2
        exit 0
    fi
fi

# --- Load the parts (#1939) -------------------------------------------------
# Only now, so a call with no command to judge never warns. The directory comes
# from `%/*`, not `dirname`, which a stripped PATH may not have.
_cut=$'\002' # marks a cut in the walk below; a part also uses it
_parts_dir="${BASH_SOURCE[0]%/*}"
[ "$_parts_dir" != "${BASH_SOURCE[0]}" ] || _parts_dir="."
for _part in bash-guard-scratch.sh bash-guard-redirect.sh bash-guard-copy.sh bash-guard-worktree.sh \
    bash-guard-prefix.sh bash-guard-sed.sh; do
    _part_loaded="" # set by the last line of each part: an empty or cut-off file also sources cleanly
    # shellcheck source=/dev/null  # six files; each is linted on its own
    if [ -f "$_parts_dir/$_part" ] && [ -r "$_parts_dir/$_part" ] &&
        . "$_parts_dir/$_part" && [ -n "$_part_loaded" ]; then
        continue
    fi
    printf '%s: cannot load %s; NOT enforcing (fail-open)\n' "$DIAG_TAG" "$_parts_dir/$_part" >&2
    # Only a fixed name goes into the JSON, so it needs no escaping and no jq.
    printf '{"systemMessage":"%s: cannot load %s, so destructive shell commands are NOT being checked. Reinstall or update the workflow plugin."}\n' \
        "$DIAG_TAG" "$_part"
    exit 0
done

# --- Caller gate is DEFERRED (#662) -----------------------------------------
# This is where the main-session gate USED to short-circuit (`[ -z "$agent_id" ]
# && exit 0`). It cannot any more: Rule B denies a main-session destructive GIT
# verb aimed at another tree's linked worktree, so the main session must reach
# the deny-set scan. The gate now lives INSIDE that scan (#1922) — see
# _rule_b_check — which also means the ordering is a deliberate PERFORMANCE
# property, not an accident: an ordinary main-session command never matches a git
# deny-head, so it finishes the walk without ever forking `git`. Only an
# already-destructive command pays for the `rev-parse` calls Rule B needs.

# --- Deny-set detection -----------------------------------------------------
# Normalize in TWO steps so statement separators survive. A real newline inside
# tool_input.command is itself a statement separator, so translate newlines (and
# carriage returns) to a literal `;` FIRST, before collapsing the remaining
# control chars to spaces — otherwise a multi-line script would join two
# statements into one segment and hide a destructive second line (#448 review).
norm="$(printf '%s' "$command_str" |
    "$TR" '\n\r' ';;' |
    "$TR" '[:cntrl:]' ' ' |
    "$TR" -s ' ')"

# The ONLY sanctioned variable-target carve-out is deleting the very directory a
# `mktemp -d` was assigned to: `d=$(mktemp -d); ... "$d"`. `mktemp_var` holds that
# exact variable NAME so operand_ok can allow a reference to `$d`/`"$d"`/`${d}` and
# NOTHING else — an unrelated live variable like `$HOME/repo` must not piggyback on
# a stray mktemp (#448 review #2). Detection runs on a STATEMENT-level split (only
# `;`/`&&`/`||`/`&`/newline, NOT the finer `$(`/`|`/`(` command-level split) so the
# `VAR=$(mktemp -d)` assignment stays intact in one piece to match. mktemp_var is
# then set as each statement is walked below, so a `$d` use is excused only if its
# mktemp assignment already appeared EARLIER in statement order (#448 review #3).
# Starts empty; the `VAR=$(mktemp)-then-use` ordering is what the carve-out targets.
# Detect the name once, on a STATEMENT-level split (only `;`/`&&`/`||`/`&`/newline,
# NOT the finer `$(`/`|`/`(` command-level split used for head-matching) so a
# `VAR=$(mktemp -d)` assignment stays intact in one piece to match. Boundary-
# anchored so a longer `.*` prefix cannot shave leading chars off the name.
# ACCEPTED GAP (#448 review #3, documented out-of-scope): detection is not
# statement-ORDER-aware, so the contrived reverse form `d=src; rm -rf $d;
# d=$(mktemp -d)` (assign live, delete, THEN stage a scratch dir under the same
# name) is not caught — the natural forms `d=$(mktemp -d); rm -rf "$d"` are.
# `sed -E` (ERE), not the default BRE (#679): the `\|` alternation in `\(^\|…\)`
# is a GNU extension. Under BSD sed the substitution never fired, mktemp_var came
# back EMPTY, and the scratch-dir carve-out silently stopped recognizing its own
# subject — the guard then over-blocks a legitimate `rm -rf "$d"`. That direction
# is fail-safe, but it is still a macOS-only behaviour difference in a security
# hook. Verified to select the same names as the BRE on both sed flavors.
mktemp_var="$(printf '%s' "$norm" |
    "$TR" ';&|' '\n\n\n' |
    "$SED" -E -n 's/.*(^|[^A-Za-z0-9_])([A-Za-z_][A-Za-z0-9_]*)=[`$]{1}[({]*mktemp[[:space:]].*/\2/p' |
    "$HEAD" -n1)"

# Fold newlines to `;` (as $norm does) BEFORE neutralizing, so a multi-line
# command is one line to the char walk and awk's record-splitting cannot drop
# statements. Prefer awk; fall back to the bash walk when awk is unusable
# (missing, or it produced nothing for a non-empty input).
#
# `BASH_GUARD_FORCE_BASH=1` forces the fallback arm. It exists because the
# fallback is otherwise UNTESTABLE: `_bin` deliberately scans /usr/bin, /bin and
# friends when PATH lacks a tool, so the usual "run it under a stripped PATH"
# trick still resolves /usr/bin/awk and silently exercises the awk arm TWICE —
# a parity test written that way passes while comparing awk against itself.
# Mirrors the PATTERNS_FORCE_BASH knob the skill code tools use for the same
# reason.
#
# A carriage return becomes a byte that is not a separator: bash keeps it inside a
# word, so `>/dev/null<CR>x` must not read as `>/dev/null;x` (#1889).
_redir_src="$(printf '%s' "$command_str" | "$TR" '\n\r' ';\001')"
norm_redir=""
if [ "${BASH_GUARD_FORCE_BASH:-0}" != "1" ] && command -v "$AWK" >/dev/null 2>&1; then
    norm_redir="$(_neutralize_quoted_gt_awk "$_redir_src")"
fi
if [ -z "$norm_redir" ] && [ -n "$_redir_src" ]; then
    norm_redir="$(_neutralize_quoted_gt_bash "$_redir_src")"
fi

# Redirection to a NON-scratch path is destructive regardless of the command
# head (e.g. `echo x > tracked.py`). Check EVERY `>` target, not just the last:
# a command can pair an early destructive redirect with a trailing scratch one
# (`cmd 2> tracked.py > /tmp/log`) — inspecting only the final `>` would miss the
# first (#448 review). Split on `>` and test each following token.
#
# Scans `norm_redir` (#720), NOT `norm`: quoted `>`s have been neutralized there,
# so only a real redirect operator is visible.
#
redir_bad=1
case "$norm_redir" in
    *">"*)
        # `norm_redir`, not `norm` (#720) — the loop must walk the SAME
        # neutralized string the case above matched, or every quoted `>` comes
        # straight back as a redirect and the fix is a no-op.
        _rest="$norm_redir"
        while :; do
            case "$_rest" in
                *">"*) ;;
                *) break ;;
            esac
            # Drop everything through the next `>`, then a leading `>` (from `>>`)
            # and any whitespace, so `_tgt` is the redirect's actual file token.
            _rest="${_rest#*>}"
            _rest="${_rest#>}" # second `>` of `>>`
            # These write no file: `>/dev/null`, and `>&1` with a separator right after
            # it (#1889). Each is matched whole, up to a character that ends the word.
            # Only a space or a tab may come first: the trim below also drops a VT or an
            # FF, which bash keeps as part of the file name.
            case "${_rest#"${_rest%%[!$' \t']*}"}" in
                /dev/null | /dev/null[$' \t;|&)']*) continue ;;
                '&'[0-9][$';|&)']*) continue ;;
            esac
            _redir_word "$_rest"
            _rest="${_rest#"${_rest%%[![:space:]]*}"}" # trim leading spaces
            _tgt="${_rest%%[[:space:]]*}"              # token up to next whitespace
            _tgt="${_tgt#&}"                           # `>&2` fd-dup, not a file — strip &
            if [ -z "$_tgt" ]; then
                case "$_rest" in
                    '&'*) ;;
                    *) continue ;;
                esac
                # `>& word`: bash allows the blank, and a word that is not a file
                # descriptor is a file name (#1912).
                _redir_word "${_rest#&}"
                case "$_word" in
                    [0-9] | [0-9][0-9] | - | /dev/null) continue ;;
                esac
                _tgt="$_word"
            fi
            # `>&1` names a descriptor. After any other `>`, digits are a file (#1923).
            case "$_rest" in
                '&'[0-9]*)
                    case "$_tgt" in
                        [0-9]) [ "$_word" = "$_tgt" ] && continue ;;
                    esac
                    ;;
            esac
            { is_scratch "$_tgt" && scratch_chars_ok "$_word"; } || {
                redir_bad=0
                break
            }
        done
        ;;
esac

# The agents that may write files: see "Rule A writer-agent carve-out" below for why
# the list is what it is. 0 means yes, as everywhere in this file.
is_writer_agent=1
case "$agent_type" in
    agent-author | *:agent-author | \
        artifact-writer | *:artifact-writer | \
        ci-fixer | *:ci-fixer | \
        debugger | *:debugger | \
        issue-filer | *:issue-filer | \
        issue-writer | *:issue-writer | \
        rebase-agent | *:rebase-agent | \
        refactorer | *:refactorer | \
        skill-author | *:skill-author | \
        test-writer | *:test-writer)
        is_writer_agent=0
        ;;
esac

# The two issue agents hold Write only for the title and body files, and both read
# untrusted text, so they get no redirect exemption (#1889). They stay on the list
# above because that list mirrors the agents' frontmatter.
is_issue_agent=1
case "$agent_type" in
    issue-filer | *:issue-filer | issue-writer | *:issue-writer) is_issue_agent=0 ;;
esac

# A writer agent may redirect, and copy or link over a file; an issue agent may not.
may_write=1
[ "$is_writer_agent" -eq 0 ] && [ "$is_issue_agent" -ne 0 ] && may_write=0

# Split the normalized command into segments on shell separators so a deny-head
# after any of them is caught (e.g. a delete chained after `ls &&`, `sleep 1 &`,
# or a newline — already mapped to `;` above). Order matters: collapse the
# two-char operators `&&`/`||` to a break FIRST, then the single-char `&`/`|`, so
# the two-char forms are not shredded into stray single breaks (#448 review).
# bash-3.2 clean — translate every separator to a newline, then read the lines.
#
# A `$(`, a backtick or a `(` can sit in the middle of a word (`/tmp/$(echo a)/../x`),
# so a segment cut at one ends with \002 (#1912). The walk removes the mark before it
# reads the segment, and only operand_spelling_ok uses it. $norm has no control
# characters, so \002 cannot come from the command. Not \001, which bash 3.2 uses
# internally. `_cut` is set above, before the parts are loaded.
segments="$(printf '%s' "$norm" |
    "$SED" 's/&&/\n/g; s/||/\n/g; s/&/\n/g; s/;/\n/g; s/|/\n/g; s/\$(/'"$_cut"'\n/g; s/`/'"$_cut"'\n/g; s/(/'"$_cut"'\n/g; s/)/\n/g')"

# Rule B (#662) target-tree tracking, threaded through the SAME ordered segment
# walk that finds the deny-head — which is what makes it statement-ORDER-correct
# for free, with none of the separate-scan machinery `mktemp_var` needed. The
# segments are already in execution order, so a `cd` recorded here necessarily
# appeared BEFORE the git verb that later reads it. `cd_dir` holds the most recent
# literal `cd` operand; `matched_dir` freezes the target at the moment a git verb
# matches (`-C <path>` when present, else whatever `cd` was in effect).
#
# The main session never stops at a match (#1922): `rm`, `mv` and `truncate` are
# allowed there and skipped, and each git verb is judged where it stands.
cd_dir=""
matched_dir=""
matched=""
# For copy_ok (#1945): `copy_head` names the copy command that the segment before this
# one belongs to, `copy_prev` is that segment, and `copy_join` holds a copy command
# whose line ends in a backslash, until all of its lines are there. `copy_comment` is 1
# once a comment has ended the command.
copy_comment=0
copy_head=""
copy_prev=""
copy_join=""
# 1 when the last segment was only a redirect cut at its `&`: `>&2 rm x` (#1959).
redir_open=0
while IFS= read -r seg; do
    seg_cut=0
    path_assigned=0
    prefix_xargs=0
    case "$seg" in
        *"$_cut") seg_cut=1 seg="${seg%"$_cut"}" ;;
    esac
    # The segment is still read as a command of its own below, so this only adds denials.
    if [ -n "$copy_join" ]; then
        copy_join="${copy_join%\\}$seg"
        case "$copy_join" in
            *\\) ;;
            *)
                copy_ok "$copy_head" "$copy_join" || {
                    matched="$copy_head"
                    break
                }
                copy_join=""
                ;;
        esac
    elif [ -n "$copy_head" ]; then
        copy_tail_ok "$seg" || {
            matched="$copy_head"
            break
        }
    fi
    copy_prev="$seg"
    [ -n "$seg" ] || continue
    # Trim leading whitespace.
    seg="${seg#"${seg%%[![:space:]]*}"}"
    if [ "$redir_open" = "1" ]; then
        redir_open=0
        case "$seg" in
            [0-9]" "* | [0-9][0-9]" "* | "- "*) path_assigned=1 seg="${seg#* }" ;;
        esac
    fi
    # Strip leading `VAR=value ` assignments, redirects, and a leading `env`/`sudo` /
    # `command`/`timeout` wrapper with its options, so the real head is exposed. Each arm must
    # make progress (consume a token) or break, so a segment that is ONLY an
    # assignment / wrapper with no following command (`first` has no trailing
    # space) terminates the loop instead of spinning.
    while :; do
        first="${seg%% *}"
        # No space left -> `first` IS the whole segment; nothing follows to
        # expose as a head, so stop (covers a bare `d=$(mktemp` fragment).
        case "$seg" in
            *" "*) ;;
            *) break ;;
        esac
        prefix_redirect && continue
        case "$first" in
            */*)
                # `NAME=/path` is an assignment (#1923); `/bin/x` and `a/b=c` are paths.
                # With an odd number of quotes the value goes on past the blank, so the
                # next word is not a command.
                case "${first%%=*}" in
                    "$first" | */*) break ;;
                esac
                _quotes="${first//[!\"\']/}"
                [ $((${#_quotes} % 2)) -eq 0 ] || break
                path_assigned=1
                seg="${seg#* }"
                seg="${seg#"${seg%%[![:space:]]*}"}"
                ;;
            *=*)
                seg="${seg#* }"
                seg="${seg#"${seg%%[![:space:]]*}"}"
                ;;
            env | sudo | command | builtin | nice | nohup | time | exec | xargs | timeout)
                seg="${seg#* }"
                seg="${seg#"${seg%%[![:space:]]*}"}"
                [ "$first" != "xargs" ] || prefix_xargs=1
                prefix_options "$first"
                ;;
            # Bash compound-command reserved words that can PRECEDE a command in a
            # split segment (`if …; then rm …; fi` splits to a segment headed by
            # `then`). Strip them so the real deny-head is exposed — a common
            # cleanup idiom, not an adversarial trick (#448 review 3).
            if | then | elif | else | fi | for | while | until | do | done | \
                case | 'esac' | 'in' | '{' | '}' | '!')
                seg="${seg#* }"
                seg="${seg#"${seg%%[![:space:]]*}"}"
                ;;
            *) break ;;
        esac
    done
    case "$seg" in
        [\<\>] | [0-9][\<\>]) redir_open=1 ;;
    esac

    # Head token and the segment tail (for two-word git heads + target scan).
    head="${seg%% *}"
    # Strip shell quoting/escaping that a real shell resolves away before running
    # the binary, so `"rm"`, `'rm'`, and `\rm` (the classic alias-bypass idiom)
    # all normalize to `rm` before the exact-token case-match (#448 review).
    head="${head#\\}" # leading backslash-escape
    head="${head#\"}"
    head="${head%\"}" # surrounding double quotes
    head="${head#\'}"
    head="${head%\'}" # surrounding single quotes
    case "$head" in
        # Rule B (#662): record a literal `cd <dir>` so a later `git reset --hard`
        # in the same command resolves against it (`cd <wt> && git reset --hard`
        # must decide identically to `git -C <wt> reset --hard` — the two forms
        # are interchangeable to the operator, so a cwd-only check would miss the
        # realistic one). Only a LITERAL operand is honored: a `$var` / `$(…)`
        # operand cannot be resolved without evaluating the shell, so it is left
        # unset and the target falls back to the payload cwd (a documented gap
        # above, and one that fails toward allow). NOT a deny-head itself — the
        # walk continues to the real command.
        cd)
            # Not followed behind `NAME=/path`, a redirect or a wrapper's option: it never
            # was, and a new target could turn a denial into an allow.
            [ "$path_assigned" = "0" ] || continue
            _cdop="${seg#* }"
            _cdop="${_cdop%% *}"
            case "$_cdop" in
                '' | -*) ;;                 # `cd` alone, or an option: no literal target
                *'$'* | *'`'*) cd_dir="" ;; # unresolvable: fall back to payload cwd
                *)
                    _cdop="${_cdop#\"}"
                    _cdop="${_cdop%\"}"
                    _cdop="${_cdop#\'}"
                    _cdop="${_cdop%\'}"
                    cd_dir="$_cdop"
                    ;;
            esac
            ;;
        rm | /bin/rm | /usr/bin/rm) # lint-allow-path: deny-set match DATA, not an invocation
            [ -n "$agent_id" ] || continue
            target_ok "$seg" && continue
            matched="rm"
            break
            ;;
        mv | /bin/mv | /usr/bin/mv) # lint-allow-path: deny-set match DATA, not an invocation
            [ -n "$agent_id" ] || continue
            target_ok "$seg" && continue
            matched="mv"
            break
            ;;
        truncate | /bin/truncate | /usr/bin/truncate) # lint-allow-path: deny-set match DATA, not an invocation
            [ -n "$agent_id" ] || continue
            target_ok "$seg" && continue
            matched="truncate"
            break
            ;;
        cp | /bin/cp | /usr/bin/cp | install | /bin/install | /usr/bin/install | ln | /bin/ln | /usr/bin/ln | tee | /bin/tee | /usr/bin/tee | dd | /bin/dd | /usr/bin/dd) # lint-allow-path: deny-set match DATA, not an invocation
            [ -n "$agent_id" ] && [ "$may_write" -ne 0 ] || continue
            copy_head="${head##*/}"
            copy_comment=0
            # $norm has a `;` for the newline, or ends there; `\|` in a grep pattern does
            # not go on.
            case "$seg$_cut$norm" in
                *\\"$_cut"*"$seg;"* | *\\"$_cut"*"$seg")
                    copy_join="$seg"
                    continue
                    ;;
            esac
            copy_ok "$copy_head" "$seg" && continue
            matched="$copy_head"
            break
            ;;
        sed | /bin/sed | /usr/bin/sed) # lint-allow-path: deny-set match DATA, not an invocation
            [ -n "$agent_id" ] && [ "$may_write" -ne 0 ] || continue
            sed_ok "$seg" && continue
            matched="sed -i"
            break
            ;;
        git | /bin/git | /usr/bin/git) # lint-allow-path: deny-set match DATA, not an invocation
            rest="${seg#"$head"}"
            rest="${rest# }"
            # Skip git's global options so `sub` lands on the real subcommand:
            # `git -C src clean -fd` must still read as `clean` (#448 review 4).
            # `-C`/`-c`/`--git-dir`/`--work-tree`/`--namespace` (separated forms)
            # take a following argument; the `--opt=val` attached forms are single
            # tokens. Loop until the head is no longer a global option.
            # Rule B (#662): `git_C` captures a literal `-C <path>` operand as it
            # is skipped, so the same pass that finds the subcommand also learns
            # the target tree. Reset per segment — a `-C` belongs to ITS OWN git
            # invocation and must never leak into a later one.
            git_C=""
            git_C_bad=0 # set when any `-C` operand in THIS invocation is unresolvable
            while :; do
                sub="${rest%% *}"
                case "$rest" in *" "*) ;; *) break ;; esac
                case "$sub" in
                    -C | -c | --git-dir | --work-tree | --namespace)
                        rest="${rest#* }"
                        rest="${rest# }" # drop opt
                        _optval="${rest%% *}"
                        if [ "$sub" = "-C" ]; then
                            case "$_optval" in
                                # UNRESOLVABLE operand. It is not enough to skip
                                # it: git re-chdirs on EVERY `-C`, so a later
                                # `-C "$var"` fully re-targets the tree. Leaving a
                                # `git_C` accumulated from an earlier LITERAL
                                # operand would make the hook decide about a tree
                                # the command may never touch — wrong in BOTH
                                # directions (a false allow if the real target is
                                # a peer worktree, or a wrong-tree deny naming an
                                # uninvolved one). So POISON the whole invocation
                                # and fall back to the cwd-only fail-open path
                                # (#662 review cycle 3, dynamically repro'd).
                                '' | *'$'* | *'`'*) git_C_bad=1 ;;
                                *)
                                    _optval="${_optval#\"}"
                                    _optval="${_optval%\"}"
                                    _optval="${_optval#\'}"
                                    _optval="${_optval%\'}"
                                    # Expand `~` PER OPERAND, before it is folded
                                    # into the chain: once joined, a mid-chain
                                    # tilde becomes `a/~`, which matches neither
                                    # `~` nor `~/*` at the end and so is never
                                    # expanded — it lands on the nonexistent
                                    # `<cwd>/a/~` and fail-opens. A leading tilde
                                    # only worked by string-shape luck (#662
                                    # review cycle 3, dynamically repro'd). Like
                                    # real chdir, an expanded (absolute) `~`
                                    # RESETS the chain.
                                    # shellcheck disable=SC2088  # the quoted `~` is
                                    # a literal match PATTERN for the operand as
                                    # typed; the $HOME substitution on the right is
                                    # exactly what SC2088 asks for.
                                    case "$_optval" in
                                        "~") [ -n "${HOME:-}" ] && _optval="$HOME" ;;
                                        "~/"*) [ -n "${HOME:-}" ] && _optval="$HOME/${_optval#\~/}" ;;
                                    esac
                                    # CHAIN repeated `-C`, matching real git: each
                                    # `-C` is a chdir relative to the PREVIOUS one,
                                    # so `-C a -C b` targets `<cwd>/a/b`. Keeping
                                    # only the last operand would resolve `b`
                                    # against cwd instead — a DIFFERENT directory,
                                    # which is not merely a missed deny: if some
                                    # unrelated `<cwd>/b` happens to be a linked
                                    # worktree, the guard denies naming the WRONG
                                    # tree (dynamically repro'd, #662 review cycle
                                    # 2). An absolute operand resets the chain,
                                    # exactly as chdir does.
                                    case "$_optval" in
                                        /*) git_C="$_optval" ;;
                                        *) git_C="${git_C:+$git_C/}$_optval" ;;
                                    esac
                                    ;;
                            esac
                        fi
                        rest="${rest#* }"
                        rest="${rest# }"
                        ;; # drop its value
                    --*=* | -*)
                        rest="${rest#* }"
                        rest="${rest# }"
                        ;; # attached/boolean opt
                    *) break ;;
                esac
            done
            sub="${rest%% *}"
            # Rule B (#662): freeze this invocation's target tree alongside the
            # match — `-C` when it named one, else the `cd` in effect at this
            # point in statement order, else "" meaning "the payload cwd". Set on
            # the same line as `matched` so the two can never disagree about which
            # invocation they describe.
            case "$sub" in
                clean)
                    target_ok "$seg" && continue
                    matched="git clean"
                    matched_dir="$(_rule_b_target)"
                    ;;
                reset)
                    case " $rest " in
                        *" --hard"*)
                            matched="git reset --hard"
                            matched_dir="$(_rule_b_target)"
                            ;;
                    esac
                    ;;
                checkout)
                    # `$rest` is padded with a trailing space in the case word,
                    # so a trailing `--` becomes `-- ` and `*" -- "*` matches both
                    # `git checkout -- file` and a bare `git checkout --`.
                    case " $rest " in
                        *" -- "*)
                            matched="git checkout --"
                            matched_dir="$(_rule_b_target)"
                            ;;
                    esac
                    ;;
                restore)
                    # Discards uncommitted work, like `checkout --` (#1959). Rule A only.
                    # With `--staged` alone it changes the index and no file.
                    [ -n "$agent_id" ] || continue
                    # Neither a comment nor a quote may hide an option or stand for one. An
                    # open quote means that the text was cut inside one: refused.
                    _opts="${rest%% #*}"
                    ! copy_quote_open "$_opts" || _opts=""
                    _opts=" ${_opts//[\"\'\\]/} "
                    _opts="${_opts%% -- *} "
                    _staged=0
                    case "$_opts" in *" --staged "* | *" -S "*) _staged=1 ;; esac
                    # Bash may turn one of these into an option.
                    case "$_opts" in *[\$\{\`]*) _staged=0 ;; esac
                    # Cut at a `$(` or a backtick, or the line goes on.
                    case "$seg_cut$rest" in 1* | *\\) _staged=0 ;; esac
                    # The split also cuts at a `2>&1` and a `&>`, so the option may be in
                    # another segment: look for it in the whole command.
                    _worktree_re='[ ;]-(-w(o|or|ork|orkt[a-z]*)?([^[:alnum:]-]|$)|-no-s|[[:alpha:]]*W)'
                    [[ ${norm//[\"\'\\]/} =~ $_worktree_re ]] && _staged=0
                    [ "$_staged" = "0" ] || continue
                    matched="git restore"
                    ;;
                worktree)
                    # Rule B verb #4 (#665). `git worktree remove --force <wt>`
                    # destroys the whole worktree directory INCLUDING uncommitted
                    # work, against the identical target the other three verbs are
                    # denied for. Only the FORCED form is denied: plain `git
                    # worktree remove` refuses a dirty tree on its own, so it has
                    # nothing unrecoverable to destroy, and denying it would block
                    # a safe verb for no benefit.
                    #
                    # Target resolution differs from every other verb here and is
                    # the load-bearing part: `worktree remove` names its target
                    # POSITIONALLY, not via `-C`. Routing it through
                    # `_rule_b_target` alone would resolve to the caller's cwd —
                    # the MAIN checkout, which is a primary tree — so the rule
                    # would fail the linked-worktree test and ALLOW every time: a
                    # silent no-op that reads as a fix. So scan the operands for
                    # the positional path, and fall back to `_rule_b_target` only
                    # when there is none to find.
                    _wt_sub="${rest#* }"
                    _wt_sub="${_wt_sub%% *}"
                    [ "$_wt_sub" = "remove" ] || continue
                    # `--force`/`-f` anywhere in the operand list, including the
                    # doubled `-f -f` / `--force --force` form git demands when the
                    # tree also holds untracked files. One `-f` is enough to match;
                    # the doubled form is a superset, not a separate shape.
                    case " $rest " in
                        *" --force "* | *" -f "*) ;;
                        *) continue ;;
                    esac
                    # First non-flag token after `remove` is the worktree path.
                    # An unresolvable operand (`$var`/backtick) is left empty so
                    # the fallback runs and the command fail-opens, matching every
                    # other unresolvable-target gap in this hook.
                    _wt_path=""
                    _wt_rest="${rest#* }"     # drop `worktree`
                    _wt_rest="${_wt_rest#* }" # drop `remove`
                    for _wt_tok in $_wt_rest; do
                        case "$_wt_tok" in
                            -*) continue ;;         # a flag
                            *'$'* | *'`'*) break ;; # unresolvable: fail open
                            *)
                                _wt_tok="${_wt_tok#\"}"
                                _wt_tok="${_wt_tok%\"}"
                                _wt_tok="${_wt_tok#\'}"
                                _wt_tok="${_wt_tok%\'}"
                                _wt_path="$_wt_tok"
                                break
                                ;;
                        esac
                    done
                    matched="git worktree remove --force"
                    # COMBINE the positional path with the `-C`/`cd` context —
                    # never either one alone. git resolves a RELATIVE operand
                    # against its effective cwd, which `-C <dir>` and a preceding
                    # `cd <dir>` both move. Assigning `matched_dir="$_wt_path"`
                    # outright (the first version of this arm) made the caller
                    # gate later join the relative path onto the PAYLOAD cwd
                    # instead, computing a DIFFERENT directory than the command
                    # actually deletes — so `cd <peer-wt> && git worktree remove
                    # --force .` resolved to the main checkout, saw a primary
                    # tree, and ALLOWED the very deletion Rule B exists to stop
                    # (repro'd against a live fixture, #677 review cycle 1).
                    #
                    # Note this is NOT the documented fail-open direction: an
                    # unresolvable target declines to decide and allows, which is
                    # deliberate, whereas this computed a confidently WRONG
                    # target. Same class as #662's unexpanded-`~` bypass: a path
                    # must be fully expanded BEFORE it is scoped, and every
                    # spelling of one target must decide alike.
                    _wt_base="$(_rule_b_target)"
                    # shellcheck disable=SC2088  # the quoted `~` patterns below
                    # are literal match PATTERNS for the operand as typed, never
                    # expansions — expansion happens in the Rule B check, which is
                    # the single place that owns it.
                    case "$_wt_path" in
                        # No positional operand. NOT a real git usage — `git
                        # worktree remove` requires a <worktree> argument and
                        # exits with a usage error without one (verified), so
                        # there is no "remove the tree I am standing in" form.
                        # This is a defensive fallback for a degenerate or
                        # mis-scanned invocation (e.g. the `-`-led basename gap
                        # above): fall back to the `-C`/`cd` base rather than
                        # leaving the target unset.
                        '') matched_dir="$_wt_base" ;;
                        # Absolute: self-contained, the base is irrelevant —
                        # exactly as an absolute operand resets a `-C` chain. The
                        # `~` forms are passed through UNEXPANDED on purpose: the
                        # Rule B check expands them against $HOME right before the
                        # `-d` test, so expanding here too would be duplicate
                        # logic that could drift (#662 made the unexpanded-tilde
                        # bypass a live finding, so the expansion lives in exactly
                        # one place).
                        /* | '~' | '~/'*) matched_dir="$_wt_path" ;;
                        # Relative: join onto the base when there is one, else
                        # let the Rule B check resolve it against the payload cwd
                        # (correct when no `-C`/`cd` moved the effective cwd).
                        *) matched_dir="${_wt_base:+$_wt_base/}$_wt_path" ;;
                    esac
                    ;;
            esac
            # One site for every verb: a subagent's match ends the walk, and the
            # main session's is judged by Rule B, which returns to allow it.
            [ -n "$matched" ] || continue
            [ -z "$agent_id" ] || break
            _rule_b_check
            matched=""
            ;;
    esac
done <<EOF
$segments
EOF
# The command ended in a backslash.
if [ -n "$copy_join" ] && [ -z "$matched" ]; then
    seg_cut=0
    copy_ok "$copy_head" "${copy_join%\\}" || matched="$copy_head"
fi

# The main session has only Rule B, and the walk has already applied it.
[ -n "$agent_id" ] || exit 0

# Redirection to a non-scratch target is its own deny reason (redir_bad=0 means
# the scan above found at least one `>` target outside a scratch root).
if [ -z "$matched" ] && [ "$redir_bad" = "0" ]; then
    matched="output redirection to a tracked path"
fi

if [ -z "$matched" ]; then
    exit 0
fi

# --- Rule A writer-agent carve-out (#720) -----------------------------------
# Rule A's deny message asserts the caller is a "read-only review/analysis
# subagent". For a subagent whose tool grant includes Edit/Write that claim is
# simply false — and it was not merely cosmetic: of the 296 denials #720
# measured in one run, 90 hit agents holding Edit/Write. Writing files IS their
# job, so denying their redirects blocks sanctioned work and (worse) blocks the
# read-only commands they use to VERIFY that work, which is how #720's
# downstream agent came to report success on a file it never changed.
#
# Deliberately narrow, because this is the one half of #720 that RELAXES a
# security control:
#
#   1. WRITING ONLY. A writer agent is exempt from the redirect deny
#      (`>`/`>>` to a tracked path), from the copy and link deny (#1945), and from
#      NOTHING else. It stays fully subject to
#      the destructive deny-set — rm / mv / truncate / git clean / git reset
#      --hard / git checkout --. "May edit files" is not "may delete the working
#      tree", and #426's origin case was precisely a review agent running
#      `rm -rf` against the live checkout.
#   2. NAME ALLOWLIST, not a self-asserted capability. The exemption keys off a
#      fixed list of agent types this marketplace ships whose frontmatter grants
#      Edit or Write, NOT off a payload field claiming its own privilege. An
#      unknown or absent agent_type keeps today's full enforcement, so this can
#      only ever narrow the deny set for agents the repo itself defines and can
#      never open a hole for an unrecognized caller. Keep in sync with the
#      `tools:` frontmatter of plugins/*/agents/*.md — validate-bash-guard.sh
#      pins the list against those files so drift fails CI rather than silently
#      exempting the wrong agent (or silently dropping a real one).
#
# The `*:name` matches tolerate the plugin-namespaced spelling (`workflow:
# ci-fixer`) as well as a bare one, since the payload's exact form is the
# harness's choice and both are in use across agentType call sites.
# The list itself is above the segment walk, which needs it too (#1945).
if [ "$may_write" -eq 0 ] &&
    [ "$matched" = "output redirection to a tracked path" ]; then
    exit 0
fi

# --- Deny (Rule A: subagent) ------------------------------------------------
# The wording splits on the carve-out above: only an agent NOT on the writer
# allowlist is described as read-only, so the message can no longer assert a role
# the caller demonstrably does not have (#720).
if [ "$is_issue_agent" -eq 0 ]; then
    reason="Blocked destructive shell (\`$matched\`) in subagent ${agent_id} (${agent_type}): this agent must not change the working tree from Bash (#426/#1889). Write the issue title and body with the Write tool, inside your \`.claude/tmp/issue-text.*\` directory. Redirecting to \`/dev/null\` or under \`/tmp\` is allowed."
elif [ "$is_writer_agent" -eq 0 ]; then
    reason="Blocked destructive shell (\`$matched\`) in subagent ${agent_id} (${agent_type}): this agent may write files, but it must not delete or mutate the live working tree (#426/#448/#720). Editing files via Edit/Write, and redirecting output to a tracked path, are both allowed. If you must remove or reset something, do it inside a fresh \`mktemp -d\` sandbox, never against the checkout."
else
    reason="Blocked destructive shell (\`$matched\`) in read-only review/analysis subagent ${agent_id}: this agent must not delete or mutate the live working tree (#426/#448). If you must reproduce something, do it inside a fresh \`mktemp -d\` sandbox, never against the checkout."
fi
_emit_deny_reason "$reason"
