#!/usr/bin/env bash
# Behavior gate for tests/lint-shared-tmp-body.sh (#1425) — proves the gate
# FIRES, not only that it passes on today's tree. Each case targets the arm that
# disagrees when its logic is removed:
#
#   the #1425 recipe (`--body-file /tmp/deferred-finding-{n}.md`) -> 1, named
#   `-F /tmp/…` and `--body-file=/tmp/…`       -> 1   (short flag, `=` form)
#   `--notes-file "/tmp/…"` (quoted)            -> 1
#   two hits in one file                        -> 1, both lines named
#   worktree `.claude/tmp/…` body path          -> 0   (the control)
#   a flag spelled inside a longer word         -> not a PUBLISH hit
#   `grep -F /tmp/x f` (a search string)        -> 0; `gh … -F /tmp/x` -> 1
#   `grep -F pat /tmp/x` (a file)               -> 1, as scratch, not publish
#   -- fixed-name scratch rule (#1426) --
#   every #1426 recipe, in fences and prose     -> 1, each line named
#   /var/tmp, /dev/shm, $TMPDIR, ${TMPDIR:-/tmp} -> 1, each line named
#   a `{N}` / `$VAR` inside the name            -> 1   (still shared)
#   paths that only CONTAIN /tmp/, bare /tmp    -> 0   (left boundary, name)
#   `${X:-/tmp/a}`, `-o/tmp/a`, `file:///tmp/a`, `"$TMPDIR"/a` -> 1
#   a mktemp XXXXXX template                    -> 0; beside a fixed name -> 1
#   an XXX placeholder mktemp does not expand   -> 1
#   a glob or escaped name (`/tmp/*.txt`)       -> 1; `**/tmp/**` prose -> 0
#   scratch marker                              -> 0, but never for a publish,
#     in any spelling of its value (`-F/tmp/x`, `=@/tmp/x`, `"${B:-/tmp/x}"`)
#   both rules broken in one tree               -> 1, both reported
#   marker-exempted hit                         -> 0
#   marked + unmarked hit in one file           -> 1, only the unmarked named
#   zero markdown files under the root          -> 1   (floor, never vacuous)
#   nonexistent scan root                       -> 1, root named
#   grep absent from PATH                       -> 77  (skip sentinel, never 0)
#   grep erroring on a file or on a hit         -> 1   (not scanned, never 0)
#   live plugins/ tree                          -> 0, AND deferred-findings.md
#     still carries the before-create and after-create checks (a protocol that
#     dropped them would leave this gate green over the #1425 failure)
#   its command fences                         -> only number and label-name
#     placeholders, so no finding text reaches a shell argument (#1437)

set -uo pipefail

SCRIPT_DIR="$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)"

# shellcheck source=tests/lib/harness.sh
source "$SCRIPT_DIR/lib/harness.sh"

GATE="$SCRIPT_DIR/lint-shared-tmp-body.sh"

test_suite "lint-shared-tmp-body fires on host-/tmp publish bodies"

WORKDIR="$(command mktemp -d)"
trap 'command rm -rf "$WORKDIR"' EXIT

OUT=""
RC=0
# run_case <body>: plant <body> as the only markdown file in a fresh root.
run_case() {
    local root
    root="$(command mktemp -d "$WORKDIR/case.XXXXXX")"
    command mkdir -p "$root/x/skills/y"
    command printf '%s\n' "$1" >"$root/x/skills/y/SKILL.md"
    RC=0
    OUT="$(SHARED_TMP_BODY_LINT_ROOT="$root" bash "$GATE" 2>&1)" || RC=$?
}

test_issue_recipe_fires() {
    run_case '     gh issue create --title "{finding.title}" \
       --body-file /tmp/deferred-finding-{n}.md \
       --label "type/{type}"'
    assert_equals "1" "$RC" "the #1425 recipe fails the gate"
    assert_contains "$OUT" "SKILL.md:2:" "the --body-file line is named"
}

test_short_and_equals_forms_fire() {
    run_case 'gh issue comment 5 -F /tmp/body.md
gh pr create --body-file=/tmp/pr.md'
    assert_equals "1" "$RC" "-F and --body-file= forms fail"
    assert_contains "$OUT" "SKILL.md:1:" "-F hit is named"
    assert_contains "$OUT" "SKILL.md:2:" "= hit is named, not collapsed"
    assert_contains "$OUT" "2 shared /tmp body recipe(s)" "count reflects both hits"
}

test_quoted_path_fires() {
    run_case 'gh release create v1 --notes-file "/tmp/notes.md"
`gh issue create --body-file '"'"'/tmp/b.md'"'"'`'
    assert_equals "1" "$RC" "a quoted /tmp path fails"
    assert_contains "$OUT" "SKILL.md:1:" "double-quoted hit is named"
    assert_contains "$OUT" "SKILL.md:2:" "single-quoted hit is named"
}

