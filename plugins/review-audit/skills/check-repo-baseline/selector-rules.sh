# shellcheck shell=bash
# Test-selector rules for check-repo-baseline: the bash twin of selector_rules.py.
# Sourced by patterns.sh once TEST_CALL_RX is set, not executed. `scan_selector` runs
# after the inventory and reads patterns.sh's globals and helpers.
#
# shellcheck disable=SC2154 # patterns.sh sets the globals read here

SELECTOR_RX='changed[-_]|[-_]changed|affected|narrow|testmon|paths-filter|ci::full-tests|diff .*--name-only'
# A tool that is itself the selector: two sides that run the same one share it.
SELECTOR_TOOL_RX='testmon|nx +affected|--changedSince|--changed-since'
FALLBACK_RX='full[-_ ]?(suite|run|matrix)|run[-_ ]?full|fall(s|ing)?[-_ ]?(back|open)'
# `--all` is a fallback only on a line that runs something (`git fetch --all`).
ALL_RX='--all([^-a-z]|$)'
ALL_CALL_RX="$TEST_CALL_RX|run-many|[A-Za-z0-9_-]+[.](sh|bash|py|js|mjs|ts|rb)"
LABEL_RX='ci::full-tests|labels.*full|full.*labels'

# One side's (pre-push's or CI's) selector, as far as text shows it. A line that
# only feeds a linter (`git diff --name-only | xargs shellcheck`) selects no tests.
selecting() { # text -> its selecting lines
    printf '%s\n' "$1" | command grep -E -- "$SELECTOR_RX" |
        command grep -vE -- "(^|[^A-Za-z0-9_])($lint_rx)([^A-Za-z0-9_]|\$)" || true
}

