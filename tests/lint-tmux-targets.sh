#!/usr/bin/env bash
# Exact tmux targets gate (issue #1417).
#
# THE BUG THIS EXISTS FOR. tmux resolves a bare `-t name` by UNIQUE PREFIX when
# no session has exactly that name. With golem-14 gone and golem-1409 alive,
# `tmux capture-pane -t golem-14` reads golem-1409's pane (its state is then
# attributed to golem-14), and `tmux send-keys -t golem-14` types into the WRONG
# golem. Measured on tmux 3.5a by #1416/#1417. The exact forms never
# prefix-match:
#
#   pane/window commands   -t "=golem-N:"   (#1416: a colonless `=name` is
#                                            rejected here as "can't find pane")
#   session commands       -t "=golem-N"
#
# WHY A GATE. ~15 call sites across scripts AND prose (an agent copies the
# spelling it reads), so a per-site fixture cannot scale — this is a structural,
# source-reading gate (memory: structural-gate-where-fixtures-dont-scale).
#
# THE RULES, applied per line of every tracked text file under plugins/:
#   1. A line naming `tmux` and a PANE/WINDOW command (capture-pane, send-keys,
#      set-option, show-options, display-message, select-pane, respawn-pane,
#      pipe-pane, kill-pane, kill-window, new-window, split-window, resize-pane)
#      must give `-t` a target starting with `=` and containing `:`.
#   2. A line naming `tmux` and a SESSION command (has-session, kill-session,
#      attach, attach-session) must give `-t` a target starting with `=` WHEN the
#      target names a golem or is a shell variable. A literal non-golem name is
#      out of scope by construction: the container docs' `docker exec … tmux
#      attach -t claude` address the only session in a single-session container.
#   A line carrying `lint-allow-tmux-target: <reason>` is exempt (e.g. a comment
#   quoting the OLD spelling as history).
#
# Each line is split at `&&`, `||`, `;` and `|`, and every tmux command in it is
# judged on its own `-t`.
#
# Each tmux command is parsed by word: its kind comes from the subcommand
# (after any global flags such as `-L sock`), and its target from `-t X`, a flag
# cluster ending in t (`-pt X`), or an attached value (`-tX`, `-t"$x"`).
#
# LIMITS — this is a source-text approximation of shell + tmux parsing, not a
# shell parser. Known blind spots, each accepted rather than modelled:
#   - same-line only: a `-t` continued onto the next line is not seen, and the
#     command word must appear on the line with `tmux`;
#   - quoting follows double/single quotes and backslash escapes outside single
#     quotes; `$'...'` strings, heredocs and nested `$( "..." )` quoting are not
#     modelled, and an unbalanced quote leaves the rest of the line quoted;
#   - value-taking flags come from a per-command table (VAL): a subcommand alias
#     or abbreviation other than `display` is not judged at all;
#   - a target built at runtime (`-t "$(pick)"`) is judged only by its text.
# The per-class non-vacuity floors catch a matcher that stops seeing the corpus. Both hold for the corpus at
# introduction; test_corpus_non_empty pins that the scan saw real call sites.
#
# Detection is awk (POSIX classes only, same on BSD and GNU). bash-3.2 clean.

set -euo pipefail

SCRIPT_DIR="$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)"
REPO_ROOT="$(cd "$SCRIPT_DIR/.." && pwd)"

# shellcheck source=tests/lib/harness.sh
source "$SCRIPT_DIR/lib/harness.sh"

test_suite "Exact tmux targets (#1417)"

# Reserved "did not run" sentinel (#538, #571) — never a bare exit 0.
SKIP_EXIT_CODE=77

if ! command -v awk >/dev/null 2>&1; then
    skip_test "GATE DID NOT RUN — awk not available (install awk to check tmux targets)"
    generate_report
    return "$SKIP_EXIT_CODE" 2>/dev/null || exit "$SKIP_EXIT_CODE"
fi

