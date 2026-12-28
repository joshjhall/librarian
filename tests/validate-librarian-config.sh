#!/usr/bin/env bash
# librarian.toml loader gate (#1384): plugins/workflow/scripts/librarian-config.{py,sh}.
#
# Each case states its expected output and exit code, and is run on BOTH runtimes.
# That is content first and parity as a consequence: two runtimes sharing a defect
# agree with each other (see validate-python-ports.sh). Function-level Python cases
# are in tests/python/test_librarian_config.py.
#
# The bash fallback may refuse TOML that python reads. It may never read a file
# differently, so the subset cases pin python's answer beside bash's exit 4.
#
# The python half is skipped, not failed, without python3 >= 3.11. Pure bash +
# coreutils; no network. bash-3.2 / BSD clean.
#
# This file is a thin entry point (#1833). The cases are in tests/librarian-config/
# and the shared helpers in tests/lib/librarian-config-sandbox.sh.

set -euo pipefail

SCRIPT_DIR="$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)"
REPO_ROOT="$(cd "$SCRIPT_DIR/.." && pwd)"

# shellcheck source=tests/lib/harness.sh
source "$SCRIPT_DIR/lib/harness.sh"

# shellcheck disable=SC2034  # read by the sandbox and the fragments
{
    SCRIPTS="$REPO_ROOT/plugins/workflow/scripts"
    LOADER="$SCRIPTS/librarian-config.sh"
    REGISTRY="$SCRIPTS/librarian-config.keys.tsv"
    DOC="$REPO_ROOT/plugins/workflow/docs/librarian-config.md"
    REAL_BASH="$(command -v bash)"
    TAB=$'\t'
}

RUNTIMES="bash"
if command -v python3 >/dev/null 2>&1 &&
    python3 -c 'import sys; sys.exit(0 if sys.version_info >= (3, 11) else 1)' 2>/dev/null; then
    RUNTIMES="bash python"
fi

test_suite "librarian.toml loader (#1384)"

# shellcheck source=tests/lib/fragments.sh
source "$SCRIPT_DIR/lib/fragments.sh"
# shellcheck source=tests/lib/librarian-config-sandbox.sh
source "$SCRIPT_DIR/lib/librarian-config-sandbox.sh"

source_fragments "$SCRIPT_DIR/librarian-config" \
    10-values.sh \
    20-ownership.sh \
    30-refusals.sh \
    40-hidden-characters.sh \
    50-runtime.sh \
    60-registry.sh

run_fragment_test test_defaults "defaults, and exit 3 for a key without one"
run_fragment_test test_precedence "env > repo > system > default"
run_fragment_test test_repo_may_only_lower_the_level "golem.level: the repo may only lower it (#1782)"
run_fragment_test test_list_command "list prints key, value and source"
run_fragment_test test_list_command_refuses "list prints no rows from a bad config"
run_fragment_test test_lists "list values"
run_fragment_test test_subset_spellings "every spelling in the bash subset"
run_fragment_test test_config_dir "system file location"
run_fragment_test test_repo_root "repo root lookup"
run_fragment_test test_config_dir_is_the_repo "a config dir that is a repo"
run_fragment_test test_foreign_repo_file "a repo file owned by another user (#1783)"
run_fragment_test test_hostile_directory_name "a hostile directory name in the refusal"
run_fragment_test test_non_utf8_directory_name "a directory name that is not UTF-8"
run_fragment_test test_foreign_config_dir_is_the_repo "a config dir that is another user's repo"
run_fragment_test test_trusted_roots_values "repo.trusted_roots values"
run_fragment_test test_each_path_is_checked "both .git and librarian.toml are checked"
run_fragment_test test_owner_lookup_fails "an owner that cannot be read"
run_fragment_test test_symlink_owner "a symlink's own owner counts"
run_fragment_test test_unreadable_files "an unreadable file is not 'all defaults'"
run_fragment_test test_permission_denied "permission errors"
run_fragment_test test_malformed "malformed files"
run_fragment_test test_schema_version "schema_version"
run_fragment_test test_unknown_misplaced_and_mistyped "unknown, misplaced and mistyped keys"
run_fragment_test test_bad_env "invalid environment overrides"
run_fragment_test test_unusual_env "blank and non-UTF-8 environment values"
run_fragment_test test_hidden_characters "Control, line-separator and invisible characters"
run_fragment_test test_hidden_set_matches_python "The bash set is the python set"
run_fragment_test test_hidden_selectors_match_python "Both runtimes hide the same variation selectors in error text"
run_fragment_test test_hidden_selectors_without_sed "Error text survives a sed that fails"
run_fragment_test test_removed_directory "a removed current directory"
run_fragment_test test_usage "usage errors"
run_fragment_test test_outside_the_subset "bash refuses what it cannot parse"
run_fragment_test test_falls_back_without_python "falls back to bash unforced"
run_fragment_test test_missing_iconv "a host without iconv"
run_fragment_test test_non_utf8_locale "a non-UTF-8 locale"
run_fragment_test test_cdpath "an exported CDPATH"
run_fragment_test test_checkout_code_does_not_run "a checkout's sitecustomize.py"
run_fragment_test test_broken_registry "a broken key registry"
run_fragment_test test_doc_matches_registry "the documented schema is the registry"
run_fragment_test test_defaults_match_config_sh "defaults agree with config.sh"
if [ "$RUNTIMES" = bash ]; then
    skip_test "python3 >= 3.11 not available: python half not run"
fi

generate_report
