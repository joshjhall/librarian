# shellcheck shell=bash
# Redirects that write no file — bash-guard tests (issue #1914 split).
#
# Covers `/dev/null` and `>&N` (#1889), and the near misses that do name a file.
# Each table row runs under both the awk and the bash scan.
#
# Sourced by tests/validate-bash-guard.sh, which defines GUARD / HOOKS_JSON /
# REAL_BASH and sources tests/lib/bash-guard-sandbox.sh BEFORE this file. This
# fragment only DEFINES test functions; the entry point dispatches them from its
# explicit ordered list.

# `/dev/null` and `>&N` write no file. Before #1889 only the writer exemption spared an
# agent from these false denials. Anything glued to them is still a file name.
test_redirect_that_writes_no_file() {
    jq_required || return 0
    local cmd force
    while IFS= read -r cmd; do
        for force in 0 1; do
            assert_equals "allow" "$(BASH_GUARD_FORCE_BASH=$force typed_decision review-audit:checker "$cmd")" \
                "allowed (force_bash=$force): $cmd"
        done
    done <<'EOF'
ls 2>/dev/null
ls >/dev/null 2>&1
ls > /dev/null
ls 2> /dev/null
ls >> /dev/null
ls 2>&1; pwd
ls 2>&1|cat
ls 2>&1&
x=$(git status 2>/dev/null)
(ls 2>&1)
ls >/dev/null|cat
ls &>/dev/null&
ls 2>/dev/null; pwd
EOF
    while IFS= read -r cmd; do
        for force in 0 1; do
            assert_equals "deny" "$(BASH_GUARD_FORCE_BASH=$force typed_decision review-audit:checker "$cmd")" \
                "denied (force_bash=$force): $cmd"
        done
    done <<'EOF'
echo x >&tracked.py
echo x &>tracked.py
ls 2>/dev/null > tracked.py
ls 2>/dev/null; echo x >tracked.py; pwd
ls 2>&1; echo x >tracked.py
echo x > /dev/null.py
echo x > /dev/null/../../repo/f
echo x >/dev/null`echo .py`
echo x >/dev/null<(:)/../f
echo x >&1.py
echo x >&1<(:)/repo/f
echo x >1;ls
echo x > /tmp/a;b/../repo/f
echo x > /tmp/a\;b/../../repo/f
echo x > /tmp/a<(:)/../../repo/f
EOF
    assert_equals "allow" "$(typed_decision review-audit:checker $'ls >\t/dev/null\tx\nls 2>&1\npwd')" \
        "a tab or a newline ends the word"
    # Bash keeps these inside a word, so the target is another file.
    local ch
    for ch in $'\r' $'\v' $'\f' $'\xe2\x80\x83'; do
        for cmd in "ls >/dev/null${ch}" "ls >${ch}/dev/null" "ls > ${ch}/dev/null" "echo x >${ch}tracked.py"; do
            assert_equals "deny" "$(typed_decision review-audit:checker "$cmd")" "denied: $(printf '%q' "$cmd")"
        done
    done
    for cmd in $'echo x >&1\r/../repo/f' $'echo x > /tmp/x\r/../../repo/f'; do
        assert_equals "deny" "$(typed_decision review-audit:checker "$cmd")" "denied: $(printf '%q' "$cmd")"
    done
}
