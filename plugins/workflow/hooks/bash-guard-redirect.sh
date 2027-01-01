# shellcheck shell=bash
# Which `>` in a command is a redirect, and what word does it write to?
#
# Sourced by bash-guard.sh, not executed (#1939): it defines functions and decides
# nothing when loaded. The rules and the accepted gaps are in that file's header.

# --- Quoted-`>` neutralization (#720) ---------------------------------------
# Only an UNQUOTED `>` is a redirect. The scan in bash-guard.sh used to read EVERY `>` in
# the command as one, so an ASCII arrow in a string (`echo "a -> b"`), an HTML
# pattern (`grep -o "<li><p>x</p></li>"`), a JS arrow fn (`()=>1`), or an
# arithmetic comparison (`$((5 > 3))`) all denied as "output redirection to a
# tracked path". Measured on one real run: 296 denials across 110 agents. The
# damage is not just noise — it denies the READ-ONLY verification commands an
# agent uses to confirm its own edit, so an agent whose Grep tool is unavailable
# can find every route to checking its work blocked and report success on a file
# it never changed (#720's downstream data-integrity case).
#
# NEUTRALIZE rather than STRIP. #720 proposed stripping quoted spans outright;
# that also deletes a quoted redirect TARGET's name, and the target text is
# exactly what is_scratch must read to tell `> "/tmp/log"` from `> "tracked.py"`.
# So replace each quoted `>` with a sentinel byte and leave every other byte
# alone: the scan cannot see the neutralized ones, and nothing else changes.
# `grep -o "<b>" f.json > tracked.py` is the case that pins the difference — the
# quoted `>` goes, the real redirect stays and still denies.
#
# The result feeds the redirect scan ONLY. `$norm` is deliberately left untouched
# for the deny-head segment walk and mktemp_var detection: those split on
# `;`/`&&`/`|` and have no quoting defect, so widening the change to them would
# be blast radius with no defect behind it.
#
# SENTINEL CHOICE: \001, applied to a copy built from `command_str` directly
# rather than from `$norm`. `$norm` is piped through `tr '[:cntrl:]' ' '`, which
# would silently eat a \001 — the neutralization would appear to work while
# actually collapsing to a space. Building this pass separately keeps the
# sentinel's consumption deliberate. Newlines are folded to `;` first, matching
# $norm's own first step, so a multi-line command still presents as one line.
#
# UNBALANCED QUOTE (`echo "unterminated > tracked.py`) reads as quoted through
# end-of-string, so the `>` is neutralized and the command allows. Accepted, and
# recorded as a DECISION rather than an oversight: an unbalanced quote is not a
# runnable command, so there is no redirect for it to actually perform.
#
# BACKSLASH-ESCAPED `\>` is neutralized too, quoted or not — the shell passes it
# to the command as a literal `>` argument and performs no redirection, so it is
# the same false positive as the quoted forms, just spelled differently. Note
# this is the ONE place the escape handling is not a pure pass-through: the
# backslash itself is preserved, only the escaped `>` becomes a sentinel. This
# applies INSIDE double quotes as well as at top level — the two are separate
# branches, and the dq one originally leaked a raw `>` (caught in pre-PR review;
# `echo "a \> b"` denied while performing no redirection at all).
#
# BARE `(( … ))` (arithmetic COMMAND, no leading `$`) is deliberately NOT treated
# as arithmetic context, even though `if ((5 > 3)); then` is a genuine remaining
# false positive. DO NOT "fix" it by also opening on a bare `((`: that spelling
# is ambiguous with NESTED SUBSHELLS, and the counter cannot tell them apart.
# Measured on this exact change before it was reverted — `((echo hi) > tracked.py)`,
# `((cat f) > tracked.py)` and `(( echo x ) > tracked.py )` all flipped to ALLOW,
# because the `((` opened a fake arithmetic span that swallowed the REAL redirect
# operator. That trades a false positive for a security FALSE NEGATIVE, which is
# strictly the worse direction for this guard. Distinguishing the two needs real
# shell parsing (`((` is arithmetic only in command position, and even then bash
# itself resolves the ambiguity by parse context), which the DETECTION SCOPE
# section of bash-guard.sh's header rules out as a non-goal. Recorded as an accepted gap with its
# evidence so the next reader does not re-derive the trap.
#
# RUNTIME: awk primary, pure-bash fallback (repo runtime policy). awk leads
# because this hook fires before EVERY Bash call in the session and the bash
# char-loop degrades superlinearly — measured 13ms at 1k chars, 114ms at 4k,
# 1294ms at 16k, versus a flat 2-5ms for awk. The fallback is a correctness
# equal, only slower, so an awk-less host stays fully guarded (this is NOT a
# fail-loud gate: silently guarding correctly-but-slower is the right outcome
# here, unlike a scanner that would emit wrong findings). Neither impl uses any
# regex, which keeps both clear of the GNU-only-regex ban (#679) by construction.
_neutralize_quoted_gt_awk() {
    printf '%s' "$1" | "$AWK" '
    {
        line = $0; out = ""; n = length(line)
        sq = 0; dq = 0; arith = 0; i = 1
        while (i <= n) {
            c = substr(line, i, 1)
            if (sq) {
                if (c == "\047") sq = 0
                out = out (c == ">" ? "\001" : c); i++; continue
            }
            if (dq) {
                # An escaped char inside double quotes is still QUOTED content,
                # so an escaped `>` here is no more a redirect than a bare one.
                # Must sentinel it exactly as the top-level branch does, or the
                # scan sees a raw `>` and denies (verified: `echo "a \> b"`
                # performs no redirection in real bash, yet denied).
                if (c == "\\" && i < n) {
                    nx = substr(line, i+1, 1)
                    out = out c (nx == ">" ? "\001" : nx)
                    i += 2; continue
                }
                if (c == "\"") dq = 0
                out = out (c == ">" ? "\001" : c); i++; continue
            }
            if (c == "\\" && i < n) {
                nx = substr(line, i+1, 1)
                out = out c (nx == ">" ? "\001" : nx)
                i += 2; continue
            }
            if (c == "\047") { sq = 1; out = out c; i++; continue }
            if (c == "\"") { dq = 1; out = out c; i++; continue }
            if (substr(line, i, 3) == "$((") { arith++; out = out "$(("; i += 3; continue }
            if (arith > 0 && substr(line, i, 2) == "))") { arith--; out = out "))"; i += 2; continue }
            if (arith > 0 && c == ">") { out = out "\001"; i++; continue }
            out = out c; i++
        }
        print out
    }' 2>/dev/null
}

