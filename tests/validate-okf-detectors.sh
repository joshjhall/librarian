#!/usr/bin/env bash
# check-okf-conformance detector behavioral gate (issue #668).
#
# check-okf-conformance validates a memory bundle against the OKF v0.2 SCHEMA
# FLOOR (§11): parseable frontmatter, a non-empty `type`, and reserved files
# (`index.md`, `log.md`) following §8/§9. Like every scanner in this family, its
# bash<->python parity is covered by tests/validate-python-ports.sh and
# tests/validate-prescan-differential.sh — neither of which can catch a
# regression where BOTH impls break the same way (#684). This gate is the
# behavioral half: purpose-built fixtures driven through the scanner, asserting
# the SPECIFIC category each must emit and — just as importantly — that the
# permissive cases stay SILENT.
#
# THE CENTRAL PROPERTY THIS GATE EXISTS TO PIN is the split between two kinds of
# failure, which the motivating epic (#664) says is how this lands wrong when
# conflated:
#
#   * THE BUNDLE is never rejected. Unknown `type` values, unrecognized extra
#     keys, a missing okf_version, an absent index.md, and version DRIFT are all
#     findings-or-silence at EXIT 0 (§11, §12). test_permissive_conformance and
#     test_version_drift own this.
#   * THE TOOL fails loud. An unresolvable/malformed version pin, a usage error,
#     and a missing file list exit NON-ZERO with an actionable message
#     (#538/#571). test_fail_loud_runtime owns this, with separate fixtures from
#     the permissive side so neither can drift into the other.
#
# The HEALTHY-BUNDLE fixture (test_healthy_bundle_is_silent) is the guard against
# the classic failure of a validator like this: a detector that fires on
# everything still passes every positive fixture. A conformant bundle exercising
# every file kind must produce EXACTLY ZERO rows.
#
# Each category is asserted against BOTH the Python primary (patterns.py) and the
# bash fallback (PATTERNS_FORCE_BASH=1 patterns.sh) — free parity reinforcement on
# top of validate-python-ports.sh's whole-corpus diff.
#
# The port reads only file CONTENT plus the bundle-root env vars, so its CWD is
# irrelevant and every fixture runs from $WORKDIR with absolute paths.
#
# SKIPS (does not fail) the python assertions when a python3>=3.11 is unavailable
# — the same posture as validate-lifecycle-detectors.sh; the bash path is still
# asserted.
#
# SPLIT (#1758): this file holds the header, the path consts and the dispatch list.
# The cases live in tests/okf-detectors/NN-<area>.sh, the drivers in
# tests/lib/okf-detectors-sandbox.sh.
#
# Pure bash-3.2 + coreutils; full /usr/bin/* paths per project convention.

set -euo pipefail

SCRIPT_DIR="$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)"
REPO_ROOT="$(cd "$SCRIPT_DIR/.." && pwd)"
SKILLS_DIR="$REPO_ROOT/plugins/review-audit/skills"

REAL_BASH="$(command -v bash)"

# shellcheck source=tests/lib/harness.sh
source "$SCRIPT_DIR/lib/harness.sh"
# shellcheck source=tests/lib/fragments.sh
source "$SCRIPT_DIR/lib/fragments.sh"
# shellcheck source=tests/lib/okf-detectors-sandbox.sh
source "$SCRIPT_DIR/lib/okf-detectors-sandbox.sh"

test_suite "check-okf-conformance detector fixtures (#668)"

HAVE_PY=0
if command -v python3 >/dev/null 2>&1 &&
    python3 -c 'import sys; sys.exit(0 if sys.version_info >= (3, 11) else 1)' 2>/dev/null; then
    HAVE_PY=1
fi

# PHYSICAL path: macOS $TMPDIR is under /var, a symlink to /private/var, so
# `mktemp -d` returns /var/... while git and realpath-based code resolve the
# same dir to /private/var/... Any prefix match between the two spellings
# fails, silently dropping rows or refusing valid paths (#932).
WORKDIR="$(command mktemp -d)"
WORKDIR="$(cd "$WORKDIR" && command pwd -P)"
trap 'command rm -rf "$WORKDIR"' EXIT

SK="$SKILLS_DIR/check-okf-conformance"

