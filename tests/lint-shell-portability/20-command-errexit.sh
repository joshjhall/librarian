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
# Sourcing tests/lib/harness.sh counts as the guard: it has the line. Either must be a
# whole line outside any function. Between `set -e` and that line there may be no tested
# `command x`, call to a function in the file, or sourced file. A
# file with no shebang is only ever sourced, so the script that sources it has to have
# the guard.
#
# Three forms are reported in every file, because the guard itself breaks them on bash 3.2:
#   - `command x &`. $! is then a wrapper, and killing it leaves x running. Write `x &`.
#   - `command` as an argument, such as `bounded_run 5 command x`. That wrapper launches
#     its arguments with `&`, so it has the same problem. Pass `x`.
#   - `command` with a builtin that changes the shell, such as `command export`. It runs
#     in a subshell and changes nothing. Write the bare name, or `builtin`.
#
# NOT COVERED: `command` in an array that is run later; a script written from a heredoc, or passed as a string to `bash -c`,
# `eval` or `trap`; a whole `if`, `case` or loop that is tested (`done || true`); and
# `set -e` inside `$(…)`, where bash 3.2 otherwise turns it off.

# shellcheck disable=SC2016 # the literal line
COMMAND_GUARD='[ "${BASH_VERSINFO[0]}" -ge 5 ] || command() { if [[ " cd echo printf read " == *" ${1-} "* ]]; then builtin "$@"; else (builtin command "$@"); fi; }'

COMMAND_SETE_RE='^[[:space:]]*set -([a-zA-Z]*e|o errexit)'
# The builtins that the guard breaks: they change the shell that runs them.
COMMAND_SHELL_BUILTINS='. alias bg break continue declare disown enable eval exec exit export fg getopts hash let local mapfile popd pushd readarray readonly return set shift shopt source trap typeset ulimit umask unalias unset wait'
COMMAND_HARNESS_RE='^[[:space:]]*(source|\.) .*lib/harness\.sh"?([[:space:]]|$)'