test_other_shared_scratch_fires() {
    run_case 'gh issue create --body-file /var/tmp/a.md
gh issue create -F /dev/shm/b.md
gh issue create --body-file "$TMPDIR/c.md"
gh issue create --body-file ${TMPDIR}/d.md'
    assert_equals "1" "$RC" "/var/tmp, /dev/shm and TMPDIR bodies fail too"
    assert_contains "$OUT" "SKILL.md:1:" "/var/tmp hit is named"
    assert_contains "$OUT" "SKILL.md:2:" "/dev/shm hit is named"
    assert_contains "$OUT" "SKILL.md:3:" "\$TMPDIR hit is named"
    assert_contains "$OUT" "SKILL.md:4:" "\${TMPDIR} hit is named"
}

test_worktree_path_passes() {
    run_case 'gh issue create --body-file .claude/tmp/deferred-finding-1420-c1-1.md
gh issue create -F ./tmp/x.md'
    assert_equals "0" "$RC" "a worktree-relative body path passes (control)"
}

test_scratch_recipes_fire() {
    run_case '```bash
git diff --name-only origin/main...HEAD > /tmp/pre-review-files.txt
bash pre-review-gates.sh /tmp/pre-review-files.txt /tmp/pre-review-numstat.txt
```
  /tmp/plan-files.txt /tmp/plan-estimates.tsv
/tmp/at-line-start.txt
write the list to `/tmp/drift-detect-files.txt` first
git diff >/tmp/no-space.txt
write the list to **/tmp/files.txt** first'
    assert_equals "1" "$RC" "the #1426 recipes fail the gate"
    local n
    for n in 2 3 5 6 7 8 9; do
        assert_contains "$OUT" "SKILL.md:$n:" "scratch line $n is named"
    done
    assert_contains "$OUT" "7 fixed-name /tmp scratch path(s)" "count reflects every line"
    assert_not_contains "$OUT" "PUBLISH BODY" "scratch is not reported as a publish"
}

test_scratch_other_roots_fire() {
    run_case 'sort a > /var/tmp/a.txt
sort a > /dev/shm/b.txt
sort a > "$TMPDIR/c.txt"
sort a > "${TMPDIR}/d.txt"
sort a > "${TMPDIR:-/tmp}/e.txt"'
    assert_equals "1" "$RC" "every shared scratch root fails"
    local n
    for n in 1 2 3 4 5; do
        assert_contains "$OUT" "SKILL.md:$n:" "scratch root on line $n is named"
    done
}

test_scratch_glued_spellings_fire() {
    run_case 'git diff > "${LIST:-/tmp/files.txt}"
LOG=${LOG:=/tmp/run.log}
sort -o/tmp/list.txt a
curl file:///tmp/x.txt
sort a > "$TMPDIR"/c.txt
sort a > "${TMPDIR:-/tmp}"/d.txt'
    assert_equals "1" "$RC" "a path glued to an expansion, flag or scheme fails"
    local n
    for n in 1 2 3 4 5 6; do
        assert_contains "$OUT" "SKILL.md:$n:" "glued spelling on line $n is named"
    done
}

test_scratch_variable_name_fires() {
    run_case 'sort a > /tmp/{N}.txt
sort a > /tmp/$N.txt
sort a > /tmp/<issue>.txt
sort a > /tmp/.lock
sort a > /tmp/"$N".txt
sort a > "/tmp/"$N'
    assert_equals "1" "$RC" "a placeholder in the name is still a shared path"
    assert_contains "$OUT" "SKILL.md:1:" "the {N} name is named"
    assert_contains "$OUT" "SKILL.md:2:" "the \$N name is named"
    assert_contains "$OUT" "SKILL.md:3:" "the <issue> name is named"
    assert_contains "$OUT" "SKILL.md:4:" "a dotfile name is named"
    assert_contains "$OUT" "SKILL.md:5:" "a name opening with a quote is named"
    assert_contains "$OUT" "SKILL.md:6:" "a name after a closing quote is named"
}

test_scratch_glob_name_fires() {
    run_case 'cat /tmp/*.txt
rm -f /tmp/*-files.txt
rm /tmp/?.txt
rm /tmp/[ab].txt
rm -rf /tmp/*
rm "/tmp/"*.txt
sort a > /tmp/\$N.txt
clear **/tmp/*.txt** first'
    assert_equals "1" "$RC" "a glob over a shared root fails"
    local n
    for n in 1 2 3 4 5 6 7 8; do
        assert_contains "$OUT" "SKILL.md:$n:" "glob or escaped name on line $n is named"
    done
    run_case 'host **/tmp/** is shared, never use **/tmp/**.
host **`/tmp/`** is shared, and so is */tmp/*
case "$p" in */tmp/*) ;; esac
rm -f .claude/tmp/*.txt "$ROOT"/tmp/*.txt'
    assert_equals "0" "$RC" "emphasis around a bare root and in-tree globs pass (control)"
}

test_marker_never_excuses_publish_spellings() {
    run_case 'gh issue create -F/tmp/x.md # lint-allow-shared-tmp: x
gh api x -F body=@/tmp/x.md # lint-allow-shared-tmp: x
gh pr create --body-file "${B:-/tmp/b.md}" # lint-allow-shared-tmp: x
gh api x --field body=@"$TMPDIR/x.md" # lint-allow-shared-tmp: x
gh release create v1 -dF /tmp/n.md # lint-allow-shared-tmp: x
args: ["--body-file","/tmp/x.md"] # lint-allow-shared-tmp: x
gh pr create "--body-file" /tmp/x.md # lint-allow-shared-tmp: x
gh release create v1 --notes-file "/tmp/n.md" # lint-allow-shared-tmp: x
gh issue create --body-file /var/tmp/a.md # lint-allow-shared-tmp: x
gh issue create -F /dev/shm/b.md # lint-allow-shared-tmp: x
glab api x -F body=@/tmp/x.md # lint-allow-shared-tmp: x
gh pr create --title "a | b; c" -F /tmp/x.md # lint-allow-shared-tmp: x
ls | gh pr create "-F" /tmp/x.md # lint-allow-shared-tmp: x
  -F description=@/tmp/x.md # lint-allow-shared-tmp: x
gh pr create --title "grep -F usage" -F /tmp/x.md # lint-allow-shared-tmp: x
gh pr create --title "a | grep -F b" -F /tmp/x.md # lint-allow-shared-tmp: x
gh pr create --title grep -F /tmp/x.md # lint-allow-shared-tmp: x'
    assert_equals "1" "$RC" "no publish spelling is excused by the scratch marker"
    local n
    for n in 1 2 3 4 5 6 7 8 9 10 11 12 13 14 15 16 17; do
        assert_contains "$OUT" "SKILL.md:$n:" "marked publish on line $n is named"
    done
    assert_contains "$OUT" "17 shared /tmp body recipe(s)" "each is reported as a publish"
    run_case 'gh issue create --body-file .claude/tmp/x.md > /tmp/out # lint-allow-shared-tmp: x
gh issue create -F .claude/tmp/x.md>/tmp/out # lint-allow-shared-tmp: x
gh pr create --body-file "$ROOT"/tmp/x.md
gh api x -F body=@.claude/tmp/x.md
grep -F pat /tmp/x # lint-allow-shared-tmp: x'
    assert_equals "0" "$RC" "an in-tree body beside marked scratch passes (control)"
}

test_scratch_contained_tmp_passes() {
    run_case 'git diff > .claude/tmp/files.txt
git diff > ./tmp/files.txt
cat .claude/memory/tmp/next-issue-5.json ${ROOT}/tmp/x ~/tmp/y
ls $(pwd)/tmp/x
ls "${ROOT}"/tmp/x "$REPO"/tmp/x <repo>/tmp/x '"'"'$REPO'"'"'/tmp/x
not a fixed `/tmp` name, never in host `/tmp`; host `/tmp/` is shared
never in host "/tmp/". The "/tmp/" root is shared; is it "/tmp/"? yes
WORK=$(mktemp -d)'
    assert_equals "0" "$RC" "in-tree tmp dirs and a bare /tmp pass (control)"
    run_case 'ls "$REPO"/tmp/x > "/tmp/a"
ls <repo>/tmp/x >/tmp/b
args: ["a","/tmp/c"]
echo "$X">"/tmp/d"'
    assert_contains "$OUT" "SKILL.md:1:" "a contained path does not excuse a quoted host path"
    assert_contains "$OUT" "SKILL.md:2:" "a contained path does not excuse a redirect"
    assert_contains "$OUT" "SKILL.md:3:" "a quoted list item is not a contained path"
    assert_contains "$OUT" "SKILL.md:4:" "a spaceless quoted redirect is not a contained path"
}

test_scratch_mktemp_template() {
    run_case 'mktemp /tmp/scan.XXXXXX
WORK="$(mktemp -d "/tmp/scan.XXXXXX")"
mktemp /tmp/scan.XXXXXX; echo ok
mktemp /tmp/scan.XXXXXX|cat
create it with `mktemp /tmp/scan.XXXXXX` first
WORK=$(mktemp /tmp/scan.XXXXXX)
WORK="$(mktemp "${TMPDIR:-/tmp}/scan.XXXXXX")"'
    assert_equals "0" "$RC" "a mktemp template is unique per call"
    run_case 'mktemp /tmp/scan.XXXXXX > /tmp/files.txt'
    assert_equals "1" "$RC" "a template does not excuse a fixed name on its line"
    run_case 'sort a > /tmp/issue-XXX
mktemp /tmp/XXX/fixed'
    assert_equals "1" "$RC" "an XXX placeholder is not a template"
    assert_contains "$OUT" "SKILL.md:1:" "XXX without mktemp is named"
    assert_contains "$OUT" "SKILL.md:2:" "XXX that does not end the path is named"
}

test_scratch_marker() {
    run_case 'echo 0 > /tmp/rc # lint-allow-shared-tmp: per-container /tmp
echo 0 > /tmp/other'
    assert_equals "1" "$RC" "an unmarked scratch line still fails beside a marked one"
    assert_contains "$OUT" "SKILL.md:2:" "the unmarked line is named"
    assert_not_contains "$OUT" "SKILL.md:1:" "the marked line is not"
    run_case 'sort a > /tmp/x # lint-allow-shared-tmp-body: skips both rules'
    assert_equals "0" "$RC" "the body marker also skips the scratch rule"
    run_case 'gh issue create --body-file /tmp/x.md # lint-allow-shared-tmp: nope'
    assert_equals "1" "$RC" "the scratch marker never excuses a publish"
}

test_both_rules_report() {
    run_case 'gh issue create --body-file /tmp/x.md
sort a > /tmp/y.txt'
    assert_equals "1" "$RC" "both rules broken fails"
    assert_contains "$OUT" "1 shared /tmp body recipe(s)" "the publish is reported"
    assert_contains "$OUT" "1 fixed-name /tmp scratch path(s)" "the scratch path is reported too"
}

test_flag_inside_word_passes() {
    run_case 'the xx-F /tmp/a.md and foo--body-file /tmp/b.md shapes are not flags'
    assert_not_contains "$OUT" "PUBLISH BODY" "a flag fused to a longer token is not a publish"
    assert_contains "$OUT" "FIXED-NAME SCRATCH" "its /tmp path still breaks the scratch rule"
}

test_grep_fixed_string_passes() {
    run_case 'grep -F /tmp/x f
command grep -nF "/tmp/x" f
grep -q -F -- /tmp/x f
grep -Fq /tmp/x f
grep -F -q /tmp/x f
grep -F '"'/tmp/x'"' f
if ! grep -F /tmp/x f; then
run `grep -F /tmp/x f` first
while grep -F /tmp/x f; do
then grep -F /tmp/x f
n=$(grep -F /tmp/x f)
! grep -F /tmp/x f
grep -F "/tmp/*.md" f
grep -F /tmp/a-b_c.md:12 f
gh pr view 5 | grep -F /tmp/x'
    assert_equals "0" "$RC" "the string grep -F searches for is not a shared file (#1438)"
    run_case 'gh issue comment 5 -F /tmp/x.md
grep -F /tmp/x f && gh issue comment 5 -F /tmp/x.md
gh issue comment 5 -F /tmp/x.md | grep -F /tmp/x'
    assert_equals "1" "$RC" "a gh publish still fails, beside a grep -F or not"
    assert_contains "$OUT" "3 shared /tmp body recipe(s)" "and every one is a publish"
}

test_grep_reading_shared_file_is_scratch() {
    local lines='grep -F pat /tmp/x
grep -F /tmp/x /tmp/y
grep -F -f/tmp/x f
grep -F --file=/tmp/x f
grep -Ff /tmp/x f
grep -F -- -f /tmp/x
grep -F - /tmp/x
grep -F /tmp/x -e pat
grep -F /tmp/x -f pats
grep -F /tmp/x --file=pats
grep -F /tmp/x --regexp=pat
grep -F /tmp/x "-f" pats
grep -F /tmp/x '"'-e'"' pat
grep -F /tmp/x -m1e pat
grep -F /tmp/x \\
grep -F /tmp/*.md
grep -F /tmp/?.md
grep -F /tmp/[ab].md
grep -F /tmp/{a,b}
grep -F "/tmp/"*
grep -F "/tmp/x"{a,b}
grep -F $TMPDIR/x f
grep -F "/tmp/"?.md
grep -F "/tmp/"?
grep -F /tmp//*
grep -F "$(</tmp/x)" f
grep -F "`</tmp/x`" f
grep -F --exclude-from=/tmp/x pat
grep -F "$id" /tmp/x
grep -F "$(cat /tmp/x)" f
grep -F pat f >/tmp/x' before
    for before in '' 'gh pr view 5 | ' 'gh pr view 5; ' 'gh pr view 5 \&\& '; do
        run_case "$(command printf '%s\n' "$lines" | command sed "s/^/$before/")"
        assert_equals "1" "$RC" "a grep that touches a shared file fails [$before]"
        assert_contains "$OUT" "31 fixed-name /tmp scratch path(s)" "each line is a scratch hit [$before]"
        assert_not_contains "$OUT" "PUBLISH BODY" "and none is a publish: -F is grep's [$before]"
    done
}

test_excused_string_does_not_hide_a_shared_path() {
    local operands='/tmp/""*
/tmp//*
/tmp
"/tmp"/y
/"tmp"/y
/t\mp/y
/t?p/y
//tmp/y
/./tmp/y
../../tmp/y
{/tmp,f}/y
f </"tmp"/y
f | sort -o"/tmp"/y
"$TMPDIR""/y"' opts
    for opts in '-F' '-F -q' '-nF --'; do
        run_case "$(command printf '%s\n' "$operands" | command sed "s#^#grep $opts /tmp/x #")"
        assert_equals "1" "$RC" "a shared path beside an excused string fails [$opts]"
        assert_contains "$OUT" "14 fixed-name /tmp scratch path(s)" "however it is spelled [$opts]"
    done
    run_case 'grep -F /tmp/x "$ROOT"/f ${ROOT}/g $(pwd)/h docs/i.md 2>/dev/null
grep -F pat "$ROOT"/tmp/x
grep -F pat <repo>/tmp/x
T=$(mktemp /tmp/a.XXXXXX); grep -F pat f'
    assert_equals "0" "$RC" "an in-tree path, /dev/null or a mktemp template beside it passes (control)"
}

test_quoted_grep_does_not_hide_publish() {
    run_case 'gh pr create --title "see | grep -F " -F /tmp/x.md --label "x"
gh pr create --title '"'see | grep -F '"' -F /tmp/x.md --label '"'x'"'
gh pr create -t '"'"'a; grep -F "'"'"' -F /tmp/x.md -b "y"
gh pr create -t '"'"'a; grep -F "'"'"' -F /tmp/x.md -b " y"'
    assert_equals "1" "$RC" "a title that ends in grep -F does not hide the publish"
    assert_contains "$OUT" "4 shared /tmp body recipe(s)" "and every one is a publish"
    run_case 'grep -F "a /tmp/x" f'
    assert_equals "1" "$RC" "a searched string with a space fires: the marker is the way out"
}

test_unrecognized_short_f_is_publish() {
    run_case 'sort -F /tmp/x # lint-allow-shared-tmp: x
grep -e pat -F /tmp/x # lint-allow-shared-tmp: x
xargs grep -F /tmp/x # lint-allow-shared-tmp: x
pgrep -F /tmp/x # lint-allow-shared-tmp: x'
    assert_equals "1" "$RC" "an -F the gate cannot tie to grep still fails (#1438)"
    assert_contains "$OUT" "4 shared /tmp body recipe(s)" "and each is read as a publish"
}

test_marker_exempts() {
    run_case '`--body-file /tmp/x.md` <!-- lint-allow-shared-tmp-body: quoting the rejected form -->'
    assert_equals "0" "$RC" "a marked line is exempt"
}

test_marker_exempts_only_its_own_line() {
    run_case '`--body-file /tmp/x.md` <!-- lint-allow-shared-tmp-body: quoted -->
gh issue create --body-file /tmp/y.md'
    assert_equals "1" "$RC" "an unmarked hit still fails beside a marked one"
    assert_contains "$OUT" "SKILL.md:2:" "the unmarked line is named"
    assert_not_contains "$OUT" "SKILL.md:1:" "the marked line is not"
}

test_empty_root_fails() {
    local root
    root="$(command mktemp -d "$WORKDIR/empty.XXXXXX")"
    RC=0
    OUT="$(SHARED_TMP_BODY_LINT_ROOT="$root" bash "$GATE" 2>&1)" || RC=$?
    assert_equals "1" "$RC" "zero files scanned is a failure, not a clean pass"
    assert_contains "$OUT" "scanned 0 markdown files" "floor message names the cause"
}

test_missing_root_fails() {
    RC=0
    OUT="$(SHARED_TMP_BODY_LINT_ROOT="$WORKDIR/does-not-exist" bash "$GATE" 2>&1)" || RC=$?
    assert_equals "1" "$RC" "a nonexistent scan root fails, never passes"
    assert_contains "$OUT" "scan root not found" "the cause is named"
}

test_missing_tool_skips_77() {
    # A PATH holding only `dirname` (the gate's one external before the tool
    # probe): grep/find/sort are absent, so the probe must exit the 77 sentinel.
    # BASH_ENV unset so no profile can restore PATH behind the test's back.
    local bin
    bin="$(command mktemp -d "$WORKDIR/bin.XXXXXX")"
    command ln -s "$(command -v dirname)" "$bin/dirname"
    RC=0
    OUT="$(env -uBASH_ENV PATH="$bin" "$BASH" "$GATE" 2>&1)" || RC=$?
    assert_equals "77" "$RC" "an absent tool exits the 77 skip sentinel, not 0"
    assert_contains "$OUT" "[SKIP]" "the skip is announced"
}

# A grep that errors (exit 2) must fail the gate: read as "no match", it would
# print [ok] over a tree nobody scanned. STUB_AT picks the failing call: `-nE` is
# the per-file scan, `-E` the classification of a hit.
test_grep_error_fails() {
    local bin root at
    bin="$(command mktemp -d "$WORKDIR/stub.XXXXXX")"
    root="$(command mktemp -d "$WORKDIR/case.XXXXXX")"
    command printf 'sort a > /tmp/x\n' >"$root/a.md"
    command cat >"$bin/grep" <<EOF
#!/usr/bin/env bash
[ "\$1" = "\$STUB_AT" ] && exit 2
exec "$(type -P grep)" "\$@"
EOF
    command chmod +x "$bin/grep"
    for at in -nE -E; do
        RC=0
        OUT="$(env -uBASH_ENV STUB_AT="$at" PATH="$bin:$PATH" SHARED_TMP_BODY_LINT_ROOT="$root" \
            "$BASH" "$GATE" 2>&1)" || RC=$?
        assert_equals "1" "$RC" "a grep error at $at fails the gate"
        assert_contains "$OUT" "grep failed on" "the grep error at $at is named"
    done
}

test_live_tree_clean() {
    RC=0
    OUT="$(bash "$GATE" 2>&1)" || RC=$?
    assert_equals "0" "$RC" "live plugins/ keeps no body or fixed-name scratch in host /tmp"
}

# has_fixed <file> <literal>: fixed-string match, so `{`, `(` and `#` in the
# needles are never read as regex by BRE, ERE, or ugrep.
has_fixed() {
    if command grep -F -- "$2" "$1" >/dev/null 2>&1; then echo yes; else echo no; fi
}

test_live_protocol_checks_present() {
    local df="$SCRIPT_DIR/../plugins/workflow/skills/ship-issue/deferred-findings.md"
    assert_equals "yes" "$(has_fixed "$df" '--body-file .claude/tmp/deferred-finding-{pr_number}-c{cycle}-{n}.md')" \
        "the fallback publishes from the worktree-local body path"
    assert_equals "yes" "$(has_fixed "$df" "tail -n 1 .claude/tmp/deferred-finding-{pr_number}-c{cycle}-{n}.md | command grep -Fx 'Deferred from PR #{pr_number}")" \
        "the before-create check reads the body file's LAST line"
    assert_equals "yes" "$(has_fixed "$df" "gh issue view {issue_number} --json body --jq .body | command grep -Fx")" \
        "the after-create check reads the published issue body"
    assert_equals "yes" "$(has_fixed "$df" "> .claude/tmp/pr-body-{pr_number}.md && command grep '[^[:space:]]' .claude/tmp/pr-body-{pr_number}.md")" \
        "a failed or empty PR body fetch is caught before gh pr edit"
    assert_equals "yes" "$(has_fixed "$df" 'gh pr edit {pr_number} --body-file .claude/tmp/pr-body-{pr_number}.md')" \
        "the PR body is published from the checked file"
    assert_equals "yes" "$(has_fixed "$df" 'gh pr comment {pr_number} --body-file .claude/tmp/deferred-report-{pr_number}-c{cycle}.md')" \
        "the PR report is published from a file"
}

# fence_markers <file>: the distinct code-fence lines, unindented, on one line.
# fence_placeholders reads only three-backtick fences, so the live test pins this
# set: a `~~~` or longer fence would otherwise go unscanned.
fence_markers() {
    { command grep -E '^[[:space:]]*(```|~~~)' "$1" || true; } |
        command awk '{ sub(/^[[:space:]]+/, ""); print }' |
        LC_ALL=C sort -u | command tr '\n' ' '
}

# fence_placeholders <file>: the distinct `{...}` and `<...>` tokens, `$` and
# backticks inside its fenced blocks, on one line. Every fence counts as commands
# unless it is tagged `text`.
fence_placeholders() {
    command awk '
        /^[[:space:]]*```/ {
            infence = !infence
            cmd = (infence && $0 !~ /```text[[:space:]]*$/)
            next
        }
        cmd { print }
    ' "$1" | { command grep -oE '[{][^}]*[}]|<[^>]*>|[$`]' || true; } |
        LC_ALL=C sort -u | command tr '\n' ' '
}

# unfenced_commands <file> <span|bare>: text outside every command fence that names
# `gh` or `glab` as a word. A `text` fence is read here, as prose, because
# fence_placeholders skips it. `span` prints each such code span; `bare` prints each paragraph
# that has the word outside a code span, wherever it sits on the line. Paragraphs are
# joined onto one line first, because a span may wrap.
unfenced_commands() {
    command awk -v want="$2" '
        function flush(    n, i, part, bare) {
            n = split(para, part, "`")
            for (i = 1; i <= n; i++) {
                if (part[i] !~ /(^|[^[:alnum:]_])(gh|glab)([[:space:]]|$)/) continue
                if (i % 2) bare = 1
                else if (want == "span") print part[i]
            }
            if (bare && want == "bare") print para
            para = ""
        }
        /^[[:space:]]*```/ {
            flush()
            infence = !infence
            cmd = (infence && $0 !~ /```text[[:space:]]*$/)
            next
        }
        cmd { next }
        /^[[:space:]]*$/ { flush(); next }
        { para = (para == "" ? $0 : para " " $0) }
        END { flush() }
    ' "$1"
}