# Pure-bash equivalent of the awk pass above. bash-3.2 clean: `${v:i:1}` slicing
# and arithmetic only, no arrays, no case-conversion, no regex.
_neutralize_quoted_gt_bash() {
    _nq_in="$1"
    _nq_out=""
    _nq_sq=0
    _nq_dq=0
    _nq_ar=0
    _nq_i=0
    _nq_n=${#_nq_in}
    while [ "$_nq_i" -lt "$_nq_n" ]; do
        _nq_c="${_nq_in:$_nq_i:1}"
        if [ "$_nq_sq" -eq 1 ]; then
            [ "$_nq_c" = "'" ] && _nq_sq=0
            [ "$_nq_c" = ">" ] && _nq_c=$'\001'
            _nq_out="$_nq_out$_nq_c"
            _nq_i=$((_nq_i + 1))
            continue
        fi
        if [ "$_nq_dq" -eq 1 ]; then
            # Same as the awk arm: an escaped `>` inside double quotes is quoted
            # CONTENT, never a redirect operator, so it takes the sentinel too.
            if [ "$_nq_c" = "\\" ] && [ $((_nq_i + 1)) -lt "$_nq_n" ]; then
                _nq_nx="${_nq_in:$((_nq_i + 1)):1}"
                [ "$_nq_nx" = ">" ] && _nq_nx=$'\001'
                _nq_out="$_nq_out$_nq_c$_nq_nx"
                _nq_i=$((_nq_i + 2))
                continue
            fi
            [ "$_nq_c" = '"' ] && _nq_dq=0
            [ "$_nq_c" = ">" ] && _nq_c=$'\001'
            _nq_out="$_nq_out$_nq_c"
            _nq_i=$((_nq_i + 1))
            continue
        fi
        if [ "$_nq_c" = "\\" ] && [ $((_nq_i + 1)) -lt "$_nq_n" ]; then
            _nq_nx="${_nq_in:$((_nq_i + 1)):1}"
            [ "$_nq_nx" = ">" ] && _nq_nx=$'\001'
            _nq_out="$_nq_out$_nq_c$_nq_nx"
            _nq_i=$((_nq_i + 2))
            continue
        fi
        case "$_nq_c" in
            "'")
                _nq_sq=1
                _nq_out="$_nq_out$_nq_c"
                _nq_i=$((_nq_i + 1))
                continue
                ;;
            '"')
                _nq_dq=1
                _nq_out="$_nq_out$_nq_c"
                _nq_i=$((_nq_i + 1))
                continue
                ;;
        esac
        if [ "${_nq_in:$_nq_i:3}" = '$((' ]; then
            _nq_ar=$((_nq_ar + 1))
            _nq_out="$_nq_out\$(("
            _nq_i=$((_nq_i + 3))
            continue
        fi
        if [ "$_nq_ar" -gt 0 ] && [ "${_nq_in:$_nq_i:2}" = '))' ]; then
            _nq_ar=$((_nq_ar - 1))
            _nq_out="$_nq_out))"
            _nq_i=$((_nq_i + 2))
            continue
        fi
        if [ "$_nq_ar" -gt 0 ] && [ "$_nq_c" = ">" ]; then
            _nq_out="$_nq_out"$'\001'
            _nq_i=$((_nq_i + 1))
            continue
        fi
        _nq_out="$_nq_out$_nq_c"
        _nq_i=$((_nq_i + 1))
    done
    printf '%s' "$_nq_out"
}

# `_redir_word <text>` sets `_word` to the first word of <text>, for
# scratch_chars_ok (#1912). Only a space or a tab ends a word, so a VT or an FF stays
# in it and is refused. An operator ends it too, but `<(` and `>(` are part of the
# word: they are left in, and refused. A quote or a backslash before the operator
# also stays in, so a quoted operator cannot hide the rest of the word. A word cut
# right after `<\` had a line continuation there, which can hide the `(`. (`>\` needs
# no arm: the scan reads each `>` in turn, and refuses what follows this one.)
_redir_word() {
    _word="${1#"${1%%[!$' \t']*}"}"
    _word="${_word%%[$' \t']*}"
    _word="${_word#&}"
    _word="${_word%%[;|&)]*}"
    case "$_word" in
        *'<('* | *'>('* | *'<\') ;;
        *) _word="${_word%%[<>]*}" ;;
    esac
}

# Keep this last: it tells bash-guard.sh that the whole file was read.
# shellcheck disable=SC2034  # read by bash-guard.sh
_part_loaded=1
