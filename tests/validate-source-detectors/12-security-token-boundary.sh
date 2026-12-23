# shellcheck shell=bash
# check-security token-boundary fixtures — area fragment of
# validate-source-detectors (#1690, split out of 10-security.sh).
#
# Covers where a GitHub or Stripe token may start and how long it must be (#1656).
# The plain "each token type fires" cases stay in 10-security.sh.
#
# Sourced, not executed. SK_SEC comes from the entry point; GHP_TOK, STRIPE_TOK
# and the drivers come from tests/lib/source-detectors-sandbox.sh.

test_security_token_boundary() {
    local d list

    # #1656 — LEFT BOUNDARY on the GitHub and Stripe prefixes. An identifier that
    # merely contains the prefix stays silent...
    d="$(fresh_dir)"
    command printf '%s\n' \
        'def test_status_weighs_by_effort_and_skips_closed_issues(unchanged):' \
        "x${GHP_TOK}" "9${GHP_TOK}" "_${GHP_TOK}" \
        "ta${STRIPE_TOK}" "9${STRIPE_TOK}" "_${STRIPE_TOK}" >"$d/ident.py"
    list="$(make_list "$d/l" "$d/ident.py")"
    assert_silent "$SK_SEC" "$list" hardcoded-secret \
        "security: a token prefix inside an identifier stays silent (#1656)"

    # ...while a token fires after every delimiter. One line per context, so the
    # row count fails if any single one is lost. The "weighs" line: an identifier
    # must not hide a token after it.
    local tok label
    for tok in "$GHP_TOK" "$STRIPE_TOK"; do
        case "$tok" in
            ghp_*) label="GitHub token pattern" ;;
            *) label="Stripe live key pattern" ;;
        esac
        d="$(fresh_dir)"
        command printf '%s\n' \
            "${tok}" "\"${tok}\"" "'${tok}'" "T=${tok}" "T:${tok}" \
            "https://h/${tok}" "u@${tok}" "Bearer ${tok}" "-${tok}" \
            "weighs_by_effort_and_skips_closed_issues ${tok}" >"$d/ctx.txt"
        list="$(make_list "$d/l" "$d/ctx.txt")"
        assert_row_count "$SK_SEC" "$list" hardcoded-secret 10 \
            "security: ${label} fires at line start and after every delimiter (#1656)"
        assert_fires "$SK_SEC" "$list" hardcoded-secret "$label" \
            "security: ${label} is the row's label in those contexts (#1656)"

        # An invalid UTF-8 byte (latin-1 0xE9) directly before the token. Its own
        # file: the runtimes render that byte differently in the evidence. The
        # locale is pinned because bash can only miss it under UTF-8.
        d="$(fresh_dir)"
        command printf '%s\n' $'caf\351'"${tok}" >"$d/latin1.txt"
        list="$(make_list "$d/l" "$d/latin1.txt")"
        assert_fires "$SK_SEC" "$list" hardcoded-secret "$label" \
            "security: ${label} fires after an invalid UTF-8 byte (#1656)" \
            LC_ALL=C.UTF-8
    done

    # A FULL-LENGTH token fires even when glued to a letter or digit, which is how
    # it looks right after an escape. One loop pass per alternative in the patterns.
    local alnum=ABCDEFGHIJKLMNOPQRSTUVWXYZ0123456789 pre
    for tok in "ghp_""$alnum" "gho_""$alnum" "ghs_""$alnum" "ghu_""$alnum" "ghr_""$alnum" \
        "ghs_""1234567_eyJ${alnum:0:20}.eyJ${alnum}.${alnum}" \
        "github_""pat_${alnum:0:22}_${alnum}${alnum:0:23}" \
        "sk_""live_${alnum:0:24}" "rk_""live_${alnum:0:24}" "pk_""live_${alnum:0:24}"; do
        d="$(fresh_dir)"
        command printf '%s\n' \
            "\"\\n${tok}\"" "\\075${tok}" "a\\x3d${tok}" "a\\u003d${tok}" \
            "a\\U0000003d${tok}" "q?t%3D${tok}" "q?t%253D${tok}" "x=3D${tok}" \
            $'\033[32m'"${tok}" "x${tok}" "_${tok}" >"$d/glued.txt"
        list="$(make_list "$d/l" "$d/glued.txt")"
        assert_row_count "$SK_SEC" "$list" hardcoded-secret 11 \
            "security: a full-length ${tok%%"${alnum:0:22}"*} token fires whatever precedes it (#1656)"
    done

    # One character SHORT of each full length, glued: silent. This pins the
    # lengths, which are what keep an identifier from firing.
    d="$(fresh_dir)"
    command printf '%s\n' \
        "xghp_""${alnum:0:35}" "xgho_""${alnum:0:35}" "xghs_""${alnum:0:35}" \
        "xghu_""${alnum:0:35}" "xghr_""${alnum:0:35}" "xghs_""1234567_eyJ${alnum:0:19}" \
        "xgithub_""pat_${alnum:0:22}_${alnum}${alnum:0:22}" \
        "xsk_""live_${alnum:0:23}" "xrk_""live_${alnum:0:23}" \
        "xpk_""live_${alnum:0:23}" >"$d/short.txt"
    list="$(make_list "$d/l" "$d/short.txt")"
    assert_silent "$SK_SEC" "$list" hardcoded-secret \
        "security: a glued body one short of full length stays silent (#1656)"

    # Every prefix also fires with the 20-character minimum after a delimiter, and
    # stays silent one character short of it.
    d="$(fresh_dir)"
    for pre in "ghp" "gho" "ghs" "ghu" "ghr" "github_pat" "sk_live" "rk_live" "pk_live"; do
        command printf 'T=%s_%s\n' "$pre" "${alnum:0:20}" >>"$d/min.txt"
        command printf 'T=%s_%s\n' "$pre" "${alnum:0:19}" >>"$d/under.txt"
    done
    list="$(make_list "$d/l" "$d/min.txt")"
    assert_row_count "$SK_SEC" "$list" hardcoded-secret 9 \
        "security: every prefix fires at the minimum length after a delimiter (#1656)"
    list="$(make_list "$d/l" "$d/under.txt")"
    assert_silent "$SK_SEC" "$list" hardcoded-secret \
        "security: a body one short of the minimum stays silent (#1656)"
}
