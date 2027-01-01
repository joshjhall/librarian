# shellcheck shell=bash
# Shell portability gate fragment (#1950), sourced by
# tests/lint-shell-portability.sh, which dispatches the tests defined here.
#
# Check 6 — `command x` under `set -e`. In bash 3.2, a failing `command x` ends the
# script even where the failure is tested: `command x || true`, `if command x`, `!`,
# `while`, `{ command x; } ||`, and a function called from any of those. It carries on
# inside `$(…)` and in a pipeline, and `command -v` never ends the script.
#
# The fix is one line, COMMAND_GUARD below, after `set -e`. On bash older than 5 it
# defines `command` as a function that runs the tool in a subshell. An untested failure
# still ends the script. tests/validate-command-errexit.sh runs it on a real bash 3.2.
#
# Do not write `(command x)` at each site instead. bash 3.2 does not end a `set -e`
# script when a `( … )` statement fails, so that hides an untested failure.
#
# A `set -e` script without the guard is reported for each of these:
#   - a tested `command x`
#   - any `command x` in a function. The scan does not look at how the function is
#     called, so it can report a safe one. The guard is the fix there too.
#   - a sourced file, because its functions may use `command`
# Sourcing tests/lib/harness.sh counts as the guard: it has the line. A file with no
# shebang is only ever sourced, so the script that sources it has to have the guard.
#
# NOT COVERED: a script written from a heredoc, or passed as a string to `bash -c`,
# `eval` or `trap`; a whole `if`, `case` or loop that is tested (`done || true`); and
# `set -e` inside `$(…)`, where bash 3.2 otherwise turns it off.

# shellcheck disable=SC2016 # the literal line
COMMAND_GUARD='[ "${BASH_VERSINFO[0]}" -ge 5 ] || command() { if [[ " cd echo printf read " == *" ${1-} "* ]]; then builtin "$@"; else (builtin command "$@"); fi; }'

COMMAND_SETE_RE='^[[:space:]]*set -([a-zA-Z]*e|o errexit)'
COMMAND_HARNESS_RE='^[[:space:]]*(source|\.) .*lib/harness\.sh"?([[:space:]]|$)'

