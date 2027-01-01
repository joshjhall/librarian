# shellcheck shell=bash
# Commands that copy or link over a file — bash-guard tests (issue #1945): `cp`,
# `install`, `ln`, `tee` and `dd` are checked for what they write, never for a source.
#
# Sourced by tests/validate-bash-guard.sh, after 80-option-and-variable-targets.sh, whose
# spelling_rows runs each row under both the awk and the bash scan. This fragment only
# DEFINES test functions; the entry point dispatches them from its ordered list.

test_copy_live_target() {
    jq_required || return 0
    spelling_rows deny <<'EOF'
cp /tmp/a live
install /tmp/a live
ln -sf /tmp/a live
ln -s /tmp/a
ls | tee live
tee /tmp/a live
tee live /tmp/a
dd if=/tmp/a of=live
dd "of=live" if=/tmp/a
cp a /tmp/../x
cp a "live"
cp a 'live'
cp a '$TMPDIR/x'
cp a live # /tmp/x
cp -- a live
cp -- a -x
cp $(echo a) live
cp /tmp/a `echo live`
cp a live -S /tmp/x
install a live -m /tmp/x
install a live --mode /tmp/x
install a live --owner /tmp/x
install a live --group /tmp/x
install a live -o /tmp/x
install a live -g /tmp/x
cp a live --suffix /tmp/x
cp a -
ls | tee -
ls | tee -a live
ls | tee --append live
cp -S';' /tmp/a live
ln -S'|' -bf /tmp/a live
cp -t';' /tmp/a
cp --suffix=';' /tmp/a live
install --suffix="|" /tmp/a live
install /tmp/a live --strip-program /tmp/x
cp a "'" ' /tmp/y #' live
cp "a\" #" live
cp -S " #" /tmp/a live
cp \ # live
cp a live # (original)
cp $(echo a) live # (original)
cp a "/tmp/b live"
ln -sf a /dev/null
install a /dev/null
\cp a live
"cp" a live
/bin/cp a live # lint-allow-path: input for the guard
/usr/bin/install a live # lint-allow-path: input for the guard
/usr/bin/cp a live # lint-allow-path: input for the guard
/bin/ln a live # lint-allow-path: input for the guard
/usr/bin/ln a live # lint-allow-path: input for the guard
/usr/bin/tee a live # lint-allow-path: input for the guard
/bin/tee a live # lint-allow-path: input for the guard
/bin/install a live # lint-allow-path: input for the guard
cp a /tmp/$x/f
tee /tmp/$x/f
cp a "$TMPDIR"$x
/bin/dd of=live # lint-allow-path: input for the guard
/usr/bin/dd of=live # lint-allow-path: input for the guard
if true; then cp a live; fi
ls && FOO=/x cp a live
ls | xargs cp -t live
cp /tmp/a /tmp/b; cp /tmp/a live
EOF
}

test_copy_live_target_in_option() {
    jq_required || return 0
    spelling_rows deny <<'EOF'
cp -t live /tmp/a
cp -tlive /tmp/a
cp -rt live /tmp/a
cp -rtlive /tmp/a
cp --target-directory=live /tmp/a
cp --target-directory live /tmp/a
cp --targ live /tmp/a
cp --targ=live /tmp/a
cp /tmp/a /tmp/b -t live
ln -t live /tmp/a
install -m 644 -t live /tmp/a
install -d /tmp/a live
install -d live /tmp/a
install -dm 755 live /tmp/a
install --directory live /tmp/a
install live /tmp/a -d
cp "-t" live /tmp/a
cp ""-t live /tmp/a
cp \-t live /tmp/a
cp -"t" live /tmp/a
cp /tmp/a /tmp/b -t
EOF
}