programs() { # text -> the tracked scripts it names, in tracked order
    # The path as written, or without its first part (`$ROOT/x.sh` arrives as
    # `ROOT/x.sh`). A directory the scan cannot read leaves only the basename, which
    # every tracked script of that name matches. One that matches nothing is `?` and
    # its basename.
    {
        printf '%s\n' "$TRACKED"
        echo //
        printf '%s\n' "$1" |
            command grep -oE '[A-Za-z0-9_./-]+[.](sh|bash|py|js|mjs|ts|rb)([^A-Za-z0-9_]|$)' |
            command sed -E -e 's/[^A-Za-z0-9_]$//' | command sort -u || true
    } | command awk '
        function base(p) { sub(/.*\//, "", p); return p }
        $0 == "//" { named = 1; next }
        !named {
            if ($0 ~ /^[A-Za-z0-9_.\/@+-]+$/) { path[++n] = $0; tracked[$0] = 1; bases[base($0)] = 1 }
            next
        }
        {
            while ($0 ~ /^[.]?\//) sub(/^[.]?\//, "")
            short = $0
            sub(/^[^\/]*\//, "", short)
            dots = ($0 ~ /[.][.]/)
            if (!dots && ($0 in tracked)) want[$0] = 1
            else if (!dots && (short in tracked)) want[short] = 1
            else if (base($0) in bases) wantbase[base($0)] = 1
            else print "?" base($0)
        }
        END { for (i = 1; i <= n; i++) if ((path[i] in want) || (base(path[i]) in wantbase)) print path[i] }'
}

selector_files() { # text -> tracked scripts it names whose own text selects
    local f named
    named="$(programs "$1")"
    while IFS= read -r f; do
        case "$f" in "" | "?"*) continue ;; esac
        if [ -n "$(selecting "$(clean "$f")")" ]; then printf '%s\n' "$f"; fi
    done <<EOF
$named
EOF
}

common() { # text text: some non-blank line is in both, ignoring outer blanks
    {
        printf '%s\n' "$1"
        echo //
        printf '%s\n' "$2"
    } | command awk '
        $0 == "//" { second = 1; next }
        { gsub(/^[ \t\v\f]+|[ \t\v\f]+$/, "") }
        $0 == "" { next }
        !second { seen[$0] = 1; next }
        $0 in seen { found = 1 }
        END { exit (found ? 0 : 1) }'
}

inline() { # text files -> its commands that are not in those files, without what
    # YAML puts around them: a list dash, `run:` or `script:`, and quotes.
    # The text goes first: a selecting line is never `//`, but a file may hold one.
    # It has a followed script's lines as `spoken` leaves them, so match both forms.
    {
        printf '%s\n' "$1"
        echo //
        clean_list "$2"
        clean_list "$2" | spoken
    } | command awk '
        $0 == "//" { inside = 1; next }
        {
            gsub(/^[ \t\v\f]+|[ \t\v\f]+$/, "")
            sub(/^(- +)?((run|script): *)?["\047]?/, "")
            sub(/["\047]$/, "")
        }
        !inside { own[$0] = 1; next }
        { delete own[$0] }
        END { for (line in own) print line }'
}

not_entry() { # text -> its script names, less the test entry points
    programs "$1" | command grep -vE '(^|[/?])run([-_]all)?[.]sh$' || true
}

tools() { # text -> the selecting tools it runs, with `--changedSince` spelled one way
    printf '%s\n' "$1" | command grep -oE -- "$SELECTOR_TOOL_RX" |
        command tr -d ' -' | command tr '[:upper:]' '[:lower:]' || true
}

shares() { # the sides reach one selecting script, hand their selection to one
    # script that is not just the test entry point, run the same selecting tool, or
    # run the same line outside a script (one recipe). Two scripts holding the same
    # line are two copies.
    common "$push_files" "$cisel_files" ||
        common "$(not_entry "$push_lines")" "$(not_entry "$cisel_lines")" ||
        common "$(tools "$push_lines")" "$(tools "$cisel_lines")" ||
        common "$(inline "$push_lines" "$push_files")" "$(inline "$cisel_lines" "$cisel_files")"
}

falls_back() { # text; the label's own line shows the override, not the fallback
    local text
    text="$(printf '%s\n' "$1" | command grep -viE -- "$LABEL_RX")" || true
    printf '%s\n' "$text" | command grep -iE -- "$FALLBACK_RX" >/dev/null ||
        has "$(printf '%s\n' "$text" | command grep -iE -- "$ALL_RX" || true)" "$ALL_CALL_RX"
}

no_fallback() { # config where
    emit "$1" "incomplete-test-selector" \
        "The test selector in $2 shows no full-suite fallback: run everything on an unmapped, deleted or cross-cutting path [test-tiers.md]" MEDIUM
}

scan_selector() { # rows for a selector the sides do not share, or an incomplete one
    # With no pre-push stage or no CI, that gap has its own row, so only the
    # selector that does exist is checked.
    local both_exist=1
    if [ -z "$prepush" ] || [ -z "$ci_files" ]; then both_exist=0; fi
    local push_where="${push_files%%"$NL"*}" ci_where="${cisel_files%%"$NL"*}"
    local push_body ci_body shared=0 push_ok=1 ci_ok=1
    push_where="$hook_target${push_where:+ via $push_where}"
    ci_where="$ci_target${ci_where:+ via $ci_where}"
    # The fallback may sit in a selecting script or next to the call to it.
    push_body="$prepush$NL$(clean_list "$push_files")"
    ci_body="$ci_text$NL$(clean_list "$cisel_files")"
    if shares; then shared=1; fi
    if [ "$both_exist" -eq 0 ]; then
        :
    elif [ "$shared$push_sel$ci_sel" = 011 ]; then
        emit "$hook_target" "unshared-test-selector" \
            "pre-push ($push_where) and CI ($ci_where) select tests in different ways: call one selector script from both [test-tiers.md]" MEDIUM
    elif [ "$shared$ci_sel" = 01 ]; then
        emit "$hook_target" "unshared-test-selector" \
            "CI ($ci_where) selects tests but pre-push ($hook_target) shows no test selector: call one selector script from both [test-tiers.md]" MEDIUM
    elif [ "$shared" -eq 0 ]; then
        emit "$ci_target" "unshared-test-selector" \
            "pre-push ($push_where) selects tests but CI ($ci_target) shows no test selector: call one selector script from both [test-tiers.md]" MEDIUM
    fi
    if [ "$push_sel" -eq 1 ] && ! falls_back "$push_body"; then push_ok=0; fi
    if [ "$ci_sel" -eq 1 ] && ! falls_back "$ci_body"; then ci_ok=0; fi
    if [ "$shared" -eq 1 ]; then
        # One selector: either side may show its fallback, and it gets one row.
        if [ "$push_ok$ci_ok" != 00 ]; then push_ok=1; fi
        ci_ok=1
    fi
    [ "$push_ok" -eq 1 ] || no_fallback "$hook_target" "$push_where"
    [ "$ci_ok" -eq 1 ] || no_fallback "$ci_target" "$ci_where"
    if [ "$ci_sel" -eq 1 ] && ! (printf '%s\n' "$ci_body" | command grep -iE -- "$LABEL_RX" >/dev/null); then
        emit "$ci_target" "incomplete-test-selector" \
            "CI selects tests ($ci_where) but shows no label that forces the full suite: honor ci::full-tests [test-tiers.md]" MEDIUM
    fi
}
