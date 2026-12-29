# shellcheck shell=bash
# Control and invisible characters in values (#1829). Sourced by tests/validate-librarian-config.sh.

# octal CODEPOINT — sets C to its UTF-8 bytes, as `printf %b` escapes.
octal() {
    local n=$(($1))
    if [ "$n" -lt 2048 ]; then
        set -- $((192 + n / 64))
    elif [ "$n" -lt 65536 ]; then
        set -- $((224 + n / 4096)) $((128 + n / 64 % 64))
    else
        set -- $((240 + n / 262144)) $((128 + n / 4096 % 64)) $((128 + n / 64 % 64))
    fi
    C="$(command printf '\\0%o' "$@" $((128 + n % 64)))"
}

# Both ends of every refused range, and the nearest characters that are allowed.
# test_hidden_set_matches_python covers the characters between them.
test_hidden_characters() {
    local c C
    fresh
    octal 0xE0041
    assert_equals '\0363\0240\0201\0201' "$C" "the encoder is right"
    for c in 0x80 0x9F 0xAD 0x61C 0x180E 0x200B 0x200F 0x2028 0x202E 0x2060 0x2064 \
        0x2066 0x206F 0xFEFF 0xFFF9 0xFFFB 0x1BCA0 0x1BCA3 0x1D173 0x1D17A 0xE0000 0xE007F; do
        octal "$c"
        bad "hidden character $c" "control or invisible character" "[golem]\nmodel = \"a${C}b\"\n"
    done
    # The last three are Cf, but they draw or arrange text.
    for c in 0xA0 0xAC 0xAE 0x61B 0x61D 0x180D 0x180F 0x200A 0x2010 0x2027 0x202F 0x205F \
        0x2065 0x2070 0xFEFE 0xFF00 0xFFF8 0xFFFC 0x1BC9F 0x1BCA4 0x1D172 0x1D17B \
        0xDFFFF 0xE0080 0xE0100 0x600 0x110BD 0x13430; do
        octal "$c"
        toml "$REPO" "[golem]\nmodel = \"a${C}b\"\n"
        expect "allowed character $c" 0 "$(command printf 'a%bb' "$C")" get golem.model
    done
}

# HIDDEN against python's CONTROL_RE over every code point from U+0080 up: bash
# spells each byte, so a set changed in one runtime only must fail here.
test_hidden_set_matches_python() {
    local src line pat hit refused=0 missed="" extra=""
    case "$RUNTIMES" in
        *python*) ;;
        *)
            skip_test "python3 >= 3.11 is not available"
            return
            ;;
    esac
    src="$(command sed -n '/^C1=/,/^)/p' "$LOADER")"
    assert_contains "$src" "HIDDEN=(" "the set was found in the script"
    # shellcheck disable=SC2034  # the evaluated source sets and reads them
    local C1 CONT HIDDEN LC_ALL=C
    eval "$src"
    # "R <char>" for each refused character, then "K <128 characters>" for the rest.
    python3 -I -B - "$SCRIPTS/librarian-config.py" >"$WORK/chars" <<'EOF'
import importlib.util, sys
spec = importlib.util.spec_from_file_location("lc", sys.argv[1])
lc = sys.modules["lc"] = importlib.util.module_from_spec(spec)
spec.loader.exec_module(lc)
points = [n for n in range(0x80, 0x110000) if not 0xD800 <= n < 0xE000]
kept = [chr(n) for n in points if not lc.has_control(chr(n))]
lines = [f"R {chr(n)}" for n in points if lc.has_control(chr(n))]
lines += ["K " + "".join(kept[i : i + 128]) for i in range(0, len(kept), 128)]
sys.stdout.buffer.write("".join(f"{line}\n" for line in lines).encode())
EOF
    while IFS= read -r line; do
        hit=0
        for pat in "${HIDDEN[@]}"; do
            # shellcheck disable=SC2254  # the pattern is a glob
            case "$line" in *$pat*)
                hit=1
                break
                ;;
            esac
        done
        case "$hit:$line" in
            1:R*) refused=$((refused + 1)) ;;
            0:R*) missed="$missed $(command printf '%s' "${line#R }" | command od -An -to1)" ;;
            1:K*) extra="$extra $pat" ;;
        esac
    done <"$WORK/chars"
    assert_equals "" "$missed" "bash refuses each character python refuses"
    assert_equals "" "$(command printf '%s' "$extra" | command od -An -to1)" "bash refuses no other character"
    assert_true "[ $refused -gt 150 ]" "the comparison was not empty: $refused"
}