# The tokenizer. It keeps a stack of open constructs, and for each `command x` decides
# at the next operator whether its failure is tested. awk, because a shell loop over
# every character is minutes of CI.
# shellcheck disable=SC2016 # awk program
COMMAND_ERREXIT_AWK='
function report(ln, why) {
    if (!(ln in seen)) { seen[ln] = 1; printf "line %d: %s: %s\n", ln, why, trim(src[ln]) }
}
function trim(s) { sub(/^[ \t]+/, "", s); return s }
function push(kind) {
    top++
    K[top] = kind; cond[top] = 0; neg[top] = 0; piped[top] = 0; pend[top] = ""
    held[top] = ""; cases[top] = 0; pat[top] = 0; dbl[top] = 0; cmdpos[top] = 1; op[top] = ";"
    safe[top] = (top > 1 ? safe[top - 1] : 0); fn[top] = (top > 1 ? fn[top - 1] : 0); closed[top] = ""
    if (kind == "$(" || kind == "`") { safe[top] = 1; fn[top] = 0 }
}
function flag_all(list, why,    a, n, k) {
    n = split(list, a, " ")
    for (k = 1; k <= n; k++) report(a[k], why)
}
# An operator ends the current command. o is the operator.
function finish(o) {
    if (o == "nl" && op[top] != "" && pend[top] == "" && closed[top] == "") return
    if (o == "|") { piped[top] = 1; pend[top] = ""; closed[top] = ""; op[top] = o; cmdpos[top] = 1; return }
    if (piped[top]) { pend[top] = ""; closed[top] = "" }
    if (o == "||" || o == "&&" || cond[top] || neg[top]) {
        flag_all(pend[top], "tested"); flag_all(closed[top], "tested")
    } else {
        if (fn[top]) flag_all(pend[top], "in a function")
        held[top] = held[top] pend[top] closed[top]
    }
    pend[top] = ""; closed[top] = ""; neg[top] = 0; piped[top] = 0
    op[top] = o; cmdpos[top] = 1
}
# Close a { } or ( ) group: what it holds is tested if the whole group is.
function close_group(    h) {
    finish(";"); h = held[top]; top--; closed[top] = closed[top] h
    op[top] = ""; cmdpos[top] = 0
}
function word_end(    w) {
    if (!inword) return
    inword = 0; w = word; word = ""
    if (dbl[top]) { if (w == "]]") dbl[top] = 0; return }
    if (want_in[top] && w == "in") { want_in[top] = 0; pat[top] = 1; cmdpos[top] = 1; return }
    if (pat[top]) { if (w == "esac") { pat[top] = 0; cases[top]--; cmdpos[top] = 0; op[top] = "" } return }
    if (after_command) {
        after_command = 0
        if (w !~ /^-[vV]/ && !safe[top]) pend[top] = pend[top] command_line " "
        op[top] = ""; return
    }
    if (skip_target) { skip_target = 0; return }
    if (!cmdpos[top]) { op[top] = ""; return }
    if (w == "if" || w == "while" || w == "until" || w == "elif") { cond[top]++; op[top] = ";"; return }
    if (w == "then" || w == "do") { if (cond[top]) cond[top]--; op[top] = ";"; return }
    if (w == "else") { op[top] = ";"; return }
    if (w == "!") { neg[top] = 1; op[top] = ";"; return }
    if (w == "{") { push("{"); if (next_fn) { fn[top] = 1; next_fn = 0 } return }
    if (w == "}" && K[top] == "{") { close_group(); return }
    if (w == "[[") { dbl[top] = 1; cmdpos[top] = 0; op[top] = ""; return }
    if (w == "case") { cases[top]++; want_in[top] = 1; cmdpos[top] = 0; op[top] = ""; return }
    if (w == "esac") { if (cases[top]) cases[top]--; cmdpos[top] = 0; op[top] = ""; return }
    if (w ~ /^[A-Za-z_][A-Za-z0-9_]*(\[[^]]*\])?[+]?=/) { op[top] = ""; return }
    if (w == "command") { after_command = 1; command_line = word_line; cmdpos[top] = 0; op[top] = ""; return }
    if ((w == "." || w == "source") && !safe[top]) report(word_line, "sourced file")
    cmdpos[top] = 0; op[top] = ""
}
function add(ch) { if (!inword) { inword = 1; word_line = ln }; word = word ch }
BEGIN { ln = 0; text = "" }
{ src[NR] = $0; text = text $0 "\n" }
END {
    n = length(text); top = 0; push("main"); ln = 1; nh = 0
    for (i = 1; i <= n; i++) {
        c = substr(text, i, 1); k = K[top]
        if (k == "\"") {
            if (c == "\n") ln++
            if (c == "\\") { if (substr(text, i + 1, 1) == "\n") ln++; i++; continue }
            if (c == "\"") { top--; add("Q"); continue }
            if (c == "`") { open_sub("`"); continue }
            if (c == "$") dollar()
            continue
        }
        if (k == "${") {
            if (c == "\n") ln++
            if (c == "\\") { i++; continue }
            if (c == "}") { top--; if (K[top] != "\"") add("V"); continue }
            if (c == "\"") { push("\""); continue }
            if (c == "\047" && K[top - 1] != "\"") { squote(); continue }
            if (c == "$") dollar()
            continue
        }
        if (c == "\\") {
            if (substr(text, i + 1, 1) == "\n") { ln++; i++; continue }
            add("E"); i++; continue
        }
        if (c == "\047") { add("Q"); squote(); continue }
        if (c == "\"") { add("Q"); push("\""); continue }
        if (c == "`") {
            if (k == "`") { word_end(); finish(";"); pop_sub(); continue }
            open_sub("`"); continue
        }
        if (c == "$") { add("V"); dollar(); continue }
        if (c == "#" && !inword) { while (substr(text, i + 1, 1) != "\n") i++; continue }
        if (c == " " || c == "\t") { word_end(); continue }
        if (c == "\n") {
            word_end(); ln++
            if (k != "array" && !dbl[top] && !pat[top] && !want_in[top]) finish("nl")
            if (nh) heredocs()
            continue
        }
        if (c == "<" || c == ">") { redirect(); continue }
        if (dbl[top] && word == "]]") word_end()
        if (dbl[top]) { if (c == "&" || c == "|" || c == "(" || c == ")") word_end(); else add(c); continue }
        if (pat[top]) {
            if (c == "|" || c == "(") { word_end(); continue }
            if (c != ")") { add(c); continue }
            word_end()
            if (pat[top]) { pat[top] = 0; op[top] = ";"; cmdpos[top] = 1; continue }
            # That was `esac)`: the ) closes what is around the case.
        }
        if (c == ";") {
            word_end()
            if (substr(text, i, 3) == ";;&") i += 2
            else if (substr(text, i, 2) == ";;" || substr(text, i, 2) == ";&") i++
            else { finish(";"); continue }
            finish(";"); if (cases[top]) pat[top] = 1
            continue
        }
        if (c == "&") {
            if (substr(text, i + 1, 1) == ">") { word_end(); continue }
            word_end()
            if (substr(text, i + 1, 1) == "&") { i++; finish("&&") }
            else { pend[top] = ""; closed[top] = ""; finish(";") }
            continue
        }
        if (c == "|") {
            word_end()
            if (substr(text, i + 1, 1) == "|") { i++; finish("||") }
            else { if (substr(text, i + 1, 1) == "&") i++; finish("|") }
            continue
        }
        if (c == "(") {
            if (inword && word ~ /=$/) { word_end(); push("array"); cmdpos[top] = 0; continue }
            if (inword) {
                j = i + 1; while (substr(text, j, 1) ~ /[ \t]/) j++
                if (substr(text, j, 1) == ")") { i = j; inword = 0; word = ""; next_fn = 1; cmdpos[top] = 1; op[top] = ";"; continue }
            }
            word_end()
            if (substr(text, i + 1, 1) == "(" && cmdpos[top]) { arith(2); op[top] = ""; cmdpos[top] = 0; continue }
            push("("); if (next_fn) { fn[top] = 1; next_fn = 0 }
            continue
        }
        if (c == ")") {
            word_end(); k = K[top] # a `}` just before it closes its own group
            if (k == "$(" || k == "<(") { finish(";"); pop_sub(); continue }
            if (k == "array") { top--; op[top] = ""; continue }
            if (k == "(") { close_group(); continue }
            bad = 1; continue
        }
        add(c)
    }
    word_end(); finish(";")
    if (top != 1 || bad) printf "could not parse this file: an open %s, or a stray )\n", K[top]
}
function squote() {
    while (++i <= n && (c = substr(text, i, 1)) != "\047") if (c == "\n") ln++
}
function arith(depth) {
    i += depth - 1
    while (depth > 0 && ++i <= n) {
        c = substr(text, i, 1)
        if (c == "(") depth++; else if (c == ")") depth--; else if (c == "\n") ln++
    }
}
# A substitution is part of a word of the command around it: save that word.
function open_sub(kind) {
    add("S"); save()
    push(kind)
}
function save() {
    sw[top] = word; si[top] = inword; sl[top] = word_line; sa[top] = after_command; sc[top] = command_line
    sf[top] = next_fn; st[top] = skip_target
    word = ""; inword = 0; after_command = 0; next_fn = 0; skip_target = 0
}
function pop_sub() {
    top--
    word = sw[top]; inword = si[top]; word_line = sl[top]; after_command = sa[top]; command_line = sc[top]
    next_fn = sf[top]; skip_target = st[top]
}
function dollar(    d) {
    d = substr(text, i + 1, 1)
    if (substr(text, i + 1, 2) == "((") { i++; arith(2); return }
    if (d == "(") { i++; open_sub("$("); return }
    if (d == "{") { i++; push("${"); return }
    if (d == "\047" && K[top] != "\"" && K[top] != "${") {
        i++
        while (++i <= n && (c = substr(text, i, 1)) != "\047") { if (c == "\\") i++; if (c == "\n") ln++ }
        return
    }
    if (d == "#" || d == "$") i++
}
function redirect(    d) {
    d = substr(text, i + 1, 1)
    if (d == "(") { word_end(); i++; open_sub("<("); return }
    if (dbl[top]) { word_end(); return }
    if (inword && word ~ /^[0-9]+$/) { inword = 0; word = "" } else word_end()
    if (substr(text, i, 3) == "<<<") { i += 2; skip_target = 1; return }
    if (substr(text, i, 2) == "<<") {
        i++; hd_dash[++nh] = 0
        if (substr(text, i + 1, 1) == "-") { hd_dash[nh] = 1; i++ }
        while (substr(text, i + 1, 1) ~ /[ \t]/) i++
        d = ""
        while (substr(text, i + 1, 1) !~ /[ \t\n;|&)<>]/) { i++; d = d substr(text, i, 1) }
        gsub(/["\047\\]/, "", d); hd[nh] = d; return
    }
    while (substr(text, i + 1, 1) ~ /[>&|]/) i++
    skip_target = 1
}
function heredocs(    h, line, e) {
    for (h = 1; h <= nh; h++)
        while (i < n) {
            line = src[ln]; i += length(line) + 1; ln++
            if (hd_dash[h]) sub(/^\t+/, "", line)
            if (line == hd[h]) break
        }
    nh = 0
}
'

CUR_CMDERR_VIOLATIONS=""
scan_file_command_errexit() {
    local file="$1"
    CUR_CMDERR_VIOLATIONS=""
    case "$(command head -n 1 "$file")" in '#!'*) ;; *) return 0 ;; esac
    command grep -E "$COMMAND_SETE_RE" "$file" >/dev/null || return 0
    command grep -E '(^|[^A-Za-z0-9_])command[[:space:]]|^[[:space:]]*(source|\.)[[:space:]]' "$file" >/dev/null || return 0
    command grep -F -- "$COMMAND_GUARD" "$file" >/dev/null && return 0
    command grep -E "$COMMAND_HARNESS_RE" "$file" >/dev/null && return 0
    CUR_CMDERR_VIOLATIONS="$(command awk "$COMMAND_ERREXIT_AWK" "$file")"
}

