# shellcheck shell=bash
# glab-fields.sh — the fixture field check shared by every glab PATH stub
# (#1324, #1479). Sourced by the stub scripts, never executed.
#
# A stub that serves a field real GitLab never returns lets the code under test
# read it, pass offline, and fail on the first live run (the #1316 lesson).
# `glab api` has no `--json` selection to refuse an unknown field, so the
# FIXTURE is what must be checked — against tests/lib/glab-api-fields.tsv, the
# allowlist measured live. One copy here so the stubs cannot drift apart.

# glab_field_kind ENDPOINT — the allowlist row an `glab api` endpoint answers
# with, or `-` for an endpoint with no row (whose JSON is then refused, so a new
# endpoint forces a measurement). A query string is ignored. A `case` `*` also
# matches `/`, so every MR sub-resource that was not measured is caught
# by its own arm BEFORE the bare-MR one — `merge_requests/7/approvals` is a new
# endpoint, not an MR.
glab_field_kind() {
    local path="${1%%\?*}"
    # `:id`, a numeric id and a url-encoded path are all one segment.
    case "$path" in
        projects/?*) path="${path#projects/}" ;;
        *)
            printf '%s' -
            return 0
            ;;
    esac
    case "$path" in
        */*) path="${path#*/}" ;;
        *) path="" ;;
    esac
    case "$path" in
        merge_requests/*/pipelines) printf 'mr_pipelines' ;;
        # The merge PUT answers with the merge request itself.
        merge_requests/*/merge) printf 'mr' ;;
        merge_requests/*/versions) printf 'mr_versions' ;;
        merge_requests/*/versions/*/*) printf '%s' - ;;
        merge_requests/*/versions/*) printf 'mr_version' ;;
        merge_requests/*/merge_ref) printf 'merge_ref' ;;
        merge_requests/*/closes_issues) printf 'issues' ;;
        merge_requests/*/*) printf '%s' - ;;
        merge_requests/*) printf 'mr' ;;
        pipelines) printf 'pipelines' ;;
        pipelines/*/jobs) printf 'jobs' ;;
        repository/commits) printf 'commits' ;;
        repository/commits/*/*) printf '%s' - ;;
        repository/commits/*) printf 'commit' ;;
        repository/branches/*/*) printf '%s' - ;;
        repository/branches/*) printf 'branch' ;;
        repository/tree) printf 'tree' ;;
        repository/compare) printf 'compare' ;;
        '') printf 'project' ;;
        *) printf '%s' - ;;
    esac
}

# glab_field_check FIELDS KIND SRC — print the top-level keys of the JSON in SRC
# that the KIND row of FIELDS does not list (GitLab's `error` body is valid on
# every endpoint). Prints nothing when every key is real, and nothing for a
# non-JSON SRC (a garbage fixture, served as-is). A missing key is fine. For a
# KIND with no row it prints `<no measured row for this endpoint> <keys>`.
# Returns non-zero when the check itself cannot run — the caller must treat
# that as a refusal, never as a clean serve.
glab_field_check() {
    python3 -I - "$1" "$2" "$3" <<'PY'
import json, sys
fields, kind, src = sys.argv[1:]
rows = {}
for line in open(fields, encoding="utf-8"):
    if line.strip() and not line.startswith("#"):
        k, _, keys = line.rstrip("\n").partition("\t")
        rows[k] = set(keys.split())
try:
    doc = json.loads(open(src, "rb").read())
except ValueError:
    sys.exit(0)  # not JSON: a garbage fixture, served as-is
objs = doc if isinstance(doc, list) else [doc]
keys = sorted({k for o in objs if isinstance(o, dict) for k in o})
if kind not in rows:
    print(f"<no measured row for this endpoint> {' '.join(keys)}")
    sys.exit(0)
allowed = rows[kind] | rows["error"]
print(" ".join(k for k in keys if k not in allowed))
PY
}