# Error text: both runtimes must replace the same variation selectors (#1836). The
# corpus holds every selector, and every kind of character that one can follow.
test_hidden_selectors_match_python() {
    local src line
    case "$RUNTIMES" in
        *python*) ;;
        *)
            skip_test "python3 >= 3.11 is not available"
            return
            ;;
    esac
    # From the character sets to the end of `printable`.
    src="$(command sed -n '/^C1=/,/^die_config()/p' "$LOADER" | command sed '$d')"
    assert_contains "$src" "printable() {" "the function was found in the script"
    python3 -I -B - "$SCRIPTS/librarian-config.py" "$WORK/in" "$WORK/want" <<'EOF'
import importlib.util, sys
spec = importlib.util.spec_from_file_location("lc", sys.argv[1])
lc = sys.modules["lc"] = importlib.util.module_from_spec(spec)
spec.loader.exec_module(lc)
VS, EXT = "\ufe0f", "\U000e0100"
lines = [VS, VS + "a", f"a{VS}\u200b{VS}b", f"a{VS}{EXT}{VS}b{VS}", "plain"]
for n in [*range(0xFDFF, 0xFE11), *range(0xE00FF, 0xE01F1)]:
    lines += [f"a{chr(n)}b", f"a{VS}{chr(n)}b", f"a{chr(n)}{VS}b"]
blank = [n for n in range(0x20, 0x110000) if chr(n).isspace()]
fill = [0x34F, 0x115F, 0x1160, 0x17B4, 0x17B5, 0x180B, 0x180C, 0x180D, 0x180F]
fill += [0x2800, 0x3164, 0xFFA0, 0x16FE4, 0x1D159]
for n in fill:
    c = chr(n)
    lines += [c, f"a{c}b", f"a {c} {c}b", f"a{c}\u200b{c}b", f"a{c}\xa0{c}b", c * 3]
    lines += [f"a{VS}{c}b", f"a{EXT}{c}b", f"a{VS}{c}{VS}{c}b"]
    lines += [f"a{c}{chr(d)}b" for d in fill]
for n in blank + fill + [0x3F, 0x41, 0xA1, 0x17B3, 0x17B6, 0x200B, 0x2603, 0x2801, 0x1F600]:
    lines += [f"a{chr(n)}{end}b" for end in (VS, VS * 2, VS * 3, EXT, VS + "c" + VS)]
want = [lc.replace_hidden(s, lambda _: "?", lc.has_control) for s in lines]
for path, out in ((sys.argv[2], lines), (sys.argv[3], want)):
    with open(path, "wb") as f:
        f.write("".join(f"{s}\n" for s in out).encode())
EOF
    # A subshell, so the script's functions stay out of the suite.
    (
        export LC_ALL=C
        eval "$src"
        while IFS= read -r line; do
            printable "$line"
            command printf '\n'
        done <"$WORK/in"
    ) >"$WORK/got"
    assert_true "[ $(command wc -l <"$WORK/in") -gt 1200 ]" "the corpus was not empty"
    assert_equals "" "$(command diff "$WORK/want" "$WORK/got" | command head -n 6)" "bash replaces what python replaces"
}

# A sed that fails must not cost the message the text it quotes.
test_hidden_selectors_without_sed() {
    local src got
    src="$(command sed -n '/^C1=/,/^die_config()/p' "$LOADER" | command sed '$d')"
    assert_contains "$src" "printable() {" "the function was found in the script"
    command mkdir -p "$WORK/nosed"
    command printf '#!/usr/bin/env sh\nexit 1\n' >"$WORK/nosed/sed"
    command chmod +x "$WORK/nosed/sed"
    got="$(
        export LC_ALL=C PATH="$WORK/nosed:$PATH"
        eval "$src"
        printable $'key\357\270\217\357\270\217 \001end'
    )"
    assert_equals "key?????? ?end" "$got" "the text stays, with each high byte replaced"
}