# scan_file <path> — print `path:line: reason: text` for every violation.
# Also prints `#checked <n>` (the number of tmux -t lines judged) as the last
# line, so callers can prove the scan was not vacuous.
scan_file() {
    awk -v path="$1" '
        BEGIN {
            checked = 0; cpane = 0; csess = 0; cname = 0
            np = split("capture-pane send-keys set-option show-options display-message display select-pane select-window respawn-pane respawn-window pipe-pane kill-pane kill-window new-window split-window resize-pane list-panes list-windows rename-window", pl, " ")
            for (i = 1; i <= np; i++) PANE[pl[i]] = 1
            ns = split("has-session kill-session attach attach-session rename-session switch-client", sl, " ")
            for (i = 1; i <= ns; i++) SESS[sl[i]] = 1
            # Per command, the flag letters that take a VALUE (from its getopt
            # string); every other letter is boolean. Per command, not a union:
            # -e is boolean for capture-pane but takes a value for new-window,
            # and a union let capture-pane -p -e swallow the -t that followed.
            VAL["capture-pane"] = "bESt"; VAL["send-keys"] = "cNt"
            VAL["set-option"] = "t"; VAL["show-options"] = "t"
            VAL["display-message"] = "cdFt"; VAL["display"] = "cdFt"
            VAL["select-pane"] = "Tt"; VAL["select-window"] = "t"
            VAL["respawn-pane"] = "cet"; VAL["respawn-window"] = "cet"
            VAL["pipe-pane"] = "t"; VAL["kill-pane"] = "t"; VAL["kill-window"] = "t"
            VAL["new-window"] = "ceFnt"; VAL["split-window"] = "ceFlt"
            VAL["resize-pane"] = "txy"; VAL["list-panes"] = "Fft"
            VAL["list-windows"] = "Fft"; VAL["rename-window"] = "t"
            VAL["has-session"] = "t"; VAL["kill-session"] = "t"
            VAL["attach"] = "cft"; VAL["attach-session"] = "cft"
            VAL["rename-session"] = "t"; VAL["switch-client"] = "ctT"
            # Rule 3 only: new-session NAMES a session with -s (its -t is a
            # group target), so its "target" letter is s.
            VAL["new-session"] = "ceFfnstxy"
        }
        function clean(tok) {
            # strip quoting and markdown backticks around a token
            gsub(/^[`"\047]+/, "", tok)
            gsub(/[`"\047,.;)]+$/, "", tok)
            return tok
        }
        # unquote_spaces — a space inside "..." or \047...\047 is part of one
        # word (a -F format, a send-keys string), so hide it from the split;
        # the placeholder never matters, since only flags and targets are read.
        function unquote_spaces(str,   out, k, ch, q) {
            out = ""; q = ""
            for (k = 1; k <= length(str); k++) {
                ch = substr(str, k, 1)
                # A backslash outside single quotes makes the next character
                # literal (shell rules), so an escaped quote never toggles state.
                if (ch == "\\" && q != "\047" && k < length(str)) {
                    out = out ch substr(str, k + 1, 1); k++; continue
                }
                if (q == "" && (ch == "\"" || ch == "\047")) q = ch
                else if (ch == q) q = ""
                else if (q != "" && ch ~ /[[:space:]]/) ch = "\002"
                out = out ch
            }
            return out
        }
        # mask_quoted_seps / unmask_seps — hide ; | & inside quotes from the
        # segment split, then restore them for the per-command parse.
        function mask_quoted_seps(str,   out, k, ch, q) {
            out = ""; q = ""
            for (k = 1; k <= length(str); k++) {
                ch = substr(str, k, 1)
                # A backslash outside single quotes makes the next character
                # literal (shell rules), so an escaped quote never toggles state.
                if (ch == "\\" && q != "\047" && k < length(str)) {
                    out = out ch substr(str, k + 1, 1); k++; continue
                }
                if (q == "" && (ch == "\"" || ch == "\047")) q = ch
                else if (ch == q) q = ""
                else if (q != "" && ch == ";") ch = "\003"
                else if (q != "" && ch == "|") ch = "\004"
                else if (q != "" && ch == "&") ch = "\005"
                out = out ch
            }
            return out
        }
        function unmask_seps(str) {
            gsub(/\003/, ";", str); gsub(/\004/, "|", str); gsub(/\005/, "\\&", str)
            return str
        }
        # judge_segment — judge every `tmux` COMMAND WORD in the segment, each
        # on its own words only. A bare index() would stop at the first
        # substring, which can sit inside an identifier
        # (`tmux_err="$(tmux kill-session …)"`) and hide the real command; and a
        # tail that ran to the segment end would let one command borrow the
        # next command `-t` value.
        function judge_segment(seg,   rest, off, cmd, nxt) {
            rest = seg
            while (match(rest, /(^|[^[:alnum:]_])tmux[[:space:]]/)) {
                off = RSTART
                if (substr(rest, off, 4) != "tmux") off++
                rest = substr(rest, off)
                cmd = rest
                if (match(substr(rest, 5), /[^[:alnum:]_]tmux[[:space:]]/)) {
                    nxt = RSTART + 5
                    cmd = substr(rest, 1, nxt - 1)
                } else nxt = 0
                judge(cmd)
                if (nxt == 0) return
                rest = substr(rest, nxt)
            }
        }
        # judge <one tmux command> — the kind comes from the SUBCOMMAND word
        # (after the global tmux flags), and the target from a real flag
        # parse: `-t X`, a cluster ending in t (`-pt X`), or an attached value
        # (`-tX`, `-t"$x"`).
        function judge(cmd,   n, w, i, j, c, rest, val, sub_, kind, t, found, tok, tl, name) {
            n = split(unquote_spaces(cmd), w, /[[:space:]]+/)
            i = 2
            while (i <= n && w[i] ~ /^-/) {
                if (w[i] ~ /^-[LSfc]$/) i++
                i++
            }
            if (i > n) return
            sub_ = clean(w[i])
            if (sub_ in PANE) kind = "pane"
            else if (sub_ in SESS) kind = "session"
            else if (sub_ == "new-session") kind = "new"
            else return
            tl = (kind == "new") ? "s" : "t"
            # getopt walk, the way tmux itself reads the words: each option
            # word is a cluster of flag letters; a VALUE-taking letter (VAL, per
            # subcommand) consumes
            # the rest of its word, or the next word when nothing is left; `t`
            # is the target. Parsing ends at `--` or at the first word that is
            # not an option (send-keys text, a set-option value). So
            # `-ptgolem-7` is -p -t golem-7, exactly as tmux would read it.
            found = 0
            i++
            while (i <= n && !found) {
                tok = clean(w[i])
                if (tok == "--" || tok !~ /^-./) break
                for (j = 2; j <= length(tok); j++) {
                    c = substr(tok, j, 1)
                    if (!index(VAL[sub_], c)) continue
                    rest = substr(tok, j + 1)
                    if (rest == "") { i++; val = (i <= n) ? clean(w[i]) : "" }
                    else val = clean(rest)
                    if (c == tl) { t = val; found = 1 }
                    break
                }
                i++
            }
            if (!found) return
            # Rule 3 (#1357): a session NAME built by hand. Session names are
            # repo-scoped (config.sh golem_session_name); a literal `golem-…`
            # target names another repo golem as readily as this one.
            name = t; sub(/^=/, "", name); sub(/:.*/, "", name)
            cname++
            if (name ~ /^golem-/ && !allow_name)
                printf "%s:%d: hand-built golem session name (%s) — use golem_session_for / golem-launch.sh session: %s\n", path, NR, t, $0
            if (kind == "new") return
            checked++
            if (kind == "pane") {
                cpane++
                if (t !~ /^=/ || t !~ /:/)
                    printf "%s:%d: pane/window target not =…: anchored (%s): %s\n", path, NR, t, $0
            } else {
                csess++
                if ((t ~ /golem/ || t ~ /\$/) && t !~ /^=/)
                    printf "%s:%d: session target not =-anchored (%s): %s\n", path, NR, t, $0
            }
        }
        /lint-allow-tmux-target:/ { next }
        /tmux/ {
            allow_name = ($0 ~ /lint-allow-golem-session-name:/)
            # Judge every command on the line: `a && tmux b -t x; tmux c -t y`
            # holds two tmux commands, and a bare target in the second must not
            # hide behind an exact one in the first.
            # Split outside quotes only: a quoted `;` or `|` (a -F format, a
            # send-keys string) must not cut a command and strand its -t.
            nseg = split(mask_quoted_seps($0), segs, /&&|\|\||;|\|/)
            for (k = 1; k <= nseg; k++) segs[k] = unmask_seps(segs[k])
            for (k = 1; k <= nseg; k++) judge_segment(segs[k])
        }
        END { printf "#checked %d %d %d %d\n", checked, cpane, csess, cname }
    ' "$1"
}

# corpus — tracked text files under plugins/ that mention tmux.
corpus() {
    (cd "$REPO_ROOT" && git ls-files -- plugins/ | while IFS= read -r f; do
        case "$f" in *.sh | *.md | *.bash | *.yml | *.yaml | *.txt) ;; *) continue ;; esac
        if command grep -l 'tmux' "$f" >/dev/null 2>&1; then printf '%s\n' "$f"; fi
    done)
}

