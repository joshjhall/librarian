#!/usr/bin/env bash
# split-verify-kinds.sh — SV_KIND_AWK, the py line scanner of split-verify.sh's
# bash fallback, extracted as a sourced fragment (#1570).
#
# Sourced, not executed. split-verify.sh sources it in place and exits 2 if it
# cannot. It only assigns one string of awk source, so it needs nothing from the
# parent. tests/python/test_py_line_kinds.py runs that string directly and holds
# it to py_line_kinds.py's answers.
# shellcheck disable=SC2034  # SV_KIND_AWK is read by split-verify.sh

# SV_KIND_AWK — load_kinds(FILE, LANG) fills kind[line number] for a py file:
# "k" starts a statement, "c" continues one, "s" starts inside a string, "n" says
# nothing (blank, comment, form feed in the indent). The awk twin of line_kinds() in
# py_line_kinds.py, which carries the reasoning (#1560): only a "k" line may
# close a level, and an "s" line is never a header. A file that does not scan
# cleanly leaves kind[] empty, so nothing is ignored and nothing closes early,
# and sets kunk: the two supply readers then print nothing. Every walk that ends
# a container at a column-zero header skips "s" lines there (#1569), or a `def`
# in a string would leave the members after it demanded by nobody.
# ks[1..kn] is `stack` there, with the same entries (#1569); kj is `joined`.
# close_levels(): pop the members (si[]) a statement at indent IND left; IND must
# be a PREFIX of the member indent, since a tab counts as one character.
SV_KIND_AWK='
function kind_of(line,   n, i, c, k, top, lit, q) {
    sub(/\r$/, "", line)
    k = (kn > 0 || kj) ? "c" : (line ~ /^[ \t\r]*([#\013\014]|$)/) ? "n" : "k"
    for (i = 1; i <= kn; i++) if (ks[i] ~ /^[sf:]/) k = "s"
    kj = 0
    n = length(line)
    i = 1
    while (i <= n) {
        c = substr(line, i, 1)
        top = (kn > 0) ? ks[kn] : ""
        if (top ~ /^[sf:]/) {
            lit = substr(top, 1, 1)
            q = substr(top, 2)
            if (c == "\\") {
                kj = (i == n)
                i += (lit != "s" && substr(line, i + 1, 1) == "{") ? 1 : 2
            }
            else if (substr(line, i, length(q)) == q) {
                if (lit == ":") kbad = 1
                kn--
                i += length(q)
            }
            else if (lit == "f" && substr(line, i, 2) == "{{") i += 2
            else {
                if (lit != "s" && c == "{") ks[++kn] = "F"
                else if (lit == ":" && c == "}") kn--
                i++
            }
            continue
        }
        if (c == "#") break
        if (c == "\"" || c == "\047") {
            q = (substr(line, i, 3) == (c c c)) ? (c c c) : c
            lit = (i > 3) ? substr(line, i - 3, 3) : substr(line, 1, i - 1)
            lit = (lit ~ /(^|[^A-Za-z0-9_])([rR]?[fFtT]|[fFtT][rR])$/) ? "f" : "s"
            ks[++kn] = lit q
            i += length(q)
            continue
        }
        if (c == "\\") { if (i < n) kbad = 1; kj = 1 }
        else if (c == "(") ks[++kn] = ")"
        else if (c == "[") ks[++kn] = "]"
        else if (c == "{") ks[++kn] = "}"
        else if (index(")]}", c)) {
            if (top != c && !(top == "F" && c == "}")) { kbad = 1; return k }
            kn--
        }
        else if (c == ":" && top == "F") ks[kn] = ":" substr(ks[kn - 1], 2)
        i++
    }
    if (kn > 0 && ks[kn] ~ /^[sf:]/ && length(ks[kn]) == 2 && !kj) kbad = 1
    return k
}
function load_kinds(file, lang,   line, n) {
    if (lang != "py") return
    while (!kbad && (getline line < file) > 0) { n++; kind[n] = kind_of(line) }
    close(file)
    kunk = (kbad || kn > 0)
    if (kunk) for (; n > 0; n--) delete kind[n]
}
function close_levels(ind) {
    while (sd > 0 && substr(si[sd], 1, length(ind)) == ind) sd--
}'
