#!/usr/bin/env bash
# loc-attributes-awk.sh — LOC_ATTR_AWK, the awk half of loc_attributes.py for the
# sizing scanners' bash fallbacks, extracted as a sourced fragment (#1623).
#
# Sourced, not executed. sizing.sh and split-verify.sh source it in place, and each
# exits 2 if it cannot. It only assigns one string of awk source, so it needs
# nothing from the parent shell.
#
# It answers which lines a Rust or Swift ATTRIBUTE marks. The unit segmenters
# stay in each host, in its `unit-segmenters-awk` region, and the two halves call
# each other: fold_line() calls is_unit_header(), which calls bare_attributes().
# awk resolves function names over the whole program, so a host may put this
# string anywhere in it, but must always pass both.
#
# The plugins install independently, so each carries a copy. The two are kept in
# sync by tests/validate-shared-scanner-sync.sh; this header is not compared.
#
# NB: no apostrophes in the awk source. It is one single-quoted shell string, so
# one would end it. Write \047.
# shellcheck disable=SC2034  # LOC_ATTR_AWK is read by the scripts that source this

# >>> shared:loc-attributes-awk (kept in sync with check-decomposition/loc-attributes-awk.sh by tests/validate-shared-scanner-sync.sh)
LOC_ATTR_AWK='
# attr_token_limit: the most tokens an attribute reader takes from one line, or
# from one attribute over all its lines in fold_line() (#1636). The awk half of
# ATTR_TOKEN_LIMIT in the .py primaries, which carries the reasoning.
function attr_token_limit() { return 10000 }
# args_end: length of the parenthesized argument list S opens with, or 0 when it
# does not close on this line, or not within args_left tokens, which the caller
# sets and this counts down. The awk half of args_end() in the .py primaries. A run of # is a token with or without the
# quote after it, or a long one takes quadratic time (#1635).
function args_end(s,   at, depth, tok, closer, n) {
    at = 0; depth = 0
    while (args_left-- > 0 && match(s, /#+"?|\/\*|"([^"\\]|\\.)*"|[()"]/)) {
        tok = substr(s, RSTART, RLENGTH)
        at += RSTART + RLENGTH - 1
        s = substr(s, RSTART + RLENGTH)
        if (tok == "\"") return 0
        if (tok == "/*" || tok ~ /^#.*"$/) {
            closer = (tok == "/*") ? "*/" : "\"" substr(tok, 1, length(tok) - 1)
            n = index(s, closer)
            if (!n) return 0
            at += n + length(closer) - 1
            s = substr(s, n + length(closer))
        }
        else if (tok == "(") depth++
        else if (tok == ")" && --depth == 0) return at
    }
    return 0
}
# bare_attributes: LINE with the arguments of its leading Swift attributes
# dropped (#1587). The awk half of bare_attributes() in the .py primaries,
# which carries the reasoning. Every function that matches a Swift
# attribute calls it, so no caller has to.
function bare_attributes(line, lang,   out, tok, n) {
    if (lang != "swift" || !index(line, "@")) return line
    out = ""; args_left = attr_token_limit()
    while (args_left-- > 0 && match(line, /^[ \t]*@?[A-Za-z_][A-Za-z0-9_.]*/)) {
        tok = substr(line, 1, RLENGTH)
        out = out tok
        line = substr(line, RLENGTH + 1)
        if (!index(tok, "@") || substr(line, 1, 1) != "(") continue
        n = args_end(line)
        if (!n) break
        out = out " "
        line = substr(line, n + 1)
    }
    return out line
}
# fold_line: line number I as a segmenter should read it. Where an item starts
# on the line that closes a multi-line attribute, that line reads as if the
# attribute had been written on one line (#1612), and fold_done is 1. Where a
# multi-line attribute closes with no item after it, fold_done is 2. It is
# STREAMING and only fold_lines() calls it. The open attribute is held in
# fold_from (the line it opened on), fold_head, fold_mark, fold_depth, fold_col
# (the column its line starts at), fold_left (how many more tokens it may have)
# and fold_close, where a backslash stands for
# the end of a string with escapes.
# Read content (blank and comment counts) from the original line.
function fold_line(line, lang, i,   rest, tok, text, n, k, was_open, opener, col) {
    fold_done = 0
    if (lang != "rs" && lang != "swift") return line
    opener = (lang == "swift") ? "@" : "#["
    col = match(line, /[^ \t]/)
    if (fold_close == "" && col <= fold_col && index(substr(line, col), opener) == 1) fold_depth = 0
    if (fold_depth && line !~ /^[ \t]/ && is_unit_header(line, lang)) fold_depth = 0
    if (!fold_depth) {
        if (!index(line, opener)) return line
        fold_head = ""; fold_close = ""; fold_col = col; fold_from = i
        fold_left = attr_token_limit()
    }
    was_open = fold_depth
    rest = line
    while (1) {
        # Over the limit, the attribute is dropped and its lines stay as they are.
        if (fold_left-- <= 0) { fold_depth = 0; fold_close = ""; return line }
        if (fold_close != "") {
            if (fold_close == "\\") n = match(rest, /^([^"\\]|\\.)*"/) ? RLENGTH : 0
            else {
                n = index(rest, fold_close)
                if (n) n += length(fold_close) - 1
            }
            if (!n) break
            rest = substr(rest, n + 1)
            fold_close = ""
        } else if (fold_depth) {
            n = match(rest, /"""|"|\/\/|\/\*|[][()]|\047\\?[][()"]\047/)
            tok = n ? substr(rest, n, RLENGTH) : ""
            if (tok ~ /^"/) {
                # The r and # that lead a raw string are part of its token.
                # Read back from the quote: a pattern that starts with the
                # run of # takes quadratic time on a long one.
                k = n
                while (k > 1 && substr(rest, k - 1, 1) == "#") k--
                if (k > 1 && substr(rest, k - 1, 1) == "r") k--
                if (k < n) { tok = substr(rest, k, n - k + 1); n = k }
            }
            text = n ? substr(rest, 1, n - 1) : rest
            gsub(/[ \t\r]+/, "", text)
            fold_head = fold_head text
            if (!n || tok == "//") break
            rest = substr(rest, n + length(tok))
            if (tok ~ /^\047/) continue
            if (tok == "/*") fold_close = "*/"
            else if (tok == "\"\"\"") fold_close = tok
            else if (tok == "\"") fold_close = "\\"
            else if (tok ~ /"$/) { gsub(/[r"]/, "", tok); fold_close = "\"" tok }
            else if (tok == "(" || tok == "[") {
                fold_depth++
                if (tok == "(") fold_head = fold_head tok
            } else {
                fold_depth--
                if (tok == ")" || !fold_depth) fold_head = fold_head tok
                fold_mark = length(fold_head)
            }
        } else if (fold_head != "" && match(rest, /^[ \t]*\/\*/) && (n = index(substr(rest, RLENGTH + 1), "*/"))) {
            # A block comment between two attributes, or before the item.
            rest = substr(rest, RLENGTH + n + 2)
        } else {
            if (lang == "rs") n = match(rest, /^[ \t]*#\[/)
            else n = match(rest, /^[ \t]*@?[A-Za-z_][A-Za-z0-9_.]*\(?/)
            if (!n) break
            tok = substr(rest, 1, RLENGTH)
            if (tok ~ /[[(]$/) {
                if (lang == "swift" && !index(tok, "@")) break
                fold_depth = 1
            }
            fold_head = fold_head tok
            rest = substr(rest, length(tok) + 1)
        }
    }
    if (!was_open || fold_depth) return line
    tok = substr(fold_head rest, fold_mark + 1)
    sub(/^[ \t\r]+/, "", tok)
    if (tok == "" || tok ~ /^\/[\/*]/) { fold_done = 2; return line }
    fold_done = 1
    return fold_head rest
}
# fold_lines: fill V[1..N] with the lines L[1..N] as a segmenter should read
# them. The awk half of read_attributes() in the .py primaries, which carries
# the reasoning. fold_open[i] is the line on which the attributes closed by the
# folded line i opened, and is unset for every other line.
function fold_lines(L, V, n, lang,   i, k, inside) {
    fold_depth = 0; fold_col = 0; fold_from = 0
    fold_head = ""; fold_close = ""
    split("", fold_open)
    for (i = 1; i <= n; i++) {
        V[i] = fold_line(L[i], lang, i)
        if (!fold_done) continue
        inside = i - 1
        if (fold_done == 1) fold_open[i] = fold_from
        else if (L[i] !~ /^[\])]/) inside = i
        for (k = fold_from + 1; k <= inside; k++) if (V[k] !~ /^[ \t]/) V[k] = " " V[k]
    }
}
# is_cfg_test: a column-zero Rust line with a `cfg` attribute that holds in test
# builds only (#1221). The awk half of CFG_TEST_SRC in the .py primaries, which
# carries the reasoning. is_attr_test() and the whole-file region rule of each
# host both call it, so the two cannot disagree.
#
# awk has no lookahead, so `other` spells out an argument that is not `test`, one
# letter at a time from the end of the word. No gsub(): in mawk it is quadratic in the
# number of replacements.
function is_cfg_test(line,    str, nest, arg, other, i) {
    if (!index(line, "#[cfg(")) return 0
    if (cfg_test_rx == "") {
        str = "\"([^\"\\\\]|\\\\.)*\""
        nest = "[(]([^()\"]|" str ")*[)]"
        for (i = 0; i < 2; i++) nest = "[(]([^()\"]|" str "|" nest ")*[)]"
        nest = str "|" nest
        arg = "([^(),\"]|" nest ")*"
        other = "[ \t]*([^(),\" \t]|" nest ")" arg
        for (i = 4; i > 0; i--)
            other = "(([^(),\"" substr("test", i, 1) (i == 1 ? " \t" : "") "]|" nest ")" arg "|" substr("test", i, 1) other ")?"
        cfg_test_rx = "^(#\\[([^]\"]|" str ")*\\][ \t]*)*#\\[cfg[(][ \t]*(test|all[(]([ \t]*" other ",)*[ \t]*test[ \t]*(," arg ")*[)])[ \t]*[)]\\]"
    }
    return line ~ cfg_test_rx
}
# is_attr_test: an ATTRIBUTE line marking the NEXT unit as test code —
# Rust #[test]/#[cfg(test)], swift-testing @Test. The awk half of
# ATTR_TEST_RE in the .py primaries (#728), replacing what was a hardcoded
# `lang == "rs"` test inline in the segmenter loop.
#
# `@Test\b` has no POSIX ERE spelling (no \b), so the boundary is written
# explicitly as "not an identifier character" — with an end-of-string
# alternative, since a bare `@Test` line has nothing after it. Other
# attributes may precede the test one on its line (#1511).
function is_attr_test(line, lang) {
    line = bare_attributes(line, lang)
    if (lang == "rs") {
        sub(/^[ \t]+/, "", line)
        return is_cfg_test(line) || line ~ /^(#\[([^\]"]|"([^"\\]|\\.)*")*\][ \t]*)*#\[test\]/
    }
    if (lang == "swift") return line ~ /^[ \t]*(@[A-Za-z_][A-Za-z0-9_.]*[ \t]+)*@Test([^A-Za-z0-9_]|$)/
    return 0
}
# is_attr_item: an attribute sharing its LINE with the item it marks
# (#1511), so it is spent there. The awk half of ATTR_ITEM_RE.
function is_attr_item(line, lang) {
    line = bare_attributes(line, lang)
    if (lang == "rs") return line ~ /^(#\[([^\]"]|"([^"\\]|\\.)*")*\][ \t]*)+[A-Za-z_:]/
    if (lang == "swift") return line ~ /^(@[A-Za-z_][A-Za-z0-9_.]*[ \t]+)+[A-Za-z_]/
    return 0
}
# attr_pending: whether a test attribute is waiting to mark a unit once LINE
# is read. The awk half of attr_pending() in the .py primaries, which
# carries the reasoning: only a column-zero attribute sets the flag (#727),
# and any column-zero item that is not a unit header clears it (#1511). On a
# header the caller consumes the flag. EVERY segmenter loop must call this
# on every column-zero line, or two loops disagree about what is a test.
function attr_pending(line, lang, is_hdr, cur) {
    if ((lang != "rs" && lang != "swift") || line ~ /^[ \t]/) return cur
    if (!is_hdr && is_attr_item(line, lang)) return 0
    if (is_attr_test(line, lang)) return 1
    return cur && (is_hdr || line ~ /^([\])}#@\r]|\/\/|\/?\*|$)/)
}
# code_text: S without its comments, strings and char literals. The awk half of
# NON_CODE_RE in the .py primaries: one left-to-right pass, so whichever
# starts first owns the text inside it, and one left open runs to the end of
# the line. A lone quote mark is a lifetime and stays.
function code_text(s,    out, tok, n, tail) {
    out = ""
    while (match(s, /\/\/|\/\*|r#*"|"|\047/)) {
        tok = substr(s, RSTART, RLENGTH)
        out = out substr(s, 1, RSTART - 1)
        s = substr(s, RSTART)
        if (tok == "//") return out
        if (tok == "\"") {
            if (!match(s, /^"([^"\\]|\\.)*"/)) return out
            s = substr(s, RLENGTH + 1)
        } else if (tok == "\047") {
            if (!match(s, /^\047(\\.[^\047]*|[^\047\\]|[^ -~]+)\047/)) {
                out = out tok
                RLENGTH = 1
            }
            s = substr(s, RLENGTH + 1)
        } else {
            tail = (tok == "/*") ? "*/" : "\"" substr(tok, 2, length(tok) - 2)
            s = substr(s, length(tok) + 1)
            n = index(s, tail)
            if (!n) return out
            s = substr(s, n + length(tail))
        }
    }
    return out s
}
# marked_block_end: last line of the block a marked non-unit item at line
# ITEM opens, or 0. The awk half of marked_block_end() in the .py primaries:
# a test attribute over a block macro marks that block and nothing after it
# (#1511), up to the first column-zero closer at or before LIMIT.
function marked_block_end(src, item, limit,    n) {
    if (code_text(src[item]) !~ /[[({][ \t\r]*$/) return 0
    for (n = item + 1; n <= limit; n++) if (src[n] ~ /^[\])}]/) return n
    return 0
}'
# <<< shared:loc-attributes-awk
