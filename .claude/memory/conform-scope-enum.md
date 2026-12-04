---
name: conform-scope-enum
description: "Commit scope is enum-restricted by .conform.yaml — pick the scope of the files changed, never a process scope like review"
type: feedback
metadata:
  node_type: memory
  originSessionId: 2afd10d9-8b06-465b-8d18-950c1bc9ec98
---

This repo's `conform` commit-msg hook enforces a **fixed scope enum** (read it
from `.conform.yaml` `scopes:` — plugin names plus repo subsystems). Process
words like `review` are NOT in it.

**Why:** `ship-issue` used to tell golems to commit review fixes as
`fix(review): …`, which the hook rejected and stalled the ship (#1243). The
skill templates now say `fix({scope}): …`, resolved per
`ship-issue/execute-protocol.md` § *Resolving `{scope}`*, and
`tests/lint-commit-scope-templates.sh` fails any workflow template that
reintroduces a literal scope.

**How to apply:** for any commit here, use the scope of the files actually
changed (`fix(workflow): …` for `plugins/workflow/**`, `fix(tests): …` for
`tests/**`), never the scope of what prompted the commit. See
[[flaky-golem-gate-watch-test]].