# inline_placeholders <file>: the fence scan's tokens, inside inline code spans that
# run `gh` or `glab`.
inline_placeholders() {
    unfenced_commands "$1" span |
        { command grep -oE '[{][^}]*[}]|<[^>]*>|[$]' || true; } |
        LC_ALL=C sort -u | command tr '\n' ' '
}

# bare_commands <file>: paragraphs with `gh` or `glab` outside both command fences and
# code spans, such as an indented code block or a `text` fence. Neither placeholder scan reads those, so the
# live file may have none.
bare_commands() {
    unfenced_commands "$1" bare
}

# Numbers and existing label names. Anything else could carry finding text.
SAFE_PLACEHOLDERS='{comp} {cycle} {eff} {issue_number} {n} {pr_number} {sev} {type} '

test_live_recipes_interpolate_no_finding_text() {
    local df="$SCRIPT_DIR/../plugins/workflow/skills/ship-issue/deferred-findings.md"
    assert_equals '``` ```bash ```text ' "$(fence_markers "$df")" \
        "deferred-findings.md uses only the fences the placeholder scan reads"
    assert_equals "$SAFE_PLACEHOLDERS" "$(fence_placeholders "$df")" \
        "deferred-findings.md commands take only numbers and label names (#1437)"
    assert_equals "" "$(inline_placeholders "$df")" \
        "its inline gh/glab commands take no placeholder at all"
    assert_equals "" "$(bare_commands "$df")" \
        "it has no gh/glab command outside a command fence, where neither scan would read it"
    assert_equals "yes" "$(has_fixed "$df" '`commit {sha}` for `PR #{pr_number}` or `MR !{pr_number}`')" \
        "a finding can be filed when there is no PR (shipping Options 2 and 3)"
    assert_equals "yes" "$(has_fixed "$df" '**never by its title**')" \
        "finding titles stay out of the PR body, where a closing keyword would act"
    assert_equals "yes" "$(has_fixed "$df" 'Do **not** hand a finding to `/workflow:file-issue`')" \
        "the hand-off that puts the title in a shell argument stays banned"
    local ep="$SCRIPT_DIR/../plugins/workflow/skills/ship-issue/execute-protocol.md"
    local cp="$SCRIPT_DIR/../plugins/workflow/skills/ship-issue/ci-review-protocol.md"
    assert_equals "yes no" "$(has_fixed "$ep" 'deferred-findings.md') $(has_fixed "$ep" 'file-issue')" \
        "execute-protocol.md files through deferred-findings.md, never file-issue"
    assert_equals "yes no" "$(has_fixed "$cp" 'Load **`deferred-findings.md`**') $(has_fixed "$cp" 'file-issue')" \
        "ci-review-protocol.md files through deferred-findings.md, never file-issue"
    assert_equals "yes" "$(has_fixed "$df" '**Put every `@name` from a finding in backticks**')" \
        "finding text notifies no account"
    assert_equals "yes" "$(has_fixed "$df" 'type/{type},severity/{sev},effort/{eff},component/{comp}"')" \
        "a deferred issue carries the effort label next-issue selects by"
    assert_equals "yes" "$(has_fixed "$df" '-F description=@.claude/tmp/deferred-finding-{pr_number}-c{cycle}-{n}.md')" \
        "the GitLab recipe reads the body from the checked file"
    assert_equals "yes" "$(has_fixed "$df" "-F labels='type/{type},severity/{sev},effort/{eff},component/{comp}'")" \
        "a deferred GitLab issue carries the effort label too"
    assert_equals "yes" "$(has_fixed "$df" "glab api projects/:id/issues/{issue_number} | command grep -F 'Deferred from MR !{pr_number} (review cycle {cycle}, finding {n}).'")" \
        "the GitLab after-create check reads the published issue"
    assert_equals "yes" "$(has_fixed "$df" 'notes -F body=@.claude/tmp/deferred-report-{pr_number}-c{cycle}.md')" \
        "the GitLab report is published from a file"
    assert_equals "yes" "$(has_fixed "$df" "(and step 2's check) says \`MR !{pr_number}\`")" \
        "the GitLab before-create check looks for the MR trailer"
    assert_equals "yes" "$(has_fixed "$df" '**Start every line taken from a finding with `> `**')" \
        "finding text cannot start a line, so GitLab runs none of it as a quick action"
    assert_equals "yes" "$(has_fixed "$df" '--title "Deferred review finding {n} from PR #{pr_number} (review cycle {cycle})"')" \
        "the issue title is fixed apart from its numbers"
}

test_placeholder_scan_sees_finding_text() {
    local f="$WORKDIR/placeholders.md"
    command printf '%s\n' 'prose {finding.description}' '  ```text' '  {titles or none}' '  ```' \
        '   ```bash' '   gh issue create --title "{finding.title}" --label "{sev}"' \
        '   gh pr comment {pr_number} --body "<finding title>"' '   ```' 'prose {after}' \
        '```sh' 'gh issue create --title "$title" --body "$(cat f)"' '```' 'prose {between}' \
        '```' 'gh issue comment 1 --body "{untagged} `cat f`"' '```' >"$f"
    assert_equals "\$ <finding title> \` {finding.title} {pr_number} {sev} {untagged} " "$(fence_placeholders "$f")" \
        "tokens in bash, sh and untagged fences are listed; prose and text fences are not"
    command printf '%s\n' '~~~bash' '~~~' '  ````sh' '  ````' >"$f"
    assert_equals '```` ````sh ~~~ ~~~bash ' "$(fence_markers "$f")" \
        "tilde and longer fences are listed, so the live pin rejects them"
    command printf '%s\n' 'run `gh issue create --title "{finding.title}"` or `glab x "$t"`' \
        'prose {after}, `{not.a.command}`' >"$f"
    assert_equals "\$ {finding.title} " "$(inline_placeholders "$f")" \
        "inline gh and glab commands are scanned; other prose is not"
    command printf '%s\n' 'run `gh issue create --title' '"{finding.title}"` now, `glab' 'x <wrapped>`' \
        '' '```bash' 'gh pr view {fenced}' '```' >"$f"
    assert_equals "<wrapped> {finding.title} " "$(inline_placeholders "$f")" \
        "a command span that wraps is scanned; a fence is left to the fence scan"
    command printf '%s\n' 'text' '' '    gh issue create --title "{finding.title}"' '' \
        '```bash' 'gh pr view 1' '```' 'ghost `gh pr view`' >"$f"
    assert_equals '    gh issue create --title "{finding.title}"' "$(bare_commands "$f")" \
        "an indented gh command is listed; fenced and inline ones are not"
    command printf '%s\n' '    cd x && gh issue create --title "{t}"' '' '$ gh pr view' '' \
        '- glab api x' '' 'see `gh`, then' 'x; gh pr view' '' 'the high `gh pr view` path' >"$f"
    assert_equals '    cd x && gh issue create --title "{t}"|$ gh pr view|- glab api x|see `gh`, then x; gh pr view|' \
        "$(bare_commands "$f" | command tr '\n' '|')" \
        "a bare gh or glab is listed wherever it sits on the line"
    command printf '%s\n' '  ```text' '  gh issue create --title "{finding.title}"' '  ```' \
        '```text' '{titles or none}' '```' '```bash' 'gh pr view 1' '```' >"$f"
    assert_equals '  gh issue create --title "{finding.title}"' "$(bare_commands "$f")" \
        "a gh command in a text fence is listed; the text and bash fences beside it are not"
    command printf '%s\n' 'run `cd x && gh issue create --title "{finding.title}"` or `(glab x <y>)`' >"$f"
    assert_equals "<y> {finding.title} " "$(inline_placeholders "$f")" \
        "a code span is scanned even when gh or glab is not its first word"
}

run_test test_issue_recipe_fires "#1425 --body-file /tmp recipe -> 1"
run_test test_short_and_equals_forms_fire "-F / --body-file= -> 1, both named"
run_test test_quoted_path_fires "quoted --notes-file / --body-file -> 1"
run_test test_other_shared_scratch_fires "/var/tmp, /dev/shm, \$TMPDIR -> 1, all named"
run_test test_worktree_path_passes ".claude/tmp body path -> 0"
run_test test_scratch_recipes_fire "#1426 scratch recipes -> 1, all named"
run_test test_scratch_other_roots_fire "/var/tmp, /dev/shm, TMPDIR scratch -> 1"
run_test test_scratch_glued_spellings_fire "\${X:-/tmp/a}, -o/tmp/a, file://, quoted TMPDIR -> 1"
run_test test_scratch_variable_name_fires "{N} / \$N in the name -> 1"
run_test test_scratch_glob_name_fires "/tmp/*.txt, ?, [ab] -> 1; **/tmp/** -> 0"
run_test test_marker_never_excuses_publish_spellings "-F/tmp, =@/tmp, :-/tmp + scratch marker -> 1"
run_test test_scratch_contained_tmp_passes "in-tree tmp, bare /tmp -> 0"
run_test test_scratch_mktemp_template "mktemp template -> 0, plus fixed -> 1"
run_test test_scratch_marker "lint-allow-shared-tmp -> 0, not for a publish"
run_test test_both_rules_report "publish + scratch -> both reported"
run_test test_flag_inside_word_passes "flag fused into a word -> not a publish"
run_test test_grep_fixed_string_passes "grep -F /tmp/x f -> 0, gh -F /tmp/x -> 1"
run_test test_grep_reading_shared_file_is_scratch "grep -F pat /tmp/x -> 1, as scratch"
run_test test_excused_string_does_not_hide_a_shared_path "grep -F /tmp/x + any other shared path -> 1"
run_test test_quoted_grep_does_not_hide_publish "a title ending in grep -F beside gh -F -> 1, as a publish"
run_test test_unrecognized_short_f_is_publish "-F of any other command -> 1, as a publish"
run_test test_marker_exempts "lint-allow-shared-tmp-body -> 0"
run_test test_marker_exempts_only_its_own_line "marked + unmarked -> 1, unmarked named"
run_test test_empty_root_fails "0 files -> 1"
run_test test_missing_root_fails "nonexistent root -> 1"
run_test test_missing_tool_skips_77 "grep absent -> 77"
run_test test_grep_error_fails "grep exit 2 -> 1, never [ok]"
run_test test_live_tree_clean "live tree -> 0"
run_test test_live_protocol_checks_present "live before/after-create checks present"
run_test test_live_recipes_interpolate_no_finding_text "#1437 live recipes interpolate no finding text"
run_test test_placeholder_scan_sees_finding_text "#1437 the placeholder scan sees finding text"

generate_report