# Explicit ORDERED fragment list — never a glob (tests/lib/fragments.sh).
FRAGMENTS="10-conformance.sh
20-runtime.sh
30-graph.sh
40-config.sh"

# shellcheck disable=SC2086  # deliberate word-splitting: FRAGMENTS is a list
source_fragments "$SCRIPT_DIR/okf-detectors" $FRAGMENTS

# run_fragment_test names the defining fragment in the failure line (#564).
run_fragment_test test_healthy_bundle_is_silent "check-okf-conformance: a conformant bundle produces ZERO findings"
run_fragment_test test_missing_type "check-okf-conformance: absent / empty / whitespace-only type"
run_fragment_test test_unparseable_frontmatter "check-okf-conformance: absent, unterminated, and malformed frontmatter"
run_fragment_test test_reserved_file_structure "check-okf-conformance: index.md §8 + log.md §9 + reserved-file exemption"
run_fragment_test test_configured_index_name_is_not_a_concept "check-okf-conformance: a CONFIGURED index name routes as an index, not a concept (#696)"
run_fragment_test test_version_drift "check-okf-conformance: drift is LOW at exit 0, and the pin has ONE source"
run_fragment_test test_permissive_conformance "check-okf-conformance: §11 MUST-NOTs stay silent (unknown type, extra keys, broken links)"
run_fragment_test test_bundle_discovery "check-okf-conformance: root override, normalization, precedence, no-bundle exit 0"
run_fragment_test test_fail_loud_runtime "check-okf-conformance: unresolvable pin / usage / missing list fail LOUD and non-zero"
run_fragment_test test_pin_resolution_parity "check-okf-conformance: bash/python resolve the version pin identically"
run_fragment_test test_evidence_truncation_parity "check-okf-conformance: >80-char multibyte evidence truncation parity"
run_fragment_test test_memory_orphan "check-okf-conformance: orphans, the no-index rule, and tolerated [[wiki-links]]"
run_fragment_test test_memory_dangling_index "check-okf-conformance: a dangling index line vs an index naming an index"
run_fragment_test test_subdirectory_index_routing "check-okf-conformance: §8 sub-index routing — each directory judged against its own index.md"
run_fragment_test test_memory_multi_index "check-okf-conformance: two indexes claiming one concept vs a repeated line"
run_fragment_test test_a_long_site_list_does_not_end_the_scan "check-okf-conformance: a site list larger than the pipe buffer does not end the scan (#1839)"
run_fragment_test test_a_missing_target_in_two_indexes_is_one_row "check-okf-conformance: a missing target in two indexes is one row at its first site"
run_fragment_test test_the_first_index_does_not_follow_the_locale "check-okf-conformance: the first index named does not depend on the locale (#1854)"
run_fragment_test test_memory_stale "check-okf-conformance: staleness against an INJECTED date, quoting stale_check"
run_fragment_test test_memory_missing_why "check-okf-conformance: per-type body requirements, and unconfigured types"
run_fragment_test test_every_directory_depth_is_walked "check-okf-conformance: graph and health checks reach every directory depth (#1761)"
run_fragment_test test_a_name_holding_a_newline_stays_in_the_bundle "check-okf-conformance: a name holding a newline never leads out of the bundle"
run_fragment_test test_a_tab_never_adds_a_column "check-okf-conformance: a tab in a name, target or stale_check never adds a column"
run_fragment_test test_a_subdirectory_index_reports_a_missing_sub_index "check-okf-conformance: a subdirectory index naming a missing sub-index is reported (#1764)"
run_fragment_test test_health_is_configurable "check-okf-conformance: a foreign vocabulary + index naming works by config alone"
run_fragment_test test_frontmatter_scoping_parity "check-okf-conformance: frontmatter keys are metadata-scoped, and a nested type does not shadow"
run_fragment_test test_fm_has_finds_a_non_first_key "check-okf-conformance: a type declared after other keys is found (fm_has row boundary)"
run_fragment_test test_bracketed_index_name_in_bash "check-okf-conformance: a bracketed index name matches itself (bash)"
run_fragment_test test_index_sizing_is_delegated "check-okf-conformance: index sizing stays delegated to check-decomposition"

generate_report
