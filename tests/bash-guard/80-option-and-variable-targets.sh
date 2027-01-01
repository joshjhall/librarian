# shellcheck shell=bash
# Targets the scratch check did not read as paths — bash-guard tests (issues #1923
# and #1933): an `mv` directory that looks like a flag, a redirect to a file named
# with digits, a command behind `NAME=/path`, and a scratch variable that the same
# command sets to something else.
#
# Sourced by tests/validate-bash-guard.sh, after 65-scratch-path-spelling.sh, whose
# spelling_is runs each row under both the awk and the bash scan. This fragment only
# DEFINES test functions; the entry point dispatches them from its ordered list.

# spelling_rows <allow|deny>: check each command on stdin, one per line.
spelling_rows() {
    local cmd
    while IFS= read -r cmd; do
        spelling_is "$1" "$cmd"
    done
}

test_target_mv_directory_option() {
    jq_required || return 0
    spelling_rows deny <<'EOF'
mv -t live /tmp/a
mv -tlive /tmp/a
mv --target-directory=live /tmp/a
mv --target-directory live /tmp/a
mv -t -x /tmp/a
mv -ft -x /tmp/a
mv -t -- /tmp/a
mv --target-directory -x /tmp/a
mv --target -x /tmp/a
\mv -t -x /tmp/a
"mv" -t -x /tmp/a
mv /tmp/a -t -x
EOF
    spelling_rows allow <<'EOF'
mv -t /tmp/x /tmp/a
mv -ft /tmp/x /tmp/a
mv -f -t /tmp/x -v /tmp/a
mv --target-directory /tmp/x /tmp/a
mv --no-target-directory -f /tmp/a /tmp/x
mv --strip-trailing-slashes -f /tmp/a /tmp/x
rm -t -x /tmp/a
EOF
}

# Digits are a file descriptor after `>&` and a file name after every other `>`.
test_target_digit_redirect() {
    jq_required || return 0
    spelling_rows deny <<'EOF'
echo x > 1
echo x >1
echo x >> 1
echo x >>1
echo x &>1
echo x 2>1
echo x > 1 2>&1
echo x <>1
ls 2>&1 >1
EOF
    spelling_is deny $'echo x >\t1'
    spelling_rows allow <<'EOF'
ls 2>&1
ls 2>&1 | wc -l
ls 2>&1; ls
echo x >&2
echo x >&2; ls
echo x 1>&2 && ls
echo x >& 2
(echo x >&2)
echo $((5 > 1))
[ 5 -gt 1 ]
EOF
}

# The guard's header lists these: the scan does not tell a comparison from a redirect.
test_target_digit_comparison_cost() {
    jq_required || return 0
    spelling_rows deny <<'EOF'
(( n > 1 ))
[[ a > 1 ]]
EOF
}

test_target_command_behind_path_assignment() {
    jq_required || return 0
    spelling_rows deny <<'EOF'
FOO=/tmp rm -rf live
FOO=x rm -rf live
FOO="/tmp" rm -rf live
FOO="$d"/x rm -rf live
PATH=/opt/bin:$PATH rm -rf live
A=/x B=/y rm -rf live
A=x B=/y mv /tmp/a live
env FOO=/tmp rm -rf live
ls; FOO=/tmp truncate -s 0 live
FOO=/tmp git reset --hard
FOO=/tmp git clean -fd
EOF
    spelling_rows allow <<'EOF'
FOO=/tmp rm -rf /tmp/a
FOO=/tmp ls live
FOO=/tmp
FOO="/tmp rm live"
./a=b rm live
EOF
}
