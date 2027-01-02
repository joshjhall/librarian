# shellcheck shell=bash
# Commands hidden behind a redirect or a wrapper's options, files edited in place by
# `sed -i`, and `git restore` — bash-guard tests (issue #1959).
#
# Sourced by tests/validate-bash-guard.sh, after 80-option-and-variable-targets.sh, whose
# spelling_rows runs each row under both the awk and the bash scan. This fragment only
# DEFINES test functions; the entry point dispatches them from its ordered list.

test_prefix_wrapper_options() {
    jq_required || return 0
    spelling_rows deny <<'EOF'
env -i cp /tmp/a live
env - rm live
env -u X rm live
env -uX rm live
env --unset X rm live
env -i A=b rm live
env -i -- rm live
env --chdir=/x -i rm live
env --chdir /x rm live
env -C /x rm live
nice --adjustment 5 rm live
time -o /tmp/t rm live
time --output /tmp/t rm live
sudo -g x rm live
sudo --group x rm live
nice -n 5 rm live
nice -n5 rm live
nice -5 mv live /tmp/a
sudo -u x rm live
sudo -nu x rm live
sudo --user x rm live
time -p rm live
time -f "%e s" rm live
exec -a name rm live
command -p rm live
command -- rm live
timeout 5 rm live
timeout "$t" rm live
timeout -k 5 10 rm live
timeout -s KILL 5s rm live
timeout --signal KILL 5 rm live
timeout --foreground 5 truncate -s 0 live
timeout 5 git reset --hard
timeout 5 env -i nice -n 5 rm live
ls && timeout 5 rm live
ls | xargs -n1 rm
ls | xargs --max-args 1 rm
ls | xargs -0 -I {} mv {} /tmp/x
ls | xargs -n 1 cp -t live
ls | xargs -d '\n' rm
EOF
}

test_prefix_leading_redirect() {
    jq_required || return 0
    spelling_rows deny <<'EOF'
>/dev/null cp /tmp/a live
2>/dev/null rm live
2> /dev/null rm live
2>>/tmp/log rm live
</tmp/a tee live
< /tmp/a tee live
<<< "a b" tee live
<<- E rm live
>a=b rm live
>&2 rm live
2>&1 rm live
2>&- rm live
&>/dev/null rm live
FOO=x >/dev/null rm live
>/dev/null 2>/tmp/log timeout 5 rm live
EOF
}

test_prefix_stays_allowed() {
    jq_required || return 0
    spelling_rows allow <<'EOF'
command -v rm live
command -V rm live
command -pv rm live
timeout 5 rm /tmp/a
timeout 5
timeout -k 5
env -i
env -u
env -i bash tests/rm.sh
timeout 60 bash tests/x.sh rm live
env -u rm ls live
nice -n 5 ls rm live
timeout 5 cp live /tmp/x
2>/dev/null rm /tmp/a
2>/dev/null ls rm live
>&2 echo rm live
>/dev/null
ls 2>&1 rm live
ls | xargs -I{} cp {} /tmp/x
ls | xargs -n 1 basename
EOF
}

# The prefix must not make the guard follow a `cd` that it did not follow before: the
# second one would move the target away from the worktree that the first one names.
test_prefix_cd_is_not_followed() {
    local seg path_assigned prefix _part_loaded _sw _sw_rest
    # shellcheck source=/dev/null
    . "${GUARD%/*}/bash-guard-prefix.sh"
    for prefix in '2>/dev/null' '> /tmp/a'; do
        seg="$prefix cd /x" path_assigned=0
        prefix_redirect
        assert_equals "cd /x:1" "$seg:$path_assigned" "stripped and marked: $prefix"
    done
    for prefix in 'env -i' 'env -u X' 'timeout 5' 'env --' 'sudo --user x' 'env --chdir=/x'; do
        seg="${prefix#* } cd /x" path_assigned=0
        prefix_options "${prefix%% *}"
        assert_equals "cd /x:1" "$seg:$path_assigned" "stripped and marked: $prefix"
    done
}