# scan_corpus — every violation across the corpus; sets SCAN_CHECKED and the
# per-class SCAN_PANE / SCAN_SESSION counts.
SCAN_CHECKED=0
SCAN_PANE=0
SCAN_SESSION=0
SCAN_NAMES=0
scan_corpus() {
    local f out last _tag c p ss nm violations=""
    SCAN_CHECKED=0
    SCAN_PANE=0
    SCAN_SESSION=0
    SCAN_NAMES=0
    while IFS= read -r f; do
        out="$(cd "$REPO_ROOT" && scan_file "$f")"
        last="${out##*$'\n'}"
        read -r _tag c p ss nm <<<"$last"
        SCAN_CHECKED=$((SCAN_CHECKED + c))
        SCAN_PANE=$((SCAN_PANE + p))
        SCAN_SESSION=$((SCAN_SESSION + ss))
        SCAN_NAMES=$((SCAN_NAMES + nm))
        out="$(printf '%s\n' "$out" | command sed '$d')"
        [ -n "$out" ] && violations="${violations}${out}"$'\n'
    done <<EOF
$(corpus)
EOF
    SCAN_VIOLATIONS="$violations"
}

# fixture_all_violations <content> — scan a planted file, print every violation.
fixture_all_violations() {
    local tmp
    tmp="$(mktemp)"
    printf '%s\n' "$1" >"$tmp"
    scan_file "$tmp" | command sed '$d'
    rm -f "$tmp"
}