# Per-file test body for the unguarded `command` check (reads CUR_FILE).
test_file_command_errexit() {
    scan_file_command_errexit "$CUR_FILE"
    assert_equals "" "$CUR_CMDERR_VIOLATIONS" \
        "$(command basename "$CUR_FILE") uses \`command\` in a form that ends a set -e script on bash 3.2: add COMMAND_GUARD from tests/lint-shell-portability/20-command-errexit.sh after \`set -e\` (#1950)"
}

# command_errexit_scan <body> — scan `set -e` plus <body>. Sets CUR_CMDERR_VIOLATIONS.
command_errexit_scan() {
    command printf '%s\n' '#!/usr/bin/env bash' 'set -euo pipefail' "$1" >"$CMDERR_TMP/case.sh"
    scan_file_command_errexit "$CMDERR_TMP/case.sh"
}

# The forms are in tests/lib/command-errexit-forms.sh. validate-command-errexit.sh runs
# the same ones on a real bash 3.2, so the verdict asserted here is a measured one.
test_negative_case_command_errexit_fires() {
    local CMDERR_TMP form
    CMDERR_TMP="$(command mktemp -d)" || {
        skip_test "mktemp unavailable"
        return 0
    }
    # shellcheck disable=SC2064
    trap "command rm -rf '$CMDERR_TMP'" RETURN

    for form in "${COMMAND_UNSAFE_FORMS[@]}"; do
        command_errexit_scan "$form"
        assert_contains "$CUR_CMDERR_VIOLATIONS" "line " "reported: $form"
        assert_not_contains "$CUR_CMDERR_VIOLATIONS" "could not parse" "parsed: $form"
        command_errexit_scan "$COMMAND_GUARD"$'\n'"$form"
        assert_equals "" "$CUR_CMDERR_VIOLATIONS" "not reported with the guard: $form"
    done
    for form in "${COMMAND_SAFE_FORMS[@]}"; do
        command_errexit_scan "$form"
        assert_equals "" "$CUR_CMDERR_VIOLATIONS" "not reported: $form"
    done

    # Shell text that could hide a site from the tokenizer, or look like one.
    command cat >"$CMDERR_TMP/mixed.sh" <<'EOF'
#!/usr/bin/env bash
set -e
# command false || true
echo "a 'quote" 'command false || true' "${x:-"}"}" # command false || true
cat <<'DOC'
command false || true
it's "unbalanced ( {
DOC
case "$x" in
    a | b) echo "$(case y in y) command false || true ;; esac)" ;;
    *) n=$((1 << 2)) ;;
