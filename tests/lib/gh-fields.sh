# shellcheck shell=bash
# gh-fields.sh — the fixture field check for the waiters' gh PATH stub (#1433).
# Sourced by the stub in tests/lib/waiters-sandbox.sh, never executed. The gh
# twin of glab-fields.sh.
#
# A stub that serves a field real GitHub never returns lets the code under test
# read it, pass offline, and fail on the first live run (the #1316 lesson).
# `gh api` without --jq has no field selection to refuse an unknown field, so
# the FIXTURE is what must be checked — against tests/lib/gh-api-fields.tsv,
# the allowlist measured live.

# gh_field_check FIELDS SRC — print the keys of the JSON in SRC that FIELDS does
# not list: top-level keys against the `runs` row (GitHub's `error` body is
# valid at the top level too), and each object in `workflow_runs` against the
# `run` row. Prints nothing when every key is real, and nothing for a non-JSON
# SRC (a garbage fixture, served as-is). A missing key is fine. Returns non-zero
# when the check itself cannot run — the caller must treat that as a refusal,
# never as a clean serve.
gh_field_check() {
    python3 -I - "$1" "$2" <<'PY'
import json, sys
fields, src = sys.argv[1:]
rows = {}
for line in open(fields, encoding="utf-8"):
    if line.strip() and not line.startswith("#"):
        k, _, keys = line.rstrip("\n").partition("\t")
        rows[k] = set(keys.split())
try:
    doc = json.loads(open(src, "rb").read())
except ValueError:
    sys.exit(0)  # not JSON: a garbage fixture, served as-is
bad = set()
if isinstance(doc, dict):
    bad |= set(doc) - (rows["runs"] | rows["error"])
    runs = doc.get("workflow_runs")
    if isinstance(runs, list):
        for run in runs:
            if isinstance(run, dict):
                bad |= set(run) - rows["run"]
print(" ".join(sorted(bad)))
PY
}
