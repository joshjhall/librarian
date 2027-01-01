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
FOO='/tmp rm live'
./a=b rm live
EOF
}

# Each row is denied only by var_reassigned. `unset &>/dev/null TMPDIR`, `unset >|f TMPDIR`
# and `d=$d>(ls)/x` are left out: the redirect scan denies them anyway.
test_target_scratch_variable_reassigned() {
    jq_required || return 0
    spelling_rows deny <<'EOF'
TMPDIR=/workspace; truncate -s 0 $TMPDIR/f
TMPDIR=/workspace; echo x > $TMPDIR/f
TMPDIR=/workspace; rm -rf "$TMPDIR"
unset TMPDIR; truncate -s 0 $TMPDIR/f
unset -v x TMPDIR; truncate -s 0 $TMPDIR/f
export TMPDIR=/workspace; rm -rf ${TMPDIR}/f
export "TMPDIR=/workspace"; rm -rf $TMPDIR/f
TMPDIR+=/../workspace; rm -rf $TMPDIR/f
: ${TMPDIR:=/workspace}; rm -rf $TMPDIR/f
: ${TMPDIR=/workspace}; rm -rf $TMPDIR/f
d=$(mktemp -d); d=/workspace; truncate -s 0 $d/f
d=$(mktemp -d); d=/workspace; rm -rf "$d"
d=$(mktemp -d); d=$d/../repo; rm -rf $d
d=$(mktemp -d); d[0]=/workspace; rm -rf $d
d=$(mktemp -d); { d=/workspace; }; rm -rf $d
d=$(mktemp -d); ls && d=/workspace && rm -rf $d
d=$(mktemp -d); read d < f; rm -rf $d
d=$(mktemp -d); read -r a d; rm -rf $d
d=$(mktemp -d); \read d; rm -rf $d
d=$(mktemp -d); for d in *; do rm -rf $d; done
d=$(mktemp -d); select d in *; do rm -rf $d; done
d=$(mktemp -d); printf -v d %s /workspace; rm -rf $d
d=$(mktemp -d); printf -vd %s /workspace; rm -rf $d
d=$(mktemp -d); f() { local d; rm -rf $d/x; }
d=$(mktemp -d); declare d; rm -rf $d
d=$(mktemp -d); typeset -r d; rm -rf $d
d=$(mktemp -d); getopts ab d; rm -rf $d
d=$(mktemp -d); d="$d /workspace"; rm -rf $d
d=$(mktemp -d); d="${d} live"; rm -rf $d
d=$(mktemp -d); d=$d" /workspace"; rm -rf $d
d=$(mktemp -d); d="$d"" /workspace"; rm -rf $d
d=$(mktemp -d); d=$d\ /workspace; rm -rf $d
d=$(mktemp -d); export "d=$d /workspace"; rm -rf $d
d=$(mktemp -d); export "d="$d" /workspace"; rm -rf $d
d=$(mktemp -d); export ""d=$d" /workspace"; rm -rf $d
unset TMPDIR>/dev/null; rm -rf $TMPDIR/f
unset>/dev/null TMPDIR; rm -rf $TMPDIR/f
unset 2>&1 TMPDIR; rm -rf $TMPDIR/f
d=$(mktemp -d); read d>/dev/null; rm -rf $d
d=$(mktemp -d); read <&3 d; rm -rf $d
d=$(mktemp -d); printf>/dev/null -v d x; rm -rf $d
d=$(mktemp -d); case x in x)d=/workspace;; esac; rm -rf $d
d=$(mktemp -d); case x in x)read d;; esac; rm -rf $d
case x in x)unset TMPDIR;; esac; rm -rf $TMPDIR/f
d=$(mktemp -d); d=$d`echo /../../workspace`; rm -rf $d
d=$(mktemp -d); d="$d"`echo /../../workspace`; rm -rf $d
d=$(mktemp -d); export "d=$d"`echo /../../workspace`; rm -rf $d
TMPDIR=$TMPDIR`echo /../workspace`; rm -rf $TMPDIR
d=$(mktemp -d); read -ad <<< /workspace; rm -rf $d
d=$(mktemp -d); read -rad < f; rm -rf $d
d=$(mktemp -d); wait -p d; rm -rf $d
d=$(mktemp -d); wait -pd; rm -rf $d/x
d=$(mktemp -d); wait -fnpd; rm -rf $d/x
d=$(mktemp -d); d=$d<(ls)/../../repo; rm -rf $d
d=$(mktemp -d); coproc d { cat; }; rm -rf $d
EOF
    # Input for the guard, never run here. Quoted, because the bash-3.2 lint reads a bare
    # bash-4 command name at the start of a statement as a use of it.
    local cmd
    for cmd in 'mapfile -t' 'readarray'; do
        spelling_is deny "d=\$(mktemp -d); $cmd d < f; rm -rf \$d"
    done
    spelling_is deny $'d=$(mktemp -d)\nd=/workspace\nrm -rf $d'
    spelling_is deny $'d=$(mktemp -d); d\\\n=/workspace; rm -rf $d'
    spelling_is deny $'unset\tTMPDIR; rm -rf $TMPDIR/f'
}