test_sed_in_place_live() {
    jq_required || return 0
    spelling_rows deny <<'EOF'
sed -i s/a/b/ live
sed -I .bak s/a/b/ live
sed -I '' 's/a; b/c/' live
sed -EI.bak 's/a; b/c/' live
sed s/$(echo a)/b/ -i live
sed -e s/a/b/ $(echo x; (echo y)) -i live
sed s#$(echo a)#b# -i live
sed -e s/a/b/ <(echo "x)") -i live
sed -i 's/a;b|c(d)&e/x y/' live
sed -i "s/\"a; b/c/" live
sed -i 's/a; b/c/' /tmp/a live
sed -i 's/a; b/c/' live /tmp/a
sed -i.bak 's/a; b/c/' live
sed -Ei 's/(a|b)/c/' live
sed -nEi.b 's/a; b/c/' live
sed -i'.bak' 's/a; b/c/' live
sed -i'' 's/a; b/c/' live
sed -i '' 's/a; b/c/' live
sed --in-place 's/a; b/c/' live
sed --in-place=.b 's/a; b/c/' live
sed --in-pl 's/a; b/c/' live
sed "-i" 's/a; b/c/' live
"sed" -i 's/a; b/c/' live
\sed -i 's/a; b/c/' live # lint-allow-gnu-regex: input for the guard
sed 's/a; b/c/' -i live
sed 's/a; b/c/' live -i
sed -i -e 's/a; b/c/' live
sed live -i -e 's/a; b/c/'
sed -i -es/a/b/ live
sed -i -f /tmp/s live
sed -i --expression 's/a; b/c/' live
sed -i --expression='s/a; b/c/' live
sed -i --file /tmp/s live
sed -i -l 5 's/a; b/c/' live
sed -i --line-length 5 's/a; b/c/' live
sed -i -- 's/a; b/c/' live
sed -i 's/a; b/c/' "live"
sed -i 's/a; b/c/' "$f"
sed -i 's/a; b/c/' *.md
sed -i 's/a; b/c/' /tmp/../x
sed -i 's/a; b/c/' $(ls)
sed -i 's/a; b/c/' `ls`
sed -i 's/a; b/c/' 2>/dev/null live
sed -i 's/a; b/c/' 2> /dev/null live
sed -i 's/a; b/c/' /tmp/a 2>&1 live
sed -i 's/a; b/c/' /tmp/a &>/dev/null live
sed -i 's/a; b/c/' live # /tmp/x
/usr/bin/sed -i 's/a; b/c/' live # lint-allow-path: input for the guard
/bin/sed -i 's/a; b/c/' live # lint-allow-path: input for the guard
timeout 5 sed -i 's/a; b/c/' live
sed -i 's/a; b/c/' /tmp/a; sed -i 's/a; b/c/' live
echo sed -i 's/a; b/c/' /tmp/a; sed -i 's/a; b/c/' live
bash -c 'ls; sed -i s/a/b/ live'
ls | xargs sed -i 's/a; b/c/'
ls | xargs -I{} sed -i 's/a; b/c/' {}
sed -i 's/a; b/c/' /tmp/a; rm live
EOF
    spelling_is deny $'sed -i \\\n -e \'s/a; b/c/\' \\\n live'
    spelling_is deny $'sed \\\n-i s/a/b/ live'
    spelling_is deny $'sed -n \\\n-i s/a/b/ live'
    spelling_is deny $'sed s/a/b/ \\\n-i live'
    spelling_is deny "sed -i 's/$(printf '%3000s' x | command tr ' ' ';')/b/' live"
    spelling_is deny $'sed -i \'s/a/b/\n s/c/d/\' live'
    # The first piece that is read ends at each character around the blank.
    local pad
    for pad in 1981 1982 1983 1984; do
        spelling_is deny "sed -i s/a/b/ /tmp/$(printf "%${pad}s" x | command tr ' ' 'x') live"
        spelling_is deny "sed -i s/a/b/ /tmp/$(printf "%${pad}s" x | command tr ' ' 'x') &>/dev/null live"
    done
    for pad in 1976 1977 1978 1979 1980 1981; do
        spelling_is deny "sed -i s/a/b/ /tmp/$(printf "%${pad}s" x | command tr ' ' 'x') 2>& 1 live"
        spelling_is deny "sed -i s/a/b/ /tmp/$(printf "%${pad}s" x | command tr ' ' 'x') >| /tmp/l live"
    done
}