# fixture_violations <content> — rules 1-2 only (exactness). Their fixtures use
# `golem-7` as a sample target, which rule 3 flags on its own; filtering its rows
# keeps each fixture judging the one rule it was written for.
fixture_violations() {
    fixture_all_violations "$1" | command grep -v 'hand-built golem session name' || true
}

# fixture_name_violations <content> — rule 3 (hand-built session names) only.
fixture_name_violations() {
    fixture_all_violations "$1" | command grep 'hand-built golem session name' || true
}

test_plugins_tree_clean() {
    scan_corpus
    if [ -n "$SCAN_VIOLATIONS" ]; then
        _fail "bad tmux golem targets in plugins/ — spell -t \"=\$sess:\" (pane/window) or -t \"=\$sess\" (session), with \$sess from golem_session_for / golem-launch.sh session N; see this file's header" "$SCAN_VIOLATIONS"
    fi
}

test_corpus_non_empty() {
    scan_corpus
    # Per class, not just a total (#1417 review): 20 pane and 25 session call
    # sites were judged at #1417. A single aggregate floor would let one whole
    # class (an identifier hiding the command, a dropped command word) stop
    # being judged and still clear the total. Each floor sits a margin under
    # its measured count, so ordinary corpus churn does not trip it.
    if [ "$SCAN_PANE" -lt 15 ]; then
        _fail "only $SCAN_PANE pane/window tmux targets judged (20 at #1417) — the matcher is not seeing the corpus"
    fi
    if [ "$SCAN_SESSION" -lt 18 ]; then
        _fail "only $SCAN_SESSION session tmux targets judged (25 at #1417) — the matcher is not seeing the corpus"
    fi
    # Rule 3 judges every target AND every new-session -s name: 56 at #1357.
    if [ "$SCAN_NAMES" -lt 40 ]; then
        _fail "only $SCAN_NAMES session names judged by rule 3 (56 at #1357) — the matcher is not seeing the corpus"
    fi
}

