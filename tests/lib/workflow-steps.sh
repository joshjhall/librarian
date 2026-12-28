# shellcheck shell=bash
# Read jobs and steps out of a GitHub Actions workflow file, so a test can RUN a
# step's real `run:` body or compare two workflows step by step.
#
# Sourced by tests/validate-skip-visibility.sh (#741, where the first two
# functions came from) and tests/validate-release-workflow.sh (#1066), after
# tests/lib/harness.sh: load_step_body calls its assertions.
#
# Everything here keys on INDENTATION, as the workflows in this repo are written:
# jobs at column 2, job keys at column 4, steps at column 6. A file laid out any
# other way yields nothing, so every caller must treat empty output as an error.
#
# bash-3.2 clean, no GNU-only regex.

# extract_step_body <file> <step-name> — print the dedented body of the named
# step's `run: |` block scalar.
#
# YAML-aware by INDENTATION, which is what a block scalar is actually delimited
# by: the body runs from the line after `run: |` through the last line indented
# deeper than the `run:` key itself, with blank lines passed through. Anchoring
# on the closing construct instead (a following `- name:`, say) would be the
# end-marker-over-grow trap this repo has already been bitten by — a moved START
# delimiter errors loudly, a moved END one silently swallows whatever follows.
#
# Matching the step name as a LITERAL via index() rather than a regex: the name
# contains parentheses ("Install agnix (pinned)"), and building a pattern from it
# would mean escaping characters whose meaning flips between BRE and ERE across
# GNU and BSD. Same reasoning as harness.sh's extract_contract.
#
# Empty output on any failure — no match, no `run:`, an empty body — so a caller
# must treat it as an error, as load_step_body below does.
extract_step_body() {
    command awk -v want="- name: $2" '
        # Locate the step. index()==1 after stripping leading blanks makes this
        # a literal prefix match on the list item, so a step whose name merely
        # CONTAINS another step name cannot be confused for it.
        !instep {
            probe = $0
            sub(/^[[:space:]]*/, "", probe)
            if (index(probe, want) == 1) { instep = 1 }
            next
        }
        # Inside the step, before its script: find the `run: |` key and record
        # the column it sits at. That column is the block scalar delimiter.
        instep && !inrun {
            if ($0 ~ /^[[:space:]]*run:[[:space:]]*\|[[:space:]]*$/) {
                match($0, /^[[:space:]]*/)
                keyindent = RLENGTH
                inrun = 1
            } else if ($0 ~ /^[[:space:]]*- name:/) {
                # Ran off the end of the step without finding a script.
                exit
            }
            next
        }
        # The body: every line indented deeper than the key. A blank line is
        # part of the scalar (it may be interior whitespace), so it does not
        # terminate — only a NON-blank line at or left of the key column does.
        inrun {
            if ($0 ~ /^[[:space:]]*$/) { buf = buf "\n"; next }
            match($0, /^[[:space:]]*/)
            if (RLENGTH <= keyindent) { exit }
            if (bodyindent == 0) { bodyindent = RLENGTH }
            print buf substr($0, bodyindent + 1)
            buf = ""
        }
    ' "$1"
}

# load_step_body <file> <step-name> <outvar> — extract, then PROVE the region is
# sound before any caller asserts against it.
#
# This guard is the reason the suite is not vacuous. An extractor that silently
# yields "" turns every downstream assertion into a comparison against nothing,
# and a body that over-grew into the next step would execute commands the case
# never meant to drive. Both are reported as failures here rather than surfacing
# as confusing behaviour later.
#
# Every local here is `__`-prefixed. The caller passes the NAME of its own
# variable and `printf -v` assigns through it, so a local sharing that name
# would shadow the caller's and the assignment would land on the shadow — the
# call returns "successfully" having set nothing, and the caller then reads an
# unset variable. Prefixing is what keeps the indirection sound for any name a
# caller picks.
load_step_body() {
    local __file="$1" __step="$2" __out="$3" __body __ok
    __body="$(extract_step_body "$__file" "$__step")"

    assert_not_empty "$__body" \
        "$(command basename "$__file"): extracted a non-empty body for step '$__step' (an empty slice would make every assertion below pass vacuously)"

    # Over-grow guard: a body that swallowed the following list item would carry
    # another `- name:` key. Checked as a value comparison, not by interpolating
    # the captured body into an eval'd assertion string.
    __ok=1
    case "$__body" in
        *"- name:"*) __ok=0 ;;
    esac
    assert_equals "1" "$__ok" \
        "$(command basename "$__file"): step '$__step' body stops at its own block scalar (it must not swallow the next step)"

    printf -v "$__out" '%s' "$__body"
}

