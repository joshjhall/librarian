#!/usr/bin/env bash
# The lefthook pre-push script `quality-gates`. lefthook starts it at the repo root
# with git's own hook arguments ($1 is the remote's name) and the refs on stdin.
#
# It is a script, not a command, because lefthook 2.2.4 skips every pre-push
# command when no pushed path still exists, whatever its `glob:` or `files:` says.
# So a push that only deletes files never started the suite (#1702).
exec bash bin/prepush-quality-gates.sh "$@"