# Rule 3 (#1357): a hand-built golem session name, in any tmux target or a
# new-session -s, fires — exact-anchored or not, literal, variable or placeholder.
test_negative_hand_built_names_fire() {
    local c out
    for c in \
        'tmux new-session -d -s golem-$n -c "$wt"' \
        'tmux new-session -d -s "golem-$N" -c "$wt" "${env_args[@]}" sh -c x' \
        'tmux new-session -ds golem-7' \
        'tmux kill-session -t =golem-{N}' \
        'tmux_err="$(LC_ALL=C tmux kill-session -t "=golem-$N" 2>&1)"' \
        'tmux has-session -t "=golem-$n" 2>/dev/null' \
        'tmux send-keys -t "=golem-$n:" -l -- "$text"' \
        '`tmux send-keys -t =golem-{N}: 1 Enter`' \
        'tmux capture-pane -p -t "=golem-$_n:" 2>/dev/null' \
        'tmux set-option -t =golem-$n: $opt val' \
        'tmux -L sock attach -t =golem-7' \
        'tmux has-session -t "=$s" && tmux kill-session -t =golem-7'; do
        out="$(fixture_name_violations "$c")"
        if [ -z "$out" ]; then _fail "hand-built session name not detected: $c"; fi
    done
}

test_hand_built_name_positive_controls() {
    local c out
    for c in \
        'tmux new-session -d -s "$SESS" -c "$wt"' \
        'tmux new-session -d -s $sess -c "$wt" -e GOLEM_ID=golem-$n sh -c x' \
        'tmux kill-session -t "=$sess"' \
        'tmux send-keys -t ={SESSION}: 1 Enter' \
        'tmux capture-pane -p -t "=$(golem_session_for "$n"):"' \
        'tmux has-session -t "=$legacy" 2>/dev/null # lint-allow-golem-session-name: probe' \
        'tmux kill-session -t =golem-7 # lint-allow-golem-session-name: legacy, ownership-checked' \
        'docker exec -it ctr tmux attach -t claude'; do
        out="$(fixture_name_violations "$c")"
        if [ -n "$out" ]; then _fail "rule 3 false positive: $c" "$out"; fi
    done
}

test_negative_pane_targets_fire() {
    local c out
    for c in \
        'tmux capture-pane -p -t "$sess" 2>/dev/null' \
        'tmux send-keys -t "golem-$n" Enter' \
        'tmux send-keys -t golem-{N} 1 Enter' \
        '`tmux send-keys -t golem-{N} …`' \
        'tmux capture-pane -p -t "=golem-$n" 2>/dev/null' \
        'tmux set-option -t "$sess" @x y' \
        'tmux display-message -p -t claude "#S"' \
        'tmux has-session -t "=golem-$n" && tmux send-keys -t "golem-$n" Enter' \
        'tmux capture-pane -p -t "=$s:" 2>/dev/null; tmux capture-pane -p -t "$s"' \
        'tmux select-window -t "$sess"' \
        'tmux list-panes -t golem-7' \
        'out="$(tmux capture-pane -p -t golem-$n)"' \
        'tmux_out="$(tmux capture-pane -p -t "$sess")"' \
        'tmux capture-pane -pt golem-7' \
        'tmux capture-pane -p -tgolem-7' \
        'tmux send-keys -t"$sess" Enter' \
        'tmux -L sock capture-pane -p -t golem-7' \
        'tmux -S /tmp/s capture-pane -p -t golem-7' \
        'tmux -f /dev/null -L x send-keys -t golem-7 Enter' \
        'tmux -2 -u capture-pane -p -t "$sess"' \
        'tmux capture-pane -ptgolem-7' \
        'tmux capture-pane -pt"$sess"' \
        'tmux capture-pane -p -S -"$n" -t golem-7' \
        'tmux capture-pane -p -e -t "$sess"' \
        'tmux display-message -p -F "#{?x,a|b}" -t golem-7' \
        "tmux display-message -p -F '#{?x,a|b}' -t golem-7" \
        'tmux send-keys -l "a && b" ; tmux send-keys -t golem-7 Enter' \
        'tmux send-keys -l "say \"a; b\"" && tmux send-keys -t golem-7 Enter' \
        'tmux send-keys -l "a; b" && tmux send-keys -t golem-7 Enter' \
        'tmux new-window & tmux send-keys -t golem-7 Enter'; do
        out="$(fixture_violations "$c")"
        if [ -z "$out" ]; then _fail "pane-target violation not detected: $c"; fi
    done
}

test_negative_session_targets_fire() {
    local c out
    for c in \
        'tmux has-session -t "golem-$N" 2>/dev/null' \
        'tmux kill-session -t golem-{N}' \
        'exec tmux attach -t "$sess"' \
        'tmux has-session -t "$golem"' \
        'tmux has-session -t "=golem-$n" && tmux kill-session -t golem-$n' \
        'tmux list-panes -t "=$s:" | tmux kill-session -t "$s"' \
        'tmux_err="$(LC_ALL=C tmux kill-session -t "$sess" 2>&1)" || tmux_rc=$?'; do
        out="$(fixture_violations "$c")"
        if [ -z "$out" ]; then _fail "session-target violation not detected: $c"; fi
    done
}

