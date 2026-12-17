---
name: python-tools-get-pytest-unit-tests
description: "A shipped Python tool with no bash twin gets function-level pytest tests (pytest is a dev dependency, run via uv); shell suites test only its CLI contract. patterns.py ports stay under the shell parity gate"
type: feedback
metadata:
  node_type: memory
  originSessionId: 9ac9652d-0e7d-46b3-8885-8321437918d8
  modified: 2026-12-17T05:20:33.825Z
---

Operator directive, 2026-12-16, tracked as epic #1408 (harness: #1409).

- **Dev-tool dependencies are fine; production stays dependency-free.** The
  no-dependency rule protects code that ships under `plugins/` and runs on a
  stock Mac. A test harness runs only on dev hosts and CI, so pytest is a dev
  tool like the pinned ruff, shellcheck and rumdl. Nothing under `plugins/` may
  import it.

- **pytest via uv, not stdlib `unittest`.** This follows our own
  `repo-baseline` Python slice: pytest pinned in `tests/requirements.txt`, run
  with no venv via `uv run --no-project --with-requirements …`. Librarian hands
  that standard to other repos, so it must follow it too.

- **Two kinds of Python, two harnesses:**

  - `patterns.py` **ports** stay under `tests/validate-python-ports.sh`. Their
    contract is the CLI TSV, shared byte-for-byte with the `patterns.sh` bash
    fallback that base macOS runs. Shell is the right harness there.

  - **Every other Python tool** (no bash twin) gets
    `tests/python/test_<stem>.py` with function-level cases. Its shell suite
    keeps only the CLI contract (arguments, exit codes, output format) plus one
    end-to-end path.

**Why:** I first argued for stdlib `unittest` to avoid a dependency, and the
operator corrected me: that rule is for production code, not dev tooling. Testing
library logic only through the CLI from shell gives coarse failures and few edge
cases, since each one costs a process spawn. It also produced coverage numbers
with no assertions behind them (`tests/python-corpus/` asserts nothing by
design). The operator wanted the pattern applied *going forward*, so that no new
code adds to the refactor debt.

**How to apply:** when adding or substantially changing a non-port Python tool,
write its pytest module in the same PR, and don't grow a function-level shell
suite for it. Until #1409 lands the harness and its ratchet gate, run the module
in the PR with the pinned `uv run … python -m pytest` command and paste the
result, since no gate runs it yet. Never grandfather a *new* tool into the
baseline: that is the debt this directive exists to stop. Read
[[parity-proves-agreement-not-correctness]] before trusting the port gate alone.