# The tokenizer. It keeps a stack of open constructs, and for each `command x` decides
# at the next operator whether its failure is tested. awk, because a shell loop over
# every character is minutes of CI. MODE picks what to report:
#   tested  each site that needs the guard
#   before  the text above the guard: a tested site, a call to a function or a sourced
#           file, from line FROM on, where `set -e` is. Or a guard that is inside a
#           function, a string or a heredoc
#   misuse  the three forms that the guard breaks
# shellcheck disable=SC2016 # awk program
COMMAND_ERREXIT_AWK='
function report(ln, why, mode) {
    if (mode != MODE || (mode == "before" && ln < FROM)) return
    if (!(ln in seen)) { seen[ln] = 1; printf "line %d: %s: %s\n", ln, why, trim(src[ln]) }
}
function trim(s) { sub(/^[ \t]+/, "", s); return s }
function push(kind) {
    top++
    K[top] = kind; cond[top] = 0; neg[top] = 0; piped[top] = 0; pend[top] = ""
    held[top] = ""; cases[top] = 0; pat[top] = 0; dbl[top] = 0; cmdpos[top] = 1; op[top] = ";"; launched[top] = 0
    safe[top] = (top > 1 ? safe[top - 1] : 0); fn[top] = (top > 1 ? fn[top - 1] : 0); closed[top] = ""
    if (kind == "$(" || kind == "`") { safe[top] = 1; fn[top] = 0 }
}
function flag_all(list, why,    a, n, k) {
    n = split(list, a, " ")
    for (k = 1; k <= n; k++) { report(a[k], why, "tested"); if (!fn[top] && why == "tested") report(a[k], "runs before the guard", "before") }
}
# An operator ends the current command. o is the operator.
function finish(o) {
    if (o == "&" && launched[top]) report(launched[top], "$! is not the tool", "misuse")
    if (o == "&") { pend[top] = ""; closed[top] = ""; o = ";" }
    if (o != "nl" || op[top] == "") launched[top] = 0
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
    inword = 0; w = word; word = ""; prev = last; last = w
    if (dbl[top]) { if (w == "]]") dbl[top] = 0; return }
    if (want_in[top] && w == "in") { want_in[top] = 0; pat[top] = 1; cmdpos[top] = 1; return }
    if (pat[top]) { if (w == "esac") { pat[top] = 0; cases[top]--; cmdpos[top] = 0; op[top] = "" } return }
    if (want_name) { want_name = 0; defined[w] = 1; next_fn = 1; op[top] = ";"; cmdpos[top] = 1; return }
    if (after_command) {
        launched[top] = command_line
        if (w == "--" || w == "-p") { after_command = 2; return }
        if (index(" " BUILTINS " " (after_command == 2 ? "cd printf read " : ""), " " w " ")) report(command_line, "changes only a subshell", "misuse")
        after_command = 0
        if (w !~ /^-p?[vV]/ && !safe[top]) pend[top] = pend[top] command_line " "
        op[top] = ""; return
    }
    if (skip_target) { skip_target = 0; return }
    if (!cmdpos[top]) {
        if (w == "command" && prev != "builtin" && K[top] != "array") report(word_line, "another command runs this `command`", "misuse")
        op[top] = ""; return
    }
    if (w == "if" || w == "while" || w == "until" || w == "elif") { cond[top]++; op[top] = ";"; return }
    if (w == "then" || w == "do") { if (cond[top]) cond[top]--; op[top] = ";"; return }
    if (w == "else") { op[top] = ";"; return }
    if (w == "function") { want_name = 1; return }
    if (w == "time" || (w == "-p" && timed)) { timed = 1; op[top] = ";"; return }
    timed = 0
    if (w == "!") { neg[top] = 1; op[top] = ";"; return }
    if (w == "{") { push("{"); if (next_fn) { fn[top] = 1; next_fn = 0 } return }
    if (w == "}" && K[top] == "{") { close_group(); return }
    if (w == "[[") { dbl[top] = 1; cmdpos[top] = 0; op[top] = ""; return }
    if (w == "case") { cases[top]++; want_in[top] = 1; cmdpos[top] = 0; op[top] = ""; return }
    if (w == "esac") { if (cases[top]) cases[top]--; cmdpos[top] = 0; op[top] = ""; return }
    if (w ~ /^[A-Za-z_][A-Za-z0-9_]*(\[[^]]*\])?[+]?=/) { op[top] = ""; return }
    if (w == "command") { after_command = 1; command_line = word_line; cmdpos[top] = 0; op[top] = ""; return }
    if ((w in defined) && !fn[top] && !safe[top]) report(word_line, "calls a function before the guard", "before")
    if ((w == "." || w == "source") && !safe[top]) { report(word_line, "sourced file", "tested"); if (!fn[top]) report(word_line, "sourced before the guard", "before") }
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
            if (c == "\047" && (K[top - 1] != "\"" || pattern[top])) { squote(); continue }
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
            else finish("&")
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
            # `f()`, `f ()` or `function f()`: a function definition.
            j = i + 1; while (substr(text, j, 1) ~ /[ \t]/) j++
            if (substr(text, j, 1) == ")") { i = j; if (inword) last = word; defined[last] = 1; inword = 0; word = ""; want_name = 0; next_fn = 1; cmdpos[top] = 1; op[top] = ";"; continue }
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
    if (MODE == "before") { if (top != 1 || bad) print "the guard is inside a function, a string or a heredoc" }
    else if (top != 1 || bad) printf "could not parse this file: an open %s, or a stray )\n", K[top]
}
function squote() {
    while (++i <= n && (c = substr(text, i, 1)) != "\047") if (c == "\n") ln++
    if (i > n) bad = 1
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
    if (d == "{") {
        i++; push("${")
        # Inside double quotes, a single quote still quotes in a pattern: "${x%%\047}\047*}".
        pattern[top] = (substr(text, i + 1, 200) ~ /^!?[A-Za-z0-9_@*]+(\[[^]]*\])?[%#\/]/)
        return
    }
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
    for (h = 1; h <= nh; h++) {
        ended = 0
        while (i < n && !ended) {
            line = src[ln]; i += length(line) + 1; ln++
            if (hd_dash[h]) sub(/^\t+/, "", line)
            ended = (line == hd[h])
        }
        if (!ended) bad = 1
    }
    nh = 0
}
'

CUR_CMDERR_VIOLATIONS=""

# _command_scan <mode> [file] — run the tokenizer on a file or stdin, and add what it
# prints to CUR_CMDERR_VIOLATIONS. A scan that fails is a violation, not a clean file.
_command_scan() {
    local out mode="$1"
    shift
    out="$(command awk -v MODE="$mode" -v FROM="$COMMAND_SETE_LINE" -v BUILTINS="$COMMAND_SHELL_BUILTINS" "$COMMAND_ERREXIT_AWK" "$@")" ||
        out="the scan failed: $out"
    CUR_CMDERR_VIOLATIONS+="${CUR_CMDERR_VIOLATIONS:+${out:+$'\n'}}$out"
}

# _command_guard_line <file> — print the number of the line that is the guard, or that
# sources the harness. Prints nothing when there is none.
_command_guard_line() {
    local n line
    while IFS=: read -r n line; do
        line="${line#"${line%%[![:space:]]*}"}"
        if [ "$line" = "$COMMAND_GUARD" ] || [[ $line =~ $COMMAND_HARNESS_RE ]]; then
            command printf '%s\n' "$n"
            return 0
        fi
    done < <(command grep -nE 'command\(\) \{|lib/harness\.sh' "$1")
}

scan_file_command_errexit() {
    local file="$1" guard COMMAND_SETE_LINE=0
    CUR_CMDERR_VIOLATIONS=""
    command grep -E '(^|[^A-Za-z0-9_])command[[:space:]]|^[[:space:]]*(source|\.)[[:space:]]' "$file" >/dev/null || return 0
    _command_scan misuse "$file"
    case "$(command head -n 1 "$file")" in '#!'*) ;; *) return 0 ;; esac
    COMMAND_SETE_LINE="$(command grep -nE "$COMMAND_SETE_RE" "$file" | command sed -n '1s/:.*//p')"
    [ -n "$COMMAND_SETE_LINE" ] || return 0
    guard="$(_command_guard_line "$file")"
    if [ -z "$guard" ]; then
        _command_scan tested "$file"
    else
        _command_scan before < <(command head -n "$((guard - 1))" "$file")
    fi
}