test_sed_in_place_scratch() {
    jq_required || return 0
    spelling_rows allow <<'EOF'
sed -n '1,80p' live
sed -n 's/a; b/c/p' live
sed -n $(echo 1)p live; grep -i x live
sed -n $(grep -i x live)p live
sed -i s/a/b/
ls | xargs -n1 echo; sed -i s/a/b/
sed -I .bak 's/a; b/c/' /tmp/a
sed 's/ -i; x/c/' live
sed -e 's/a; b/c/' -- live -i
sed -i 's/a;b|c(d)&e/x y/' /tmp/a
sed -i.bak 's/a; b/c/' /tmp/a /tmp/b
sed -i '' 's/a; b/c/' /tmp/a
sed -i -e 's/a; b/c/' -e 's/live/x/' /tmp/a
sed -i 's/a; b/c/' "$TMPDIR/a"
sed -i 's/a; b/c/' /tmp/a 2>/dev/null
sed -i 's/a; b/c/' /tmp/a 2>&1 | head
sed -i 's/a; b/c/' /tmp/a && ls live
sed -i 's/a; b/c/' /tmp/a # it's live
(sed -i 's/a; b/c/' /tmp/a)
d=$(mktemp -d); sed -i 's/a; b/c/' "$d/f"
d=$(mktemp -d); sed -i 's/a; b/c/' "$d"/*.sh && ls
d="$(mktemp -d)"; sed -i 's/a; b/c/' "$d/f"
grep 'x|sed -i' f
grep "x|sed -i" f
grep 'sed -i\|perl -i' f # lint-allow-gnu-regex: input for the guard
echo 'x; sed -i'
grep 'x|sed -i' f; echo 'a b' c 'd e' g
grep 'sed -i\|cat x' f 'a b' c # lint-allow-gnu-regex: input for the guard
echo sed -i s/a/b/ live
sed --help
EOF
    spelling_is allow $'sed -i \\\n -e \'s/a; b/c/\' \\\n /tmp/a'
    spelling_is allow $'sed -i \\\n-e \'s/a; b/c/\' /tmp/a\\\n && ls'
    # Longer than the piece that is read first.
    spelling_is allow "sed -i 's/$(printf '%3000s' x | command tr ' ' ';')/ live/' /tmp/a"
}

# Harmless, and refused: the guard's header lists them.
test_sed_in_place_costs() {
    jq_required || return 0
    spelling_rows deny <<'EOF'
d=$(mktemp -d); s="$d/f"; sed -i 's/a; b/c/' "$s"
d=$(mktemp -d); cd "$d" && sed -i 's/a; b/c/' f
sed -i s/$(echo a)/b/ /tmp/a
sed -i 's/a; b/c/' /tmp/a>/dev/null
sed -i/tmp/b/* 's/a; b/c/' /tmp/a
sed --in-place=/tmp/b/* 's/a; b/c/' /tmp/a
ls /tmp/x | xargs sed -i 's/a; b/c/'
d=$(mktemp -d); git -C "$d" restore f # lint-allow-unguarded-sandbox: text for the guard to classify, never run
grep 'x|git restore --staged' f
git restore --staged live # not --worktree
git restore --staged live; grep -W x f
EOF
    spelling_is deny $'cat <<E\nsed -i edits the file\nE'
}

test_sed_by_other_callers() {
    jq_required || return 0
    local cmd="sed -i 's/a; b/c/' live"
    assert_equals "allow" "$(typed_decision workflow:ci-fixer "$cmd")" "a writer agent may edit in place"
    assert_equals "deny" "$(typed_decision workflow:issue-filer "$cmd")" "an issue agent may not"
    assert_equals "deny" "$(typed_decision workflow:ci-fixer "$cmd; timeout 5 rm live")" "a writer's rm is still denied"
    run_guard "$(jsonpayload "" "sed -i s/a/b/ live; timeout 5 rm live; git restore f")"
    assert_equals "allow" "$(decision "$GUARD_OUT")" "the main session is not checked"
}

test_restore_and_bin_names() {
    jq_required || return 0
    spelling_rows deny <<'EOF'
git restore live
git restore .
git restore -- live
git restore --source HEAD live
git -C x restore live
git restore --staged --worktree live
git restore --staged -W live
git restore -SW live
git restore -- --staged
git restore live # --staged x
git restore --staged "--worktree" live
git restore --staged '-W' live
git restore --staged \--worktree live
git restore --staged --worktr live
git restore --staged -s "x #" -W live
git restore --staged live ';' --worktree
git restore --staged $(echo x) --worktree live
git restore --staged `echo x` --worktree live
git restore --staged $(cat /tmp/o) live
git restore --staged `cat /tmp/o` live
git restore --staged {--worktree,live}
git restore --staged $f live
git restore --staged "$f" live
git restore --staged live 2>&1 --worktree
git restore --staged live 2>&1 -W
git restore --staged live &>/dev/null --work
git restore --staged --no-staged live
sudo -p "a b" rm live
/bin/git restore live # lint-allow-path: input for the guard
/bin/git reset --hard # lint-allow-path: input for the guard
/bin/git clean -fd # lint-allow-path: input for the guard
/bin/truncate -s 0 live # lint-allow-path: input for the guard
EOF
    spelling_rows allow <<'EOF'
git restore --staged live
git restore -S live
git restore -S live WORKFLOW.md
git restore --staged -- live
git restore --staged -- "$f" live{,.b}
git restore "--staged" live
git restore --staged live 2>&1 | head
git restore --staged live; cargo test --workspace
/bin/git status # lint-allow-path: input for the guard
EOF
    spelling_is deny $'git restore --staged \\\n --worktree live'
    spelling_is deny $'git restore --staged \\\n-W live'
    spelling_is deny $'git restore --staged \\\n $f live'
    spelling_is allow $'git restore --staged live\nls'
    # No marker inside these: a comment after them is refused.
    spelling_is allow "/bin/git clean -fd /tmp/a" # lint-allow-path: input for the guard
    spelling_is allow "/bin/truncate -s 0 /tmp/a" # lint-allow-path: input for the guard
    assert_equals "deny" "$(typed_decision workflow:ci-fixer 'git restore live')" "a writer agent may not discard work"
}
