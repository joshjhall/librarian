#!/usr/bin/env bash
# ship-issue — non-lossy split verification (portable bash fallback)
#
# A reviewer that suggests a decomposition is cheap to ignore; a reviewer that
# suggests one AND can PROVE the split lost nothing is cheap to accept. This tool
# is that proof (issue #695, AC8). Five mechanical checks:
#
#   1. LOC CONSERVATION  — production LOC across results ~= original, modulo new
#      import/mod/__init__ boilerplate (SPLIT_LOC_TOLERANCE, default 40).
#   2. UNIT PRESERVATION — every top-level unit present before is present after.
#      An inline Rust test module whose members ALL survive at top level counts
#      as preserved (#1497).
#   3. FAN-IN RESOLUTION — a unit referenced before is still defined-or-referenced
#      somewhere after, so no call site dangles.
#   4. MARKDOWN REACHABILITY — every heading that MOVED out is reachable by a link
#      from the post-split original. A split that moves prose out but leaves no
#      link has LOST content, not decomposed it.
#   5. MEMORY-BUNDLE INDEX LINE (#729) — a concept extracted from a memory bundle
#      is named by an index. This turns the scanner's "AND add its index line"
#      from advisory prose into a checkable rule: half-following it produces a
#      memory that is written but never recallable (#697), silently.
#
# Usage: split-verify.sh <original-file> <post-split-original> [<result-file> ...]
#
# ARGUMENT CONTRACT. <original-file> is the PRE-split snapshot (typically
# `git show HEAD:path > /tmp/before.ext`). The FIRST result argument is the
# POST-split original — the same logical file after the split. Remaining results
# are the files content moved INTO. The first/rest distinction is load-bearing
# for the markdown check: a file linking to itself proves nothing about
# reachability, so only the "moved into" files count as link destinations.
#
# Output: TSV to stdout: file\tline\tcategory\tevidence\tcertainty
#   category is one of: split-loc-drift, split-unit-lost, split-fanin-dangling,
#   split-heading-unreachable, split-memory-orphan, split-verified
#
# Exit codes:
#   0 = verification ran (findings may or may not exist)
#   1 = usage error, or a named file is missing
#   2 = required runtime absent (fail loud — never a silent "no findings")
#
# Note: Uses full paths for commands per project shell-scripting conventions.
#
# Runtime: Python 3.11+ primary (split-verify.py) with this bash script as the
# portable fallback. SPLIT_VERIFY_FORCE_BASH=1 forces this bash body.
# See CLAUDE.md § Key conventions (runtime policy).
set -euo pipefail

# --- runtime selection: prefer python3>=3.11, else this bash fallback --------
_here="$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)"
if [ "${SPLIT_VERIFY_FORCE_BASH:-0}" != "1" ] && [ -f "$_here/split-verify.py" ] &&
    command -v python3 >/dev/null 2>&1 &&
    python3 -c 'import sys; sys.exit(0 if sys.version_info >= (3, 11) else 1)' 2>/dev/null; then
    exec python3 "$_here/split-verify.py" "$@"
fi

if [ "$#" -lt 2 ]; then
    echo "Usage: split-verify.sh <original-file> <post-split-original> [<result-file> ...]" >&2
    exit 1
fi

if ! command -v awk >/dev/null 2>&1; then
    echo "Error: ship-issue split verification requires either python3>=3.11 or awk; found neither." >&2
    echo "  Install python3.11+ (preferred), or a POSIX awk (gawk/mawk/nawk)." >&2
    echo "  This tool refuses to report 'verified' when it cannot verify." >&2
    exit 2
fi

ORIGINAL="$1"
shift
POST_ORIGINAL="$1"
# An ARRAY, not a space-joined string: a result path containing a space or glob
# character (`docs/getting started.md` is entirely plausible for prose, which is
# what this tool's markdown arm exists for) would otherwise word-split into two
# nonexistent paths. bash 3.2 has indexed arrays — only ASSOCIATIVE arrays are
# off-limits under the portability policy.
RESULTS=("$@")

for f in "$ORIGINAL" "${RESULTS[@]}"; do
    if [ ! -f "$f" ]; then
        echo "Error: file not found: $f" >&2
        exit 1
    fi
done

SPLIT_LOC_TOLERANCE="${SPLIT_LOC_TOLERANCE:-40}"

# lang_of PATH — language key from the extension, mirroring sizing.sh.
#
# CASE-INSENSITIVE, matching lang_of() in split-verify.py, which lowercases
# before the EXT_LANG lookup (#754). A literal `case` here classified `Upper.PY`
# as no-language under bash while python called it py, so the two runtimes
# disagreed about whether a split preserved the original's language at all.
# Same rule as is_decl_file (#726) — the same target must decide alike in every
# spelling. Bracket classes keep it fork-free and bash-3.2 clean (`${1,,}` is
# bash 4; this tree targets macOS's stock 3.2).
lang_of() {
    case "$1" in
        *.[Pp][Yy]) echo "py" ;;
        *.[Jj][Ss] | *.[Jj][Ss][Xx] | *.[Mm][Jj][Ss] | *.[Cc][Jj][Ss]) echo "js" ;;
        *.[Tt][Ss] | *.[Tt][Ss][Xx]) echo "ts" ;;
        *.[Rr][Ss]) echo "rs" ;;
        *.[Gg][Oo]) echo "go" ;;
        *.[Ss][Hh] | *.[Bb][Aa][Ss][Hh]) echo "sh" ;;
        *.[Mm][Dd] | *.[Mm][Aa][Rr][Kk][Dd][Oo][Ww][Nn]) echo "md" ;;
        *.[Ss][Ww][Ii][Ff][Tt]) echo "swift" ;;
        *) echo "" ;;
    esac
}