# job_names <file> — every job id under `jobs:`, one per line.
job_names() {
    command awk '
        /^jobs:/ { on = 1; next }
        /^[^[:space:]#]/ { on = 0 }
        on && /^  [A-Za-z0-9_-]+:[[:space:]]*(#.*)?$/ {
            sub(/^  /, ""); sub(/:.*$/, ""); print
        }
    ' "$1"
}

# job_lines <file> <job> — the job's lines exactly as written. A comment above the
# NEXT job counts as this job's, so compare with job_block and use this only for
# text that will be run.
job_lines() {
    command awk -v want="$2" '
        /^jobs:/ { on = 1; next }
        /^[^[:space:]#]/ { on = 0; injob = 0 }
        on && /^  [^[:space:]#]/ {
            key = $0; sub(/^  /, "", key); sub(/:.*$/, "", key)
            injob = (key == want)
        }
        on && injob { print }
    ' "$1"
}

# drop_comments — stdin without comment-only and blank lines.
drop_comments() {
    command awk '!/^[[:space:]]*(#.*)?$/'
}

# job_block <file> <job> — job_lines without comment-only and blank lines.
job_block() {
    job_lines "$1" "$2" | drop_comments
}

# trigger_block <file> — the workflow's `on:` block, without comments.
trigger_block() {
    command awk '
        /^on:/ { on = 1; print; next }
        /^[^[:space:]#]/ { on = 0 }
        on { print }
    ' "$1" | drop_comments
}

# job_key <file> <job> <key> — the value of a job-level key (column 4), or
# nothing when the job does not set it. For a key holding a block, prints only
# what sits on its own line.
job_key() {
    job_block "$1" "$2" | command awk -v want="    $3:" '
        index($0, want) == 1 {
            v = substr($0, length(want) + 1)
            sub(/^[[:space:]]+/, "", v); sub(/[[:space:]]+#.*$/, "", v)
            print v
        }'
}

# job_key_block <file> <job> <key> — a job-level key with everything nested in it.
job_key_block() {
    job_block "$1" "$2" | command awk -v want="    $3:" '
        /^    [^[:space:]]/ { on = (index($0, want) == 1) }
        on { print }'
}

# job_steps <file> <job> — the job's step names in order. A step with no `name:`
# prints as `(unnamed)`, so a caller comparing steps cannot miss it.
job_steps() {
    job_block "$1" "$2" | command awk '
        /^      - name:/ { sub(/^      - name:[[:space:]]*/, ""); print; next }
        /^      - / { print "(unnamed)" }'
}

# step_lines <file> <job> <step-name> — the whole step (name, uses, with, env, run)
# exactly as written. A comment inside a `run:` body is part of the script: one in
# the middle of a `\` continuation ends the command. The name must match exactly.
step_lines() {
    job_lines "$1" "$2" | command awk -v want="      - name: $3" '
        /^      - / { on = ($0 == want) }
        on { print }'
}

# step_block <file> <job> <step-name> — step_lines without comment-only and blank
# lines, for comparing two steps.
step_block() {
    step_lines "$1" "$2" "$3" | drop_comments
}

# step_key <file> <job> <step-name> <key> — the value of a step-level key
# (column 8), or nothing.
step_key() {
    step_block "$1" "$2" "$3" | command awk -v want="        $4:" '
        index($0, want) == 1 {
            v = substr($0, length(want) + 1)
            sub(/^[[:space:]]+/, "", v); print v
        }'
}