# Per-file test body for the unguarded `command` check (reads CUR_FILE).
test_file_command_errexit() {
    scan_file_command_errexit "$CUR_FILE"
    assert_equals "" "$CUR_CMDERR_VIOLATIONS" \
        "$(command basename "$CUR_FILE") uses \`command\` in a form that fails on bash 3.2. For a tested site, add COMMAND_GUARD from tests/lint-shell-portability/20-command-errexit.sh after \`set -e\`; for the others, see that file (#1950)"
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

    # A guard that does not take effect, or takes effect too late. Each is <reason>|<body>.
    local inside="the guard is inside a function, a string or a heredoc"
    for form in "line 4: tested|# $COMMAND_GUARD"$'\ncommand false || true' \
        'line 3: runs before the guard|command false || true'$'\n'"$COMMAND_GUARD" \
        "$inside|f() {"$'\n'"$COMMAND_GUARD"$'\n}\ncommand false || true' \
        $'line 4: calls a function before the guard|f() { command false; }\nf || true\n'"$COMMAND_GUARD" \
        $'line 4: calls a function before the guard|f () { command false; }\nf || true\n'"$COMMAND_GUARD" \
        $'line 4: calls a function before the guard|function f { command false; }\nf || true\n'"$COMMAND_GUARD" \
        $'line 3: sourced before the guard|. ./lib.sh\nlib_fn || true\n'"$COMMAND_GUARD" \
        $'line 4: tested|# . "$D/lib/harness.sh"\ncommand false || true' \
        $'line 3: runs before the guard|command false || true\n. "$D/lib/harness.sh"' \
        "$inside|"$'f() {\n. "$D/lib/harness.sh"\n}\ncommand false || true' \
        "$inside|cat <<'DOC'"$'\n'"$COMMAND_GUARD"$'\nDOC\ncommand false || true'; do
        command_errexit_scan "${form#*|}"
        assert_contains "$CUR_CMDERR_VIOLATIONS" "${form%%|*}" "reported in spite of the guard text: ${form#*|}"
        assert_not_contains "$CUR_CMDERR_VIOLATIONS" "could not parse" "parsed: ${form#*|}"
    done
    command_errexit_scan $'f() {\n    command false\n}\nif true; then\n    '"$COMMAND_GUARD"$'\n    f || true\nfi'
    assert_equals "" "$CUR_CMDERR_VIOLATIONS" "a function above the guard runs after it, and the guard may be indented"

    command_errexit_scan $'source "$D/lib/harness.sh"\ncommand false || true'
    assert_equals "" "$CUR_CMDERR_VIOLATIONS" "sourcing the harness counts as the guard"

    # What the guard breaks is reported with the guard in place.
    for form in 'command sleep 1 &' 'command sleep 1&' 'command sleep 1 2>&1& wait' 'command sleep 1 >/dev/null 2>&1 &' 'true | command cat &' \
        'bounded_run 5 command sleep 9' 'x="$(bounded_run 5 command sleep 9)" || true' \
        'command -- cd /' 'command -p read -r x' 'command -- export A=1' \
        'command export A=1' 'command . ./lib.sh' 'f() { command exec true; }'; do
        command_errexit_scan "$COMMAND_GUARD"$'\n'"$form"
        assert_contains "$CUR_CMDERR_VIOLATIONS" "line 4: " "reported with the guard: $form"
    done
    for form in 'sleep 1 &' '(command sleep 1) &' 'command true; sleep 1 &' 'command true && echo "a & b"' \
        'command true 2>&1' 'command -p ls' 'echo "command"' 'tools=(command)' $'command true\nsleep 1 &'; do
        command_errexit_scan "$COMMAND_GUARD"$'\n'"$form"
        assert_equals "" "$CUR_CMDERR_VIOLATIONS" "not reported with the guard: $form"
    done

    local awk_program="$COMMAND_ERREXIT_AWK"
    COMMAND_ERREXIT_AWK='BEGIN { exit 3 }'
    command_errexit_scan 'command false || true'
    assert_contains "$CUR_CMDERR_VIOLATIONS" "the scan failed" "a scan that fails is reported, not passed"
    COMMAND_ERREXIT_AWK="$awk_program"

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
if [[ $x == a ]]; then :; fi; y="${x%%'"'*}${x:-'}"
command false 2>&1 >/dev/null || true # line 15
echo "$(echo hi)" && command false \
    --flag || true