# Harmless, and refused: the guard's header lists them.
test_target_scratch_variable_cost() {
    jq_required || return 0
    spelling_rows deny <<'EOF'
TMPDIR=/tmp/x; rm $TMPDIR/f
local d; d=$(mktemp -d); rm -rf $d
d=$(mktemp -d); rm -rf $d; unset d
d=$(mktemp -d); echo "d=$d done"; rm -rf $d
d=$(mktemp -d); echo "in d=$d"; rm -rf $d
d=$(mktemp -d); x=`echo d=$d`; rm -rf $d
EOF
    spelling_is deny $'d=$(mktemp -d)\npython3 - "$d" <<\'E\'\nd=sys.argv[1]\nE\nrm -rf "$d"'
}

# One scan per name, however many words use it: a scan for every word took 72 s on a
# 55 KB command, and a hook that times out does not deny. Each name keeps its own answer.
test_target_scratch_variable_scanned_once() {
    jq_required || return 0
    local cmd='d=$(mktemp -d); rm $TMPDIR/a $d/a $TMPDIR/b $d/b; rm $TMPDIR/c $d/c' trace scans
    trace="$(jq -cn --arg c "$cmd" '{tool_name:"Bash",cwd:"/tmp",agent_id:"x",
        agent_type:"review-audit:checker",tool_input:{command:$c}}' | bash -x "$GUARD" 2>&1)"
    scans="$(printf '%s\n' "$trace" | command grep -c 'local name=[A-Za-z]* .*text=')"
    assert_equals "2" "$scans" "one scan for TMPDIR and one for d"
    spelling_rows deny <<'EOF'
d=$(mktemp -d); TMPDIR=/workspace; rm $d/a; rm $TMPDIR/a
d=$(mktemp -d); rm $TMPDIR/a; d=/workspace; rm $d/a
EOF
}

test_target_scratch_variable_untouched() {
    jq_required || return 0
    spelling_rows allow <<'EOF'
d=$(mktemp -d); truncate -s 0 $d/file
truncate -s 0 $TMPDIR/x
echo x > $TMPDIR/x
d=`mktemp -d`; rm -rf $d
TMPDIR=$(mktemp -d); rm -rf $TMPDIR
local d=$(mktemp -d); rm -rf $d
d=$(mktemp -d); find $d -type d; rm -rf $d
d=$(mktemp -d); echo "d=$d"; rm -rf "$d"
d=$(mktemp -d); echo "d=${d}" | cat; rm -rf "$d"
d=$(mktemp -d); echo d=$d done; rm -rf "$d"
d=$(mktemp -d); echo "in d=$d done"; rm -rf "$d"
d=$(mktemp -d); d="$d"; rm -rf "$d"
d=$(mktemp -d); d=${d}; rm -rf "$d"
TMPDIR=$TMPDIR; rm -rf $TMPDIR/f
d=$(mktemp -d); echo "d=$d">/tmp/log; rm -rf "$d"
d=$(mktemp -d); echo d=$d>&2; rm -rf "$d"
d=$(mktemp -d); echo "d=$d">>/tmp/log; rm -rf "$d"
d=$(mktemp -d); sleep 1 & wait $!; rm -rf "$d"
d=$(mktemp -d); read -ra x < $d/f; read -rd '' x; rm -rf "$d"
TMPDIR="$(mktemp -d)"; rm -rf $TMPDIR/f
d=$(mktemp -d); echo "d: $d" 2>&1; rm -rf "$d"
d=$(mktemp -d); dd=/workspace; rm -rf $d
d=$(mktemp -d); x_d=/workspace; a-d=x; rm -rf $d
d=$(mktemp -d); read -r -d '' x; rm -rf $d
d=$(mktemp -d); for x in $d/*; do ls -d $x; done; rm -rf $d
d=$(mktemp -d); printf '%s d\n' -v; rm -rf $d
d=$(mktemp -d); unset x; ls d; rm -rf $d
d=$(mktemp -d); export d; rm -rf $d
d=$(mktemp -d); d=/workspace; ls $d
d=$(mktemp -d); d=/workspace; rm -rf /tmp/a
EOF
    spelling_is allow $'d=$(mktemp -d); read x\nls d\nrm -rf $d'
    spelling_is allow $'d=$(mktemp -d); echo\t"d=$d"; rm -rf "$d"'
}
