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
    README="$REPO_ROOT/plugins/workflow/README.md"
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
    60-registry.sh \
    70-environment.sh

run_fragment_test test_defaults "defaults, and exit 3 for a key without one"
run_fragment_test test_precedence "env > repo > system > default"
run_fragment_test test_repo_may_only_lower_the_level "golem.level: the repo may only lower it (#1782)"
run_fragment_test test_list_command "list prints key, value and source"
run_fragment_test test_list_command_refuses "list prints no rows from a bad config"
run_fragment_test test_lists "list values"
run_fragment_test test_multi_line_arrays "arrays over several lines (#1388)"
run_fragment_test test_repo_file "--repo-file names the repo's file (#1388)"
run_fragment_test test_key_without_a_variable "a key without a variable (#1388)"
run_fragment_test test_bool_values "true and false (#1870)"
run_fragment_test test_enum_values "a value from a fixed set (#1387)"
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
run_fragment_test test_docs_are_generated "the documented tables are the registry (#1388)"
run_fragment_test test_defaults_match_config_sh "defaults agree with config.sh"
run_fragment_test test_every_default_has_a_key "every config.sh default has a key, and every key a reader"
run_fragment_test test_readme_defaults "the hand-written README rows agree with the registry"
run_fragment_test test_env_command "env prints what the files add"
run_fragment_test test_env_command_refuses "env refuses what a variable cannot hold"
run_fragment_test test_env_command_limits_repo_strings "env takes only plain names from a repo file"
run_fragment_test test_every_setting_from_a_file "every setting: file value, and the environment wins"
run_fragment_test test_defaults_do_not_mask_the_files "config.sh's defaults do not hide the files"
run_fragment_test test_empty_list_is_not_the_default "an empty list is not the default"
run_fragment_test test_every_file_location_is_found "each place a file can be is looked at"
run_fragment_test test_no_file_starts_no_loader "no librarian.toml: nothing changes"
run_fragment_test test_config_sh_by_its_bare_name "config.sh can be sourced by its bare name"
run_fragment_test test_unreachable_file_is_not_absent "an unreachable file is not an absent one"
run_fragment_test test_loaded_marker "a polled child does not load again"
run_fragment_test test_polling_callers_set_the_marker "the polling callers mark their children"
run_fragment_test test_scripts_load_before_they_read "each script loads the files before it reads a setting"
run_fragment_test test_scripts_use_the_file_values "file values change what the scripts do"
run_fragment_test test_scripts_stop_on_a_broken_file "each script stops on a broken file"
run_fragment_test test_no_script_ignores_a_failed_load "no script ignores a failed load"
run_fragment_test test_hook_and_watcher_share_the_feed "the hook and the watchers agree on the feed"
run_fragment_test test_hook_ignores_a_broken_file_on_the_golems_branch "a broken file on a golem's branch does not silence it"
if [ "$RUNTIMES" = bash ]; then
    skip_test "python3 >= 3.11 not available: python half not run"
fi

generate_report