# One typed operand that bash can turn into several, so that the last is a target (#1959).
test_copy_one_word_that_splits() {
    jq_required || return 0
    spelling_rows deny <<'EOF'
cp live{,.bak}
install live{,.new}
cp -p live{,.bak}
cp "live"{,.bak}
cp plugins/*.md
cp "$d"/*.md
cp plugins/?.md
cp plugins/[ab].md
cp $a
cp ${a}
cp "$@"
cp "${@:1}"
cp "${a[@]}"
a="/tmp/a live"; cp $a
EOF
    spelling_rows allow <<'EOF'
cp live
cp "$1"
cp "${a}"
cp 'live{,.bak}'
cp "*.md"
cp {}
EOF
}

# A redirect or a continued line can stand before the target.
test_copy_target_after_redirect() {
    jq_required || return 0
    spelling_rows deny <<'EOF'
cp /tmp/a live 2>/dev/null
cp /tmp/a live 2>&1
cp /tmp/a 2>/dev/null live
cp /tmp/a 2> /dev/null live
cp /tmp/a live 2> /tmp/log
cp /tmp/a /tmp/b < /tmp/c live
cp /tmp/a /tmp/b 2>&1 live
cp /tmp/a /tmp/b &>/dev/null live
cp /tmp/a /tmp/b >/dev/null 2>&1 2>&1 live
cp /tmp/a /tmp/b 2>&1 -t live
cp /tmp/a /tmp/b 2>& 1 live
EOF
    spelling_is deny $'cp /tmp/a \\\n live'
    spelling_is deny $'cp \\\n -r \\\n /tmp/a \\\n live && ls'
    spelling_is deny $'cp /tmp/a live \\\n'
    spelling_is deny $'cp /tmp/a\\\n live'
    spelling_is deny $'cp -f\\\n /tmp/a live'
    spelling_is deny $'dd if=/tmp/a\\\n of=live'
    spelling_is allow $'cp live\\\n /tmp/x'
    spelling_is allow $'cp live /tmp/x\n>/tmp/log echo hi'
    spelling_is allow 'cp live /tmp/x;>/tmp/log echo hi'
    spelling_is deny $'cp /tmp/a \\\n -t live \\\n /tmp/b'
    spelling_is allow $'cp live \\\n /tmp/x'
    spelling_is allow $'cp \\\n -r \\\n live \\\n /tmp/x && ls live'
    spelling_is allow $'cp live /tmp/x \\\n'
}

# A denied verb next to an allowed copy is still seen.
test_copy_does_not_hide_other_verbs() {
    jq_required || return 0
    spelling_rows deny <<'EOF'
cp a /tmp/x; rm live
cp a /tmp/x & rm live
cp a /tmp/x 2>&1; rm live
cp a /tmp/x > live
EOF
    spelling_is deny $'cp a /tmp/x \\\n; rm live'
    spelling_is deny $'cp a /tmp/x # note\ncp $(echo a) live'
}

test_copy_to_scratch() {
    jq_required || return 0
    spelling_rows allow <<'EOF'
cp tracked /tmp/x
cp tracked /tmp
cp /tmp/a /tmp/b
cp -r plugins tests /tmp/x
cp -t /tmp/x live
cp -t/tmp/x live
cp -rt /tmp/x live
cp --target-directory=/tmp/x live
cp --target-directory /tmp/x live
cp -t /tmp/x live other
ln -t /tmp/x live
install -t /tmp/x live other
cp live "/tmp/x"
cp live '/tmp/x'
cp "my file" /tmp/x
cp " #" /tmp/x
cp "a 'b' #" /tmp/x
cp "$src" /tmp/x
cp live $TMPDIR/x
cp live "$TMPDIR/x"
cp {a,b} /tmp/x
cp *.md /tmp/x
cp live /dev/null
while IFS= read -r f; do cp "$f" "$TMPDIR"/x; done
tee /tmp/x <<< "a"
cp live /tmp/x -S .bak
cp live /tmp/x 2>/dev/null
cp live /tmp/x 2> /dev/null
cp live /tmp/x 2>&1
cp live /tmp/x 2>&1 | head
cp live /tmp/x 2>&1 && ls live
cp live /tmp/x &>/dev/null
cp live /tmp/x &>/dev/null; ls live
cp live /tmp/x & ls live
cp live /tmp/x; echo $(ls live)
cp live /tmp/x; ls 2>&1 live
cp live /tmp/x && (ls live)
cp live /tmp/x # then live
cp live /tmp/x # it's
cp live /tmp/x # keep (original)
cp "$a" 'b' /tmp/x # keep (original)
ls | tee /tmp/x # `jq` and $(all)
cp live /tmp/x # see 2>&1 there
cp live /tmp/x 2>&1 # keep (original)
cp live /tmp/x 2>& 1
cp live /tmp/x >& 2
cp live /tmp/x 2>& 1 | head
f=$(mktemp); ls | tee "$f"
f=$(mktemp); cp live $f
f="$(mktemp)"; ls | tee "$f"
f=`mktemp`; ls | tee "$f"
d=$(mktemp -d); cp live "$d/x"
d=$(mktemp -d); cp live "$d"/x
d=$(mktemp -d); cp live $d
d="$(mktemp -d)"; cp live "$d/x" && ls
install -m 755 live /tmp/x
install -m "$m" live /tmp/x
install -Dm755 live /tmp/x
install -d /tmp/a /tmp/b
ln -s /workspace/x /tmp/x
ln -sfn live /tmp/x
ls | tee /tmp/x
ls | tee -a /tmp/x /tmp/y
ls | tee
ls | tee /dev/null
ls | tee /dev/stderr | wc -l
ls | tee /dev/stdout
ls | tee /dev/tty
dd if=live of=/dev/stdout
dd if=live of=/dev/stderr
dd if=live of=/tmp/x bs=1
dd if=live of=/dev/null
dd if=live
EOF
}

# The names as text, with nothing that could be a target.
test_copy_names_as_text() {
    jq_required || return 0
    spelling_rows allow <<'EOF'
grep 'cp \|ln -s' f # lint-allow-gnu-regex: input for the guard
grep 'ln -s\|cp' f # lint-allow-gnu-regex: input for the guard
grep 'cp\|ln -s\|x' f # lint-allow-gnu-regex: input for the guard
grep -E 'a|ln -s' tests/x
grep -E "a|ln -s" tests/x
grep 'x|cp' a b
grep "x|cp" a b
cp --help
cp live
install live
echo cp a live
make install live
command -v install
EOF
}

# The looser reading of a mktemp variable is for copies only: `rm` keeps its denial.
test_copy_mktemp_reading_is_not_shared() {
    jq_required || return 0
    spelling_rows deny <<'EOF'
d="$(mktemp -d)"; cp a "$d/x"; rm -rf "$d"
d="$(mktemp -d)"; d=/workspace; cp a "$d/x"
d=$(mktemp -d); d=/workspace; cp a "$d/x"
d="$(mktemp -d)"; cp a "$e/x"
f=$(mktemp); cp a "$f"; rm "$f"
f=$(mktemp); f=/workspace/x; cp a "$f"
f=$(mktempx); cp a "$f"
EOF
}

# Harmless, and refused: the guard's header lists them.
test_copy_accepted_costs() {
    jq_required || return 0
    spelling_rows deny <<'EOF'
cp a "$out"
cd /tmp/x && cp a .
a=$(mktemp -d); b=$(mktemp -d); cp x "$b"
cp "$(pwd)/a" /tmp/x
cp "a;b" /tmp/x
ls | tee >(wc)
cp -S~ a /tmp/x
install -m"$m" a /tmp/x
cp a /tmp/x>/dev/null
cp a\"b /tmp/x # note
cp "a #1" /tmp/x # note
cp "it's" /tmp/x
tee /tmp/x <<< "a b"
tee /tmp/x < "my file"
cp a /dev/stdout
ls | tee /dev/fd/3
while IFS= read -r f; do cp "$f" "$TMPDIR/x"; done
grep "x|cp a b" f
grep 'x|cp -t' f
EOF
    spelling_is deny $'cp a /tmp/x 2>&1 \\\n | head'
    spelling_is deny $'cat <<E\ninstall the hook\nE'
    spelling_is deny $'cp a /tmp/x\\\\\necho live'
}

test_copy_by_other_callers() {
    jq_required || return 0
    local agent cmd
    for cmd in 'cp /tmp/a live' 'ls | tee live' 'ln -sf /tmp/a live'; do
        for agent in agent-author artifact-writer ci-fixer debugger rebase-agent refactorer skill-author test-writer; do
            assert_equals "allow" "$(typed_decision "workflow:$agent" "$cmd")" "$agent may write: $cmd"
        done
        for agent in issue-filer workflow:issue-writer general-purpose; do
            assert_equals "deny" "$(typed_decision "$agent" "$cmd")" "$agent may not: $cmd"
        done
        run_guard "$(jsonpayload "" "$cmd")"
        assert_equals "allow" "$(decision "$GUARD_OUT")" "the main session is not checked: $cmd"
    done
    assert_equals "deny" "$(typed_decision workflow:ci-fixer 'cp a live; rm live')" "a writer's rm is still denied"
}