EOF
    scan_file_command_errexit "$CMDERR_TMP/mixed.sh"
    assert_equals "line 15: line 16: " \
        "$(command sed -n 's/^\(line [0-9]*: \).*/\1/p' <<<"$CUR_CMDERR_VIOLATIONS" | command tr -d '\n')" \
        "only the real sites are reported, at their own lines"
    assert_not_contains "$CUR_CMDERR_VIOLATIONS" "could not parse" "the mixed fixture parses"

    # bash 3.2 cannot parse these, so they are not in the shared table.
    for form in $'case a in\na) : ;&\nb) command false || true ;;\nesac' \
        $'case a in\na) : ;;&\nb) command false || true ;;\nesac' \
        $'true |& cat\n:\ncommand false || true'; do
        command_errexit_scan "$form"
        assert_contains "$CUR_CMDERR_VIOLATIONS" "line 5: tested" "reported at its line: $form"
    done

    command printf '%s\n' '#!/bin/sh' 'set -o errexit' 'command false || true' >"$CMDERR_TMP/o.sh"
    scan_file_command_errexit "$CMDERR_TMP/o.sh"
    assert_contains "$CUR_CMDERR_VIOLATIONS" "line 3: tested" "set -o errexit counts as set -e"

    command printf '%s\n' '#!/bin/sh' '. ./lib.sh' 'command false || true' 'set -e' "$COMMAND_GUARD" >"$CMDERR_TMP/late.sh"
    scan_file_command_errexit "$CMDERR_TMP/late.sh"
    assert_equals "" "$CUR_CMDERR_VIOLATIONS" "a site above set -e is not reported when the guard follows set -e"

    command printf '%s\n' '#!/bin/sh' 'set -e' '. ./lib.sh' >"$CMDERR_TMP/src.sh"
    scan_file_command_errexit "$CMDERR_TMP/src.sh"
    assert_contains "$CUR_CMDERR_VIOLATIONS" "sourced file" "a set -e script that sources a file is reported"

    # A library runs under the guard of the script that sources it, so what the guard breaks
    # is reported with no shebang, and with no `set -e`.
    command printf '%s\n' 'f() {' 'command sleep 1 &' '}' >"$CMDERR_TMP/lib.sh"
    scan_file_command_errexit "$CMDERR_TMP/lib.sh"
    assert_contains "$CUR_CMDERR_VIOLATIONS" 'line 2: $! is not the tool' "reported in a file with no shebang"
    command printf '%s\n' '#!/bin/sh' 'bounded_run 5 command sleep 9' >"$CMDERR_TMP/lib.sh"
    scan_file_command_errexit "$CMDERR_TMP/lib.sh"
    assert_contains "$CUR_CMDERR_VIOLATIONS" "line 2: another command runs this" "reported in a script without set -e"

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
