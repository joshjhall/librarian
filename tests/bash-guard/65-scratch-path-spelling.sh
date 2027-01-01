# shellcheck shell=bash
# Spellings that hide where a scratch path goes — bash-guard tests (issue #1912).
#
# Each denied command starts under /tmp as text, but bash can write outside /tmp
# with it. Each table row runs under both the awk and the bash scan.
#
# Sourced by tests/validate-bash-guard.sh, which defines GUARD / HOOKS_JSON /
# REAL_BASH and sources tests/lib/bash-guard-sandbox.sh BEFORE this file. This
# fragment only DEFINES test functions; the entry point dispatches them from its
# explicit ordered list.

# spelling_is <allow|deny> <command>
spelling_is() {
    local force
    for force in 0 1; do
        assert_equals "$1" "$(BASH_GUARD_FORCE_BASH=$force typed_decision review-audit:checker "$2")" \
            "$1 (force_bash=$force): $(printf '%q' "$2")"
    done
}

# Each word runs as a redirect target and as a `truncate` operand.
test_spelling_hidden_path_words() {
    jq_required || return 0
    local word
    while IFS= read -r word; do
        spelling_is deny "echo x > $word"
        spelling_is deny "truncate -s 0 $word"
    done <<'EOF'
/tmp/.\./repo/f
/tmp/.''./repo/f
/tmp/"."./repo/f
/tmp/$"."./repo/f
/tmp/$'\x2e'./repo/f
/tmp/.?/repo/f
/tmp/.[.]/repo/f
/tmp/.*/repo/f
/tmp/a/.*
/tmp/a/.b*/x
/tmp/.a/.b*/x
/tmp/.a/b/.*/x
/tmp/.*/.a/x
/tmp/{.,}./repo/f
/tmp/{a,b}
/tmp/.${e}./repo/f
/tmp/.$1./repo/f
/tmp/$v
/tmp/a\ b/../../repo/f
/tmp/$(echo a)/../../repo/f
/tmp/`echo a`/../../repo/f
/tmp/a<(:)/../../repo/f
/tmp/a<(:)/.\./repo/f
/tmp/a>(:)/.\./repo/f
/tmp/*(.|..)/repo/f
/tmp/@(.|..)/repo/f
$TMPDIRX/f
${TMPDIR}x/f
$TMPDIR/.$e./repo/f
EOF
    # A line continuation, and characters that bash keeps inside a word.
    for word in $'/tmp/.\\\n./repo/f' $'/tmp/a\r/../../repo/f' \
        $'/tmp/a\v/../../repo/f' $'/tmp/a\f/../../repo/f'; do
        spelling_is deny "echo x > $word"
        spelling_is deny "truncate -s 0 $word"
    done
    # The same between the `<` or `>` and the `(` of a process substitution. The blank
    # inside it matters: it hides the `..` from is_scratch.
    for word in $'/tmp/a<\\\n( :)/../../repo/f' $'/tmp/a>\\\n( :)/../../repo/f' \
        $'/tmp/a<\\\n\\\n( :)/../../repo/f'; do
        spelling_is deny "echo x > $word"
        spelling_is deny "echo x >& $word"
        spelling_is deny "truncate -s 0 $word"
    done
    spelling_is deny $'echo x > \v/tmp/f'
    # The rest of the word looks like a flag, or the start looks like an fd number.
    for word in $'\r' $'\v' $'\f'; do
        spelling_is deny "truncate -s 0 /tmp/a${word}-/../../repo/f"
        spelling_is deny "echo x > 1${word}.py"
    done
}

test_spelling_operands() {
    jq_required || return 0
    local cmd
    while IFS= read -r cmd; do
        spelling_is deny "$cmd"
    done <<'EOF'
d=$(mktemp -d); truncate -s 0 $d/../repo/f
d=$(mktemp -d); truncate -s 0 "$d"/.$e./repo/f
d=$(mktemp -d); rm -rf $d/.*
truncate -s 0 /tmp/a live/b=c
truncate -s 0 b=c /tmp/a
rm /tmp/a=b
rm -r live=x /tmp/a
rm live:-x=y /tmp/a
rm -f$v /tmp/a
rm /tmp/truncate-s live=x
mv /tmp/truncate--size live=x /tmp/b
truncate -r -s live=x /tmp/a
d=$(mktemp -d); echo x > $d/f
IFS=:; v=a:live/b; truncate -s 0 /tmp/$v
IFS=/; d=$(mktemp -d); rm -rf $d
IFS=/; rm -rf $TMPDIR/a
while IFS= read -r l; do echo "$l"; done; rm -rf $TMPDIR/a
while IFS= read -r l; do echo "$l"; done; echo x > $TMPDIR/a
truncate -s {0,live} /tmp/a
truncate -s $v /tmp/a
rm -rf /tmp/a $(cat list)
rm -rf /tmp/a `cat list`
mv -tlive /tmp/a
mv -ftlive /tmp/a
mv -t/tmp/d /tmp/a
mv --target-directory=live /tmp/a
mv --t=live /tmp/a
\mv -tlive /tmp/a
"mv" -tlive /tmp/a
rm /tmp/a -- -live
rm -rf /tmp/a &>/dev/null live
rm -rf /tmp/a &>> /dev/null live; ls
truncate -s 0 /tmp/a &>/tmp/log live/f
rm /tmp/a &>/dev/null /tmp/b &>/dev/null live
rm /tmp/a &>/dev/null 2>&1
ls &>/tmp/x.log </dev/null; rm /tmp/a
EOF
    spelling_is deny $'rm /tmp/a &\\\n>/dev/null live'
    spelling_is deny '/bin/mv -tlive /tmp/a' # lint-allow-path: guard input DATA, not an invocation
}

# Harmless commands that the check also refuses. The guard's header lists each kind;
# a kind that starts to pass must leave that list.
test_spelling_accepted_costs() {
    jq_required || return 0
    local cmd
    while IFS= read -r cmd; do
        spelling_is deny "$cmd"
    done <<'EOF'
rm /tmp/a+b
rm /tmp/a~
echo x > /tmp/$(date).log
rm /tmp/.cache*
truncate -s "0" /tmp/x
truncate -s '<10K' /tmp/x
truncate -s $n /tmp/x
truncate --size="0" /tmp/x
truncate --reference="$TMPDIR"/r /tmp/x
mv --suffix=~ /tmp/x /tmp/y
mv -S.txt /tmp/x /tmp/y
git clean -fd --exclude=*.log /tmp/x
rm /tmp/a &>/dev/null # c
rm /tmp/a; ls &>/dev/null # c
ls &>/dev/null -la; rm /tmp/a
grep '&>' f; rm /tmp/a
x=`rm /tmp/a`
x=`ls > /tmp/a`
ls >& $fd
EOF
    spelling_is deny $'rm /tmp/a\r\nls'
}

# A writer agent may redirect anywhere, so for it only the operand check sees these.
test_spelling_amp_redirect_writer() {
    jq_required || return 0
    local cmd want
    while IFS=' ' read -r want cmd; do
        assert_equals "$want" "$(typed_decision workflow:test-writer "$cmd")" "$want (writer): $cmd"
    done <<'EOF'
deny rm /tmp/a &>/dev/null live
deny rm /tmp/a &>"x;" live
deny rm /tmp/a &>'|' live
deny rm /tmp/a &>/tmp/x\; live
deny rm /tmp/a &>>"x&" live
deny rm /tmp/a &>`echo x;echo y` live
deny rm /tmp/a &>${v:-a;b} live
deny rm /tmp/a &>${v-a;b} live
deny rm /tmp/a &>${v-${w};b} live
deny rm /tmp/a &>"${v-";"}" live
deny rm /tmp/a &>""";" live
deny rm /tmp/a &>x";" live
deny rm /tmp/a &>"$v" live
deny rm /tmp/a &>${v} live
deny grep '&>' f; rm /tmp/a
allow rm /tmp/a &>/dev/null
allow rm /tmp/a &>$log; ls
allow rm /tmp/a &>>out-1.log && ls
allow d=$(mktemp -d); ls &>"$d/log"; rm -rf "$d"
allow d=$(mktemp -d); ls &>"${d}"/log; rm -rf "$d"
allow d=$(mktemp -d); ls &>${d}/a${n}.log; rm -rf "$d"
EOF
}

# The hook must read a glob as typed, not as the file names it matches.
test_spelling_glob_that_matches() {
    jq_required || return 0
    local box
    box="$(mktemp -d /tmp/bash-guard-glob.XXXXXX)"
    : >"$box/.x"
    assert_file_exists "$box/.x" "the sandbox has a file for the glob to match"
    spelling_is deny "rm -rf $box/.*"
    spelling_is deny "truncate -s 0 $box/.*"
    rm -rf "$box"
}

# `>&` before a file name writes that file, with or without a blank between them.
test_spelling_amp_blank() {
    jq_required || return 0
    local cmd
    while IFS= read -r cmd; do
        spelling_is deny "$cmd"
    done <<'EOF'
echo x >& tracked.py
echo x >&  tracked.py; ls
echo x >& 1.py
echo x >& /dev/null.py
echo x >& /tmp/../repo/f
echo x >& /tmp/.\./repo/f
echo x >& $f
echo x >&/tmp/.\./repo/f
echo x >&/tmp/{.,}./repo/f
echo x >&/tmp/{a,b}
EOF
    spelling_is deny $'echo x >&\ttracked.py'
    while IFS= read -r cmd; do
        spelling_is allow "$cmd"
    done <<'EOF'
echo x >& 2
echo x >& 2; ls
(echo x >& 2)
echo x 2>& -
echo x >& /dev/null
echo x >& /dev/null; ls
echo x >& /tmp/x.log
echo x >&/tmp/x.log
echo x >& 12
EOF
}

test_spelling_ordinary_scratch_use() {
    jq_required || return 0
    local cmd
    while IFS= read -r cmd; do
        spelling_is allow "$cmd"
    done <<'EOF'
echo x > /tmp/x.log
echo x >> /tmp/a-b/x_1.log
echo x > /tmp/x; cat /tmp/x
echo x > /tmp/x;cat /tmp/x
echo x >/tmp/x&&cat /tmp/x
echo x >/tmp/x|cat
(ls > /tmp/x)
y=$(ls > /tmp/x)
ls >/tmp/x 2>/tmp/y
ls >/tmp/x 2>&1
ls >/tmp/x>/tmp/y
cat > /tmp/x <<END
cat >/tmp/x<<END
cat >/tmp/x<<\END
ls 2>/dev/null
echo x > $TMPDIR/x
echo x > ${TMPDIR}/x
echo x > "$TMPDIR"/x
rm -rf /tmp/x/* /tmp/y*.log
rm -rf /tmp/.cache/*
truncate -s 0 /tmp/.x/a*.log
rm -rf /tmp/.a/b/*/.c/d*
truncate -s 0 /tmp/x
truncate -s +10K /tmp/x
truncate --size=0 /tmp/x
truncate --size +10K /tmp/x
truncate -r a+b /tmp/x
truncate --reference a+b /tmp/x
truncate -s +10K -r a+b /tmp/x
mv /tmp/x /tmp/y
mv -f -t /tmp/d /tmp/x
mv --no-target-directory /tmp/x /tmp/y
rm -rf -- /tmp/x
rm -rf /tmp/x &>/dev/null
rm -rf /tmp/x &> /dev/null; ls
rm -rf /tmp/x &>>/tmp/log || true
rm -rf /tmp/x; ls | wc -l
(rm -rf /tmp/x)
d=$(mktemp -d); truncate -s 0 $d/file
d=$(mktemp -d); truncate -s 0 ${d}/file
d=$(mktemp -d); truncate -r $d/ref /tmp/x
d=$(mktemp -d); rm -rf "$d"
d=$(mktemp -d); rm -rf "$d"/*
d=$(mktemp -d); rm -rf "${d}"
rm -rf "${TMPDIR}"/x
d=$(mktemp -d); while IFS= read -r l; do echo "$l"; done; rm -rf "$d"
while IFS= read -r l; do echo "$l"; done; rm -rf "$TMPDIR"/a
while IFS= read -r l; do echo "$l"; done; echo x > "$TMPDIR"/a
EOF
    spelling_is allow $'ls > /tmp/x\nrm -rf\t/tmp/x\npwd'
    spelling_is allow '/usr/bin/truncate -s +10K /tmp/x' # lint-allow-path: guard input DATA, not an invocation
}

# The mark on a cut segment must not reach the head match or Rule B.
test_spelling_cut_mark_keeps_heads() {
    jq_required || return 0
    local cmd
    while IFS= read -r cmd; do
        spelling_is deny "$cmd"
    done <<'EOF'
rm$(echo) x
`git clean`
`git reset --hard`
git clean`echo`
rm() { :; }
EOF
}
