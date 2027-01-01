#!/usr/bin/env bash
# Run the plugin tools' pytest unit tests (#1409) via the first usable runner.
#
# Runner order:
#   1. uv run --no-project --with-requirements tests/requirements.txt
#      (the pinned path; PROBED first, bounded, so an offline host with a cold
#      uv cache degrades to the next runner instead of hanging or hard-failing)
#   2. python3 >= 3.11 with pytest importable (unpinned; a host convenience)
#   3. none -> exit 77, the reserved "did not run" sentinel
#
# Exit codes: pytest's own (0 pass; 1 failures; 2-4 usage/internal; 5 NO TESTS
# COLLECTED), or 77 when no runner resolved. A caller must treat 5 as a FAILURE:
# an empty collection is the vacuous-green shape (#538/#571).
# tests/validate-pytest.sh does, and owns the CI "a skip is red" rule.
#
# Environment:
#   PYTEST_TEST_DIR      test dir (default tests/python) — for the gate's own
#                        negative fixtures
#   PYTEST_COVERAGE_XML  also write Cobertura coverage of plugins/ to this path.
#                        Needs pytest-cov: the uv path has it pinned; the python3
#                        fallback must have it importable, or it is not used.
#   UV_PROBE_TIMEOUT     bound on the uv probe, seconds (default 60)
#   LIBRARIAN_PYTEST_REQUIRED=1
#                        no runner is a FAILURE (exit 1), not a 77 skip. CI sets
#                        it: a skip there is the inert-gate shape (#538/#571).
#
# Extra arguments are passed through to pytest. bash-3.2 / BSD clean.

set -euo pipefail
# bash 3.2: without this, a failed `command x || ...` ends the script (#1950).
[ "${BASH_VERSINFO[0]}" -ge 5 ] || command() { if [[ " cd echo printf read " == *" ${1-} "* ]]; then builtin "$@"; else (builtin command "$@"); fi; }

BIN_DIR="$(cd "$(command dirname "${BASH_SOURCE[0]}")" && pwd)"
REPO_ROOT="$(command dirname "$BIN_DIR")"

# shellcheck source=bin/bounded-run.sh
source "$BIN_DIR/bounded-run.sh"

REQUIREMENTS="$REPO_ROOT/tests/requirements.txt"
TEST_DIR="${PYTEST_TEST_DIR:-$REPO_ROOT/tests/python}"
UV_PROBE_TIMEOUT="${UV_PROBE_TIMEOUT:-60}"
COVERAGE_XML="${PYTEST_COVERAGE_XML:-}"

# Importing tools would otherwise drop __pycache__/ beside them in plugins/.
export PYTHONDONTWRITEBYTECODE=1

modules="pytest"
[ -z "$COVERAGE_XML" ] || modules="pytest, pytest_cov"

UV_RUN=(uv run --no-project --python '>=3.11' --with-requirements "$REQUIREMENTS" python)

# uv_note — why the uv runner was not used, for the no-runner message.
uv_note="uv not on PATH"
probe_uv() {
    command -v uv >/dev/null 2>&1 || return 1
    if bounded_run "$UV_PROBE_TIMEOUT" "${UV_RUN[@]}" -c "import $modules" >/dev/null 2>&1; then
        return 0
    fi
    uv_note="uv present, but its probe failed or exceeded UV_PROBE_TIMEOUT=${UV_PROBE_TIMEOUT}s (offline? cold cache?)"
    return 1
}

probe_python3() {
    command -v python3 >/dev/null 2>&1 || return 1
    # Version check and import as SEPARATE statements: `sys.exit(cond); import x`
    # on one line exits before the import ever runs, so it never tested pytest.
    python3 -c "import sys
if sys.version_info < (3, 11):
    sys.exit(1)
import $modules" >/dev/null 2>&1
}

if probe_uv; then
    runner=("${UV_RUN[@]}")
    command printf 'Runner: uv run --with-requirements tests/requirements.txt (pinned)\n' >&2
elif probe_python3; then
    runner=(python3)
    command printf 'Runner: python3 with an importable pytest (UNPINNED — install uv for the pinned run)\n' >&2
else
    command printf 'run-pytest: no runner — install uv (pinned path) or pytest under python3>=3.11 (needs: %s)\n' \
        "$modules" >&2
    command printf 'run-pytest: uv: %s\n' "$uv_note" >&2
    if [ "${LIBRARIAN_PYTEST_REQUIRED:-}" = "1" ]; then
        command printf 'run-pytest: LIBRARIAN_PYTEST_REQUIRED=1 — a skip here is a FAILURE\n' >&2
        exit 1
    fi
    exit 77
fi

args=(-m pytest "$TEST_DIR" -p no:cacheprovider -q)
if [ -n "$COVERAGE_XML" ]; then
    args+=(--cov="$REPO_ROOT/plugins" --cov-report="xml:$COVERAGE_XML" --cov-report=term)
fi

rc=0
(cd "$REPO_ROOT" && "${runner[@]}" "${args[@]}" "$@") || rc=$?
if [ "$rc" -eq 5 ]; then
    command printf 'run-pytest: NO TESTS COLLECTED under %s — that is a failure, not a pass\n' \
        "$TEST_DIR" >&2
fi
exit "$rc"