test_positive_controls_pass() {
    local c out
    for c in \
        'tmux capture-pane -p -S -"$n" -t "=$sess:" 2>/dev/null' \
        'tmux send-keys -t "=golem-$n:" -l -- "$text"' \
        '`tmux send-keys -t =golem-{N}: 1 Enter`' \
        'tmux set-option -t =golem-$n: $opt val' \
        'tmux has-session -t "=golem-$N" 2>/dev/null' \
        'tmux kill-session -t =golem-{N}' \
        'docker exec -it ctr tmux attach -t claude' \
        'tmux has-session -t claude 2>/dev/null' \
        'tmux new-session -d -s golem-$n' \
        'tmux capture-pane -pt "=golem-$n:"' \
        'tmux -2 -L x capture-pane -p -t "=golem-1:"' \
        'tmux send-keys -t "=golem-1:" -- -latest -state -test' \
        'tmux send-keys -l "a; b | c && d" && tmux send-keys -t "=golem-1:" Enter' \
        'tmux capture-pane -pt=golem-7:' \
        'tmux display-message -p -F "#S -t golem-7" -t "=golem-1:"' \
        'tmux set-option -t "=golem-1:" @x -t' \
        'tmux send-keys -t"=$sess:" Enter' \
        'tmux new-window -d & tmux kill-session -t =golem-1' \
        'tmux has-session -t "=golem-$n" 2>/dev/null && tmux capture-pane -p -t "=golem-$n:" || true' \
        '# `tmux has-session -t "$sess"` was the old guard  # lint-allow-tmux-target: history'; do
        out="$(fixture_violations "$c")"
        if [ -n "$out" ]; then _fail "false positive on a correct/exempt spelling: $c" "$out"; fi
    done
}

# One bare and one exact fixture per modelled subcommand, so a command dropped
# from the pane or session list (or filed under the wrong one) turns red here
# instead of silently judging nothing. This pins table MEMBERSHIP only, not each
# VAL string: a fixture with no other flags cannot tell a wrong value-taking
# letter apart. The VAL strings are pinned by the flag-shape fixtures above
# (-p -e -t, -p -S -N -t, -F fmt -t) for the commands that carry such flags.
test_every_modelled_command() {
    local c out
    for c in capture-pane send-keys set-option show-options display-message display \
        select-pane select-window respawn-pane respawn-window pipe-pane kill-pane \
        kill-window new-window split-window resize-pane list-panes list-windows \
        rename-window; do
        out="$(fixture_violations "tmux $c -t golem-7")"
        case "$out" in *"pane/window target"*) ;; *) _fail "pane command $c: bare -t golem-7 not flagged as a pane target" "$out" ;; esac
        out="$(fixture_violations "tmux $c -t =golem-7:")"
        [ -z "$out" ] || _fail "pane command $c: exact -t =golem-7: flagged" "$out"
    done
    for c in has-session kill-session attach attach-session rename-session switch-client; do
        out="$(fixture_violations "tmux $c -t golem-7")"
        case "$out" in *"session target"*) ;; *) _fail "session command $c: bare -t golem-7 not flagged as a session target" "$out" ;; esac
        out="$(fixture_violations "tmux $c -t =golem-7")"
        [ -z "$out" ] || _fail "session command $c: exact -t =golem-7 flagged" "$out"
    done
}

run_test test_plugins_tree_clean "no bare golem tmux targets under plugins/"
run_test test_corpus_non_empty "the scan judged real tmux call sites (not vacuous)"
run_test test_negative_pane_targets_fire "negative fixtures: bare pane/window targets fire"
run_test test_negative_session_targets_fire "negative fixtures: bare golem/variable session targets fire"
run_test test_every_modelled_command "every modelled subcommand: bare target fires with its class, exact passes"
run_test test_positive_controls_pass "positive controls: exact, container-literal, and exempt spellings pass"
run_test test_negative_hand_built_names_fire "rule 3: hand-built golem session names fire (#1357)"
run_test test_hand_built_name_positive_controls "rule 3: helper-built, placeholder and exempt names pass"

generate_report
