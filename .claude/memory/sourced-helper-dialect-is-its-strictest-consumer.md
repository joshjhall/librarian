---
name: sourced-helper-dialect-is-its-strictest-consumer
description: A sourced shell helper must parse in the strictest shell that sources it — bin/bounded-run.sh is sourced by the justfile under POSIX sh (dash), not only bash
type: feedback
metadata:
  node_type: memory
---

A sourced helper runs in the **caller's** shell, so its dialect is set by its
strictest consumer, not by its shebang or by "bash-3.2 clean".
`bin/bounded-run.sh` is sourced by the justfile's `lint` recipe, and the justfile
sets no `shell`, so on Debian/Ubuntu that is **dash**. A bash-only construct in
the function body — `10#N` arithmetic, `$SECONDS`, `[[ ]]`, arrays — breaks
`just lint` there, while every bash-run suite stays green. In #1508 `10#$cap`
passed the helper's own suite and was caught only by the pre-push
`validate-lint-gates.sh` `just lint` cases.

**Why:** the bash-3.2 portability gate and the helper's own tests all run bash,
so they cannot see a POSIX-sh-only failure. On macOS `sh` is bash in posix mode,
so the failure is Linux-only as well.

**How to apply:** before editing a sourced helper, grep for every `.`/`source` of
it, including `justfile`, and check which shell each consumer runs. Run the
change under `dash -c '. ./bin/<helper>; …'` too. `tests/validate-bounded-run.sh`
has a `test_runs_under_posix_sh` case for this helper. Related:
[[octal-month-date-arithmetic]], [[targeted-gates-miss-what-only-the-suite-checks]].