esac
[[ $x == a* && $y =~ ^(b|c)$ ]] && arr=(one "two" command)
if [[ $x == a ]]; then :; fi
command false 2>&1 >/dev/null || true # line 15
echo "$(echo hi)" && command false \
    --flag || true
EOF
    scan_file_command_errexit "$CMDERR_TMP/mixed.sh"
    assert_equals "line 15: line 16: " \
        "$(command sed -n 's/^\(line [0-9]*: \).*/\1/p' <<<"$CUR_CMDERR_VIOLATIONS" | command tr -d '\n')" \
        "only the real sites are reported, at their own lines"
    assert_not_contains "$CUR_CMDERR_VIOLATIONS" "could not parse" "the mixed fixture parses"

    command printf '%s\n' '#!/bin/sh' 'set -e' '. ./lib.sh' >"$CMDERR_TMP/src.sh"
    scan_file_command_errexit "$CMDERR_TMP/src.sh"
    assert_contains "$CUR_CMDERR_VIOLATIONS" "sourced file" "a set -e script that sources a file is reported"

    command printf '%s\n' 'set -e' 'command false || true' >"$CMDERR_TMP/sourced.sh"
    scan_file_command_errexit "$CMDERR_TMP/sourced.sh"
    assert_equals "" "$CUR_CMDERR_VIOLATIONS" "a file with no shebang is not reported"

    command printf '%s\n' '#!/bin/sh' 'command false || true' >"$CMDERR_TMP/no-e.sh"
    scan_file_command_errexit "$CMDERR_TMP/no-e.sh"
    assert_equals "" "$CUR_CMDERR_VIOLATIONS" "a script without set -e is not reported"

    command printf '%s\n' '#!/bin/sh' 'set -e' 'echo "$(open' 'command false' >"$CMDERR_TMP/open.sh"
    scan_file_command_errexit "$CMDERR_TMP/open.sh"
    assert_contains "$CUR_CMDERR_VIOLATIONS" "could not parse" "a file the scan cannot follow is reported, not passed"
}
