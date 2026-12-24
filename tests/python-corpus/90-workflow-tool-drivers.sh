# shellcheck shell=bash
# workflow Python tools DRIVERS — python coverage invocations (issue #779).
#
# The place for `coverage run` driver blocks for shipped Python tools that are
# not named patterns.py, and so are not reached by the glob-driven loop in
# tests/coverage-python.sh.
#
# No driver is left here. The scripts/ tools, plan-lens.py, split-verify.py,
# sizing.py and okf-migrate's migrate.py were RETIRED (#1409, #1411, #1412,
# #1413, #1414, #1639, #1499): their coverage now comes from their pytest modules
# under tests/python/, uploaded under the Codecov `python-unit` flag.
#
# WHY THIS FILE EXISTS. #748 added these drivers straight into the entry point,
# which had declared itself a THIN ENTRY POINT under the #564 split-suite
# contract — so the file grew past its shell budget while quoting the convention
# it was breaking. The fixtures went into a fragment; the ~370 lines of drivers
# did not. This is the other half of that move.
#
# THIS FRAGMENT IS SOURCED IN A DIFFERENT PHASE THAN THE FIXTURE FRAGMENTS, and
# that is the reason it is sourced from its own list rather than appended to the
# `10-…70-` one. Those build fixtures and must run BEFORE the glob driver loop;
# these are drivers and must run AFTER it, once COVERAGE_FILE is exported and the
# ports have been driven. Two phases, two source points — appending this file to
# the fixture list would run every invocation below before COVERAGE_FILE was set,
# scattering the data files outside WORKDIR where `combine` never sees them.
#
# Consumed from the entry point, which establishes ALL of these first:
#   WORKDIR / PLUGINS_DIR   paths
#   run_coverage            the resolved coverage runner (function, not a string)
#   run_count               the tally the final [ok] line reports
# plus the fixture path-list variables that tests/python-corpus/70-okf.sh
# exports. Under `set -u` an ordering mistake surfaces immediately as an unbound
# variable rather than as a silently smaller measurement.
#
# NOTE: nothing here asserts — coverage-python.sh is a Codecov driver, not a test
# suite.
#
# tests/validate-coverage-corpus.sh's test_declared_tools_have_drivers searches
# THIS FILE as well as the entry point — a declared tool whose driver block is
# deleted from here must still fail that gate (#779 AC3, verified by mutation).