# The shared awk analysis library: production-LOC measurement plus unit-name and
# heading extraction. Emitted in one place and reused by each invocation below so
# the three modes cannot disagree about what a unit is.
awk_lib() {
    command cat <<'AWKLIB'
    # >>> shared:unit-segmenters-awk (kept in sync with ship-issue/sizing.sh by tests/validate-shared-scanner-sync.sh)
    # args_end: length of the parenthesized argument list S opens with, or 0 when it
    # does not close on this line. The awk half of args_end() in the .py primaries.
    function args_end(s,   at, depth, tok, closer, n) {
        at = 0; depth = 0
        while (match(s, /#+"|\/\*|"([^"\\]|\\.)*"|[()"]/)) {
            tok = substr(s, RSTART, RLENGTH)
            at += RSTART + RLENGTH - 1
            s = substr(s, RSTART + RLENGTH)
            if (tok == "\"") return 0
            if (tok == "/*" || substr(tok, 1, 1) == "#") {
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
    # which carries the reasoning. Every function below that matches a Swift
    # attribute calls it, so no caller has to.
    function bare_attributes(line, lang,   out, tok, n) {
        if (lang != "swift" || !index(line, "@")) return line
        out = ""
        while (match(line, /^[ \t]*@?[A-Za-z_][A-Za-z0-9_.]*/)) {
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
    # attribute had been written on one line (#1612), and fold_done is set. It is
    # STREAMING and only fold_lines() calls it. The open attribute is held in
    # fold_from (the line it opened on), fold_head, fold_mark, fold_depth, fold_col
    # (the column its line starts at) and fold_close, where a backslash stands for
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
        }
        was_open = fold_depth
        rest = line
        while (1) {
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
        if (tok == "" || tok ~ /^\/[\/*]/) return line
        fold_done = 1
        return fold_head rest
    }
    # fold_lines: fill V[1..N] with the lines L[1..N] as a segmenter should read
    # them. The awk half of read_attributes() in the .py primaries, which carries
    # the reasoning. fold_open[i] is the line on which the attributes closed by the
    # folded line i opened, and is unset for every other line.
    function fold_lines(L, V, n, lang,   i, k) {
        fold_depth = 0; fold_col = 0; fold_from = 0
        fold_head = ""; fold_close = ""
        split("", fold_open)
        for (i = 1; i <= n; i++) {
            V[i] = fold_line(L[i], lang, i)
            if (!fold_done) continue
            fold_open[i] = fold_from
            for (k = fold_from + 1; k < i; k++) if (V[k] !~ /^[ \t]/) V[k] = " " V[k]
        }
    }
    function is_unit_header(line, lang) {
        line = bare_attributes(line, lang)
        if (lang == "py") return line ~ /^(async[ \t]+)?(def|class)[ \t]+[A-Za-z_][A-Za-z0-9_]*/
        if (lang == "js") return line ~ /^((export[ \t]+)?(default[ \t]+)?(async[ \t]+)?(function|class|const|let|var)[ \t]+[A-Za-z_$][A-Za-z0-9_$]*|(describe|it|test|suite|context)[ \t]*\([ \t]*["\047`][A-Za-z_$][A-Za-z0-9_$]*)/
        if (lang == "ts") return line ~ /^((export[ \t]+)?(default[ \t]+)?(declare[ \t]+)?(async[ \t]+)?(const[ \t]+enum|abstract[ \t]+class|function|class|const|let|var|interface|type|enum|namespace|module)[ \t]+[A-Za-z_$][A-Za-z0-9_$]*|(describe|it|test|suite|context)[ \t]*\([ \t]*["\047`][A-Za-z_$][A-Za-z0-9_$]*)/
        if (lang == "rs") return line ~ /^(#\[([^\]"]|"([^"\\]|\\.)*")*\][ \t]*)*((pub(\([a-z:_ ]+\))?|default|async|unsafe|const|extern([ \t]+"[^"]*")?)[ \t]+)*(macro_rules![ \t]+[A-Za-z_][A-Za-z0-9_]*|impl(<([^<>]|<([^<>]|<[^<>]*>)*>)*>)?[ \t]+([^ \t].*[ \t]for[ \t]+)?(&[ \t]*)?([\047][A-Za-z_][A-Za-z0-9_]*[ \t]+)?(mut[ \t]+)?(dyn[ \t]+)?([A-Za-z_][A-Za-z0-9_]*::)*[A-Za-z_][A-Za-z0-9_]*|extern[ \t]+crate[ \t]+[A-Za-z_][A-Za-z0-9_]*|(fn|struct|enum|trait|mod|type|static|const|union)[ \t]+[A-Za-z_][A-Za-z0-9_]*)/
        if (lang == "go") return line ~ /^func[ \t]*\([ \t]*([A-Za-z_][A-Za-z0-9_]*[ \t]+)?\*?[ \t]*[A-Za-z_][A-Za-z0-9_]*(\[[^\]]*\])?[ \t]*\)[ \t]*[A-Za-z_][A-Za-z0-9_]*/ || line ~ /^(func|type|var|const)[ \t]+[A-Za-z_][A-Za-z0-9_]*/ || line ~ /^(var|const|type)[ \t]*\(/
        if (lang == "swift") return line ~ /^((public|private|internal|fileprivate|open|final|static|class|override|indirect|@[A-Za-z_][A-Za-z0-9_.]*)[ \t]+)*(func|class|struct|enum|protocol|extension|actor|typealias)[ \t]+[A-Za-z_][A-Za-z0-9_]*/
        if (lang == "sh") return line ~ /^(function[ \t]+)?[A-Za-z_][A-Za-z0-9_]*[ \t]*\([ \t]*\)/ || line ~ /^function[ \t]+[A-Za-z_][A-Za-z0-9_]*/
        return 0
    }
    # unit_name: the captured identifier. POSIX awk has no capture groups, so the
    # keyword prefix is stripped and the leading identifier read off directly —
    # equivalent to patterns.py group(1) for every arm above.
    function unit_name(line, lang,   s, r, recv) {
        s = bare_attributes(line, lang)
        if (lang == "py") { sub(/^(async[ \t]+)?(def|class)[ \t]+/, "", s) }
        else if (lang == "js") { if (s ~ /^(describe|it|test|suite|context)[ \t]*\(/) sub(/^(describe|it|test|suite|context)[ \t]*\([ \t]*["\047`]/, "", s); else sub(/^(export[ \t]+)?(default[ \t]+)?(async[ \t]+)?(function|class|const|let|var)[ \t]+/, "", s) }
        else if (lang == "ts") { if (s ~ /^(describe|it|test|suite|context)[ \t]*\(/) sub(/^(describe|it|test|suite|context)[ \t]*\([ \t]*["\047`]/, "", s); else sub(/^(export[ \t]+)?(default[ \t]+)?(declare[ \t]+)?(async[ \t]+)?(const[ \t]+enum|abstract[ \t]+class|function|class|const|let|var|interface|type|enum|namespace|module)[ \t]+/, "", s) }
        else if (lang == "rs") {
            # Strip modifiers, then the item keyword. `impl` additionally drops
            # its generics, an optional `Trait for`, and a leading `&`, so the
            # captured identifier is the TYPE — mirroring the impl arm of
            # UNIT_RE["rs"] in patterns.py (#727).
            #
            # `extern crate` is stripped BEFORE the modifier pass: that pass
            # would otherwise consume the `extern` as a modifier and leave
            # `crate foo`, whose leading identifier reads as `crate` rather
            # than the crate name.
            #
            # Attributes sharing the header line go first of all (#1511).
            sub(/^(#\[([^\]"]|"([^"\\]|\\.)*")*\][ \t]*)+/, "", s)
            sub(/^(pub(\([a-z:_ ]+\))?[ \t]+)?extern[ \t]+crate[ \t]+/, "", s)
            sub(/^((pub(\([a-z:_ ]+\))?|default|async|unsafe|const|extern([ \t]+"[^"]*")?)[ \t]+)*/, "", s)
            if (s ~ /^macro_rules![ \t]+/) { sub(/^macro_rules![ \t]+/, "", s) }
            else if (s ~ /^impl/) {
                sub(/^impl(<([^<>]|<([^<>]|<[^<>]*>)*>)*>)?[ \t]+/, "", s)
                sub(/^[^ \t].*[ \t]for[ \t]+/, "", s)
                sub(/^&[ \t]*/, "", s)
                # Borrow markers before the type: a lifetime (\047 is an
                # apostrophe — a literal one would end this single-quoted awk
                # program) and/or `mut`. Without these, `for &mut Foo` yields
                # the keyword `mut` as the unit name.
                sub(/^[\047][A-Za-z_][A-Za-z0-9_]*[ \t]+/, "", s)
                sub(/^mut[ \t]+/, "", s)
                sub(/^dyn[ \t]+/, "", s)
                # Path prefix: capture the LAST segment, so crate::bar::Baz
                # clusters with an unqualified Baz rather than under `crate`.
                sub(/^([A-Za-z_][A-Za-z0-9_]*::)+/, "", s)
            }
            else { sub(/^(fn|struct|enum|trait|mod|type|static|const|union)[ \t]+/, "", s) }
        }
        else if (lang == "go") {
            # A METHOD is named Receiver_Method (#727). awk has no capture
            # groups, so the receiver type is read off the parenthesized clause
            # and re-joined to the method name by hand — the same string
            # patterns.py builds by joining its two groups.
            if (s ~ /^func[ \t]*\(/) {
                r = s
                sub(/^func[ \t]*\([ \t]*/, "", r)
                sub(/^[A-Za-z_][A-Za-z0-9_]*[ \t]+/, "", r)   # binder, if named
                sub(/^\*[ \t]*/, "", r)                        # pointer receiver
                if (!match(r, /^[A-Za-z_][A-Za-z0-9_]*/)) return ""
                recv = substr(r, 1, RLENGTH)
                r = substr(r, RLENGTH + 1)
                sub(/^\[[^\]]*\]/, "", r)                      # generic params
                sub(/^[ \t]*\)[ \t]*/, "", r)
                if (!match(r, /^[A-Za-z_][A-Za-z0-9_]*/)) return ""
                return recv "_" substr(r, 1, RLENGTH)
            }
            # A GROUPED declaration is named for its keyword.
            if (match(s, /^(var|const|type)[ \t]*\(/)) {
                match(s, /^(var|const|type)/)
                return substr(s, 1, RLENGTH)
            }
            sub(/^(func|type|var|const)[ \t]+/, "", s)
        }
        # swift: `class` appears in BOTH the modifier group and the keyword
        # alternation (`class func` is a type method; `class Foo` is a type).
        # POSIX awk ERE is leftmost-LONGEST over the whole match, and only one
        # parse of each valid spelling reaches a trailing identifier, so the two
        # resolve without an ordering hack. A malformed spelling that captures a
        # KEYWORD as the name is rejected by is_reserved_name below.
        else if (lang == "swift") { sub(/^((public|private|internal|fileprivate|open|final|static|class|override|indirect|@[A-Za-z_][A-Za-z0-9_.]*)[ \t]+)*(func|class|struct|enum|protocol|extension|actor|typealias)[ \t]+/, "", s) }
        else if (lang == "sh") { sub(/^function[ \t]+/, "", s); sub(/[ \t]*\(.*$/, "", s) }
        if (match(s, /^[A-Za-z_$][A-Za-z0-9_$]*/)) return substr(s, 1, RLENGTH)
        return ""
    }
    # is_reserved_name: NM is a keyword that must never be accepted as a unit
    # name. The awk half of RESERVED_UNIT_NAME in the .py primaries (#728).
    #
    # Swift `class` sits in BOTH the modifier group and the keyword alternation,
    # so `open class override Foo` parses `class` as the keyword and yields
    # `override` as the name — which would become a seam family and a
    # god-module concern in human-read evidence. A post-match filter rather than
    # a negative lookahead because POSIX awk ERE has NO lookahead: a
    # Python-only construct there would make the two impls disagree on exactly
    # these lines. A fixed-string membership test transcribes verbatim.
    function is_reserved_name(nm, lang) {
        if (lang != "swift") return 0
        return index(" public private internal fileprivate open final static class override indirect func struct enum protocol extension actor typealias associatedtype ", " " nm " ") > 0
    }
    function is_test_header(line, lang) {
        line = bare_attributes(line, lang)
        if (lang == "py") return line ~ /^(async[ \t]+)?def[ \t]+test_/ || line ~ /^class[ \t]+Test/
        if (lang == "js" || lang == "ts") return line ~ /^[ \t]*(describe|it|test)[ \t]*\(/
        if (lang == "go") return line ~ /^func[ \t]+(Test|Benchmark|Fuzz|Example)([A-Z_]|[ \t]*\()/ || line ~ /^func[ \t]*\([^)]*\)[ \t]*(Test|Benchmark|Fuzz|Example)([A-Z_]|[ \t]*\()/
        if (lang == "swift") return line ~ /^((public|private|internal|fileprivate|open|final|static|class|override|indirect|@[A-Za-z_][A-Za-z0-9_.]*)[ \t]+)*(func[ \t]+test|class[ \t]+[A-Za-z_][A-Za-z0-9_]*[ \t]*:[^{]*XCTestCase)/
        if (lang == "sh") return line ~ /^(function[ \t]+)?test_[A-Za-z0-9_]*[ \t]*\([ \t]*\)/
        return 0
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
        if (lang == "rs") return line ~ /^[ \t]*(#\[([^\]"]|"([^"\\]|\\.)*")*\][ \t]*)*#\[(cfg\(test\)|test)\]/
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
    }
    function is_comment(line, lang) {
        if (lang == "py" || lang == "sh") return line ~ /^[ \t]*#/
        if (lang == "js" || lang == "ts" || lang == "rs" || lang == "go" || lang == "swift") return line ~ /^[ \t]*(\/\/|\/\*|\*)/
        return 0
    }
    # is_test_file: a file whose TESTS ARE ITS CONTENT, by PATH convention alone
    # (#851). The awk half of is_test_file() in the .py primaries.
    #
    # NOT is_test_header above: that classifies a UNIT by its content, this
    # classifies a FILE by its path, and only the second decides whether the
    # classification SUBTRACTS from production LOC. In a separate-file ecosystem
    # (*.test.ts, test_*.py, *_test.go, tests/**) a test files test code IS its
    # production content, so subtracting it scored the file near zero and it
    # never appeared. The same-file conventions (rs cfg-test, py __name__, sh
    # banner) key off CONTENT and are untouched.
    #
    # Segment-anchored, so contest.py / latest.js / attestation.go are NOT
    # matched while tests/helper.py IS. Directory arms cross a slash on purpose;
    # the name arms are matched against the BASENAME so they cannot — without
    # that split a DIRECTORY named test_helpers/ would make real source under it
    # read as test code (#568).
    #
    # NB: no apostrophes in this region — the awk program is a single-quoted
    # shell string, so one would end it.
    function is_test_file(p,   base, i, seg, segs, n) {
        n = split("tests test __tests__ spec __pycache__", segs, " ")
        for (i = 1; i <= n; i++) {
            seg = segs[i]
            if (index(p, seg "/") == 1) return 1
            if (index(p, "/" seg "/") > 0) return 1
        }
        base = p
        sub(/^.*\//, "", base)
        if (base ~ /^test_[^\/]*\.[^\/]*$/) return 1
        if (base ~ /(_test|_spec|\.test|\.spec)\.[^\/]*$/) return 1
        return 0
    }
    # <<< shared:unit-segmenters-awk
AWKLIB
}

# production_loc FILE LANG [CLASS_PATH] — production LOC (total minus
# blank/comment/test). CLASS_PATH (#1495), when given, is the path that
# is_test_file() classifies instead of FILE: the pre-split snapshot is usually a
# temp path that is never a test path, while the same logical file is.
production_loc() {
    # `-v path` (#851): is_test_file() decides whether test units SUBTRACT
    # from production LOC, and it keys off the PATH. Without it every file
    # would look like a non-test file here while sizing.sh saw the truth —
    # the two halves of one verification disagreeing, which is exactly what
    # the parity gate exists to catch.
    LC_ALL=C command awk -v lang="$2" -v path="${3:-$1}" "$(awk_lib)"'
    { L[NR] = $0 }
    END {
        total = NR
        nu = 0
        pending_test = 0
        if (lang != "" && lang != "md") {
            fold_lines(L, V, total, lang)
            for (i = 1; i <= total; i++) {
                line = V[i]
                # Table-driven since #728 (was hardcoded to rs). Same
                # header-first ordering as the two scanners: a one-line
                # @Test func must still register as a unit, since the whole job
                # of this tool is proving no unit was lost in a split.
                #
                # NB: no apostrophes in this region — the awk program is a
                # single-quoted shell string, so one would end it and the rest
                # would be parsed as shell.
                is_hdr = is_unit_header(line, lang)
                pending_test = attr_pending(line, lang, is_hdr, pending_test)
                if (!is_hdr) continue
                if (unit_name(line, lang) == "") continue
                # See is_reserved_name: a keyword captured as a name means a
                # modifier was parsed as the unit keyword (#728). pending_test
                # MUST be cleared here — the dropped header is what the
                # attribute was marking, so leaving it set carries the mark onto
                # the NEXT genuine unit and counts a PRODUCTION unit as test.
                if (is_reserved_name(unit_name(line, lang), lang)) { pending_test = 0; continue }
                nu++
                us[nu] = i
                if (pending_test) { ut[nu] = 1; pending_test = 0 }
                else if (is_test_header(line, lang)) ut[nu] = 1
                else ut[nu] = 0
            }
        }
        for (i = 1; i <= nu; i++) uend[i] = (i < nu) ? us[i + 1] - 1 : total
        for (i = 1; i <= nu; i++) {
            if (!ut[i]) continue
            for (j = us[i]; j <= uend[i]; j++) tl[j] = 1
        }
        for (i = 1; i <= total; i++) {
            hit = 0
            if (lang == "py" && L[i] ~ /^if[ \t]+__name__/) hit = 1
            else if (lang == "rs" && V[i] ~ /^(#\[([^\]"]|"([^"\\]|\\.)*")*\][ \t]*)*#\[cfg\(test\)\]/) hit = 1
            else if (lang == "sh" && L[i] ~ /^#[ \t]*-+[ \t]*tests?[ \t]*-+/) hit = 1
            # Bounded to the unit the marker INTRODUCES, not to EOF (#727) —
            # the same rule sizing.sh and the .py primaries apply. This loop
            # lives OUTSIDE the shared region, so the sync gate cannot see it:
            # it is the fourth sibling doing the identical LOC-exclusion job
            # ([[harden-one-knob-grep-every-sibling]]). Left unbounded, a
            # mid-file test module would exclude every production unit after it
            # and skew the LOC-conservation check either way.
            if (hit) {
                # A marker folded onto its closing line starts where it opened.
                first = (i in fold_open) ? fold_open[i] : i
                stop = total
                for (k = 1; k <= nu; k++) if (us[k] >= i) { stop = uend[k]; break }
                # An attribute marker spent on a non-unit item before that unit
                # (#1511) covers at most the block of that item, so look for a
                # later marker. The next unit being a test proves nothing: it may
                # have its own marker.
                if (lang == "rs") {
                    lim = (k <= nu) ? us[k] - 1 : total
                    live = 1
                    for (j = i; live && j <= lim; j++)
                        live = attr_pending(V[j], lang, 0, live)
                    if (!live) {
                        lim = marked_block_end(V, j - 1, lim)
                        for (j = first; j <= lim; j++) tl[j] = 1
                        continue
                    }
                }
                for (j = first; j <= stop; j++) tl[j] = 1
                break
            }
        }
        # tf (#851): a TEST FILE by path convention counts its test lines as
        # production — the same rule sizing.sh and the .py primaries apply, and
        # a divergence here surfaces as a parity failure. A test line still
        # falls through to the blank/comment tally when tf, or its blanks and
        # comments would be counted as code.
        tf = is_test_file(path)
        blank = 0; comment = 0; test_excluded = 0
        for (i = 1; i <= total; i++) {
            if (i in tl) { test_excluded++; if (!tf) continue }
            if (L[i] ~ /^[ \t]*$/) { blank++; continue }
            if (is_comment(L[i], lang)) { comment++; continue }
        }
        print total - blank - comment - (tf ? 0 : test_excluded)
    }
    ' "$1"
}

# unit_names FILE LANG — every top-level unit, one per line, as
# `name<TAB>t` for a test unit and `name<TAB>p` otherwise. The test flag rides
# on the SAME segmenter loop so the evidence count cannot drift from the set.
# A py header that is string text is not a unit (#1560, #1569), as
# without_text() does in the .py port. A py file that does not scan cleanly
# keeps its raw names, so an ORIGINAL still demands them; pass `supply` for a
# RESULT, which then supplies none. Either way the doubt over-reports.
unit_names() {
    [ -n "$2" ] && [ "$2" != "md" ] || return 0
    LC_ALL=C command awk -v lang="$2" -v supply="${3:-}" "$(awk_lib)
$SV_FOLD_AWK
$SV_KIND_AWK"'
    BEGIN { load_kinds(ARGV[1], lang); load_folded(ARGV[1], lang) }
    (kunk && supply != "") || kind[FNR] == "s" { next }
    {
        # SECOND segmenter loop in this file — production_loc() above has its
        # own. Both must apply the same rules or the two halves of one
        # verification disagree about what a unit is. #728 updated this one to
        # match: table-driven attribute tests (was hardcoded to rs),
        # header-first ordering so a one-line `@Test func` still registers, and
        # the reserved-name filter so a keyword captured as a name never becomes
        # a phantom unit. Without the last one this loop counted 3 units where
        # production_loc() and the python port counted 2 — caught as a parity
        # failure ([[harden-one-knob-grep-every-sibling]]).
        if (FNR in V) $0 = V[FNR]
        is_hdr = is_unit_header($0, lang)
        pending = attr_pending($0, lang, is_hdr, pending)
        if (!is_hdr) next
        nm = unit_name($0, lang)
        if (nm == "") next
        # Clears `pending` for the same reason production_loc() does: the
        # dropped header is what the attribute was marking, so leaving it set
        # would carry the mark onto the next genuine unit.
        if (is_reserved_name(nm, lang)) { pending = 0; next }
        # TEST UNITS ARE UNITS, at every path (#1495): a deleted test case is
        # lost content whether or not LOC counts it as production, so the path
        # predicate governs LOC alone. Mirrors unit_names(lines, lang) in the
        # .py port.
        if (pending) { pending = 0; print nm "\tt"; next }
        if (is_test_header($0, lang)) { print nm "\tt"; next }
        print nm "\tp"
    }
    ' "$1"
}

# SV_BOX_AWK — is_box(): does a column-zero TEST unit header open a test
# CONTAINER (#1497 rs, #1509 py/swift)? The awk twin of TEST_CONTAINER_HEADER_RE
# in split_members.py; the caller has already established the unit is a test (an
# attribute, or is_test_header), so this reads the header SHAPE only. A Swift
# name must be followed by `:`, so `class func testX()` is never a container.
SV_BOX_AWK='
function is_box(line, lang) {
    if (lang == "rs") return line ~ /^(#\[([^\]"]|"([^"\\]|\\.)*")*\][ \t]*)*(pub(\([a-z:_ ]+\))?[ \t]+)?mod[ \t]+/
    if (lang == "py") return line ~ /^class[ \t]/
    if (lang == "swift") return line ~ /(^|[ \t])class[ \t]+[A-Za-z_][A-Za-z0-9_]*[ \t]*:[^{]*XCTestCase/
    return 0
}
# box_ends(): does LINE end the open py container early? Call it on EVERY line
# while a container is open; it records in the global qodd whether any line so
# far held an odd number of either triple-quote kind, counted per kind. Mirrors
# the END rule of test_containers() in split_members.py, which carries the full
# reasoning: a py class ends early only at a column-zero `if __name__` guard,
# and never after an odd-quote line (the guard might sit inside a string).
# Every doubt keeps the span open, which over-reports and never hides a loss.
# rs/swift: never early.
# The header handler resets qodd (and sets hdrwrap, the START rule) per box.
function box_ends(line, lang,   closes, t, q) {
    if (lang != "py") return 0
    closes = !qodd && line ~ /^if[ \t]+__name__/
    t = line
    q = gsub(/"""/, "", t)
    t = line
    if (q % 2 || gsub(/[\047][\047][\047]/, "", t) % 2) qodd = 1
    return closes
}'

# SV_KIND_AWK (load_kinds, close_levels) lives in a sourced fragment (#1570). A
# failed load exits 2, this tool's "cannot verify" code, before any row is
# printed: a half-loaded run must never look like a verdict.
# shellcheck source=./split-verify-kinds.sh
. "$_here/split-verify-kinds.sh" || {
    echo "Error: split-verify: cannot load $_here/split-verify-kinds.sh" >&2
    echo "  This tool refuses to report 'verified' when it cannot verify." >&2
    exit 2
}

# SV_FOLD_AWK — load_folded(FILE, LANG) fills V[line number] with FILE as a
# segmenter should read it (fold_lines() in the shared region, #1612). Only rs and
# swift have attributes to fold, so for any other language V stays empty.
SV_FOLD_AWK='
function load_folded(file, lang,   line, n, raw) {
    if (lang != "rs" && lang != "swift") return
    while ((getline line < file) > 0) raw[++n] = line
    close(file)
    fold_lines(raw, V, n, lang)
}'

# test_container_members FILE LANG — `container<TAB>member` for every unit
# nested inside a test CONTAINER: an inline Rust test MODULE (#1497), a py
# `class Test…`, or a Swift XCTestCase class (#1509). Mirrors
# test_container_members() in split_members.py: the container is a column-zero
# test unit whose header is_box() accepts, its span runs to the next top-level
# unit, and EVERY indented unit header in that span is a member (helpers too, so
# a dropped helper keeps the container reported). A container with no members
# prints nothing and so vouches for nothing. NESTING IS KEPT (#1510, see the
# docstring there): a member no other member encloses keeps its bare name (in py any
# STATEMENT that dedents out of a member closes it, #1560); an enclosed
# one prints its full ancestor chain, `Outer::A::name` (#1536),
# so `struct X` + `impl X { fn new }` yields `X`, `X`, `X::new`.
test_container_members() {
    case "$2" in rs | py | swift) ;; *) return 0 ;; esac
    LC_ALL=C command awk -v lang="$2" "$(awk_lib)
$SV_BOX_AWK
$SV_FOLD_AWK
$SV_KIND_AWK"'
    BEGIN { load_kinds(ARGV[1], lang); load_folded(ARGV[1], lang) }
    # Each member is keyed by its full ancestor chain (#1536): sd/si/sn is the
    # stack of open ancestors, outermost first, popped while its top is as deep
    # or deeper than the member. Mixed tab/space member indents make that
    # character count unreliable, so such a container also gets
    # `::mixed-indent`, a key no unit can supply (mirrors MIXED_INDENT_MEMBER in
    # split_members.py): it stays reported.
    function flush() {
        if (mtab && msp) print box "\t::mixed-indent"
        mtab = 0; msp = 0; sd = 0
    }
    {
        if (FNR in V) $0 = V[FNR]
        if (box != "" && box_ends($0, lang)) { flush(); box = "" }
        if ($0 !~ /^[ \t]/) {
            if (box != "" && hdrwrap && $0 ~ /^\)/) { hdrwrap = 0; next }
            # Same top-level walk as unit_names() above, so the container span
            # ends exactly where the segmenter starts the next unit.
            is_hdr = kind[FNR] != "s" && is_unit_header($0, lang)
            pending = attr_pending($0, lang, is_hdr, pending)
            if (!is_hdr) next
            nm = unit_name($0, lang)
            if (nm == "") next
            if (is_reserved_name(nm, lang)) { pending = 0; next }
            flush()
            box = ""
            qodd = 0
            if ((pending || is_test_header($0, lang)) && is_box($0, lang)) box = nm
            # START rule: the base list of a wrapped py header is not body.
            hdrwrap = (box != "" && lang == "py" && $0 ~ /\([ \t\r]*$/)
            pending = 0
            next
        }
        if (box == "" || hdrwrap || kind[FNR] == "s") next
        s = $0
        sub(/^[ \t]+/, "", s)
        ind = substr($0, 1, length($0) - length(s))
        if (kind[FNR] == "k") close_levels(ind)
        if (!is_unit_header(s, lang)) next
        m = unit_name(s, lang)
        if (m == "" || is_reserved_name(m, lang)) next
        if (ind ~ /\t/) mtab = 1
        if (ind ~ / /) msp = 1
        while (sd > 0 && length(si[sd]) >= length(ind)) sd--
        key = ""
        for (i = 1; i <= sd; i++) key = key sn[i] "::"
        print box "\t" key m
        sd++; si[sd] = ind; sn[sd] = m
    }
    END { flush() }
    ' "$1"
}

# nested_units FILE LANG — `Top::name` for every indented unit header inside
# each top-level unit's span, a deeper header keyed by its full chain
# `Top::A::name` (#1510, #1536). The supply side of a test container's qualified
# members: a moved `impl Fixture { fn new }` prints `Fixture::new`. Depth is
# ranked by indent, so the chain assumes conventional formatting; a unit whose
# block mixes tab and space header indents (the one mis-ranking shape detected)
# prints nothing, an over-report. Mirrors nested_unit_keys()
# in split_members.py; the top-level walk is the same as unit_names() above. Only
# the unit's OWN block supplies: the first column-zero line that is not a new
# header, blank, a comment, or a header continuation (`)`, `{`, `where`) closes
# it, so a member hoisted into a top-level `if` block after the parent is not
# credited to the parent (see the docstring there). String text supplies nothing
# and a py statement closes the levels it dedents out of (#1560), as above.
nested_units() {
    [ -n "$2" ] && [ "$2" != "md" ] || return 0
    LC_ALL=C command awk -v lang="$2" "$(awk_lib)
$SV_FOLD_AWK
$SV_KIND_AWK"'
    BEGIN { load_kinds(ARGV[1], lang); load_folded(ARGV[1], lang) }
    kunk || kind[FNR] == "s" { next }
    # Keys are buffered per unit and printed when its block closes, unless its
    # header indents mixed tabs and spaces. sd/si/sn is the ancestor stack.
    function flush(   i) {
        if (!(utab && usp)) for (i = 1; i <= nk; i++) print kb[i]
        nk = 0; sd = 0; utab = 0; usp = 0
    }
    {
        if (FNR in V) $0 = V[FNR]
        if ($0 !~ /^[ \t]/) {
            if (is_unit_header($0, lang)) {
                nm = unit_name($0, lang)
                if (nm != "" && !is_reserved_name(nm, lang)) { flush(); cur = nm; next }
            }
            if ($0 ~ /^[ \t\r]*$/ || is_comment($0, lang)) next
            if ($0 ~ /^[){]/ || $0 ~ /^where([ \t]|$)/) next
            flush()
            cur = ""
            next
        }
        if (cur == "") next
        s = $0
        sub(/^[ \t]+/, "", s)
        ind = substr($0, 1, length($0) - length(s))
        if (kind[FNR] == "k") close_levels(ind)
        if (!is_unit_header(s, lang)) next
        m = unit_name(s, lang)
        if (m == "" || is_reserved_name(m, lang)) next
        if (ind ~ /\t/) utab = 1
        if (ind ~ / /) usp = 1
        while (sd > 0 && length(si[sd]) >= length(ind)) sd--
        key = cur
        for (i = 1; i <= sd; i++) key = key "::" sn[i]
        nk++; kb[nk] = key "::" m
        sd++; si[sd] = ind; sn[sd] = m
    }
    END { flush() }
    ' "$1"
}

# SV_SIG_AWK — the awk twin of significant_line() in the .py port: trim space,
# tab and CR, fold inner tabs to spaces, and drop blank, comment, `use`, and
# lone-brace lines. Shared by the two helpers below so they cannot disagree.
SV_SIG_AWK='
function sig(line,   t) {
    t = line
    sub(/^[ \t\r]+/, "", t)
    sub(/[ \t\r]+$/, "", t)
    gsub(/\t/, " ", t)
    if (t == "" || t == "{" || t == "}" || t == "};") return ""
    # A lone form feed is the page-break convention, not content (#1546).
    if (t ~ /^[ \r\f\013]*$/) return ""
    # Not a bare leading `*`: `*counter += 1;` is a statement (see the .py).
    if (t ~ /^(\/\/|\/\*|use |pub use )/) return ""
    return t
}'

# line_counts FILE... — `count<TAB>line` for every significant line across the
# files, so a line held N times is demanded N times (mirrors line_counts()).
line_counts() {
    LC_ALL=C command awk "$SV_SIG_AWK"'
    { t = sig($0); if (t != "") c[t]++ }
    END { for (k in c) print c[k] "\t" k }
    ' "$@"
}

# test_container_body FILE LANG — `container<TAB>line` for every significant
# body line of a test container (#1497, #1509). Mirrors
# test_container_body() in the .py port; the container walk is the same as
# test_container_members() above. Names alone cannot see content that is not a
# unit (macro-invocation test cases), so the body lines close that gap. Pass
# container_view()'s output, so a py member header is compared without `self`.
# A column-zero line in the span is body too (#1546), except a unit header, a
# lone test attribute, and an attribute run ending at a unit header; the .py
# docstring has the rules. A run is buffered (held_box/held_line) while it
# lasts: a header reached with its brackets balanced discards it, a header that
# closes a wrapped attribute discards that attribute, anything else (or EOF)
# prints it under its container.
test_container_body() {
    case "$2" in rs | py | swift) ;; *) return 0 ;; esac
    LC_ALL=C command awk -v lang="$2" "$(awk_lib)
$SV_BOX_AWK
$SV_FOLD_AWK
$SV_KIND_AWK
$SV_SIG_AWK"'
    BEGIN { load_kinds(ARGV[1], lang); load_folded(ARGV[1], lang) }
    # scan_attributes(): mirrors the .py helper (depth after LINE, or -1 when
    # it holds more than attributes). LINE and D are by-value copies.
    function scan_attributes(line, lang, d,   i, c) {
        i = 1
        while (1) {
            if (d == 0) {
                line = substr(line, i)
                sub(/^[ \t\r]+/, "", line)
                if (line == "") return 0
                if (lang == "py" ? line ~ /^#/ : line ~ /^\/\//) return 0
                if (lang == "rs") {
                    if (substr(line, 1, 2) != "#[") return -1
                    i = 2
                } else {
                    if (!match(line, /^@[A-Za-z_][A-Za-z0-9_.]*/)) return -1
                    i = RLENGTH + 1
                    if (substr(line, i, 1) != "(") continue
                }
            }
            if (i > length(line)) return d
            c = substr(line, i, 1)
            if (index("([{", c)) d++
            else if (index(")]}", c)) d--
            i++
        }
    }
    function opens_run(line, lang) {
        return line ~ /^(@|#\[)/ && scan_attributes(line, lang, 0) >= 0
    }
    # end_run(): close the open run, printing its first KEEP lines.
    function end_run(keep,   i) {
        for (i = 1; i <= keep; i++) print held_box[i] "\t" held_line[i]
        held = 0; run = 0; depth = 0
    }
    # buffer_line(): hold LINE for the open container until the run resolves.
    # A lone column-zero test attribute is never body.
    function buffer_line(line, lang,   t) {
        if (line !~ /^[ \t]/ && is_attr_test(line, lang) && scan_attributes(line, lang, 0) == 0) return
        t = sig(line)
        if (t != "") { held++; held_box[held] = box; held_line[held] = t }
    }
    END { end_run(held) }
    {
        # Headers are read from the folded line (#1612), content from RAW.
        raw = $0
        if (FNR in V) $0 = V[FNR]
        if (box != "" && box_ends($0, lang)) { end_run(held); box = "" }
        is_hdr = kind[FNR] != "s" && is_unit_header($0, lang)
        # Before the run branch, which can consume the line: an attribute held
        # in a run still marks its unit.
        pending = attr_pending($0, lang, is_hdr, pending)
        if (run) {
            # A folded header line closes the attribute the run is still in. A
            # bracket quoted in an earlier one leaves depth above 0, so depth
            # cannot tell where that one opened, but fold_open can.
            if (is_hdr) end_run(depth == 0 ? 0 : !(FNR in fold_open) ? held : fold_open[FNR] > run ? held_at[fold_open[FNR]] : 0)
            else {
                held_at[FNR] = held
                after = (depth > 0 || opens_run(raw, lang)) ? scan_attributes(raw, lang, depth) : -1
                if (after >= 0) { depth = after; buffer_line(raw, lang); next }
                end_run(held)
            }
        }
        # A header may close on an indented line, so RAW alone cannot tell.
        if (is_hdr || raw !~ /^[ \t]/) {
            if (box != "" && hdrwrap && $0 ~ /^\)/) { hdrwrap = 0; next }
            if (box != "" && !hdrwrap && opens_run(raw, lang)) {
                run = FNR
                depth = scan_attributes(raw, lang, 0)
                buffer_line(raw, lang)
                next
            }
            if (!is_hdr) {
                # Column-zero statement inside the span: body (#1546).
                if (box != "" && !hdrwrap) { t = sig(raw); if (t != "") print box "\t" t }
                next
            }
            nm = unit_name($0, lang)
            if (nm == "") next
            if (is_reserved_name(nm, lang)) { pending = 0; next }
            box = ""
            qodd = 0
            if ((pending || is_test_header($0, lang)) && is_box($0, lang)) box = nm
            # START rule: the base list of a wrapped py header is not body.
            hdrwrap = (box != "" && lang == "py" && $0 ~ /\([ \t\r]*$/)
            pending = 0
            next
        }
        if (box == "" || hdrwrap) next
        t = sig(raw)
        if (t != "") print box "\t" t
    }
    ' "$1"
}

# container_view FILE LANG — FILE with each py test-container member header
# minus `self` (#1509), including the lone `self,` line of a formatter-wrapped
# signature: a method moved to a function loses it. KNOWN LIMITS as in the .py
# PY_RECV_* note (annotated receiver, classmethod decorator). Mirrors
# container_view() in the .py port. The ONE place the normalization happens:
# the body rule reads BOTH the container body and the original's line counts
# from this view, since normalizing only the body would demand the rewritten
# header zero times — a vacuous check. Every other language prints FILE as-is.
# ONLY A MEMBER THE MOVE MAKES TOP-LEVEL is rewritten (#1537): one no other
# member encloses, which test_container_members() keys bare. An enclosed one
# keeps `self` with its parent.
container_view() {
    if [ "$2" != "py" ]; then
        command cat "$1"
        return
    fi
    LC_ALL=C command awk -v lang="$2" "$(awk_lib)
$SV_BOX_AWK
$SV_KIND_AWK"'
    BEGIN { load_kinds(ARGV[1], lang) }
    # sd/si is the stack of open member indents: a header found with it empty
    # is one no other member encloses.
    {
        if (box != "" && box_ends($0, lang)) box = ""
        if ($0 !~ /^[ \t]/) {
            print
            wrapped = 0
            if (box != "" && hdrwrap && $0 ~ /^\)/) { hdrwrap = 0; next }
            is_hdr = kind[FNR] != "s" && is_unit_header($0, lang)
            if (!is_hdr) next
            nm = unit_name($0, lang)
            if (nm == "") next
            if (is_reserved_name(nm, lang)) next
            qodd = 0
            sd = 0
            box = (is_test_header($0, lang) && is_box($0, lang)) ? nm : ""
            hdrwrap = (box != "" && $0 ~ /\([ \t\r]*$/)
            next
        }
        ln = $0
        if (box != "" && !hdrwrap) {
            s = ln
            sub(/^[ \t]+/, "", s)
            t = ln
            sub(/^[ \t\r]+/, "", t)
            sub(/[ \t\r]+$/, "", t)
            hdr = 0
            ind = substr($0, 1, length($0) - length(s))
            if (kind[FNR] == "k") close_levels(ind)
            if (kind[FNR] != "s" && is_unit_header(s, lang)) {
                m = unit_name(s, lang)
                if (m != "" && !is_reserved_name(m, lang)) {
                    while (sd > 0 && length(si[sd]) >= length(ind)) sd--
                    hdr = (sd == 0)
                    sd++; si[sd] = ind
                }
            }
            # The receiver of a formatter-wrapped signature sits alone on the
            # line DIRECTLY after a header ending in `(`; blank it there only.
            if (wrapped && (t == "self" || t == "self,")) ln = ""
            else if (hdr) {
                sub(/\([ \t]*self[ \t]*\)/, "()", ln)
                sub(/\([ \t]*self[ \t]*,[ \t]*/, "(", ln)
            }
            wrapped = (hdr && t ~ /\($/) ? 1 : 0
        }
        print ln
    }
    ' "$1"
}

# md_headings FILE — heading texts outside fenced code blocks.
md_headings() {
    LC_ALL=C command awk '
    /^```/ || /^~~~/ { fenced = !fenced; next }
    fenced { next }
    /^#+[ \t]+/ {
        t = $0
        sub(/^#+[ \t]+/, "", t)
        sub(/[ \t]+$/, "", t)
        if (t != "") print t
    }
    ' "$1"
}

# tokens FILE — identifier tokens, deduplicated.
tokens() {
    LC_ALL=C command awk '
    { gsub(/[^A-Za-z0-9_$]+/, " "); n = split($0, a, " "); for (i = 1; i <= n; i++) if (a[i] != "") seen[a[i]] = 1 }
    END { for (k in seen) print k }
    ' "$1"
}

emit() {
    command printf '%s\t%s\t%s\t%s\t%s\n' "$ORIGINAL" "1" "$1" "$2" "$3"
}

ORIG_LANG="$(lang_of "$ORIGINAL")"
# Classified on ORIGINAL or RESULTS[0] (#1495): the pre-split snapshot is
# typically a temp path, never a test path, so a tests/ file measured 237 LOC
# before and 945 after. RESULTS[0] is the same logical file at its REAL path.
# Mirrors `is_test_file(original) or is_test_file(results[0])` in the .py port.
# Pick the path to classify by: ORIGINAL when it is a test path, else
# RESULTS[0]. Classifying that one path yields exactly the OR.
sv_is_test_path() {
    # The program starts on a NEW line: $(awk_lib) strips its trailing newline,
    # so code appended on the same line lands inside the library's closing
    # `# <<<` comment and never runs (every path then reads as a test path).
    LC_ALL=C command awk -v p="$1" "$(awk_lib)"'
    BEGIN { exit (is_test_file(p) ? 0 : 1) }' </dev/null
}
ORIG_CLASS_PATH="${RESULTS[0]}"
sv_is_test_path "$ORIGINAL" && ORIG_CLASS_PATH="$ORIGINAL"
ORIG_TEST_FILE=0
sv_is_test_path "$ORIG_CLASS_PATH" && ORIG_TEST_FILE=1
ORIG_PROD="$(production_loc "$ORIGINAL" "$ORIG_LANG" "$ORIG_CLASS_PATH")"
ORIG_UNITS_FILE="$(command mktemp)"
ORIG_TEST_UNITS_FILE="$(command mktemp)"
RESULT_UNITS_FILE="$(command mktemp)"
RESULT_TOKENS_FILE="$(command mktemp)"
RESULT_KEYS_FILE="$(command mktemp)"
RESULT_KINDS_FILE="$(command mktemp)"
LOST_FILE="$(command mktemp)"
PRESERVED_FILE="$(command mktemp)"
LINES_FILE="$(command mktemp)"
ORIG_VIEW_FILE="$(command mktemp)"
trap 'command rm -f "$ORIG_UNITS_FILE" "$ORIG_TEST_UNITS_FILE" "$RESULT_UNITS_FILE" "$RESULT_TOKENS_FILE" "$RESULT_KEYS_FILE" "$RESULT_KINDS_FILE" "$LOST_FILE" "$PRESERVED_FILE" "$LINES_FILE" "$ORIG_VIEW_FILE"' EXIT

unit_names "$ORIGINAL" "$ORIG_LANG" >"$ORIG_TEST_UNITS_FILE"
command cut -f1 "$ORIG_TEST_UNITS_FILE" | command sort -u >"$ORIG_UNITS_FILE"

# Does a result's test PATH make its unmarked units tests (#1586)? Moving tests
# under tests/ drops their `#[cfg(test)]`, so yes, unless the original was a test
# file, whose production helpers move to test paths too. Asked of ALL results
# rather than RESULTS[0], so argument order cannot flip it: a production original
# always keeps a result at a non-test path.
PATH_MARKS_TESTS=0
if ! sv_is_test_path "$ORIGINAL"; then
    for f in "${RESULTS[@]}"; do
        sv_is_test_path "$f" || PATH_MARKS_TESTS=1
    done
fi

RESULT_PROD=0
RESULT_COUNT=0
for f in "${RESULTS[@]}"; do
    flang="$(lang_of "$f")"
    p="$(production_loc "$f" "$flang")"
    RESULT_PROD=$((RESULT_PROD + p))
    RESULT_COUNT=$((RESULT_COUNT + 1))
    # RESULT_KEYS_FILE is NOT deduplicated (#1510): the per-key count is the
    # supply a test container's members are matched against.
    # RESULT_KINDS_FILE keeps the p/t flag (#1586).
    path_test=0
    if [ "$PATH_MARKS_TESTS" = "1" ] && sv_is_test_path "$f"; then path_test=1; fi
    unit_names "$f" "$flang" supply |
        LC_ALL=C command awk -F '\t' -v t="$path_test" '{ print $1 "\t" (t ? "t" : $2) }' |
        command tee -a "$RESULT_KINDS_FILE" | command cut -f1 |
        command tee -a "$RESULT_UNITS_FILE" >>"$RESULT_KEYS_FILE"
    nested_units "$f" "$flang" >>"$RESULT_KEYS_FILE"
    tokens "$f" >>"$RESULT_TOKENS_FILE"
done
command sort -u -o "$RESULT_UNITS_FILE" "$RESULT_UNITS_FILE"
command sort -u -o "$RESULT_TOKENS_FILE" "$RESULT_TOKENS_FILE"

# A lost test container is PRESERVED when it has members and every one of them
# survives in the results (#1497): a first-level member as a top-level unit, a
# deeper one (`Fixture::new`) inside a same-named result unit (#1510). Only a
# name that was NOT already a top-level unit before the split may vouch: names
# carry no location, so a surviving unrelated top-level `helper` would otherwise
# vouch for a nested `helper` that was dropped. A qualified `P::x` needs no
# exclusion of its own: its bare parent `P` is always a member too (see the .py
# port). COUNTS, not a set (#1510): a key the
# containers hold N times needs N new copies in the results, so one surviving
# `setup` cannot vouch for two. Mirrors orig_names / result_keys / demand in the
# .py port. Keyed on FILENAME, not NR==FNR: an empty input file would make
# NR==FNR true for the next file too. A container whose own name survived is
# not "lost", so it is never listed; a production unit of the same name is not
# the container surviving (#1586).
test_container_members "$ORIGINAL" "$ORIG_LANG" |
    LC_ALL=C command awk -F '\t' '
    FILENAME == ARGV[1] { orig[$1] = 1; if ($2 == "p") prod[$1] = 1; next }
    FILENAME == ARGV[2] { res[$0]++; next }
    FILENAME == ARGV[3] { if ($2 == "t") rtest[$1] = 1; next }
    { k++; box[k] = $1; mem[k] = $2; cnt[$2]++ }
    END {
        for (i = 1; i <= k; i++) {
            n[box[i]] = 1
            have = (mem[i] in res) ? res[mem[i]] : 0
            if ((mem[i] in orig) || have < cnt[mem[i]]) bad[box[i]] = 1
        }
        for (c in n) {
            survived = (c in prod) ? (c in rtest) : (c in res)
            if (!(c in bad) && !survived) print c
        }
    }
    ' "$ORIG_TEST_UNITS_FILE" "$RESULT_KEYS_FILE" "$RESULT_KINDS_FILE" - | command sort -u >"$PRESERVED_FILE"

# CONTENT, not only names (mirrors the body-line clause in the .py port): every
# significant body line of a name-preserved container must appear in the
# results at least as often as in the WHOLE original, or the container is
# dropped from PRESERVED_FILE. Rows are tagged o (original) / r (results) /
# b (body) so one awk pass can compare the three counts.
if [ -s "$PRESERVED_FILE" ]; then
    {
        # Both sides from container_view() (#1509): a py header rewritten to
        # drop `self` is demanded at its real count, not at zero.
        container_view "$ORIGINAL" "$ORIG_LANG" >"$ORIG_VIEW_FILE"
        line_counts "$ORIG_VIEW_FILE" | command sed 's/^/o\t/'
        line_counts "${RESULTS[@]}" | command sed 's/^/r\t/'
        test_container_body "$ORIG_VIEW_FILE" "$ORIG_LANG" | command sed 's/^/b\t/'
    } >"$LINES_FILE"
    LC_ALL=C command awk -F '\t' '
    FILENAME == ARGV[1] { keep[$0] = 1; next }
    $1 == "o" { o[substr($0, length($1 $2) + 3)] = $2; next }
    $1 == "r" { r[substr($0, length($1 $2) + 3)] = $2; next }
    $1 == "b" { k++; bx[k] = $2; ln[k] = substr($0, length($1 $2) + 3); next }
    END {
        for (i = 1; i <= k; i++) if ((r[ln[i]] + 0) < (o[ln[i]] + 0)) bad[bx[i]] = 1
        for (c in keep) if (!(c in bad)) print c
    }
    ' "$PRESERVED_FILE" "$LINES_FILE" | command sort -u >"$PRESERVED_FILE.next"
    command mv "$PRESERVED_FILE.next" "$PRESERVED_FILE"
fi

FINDINGS=0

# --- 1. LOC conservation -----------------------------------------------------
DELTA=$((RESULT_PROD - ORIG_PROD))
if [ "$DELTA" -lt "-$SPLIT_LOC_TOLERANCE" ]; then
    FINDINGS=$((FINDINGS + 1))
    emit "split-loc-drift" \
        "split lost $((-DELTA)) production LOC: ${ORIG_PROD} before, ${RESULT_PROD} across ${RESULT_COUNT} result file(s) (tolerance ${SPLIT_LOC_TOLERANCE}) — content may have been dropped rather than moved" \
        "HIGH"
fi

# --- 2. unit preservation ----------------------------------------------------
# LOST_FILE: `name<TAB>shown` per lost unit, in ORIG_UNITS_FILE order. The awk
# twin of lost_units() in split_members.py, which has the rule: a name both a
# production and a test unit held is two demands, and one survivor never settles
# both (#1586).
LC_ALL=C command awk -F '\t' '
    FILENAME == ARGV[1] { o[$1, $2] = 1; next }
    FILENAME == ARGV[2] { r[$1, $2] = 1; next }
    FILENAME == ARGV[3] { kept[$1] = 1; next }
    {
        no_p = !(($1, "p") in r)
        no_t = !(($1, "t") in r) && !($1 in kept)
        if (no_p && no_t) print $1 "\t" $1
        else if ((($1, "p") in o) && (($1, "t") in o) && (no_p || no_t))
            print $1 "\t" $1 (no_p ? " (production)" : " (test)")
    }
    ' "$ORIG_TEST_UNITS_FILE" "$RESULT_KINDS_FILE" "$PRESERVED_FILE" "$ORIG_UNITS_FILE" >"$LOST_FILE"
LOST="$(command cut -f2 "$LOST_FILE")"
if [ -n "$LOST" ]; then
    FINDINGS=$((FINDINGS + 1))
    lost_n="$(command printf '%s\n' "$LOST" | command wc -l | command tr -d ' ')"
    shown="$(command printf '%s\n' "$LOST" | command head -5 | command tr '\n' ',' | command sed 's/,$//; s/,/, /g')"
    more=""
    [ "$lost_n" -gt 5 ] && more=" (+$((lost_n - 5)) more)"
    emit "split-unit-lost" \
        "${lost_n} top-level unit(s) present before the split are absent after: ${shown}${more}" \
        "HIGH"
fi

# --- 3. fan-in resolution ----------------------------------------------------
# A unit still CALLED in the result set but no longer DEFINED there has a
# dangling call site: the caller survived the split, the callee did not.
#
# THE PREDICATE IS "referenced AND NOT defined", not "neither defined nor
# referenced" (the shape this started as, which could never fire). A name that is
# neither defined nor referenced after the split is simply GONE — already
# reported by check 2 as a lost unit, with nothing dangling behind it. The
# dangerous case is the opposite: live callers pointing at a definition that no
# longer exists. Reported IN ADDITION to check 2's row; they say different things.
while IFS=$'\t' read -r name _; do
    [ -n "$name" ] || continue
    # Deliberate UNDER-report (#1586): when the other kind still defines the
    # name, that definition is itself a token, so a caller of the lost unit
    # cannot be told from it. Check 2's row still names the lost unit.
    command grep -qxF -- "$name" "$RESULT_UNITS_FILE" && continue
    command grep -qxF -- "$name" "$RESULT_TOKENS_FILE" || continue
    FINDINGS=$((FINDINGS + 1))
    emit "split-fanin-dangling" \
        "unit '${name}' is still referenced after the split but is no longer defined in any result file — its callers dangle" \
        "HIGH"
done <"$LOST_FILE"

# --- 4. markdown reachability ------------------------------------------------
if [ "$ORIG_LANG" = "md" ]; then
    UNREACHABLE=""
    UNREACH_N=0
    # Link targets in the POST-split original — the pointers that make moved
    # content reachable. Only files content moved INTO count as destinations: a
    # file linking to itself proves nothing.
    LINKS="$(LC_ALL=C command grep -oE '\]\([^)]+\)' "$POST_ORIGINAL" 2>/dev/null | command sed 's/^](//; s/)$//' || true)"

    # PER-HEADING DESTINATIONS, not a flattened "does any link point at any
    # moved-into file?" flag. Reachability is a claim about ONE heading and the
    # ONE file it landed in, so it is resolved per heading: which file received
    # it, and does the post-split original link to THAT file?
    #
    # The flattened form passes a split where heading A moved into a linked file
    # and heading B moved into a file nothing points at — A's link vouches for B
    # and the tool reports `split-verified` while B is genuinely unreachable. It
    # needed TWO destination files to appear, which no fixture had, and BOTH
    # impls had it, so parity was green on a shared defect.
    #
    # `heading<TAB>destination-basename` rows; results[0] is the post-split
    # original itself and is excluded — a file linking to itself proves nothing.
    HEADING_DEST_FILE="$(command mktemp)"
    first=1
    for f in "${RESULTS[@]}"; do
        if [ "$first" = "1" ]; then
            first=0
            continue
        fi
        case "$(lang_of "$f")" in
            md)
                md_headings "$f" | while IFS= read -r h; do
                    [ -n "$h" ] && command printf '%s\t%s\n' "$h" "${f##*/}"
                done >>"$HEADING_DEST_FILE"
                ;;
        esac
    done

    SURVIVING="$(md_headings "$POST_ORIGINAL")"
    while IFS= read -r heading; do
        [ -n "$heading" ] || continue
        command grep -qxF -- "$heading" <<<"$SURVIVING" && continue
        # Which file received this heading? The FIRST match wins, mirroring
        # python's setdefault.
        dest="$(LC_ALL=C command awk -F'\t' -v h="$heading" '$1 == h { print $2; exit }' "$HEADING_DEST_FILE" 2>/dev/null || true)"
        if [ -z "$dest" ]; then
            # Present in no result file at all — lost outright.
            UNREACH_N=$((UNREACH_N + 1))
            if [ -z "$UNREACHABLE" ]; then
                UNREACHABLE="$heading"
            elif [ "$UNREACH_N" -le 3 ]; then
                UNREACHABLE="${UNREACHABLE}; ${heading}"
            fi
            continue
        fi
        anchor="$(command printf '%s' "$heading" | LC_ALL=C command tr '[:upper:]' '[:lower:]' |
            LC_ALL=C command sed 's/[^a-z0-9 -]//g; s/^[ ]*//; s/[ ]*$//; s/ /-/g')"
        # Reachable only via a link to ITS OWN destination, or its anchor.
        if command grep -qF -- "$dest" <<<"$LINKS"; then
            continue
        fi
        if command grep -qF -- "#${anchor}" <<<"$LINKS"; then
            continue
        fi
        UNREACH_N=$((UNREACH_N + 1))
        if [ -z "$UNREACHABLE" ]; then
            UNREACHABLE="$heading"
        elif [ "$UNREACH_N" -le 3 ]; then
            UNREACHABLE="${UNREACHABLE}; ${heading}"
        fi
    done <<EOF
$(md_headings "$ORIGINAL")
EOF
    command rm -f "$HEADING_DEST_FILE"

    if [ "$UNREACH_N" -gt 0 ]; then
        FINDINGS=$((FINDINGS + 1))
        more=""
        [ "$UNREACH_N" -gt 3 ] && more=" (+$((UNREACH_N - 3)) more)"
        emit "split-heading-unreachable" \
            "${UNREACH_N} heading(s) moved out of the original with no link left behind: ${UNREACHABLE}${more} — progressive disclosure requires a one-line pointer, or the content is lost" \
            "HIGH"
    fi
fi

# ---- 5. memory-bundle index line (#729) ------------------------------------
# Mirrors the check-5 block in split-verify.py; see that comment for why the
# invariant needs to be mechanical rather than advisory prose (#697), and why
# whole-bundle orphan detection stays out of scope here. That whole-bundle pass
# now ships in check-okf-conformance (bundle_graph.py, #669); it audits the
# bundle as it stands, while this check judges one proposed split as it is made.
#
# Classified on POST_ORIGINAL, never on ORIGINAL: the latter is the PRE-split
# snapshot and is typically a temp path, which is never under the bundle root,
# so classifying it would make this check silently never fire.
#
# Bundle root normalization mirrors _bundle_root() — empty means classification
# is off, and every spelling of the same root must decide alike.
SV_BUNDLE_ROOT="${MEMORY_BUNDLE_ROOT-.claude/memory}"
while :; do
    case "$SV_BUNDLE_ROOT" in
        ./*) SV_BUNDLE_ROOT="${SV_BUNDLE_ROOT#./}" ;;
        */) SV_BUNDLE_ROOT="${SV_BUNDLE_ROOT%/}" ;;
        *) break ;;
    esac
done

# sv_bundle_kind PATH — "index", "concept", or empty. Mirrors bundle_kind().
sv_bundle_kind() {
    [ -n "$SV_BUNDLE_ROOT" ] || return 0
    case "$1" in
        "$SV_BUNDLE_ROOT"/*.md | */"$SV_BUNDLE_ROOT"/*.md) ;;
        *) return 0 ;;
    esac
    case "${1##*/}" in
        MEMORY.md | index.md | index-*) command printf 'index' ;;
        *) command printf 'concept' ;;
    esac
}

if [ "$(sv_bundle_kind "$POST_ORIGINAL")" = "concept" ]; then
    ORPHANS=""
    ORPHAN_N=0
    # Every index in the bundle, concatenated — the pointer line may live in any
    # of them (the root MEMORY.md or a topic sub-index).
    INDEX_TEXT=""
    if [ -d "$SV_BUNDLE_ROOT" ]; then
        for idx in "$SV_BUNDLE_ROOT"/MEMORY.md "$SV_BUNDLE_ROOT"/index.md "$SV_BUNDLE_ROOT"/index-*.md; do
            [ -f "$idx" ] || continue
            INDEX_TEXT="${INDEX_TEXT}
$(command cat "$idx")"
        done
    fi
    # RESULTS[0] is POST_ORIGINAL itself; only the files content moved INTO can
    # be orphaned by this split.
    sv_i=1
    while [ "$sv_i" -lt "${#RESULTS[@]}" ]; do
        sv_r="${RESULTS[$sv_i]}"
        sv_i=$((sv_i + 1))
        [ "$(sv_bundle_kind "$sv_r")" = "concept" ] || continue
        sv_base="${sv_r##*/}"
        command grep -qF -- "$sv_base" <<<"$INDEX_TEXT" && continue
        ORPHAN_N=$((ORPHAN_N + 1))
        if [ -z "$ORPHANS" ]; then
            ORPHANS="$sv_base"
        elif [ "$ORPHAN_N" -le 3 ]; then
            ORPHANS="${ORPHANS}; ${sv_base}"
        fi
    done
    if [ "$ORPHAN_N" -gt 0 ]; then
        FINDINGS=$((FINDINGS + 1))
        more=""
        [ "$ORPHAN_N" -gt 3 ] && more=" (+$((ORPHAN_N - 3)) more)"
        emit "split-memory-orphan" \
            "${ORPHAN_N} extracted concept(s) with no index line: ${ORPHANS}${more} — an extracted concept absent from the index is written but never recallable; add its pointer line" \
            "HIGH"
    fi
fi

if [ "$FINDINGS" -eq 0 ]; then
    unit_total="$(command wc -l <"$ORIG_UNITS_FILE" | command tr -d ' ')"
    # The evidence names what it checked (#1495): a bare "237 LOC" was read as
    # the whole file when it excluded 40 test functions. Same dedupe-by-name as
    # the .py set comprehension.
    test_total="$(LC_ALL=C command awk -F '\t' '$2 == "t" && !seen[$1]++ { n++ } END { print n + 0 }' "$ORIG_TEST_UNITS_FILE")"
    loc_note=""
    unit_note=""
    if [ "$test_total" -gt 0 ]; then
        unit_note=" (${test_total} test)"
        [ "$ORIG_TEST_FILE" = "1" ] || loc_note=" (${test_total} test unit(s) excluded from LOC)"
    fi
    preserved_n="$(command wc -l <"$PRESERVED_FILE" | command tr -d ' ')"
    [ "$preserved_n" -gt 0 ] && unit_note="${unit_note}, ${preserved_n} test container(s) verified by their members"
    emit "split-verified" \
        "split is non-lossy: ${ORIG_PROD} -> ${RESULT_PROD} production LOC across ${RESULT_COUNT} file(s)${loc_note}, all ${unit_total} top-level unit(s) preserved${unit_note}, no dangling references" \
        "HIGH"
fi
