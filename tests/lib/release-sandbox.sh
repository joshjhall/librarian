# shellcheck shell=bash
# Shared sandbox helpers for the release-toolchain test fragments
# (issue #564 — extracted from tests/validate-release.sh).
#
# Sourced by tests/validate-release.sh BEFORE its group fragments under
# tests/release/. Only helpers used by more than one group live here: the two
# sandbox constructors, the gh/cosign release-verification stubs (#1065), and
# the run_verify/need_jq runner the two verify-publish groups share. A group's
# own stubs (gc_stub_curl, run_git_automation, ...) stay in that group's fragment.
#
# Each sandbox is a fresh subdir under the module-level WORKDIR, so a per-helper
# RETURN trap (which would fire when the helper returns, before the test body
# runs) is unnecessary — WORKDIR is cleaned once when the suite exits.
#
# REPO_ROOT is defined by the entry point before it sources this file.

# shellcheck disable=SC2034  # WORKDIR is read by the group fragments

# Module-level scratch dir, cleaned up once when the suite exits. Each sandbox is
# a fresh subdir under it, so a per-helper RETURN trap (which would fire when the
# helper returns, before the test body runs) is unnecessary.
# Resolved to the PHYSICAL path: on macOS $TMPDIR is under /var, a symlink to
# /private/var, so `mktemp -d` returns /var/... while `git rev-parse
# --show-toplevel` (and realpath-based guards) report /private/var/... Code
# under test that prefix-matches the two spellings never matches (#932).
WORKDIR="$(command mktemp -d)"
WORKDIR="$(cd "$WORKDIR" && command pwd -P)"
trap 'command rm -rf "$WORKDIR"' EXIT

# Hermetic against the operator's shell. RELEASE_VERIFY_REQUIRE_COSIGN=1 is the
# kind of knob someone exports in a profile, and it turned 7 cosign-absent cases
# red on that host only, while CI stayed green (#1480). Every case starts from
# the verifier's defaults; a case that needs a knob sets it for its own call.
unset RELEASE_VERIFY_TIMEOUT RELEASE_VERIFY_INTERVAL RELEASE_VERIFY_CALL_BOUND \
    RELEASE_VERIFY_SKEW RELEASE_VERIFY_COSIGN_BOUND RELEASE_VERIFY_COSIGN \
    RELEASE_VERIFY_REQUIRE_COSIGN

# make_bin_sandbox <varname>
# Creates a fresh sandbox subdir with a copy of bin/ and a synthetic VERSION
# (1.2.3), and assigns its path to the caller's named variable. Enough for
# release.sh's pre-node error paths and for generate-release-notes.sh (which
# sources nothing).
make_bin_sandbox() {
    local __out="$1"
    local dir
    dir="$(command mktemp -d "$WORKDIR/sandbox.XXXXXX")" || return 1
    command cp -R "$REPO_ROOT/bin" "$dir/bin"
    command printf '1.2.3\n' >"$dir/VERSION"
    printf -v "$__out" '%s' "$dir"
}

# make_full_sandbox <varname>
# As make_bin_sandbox, plus the manifests and validator release.sh stamps on its
# happy path: tests/validate-manifests.mjs, .claude-plugin/, and plugins/. The
# copied manifests are internally valid; release.sh restamps them all to the new
# version, so the initial VERSION≠manifest skew is harmless.
make_full_sandbox() {
    local __out="$1"
    local dir
    dir="$(command mktemp -d "$WORKDIR/sandbox.XXXXXX")" || return 1
    command cp -R "$REPO_ROOT/bin" "$dir/bin"
    command mkdir -p "$dir/tests"
    command cp "$REPO_ROOT/tests/validate-manifests.mjs" "$dir/tests/"
    command cp -R "$REPO_ROOT/.claude-plugin" "$dir/.claude-plugin"
    command cp -R "$REPO_ROOT/plugins" "$dir/plugins"
    command printf '1.2.3\n' >"$dir/VERSION"
    printf -v "$__out" '%s' "$dir"
}

# --- gh stub for the release-publish verification (#1065) -------------------
#
# Used by 40-git-automation.sh (the --full-auto defer path end to end),
# 45-release-verify.sh and 46-release-verify-cosign.sh (verify_ci_release
# directly), so it lives here.

# A fixed 40-hex commit the git stubs report for `rev-parse v<tag>^{commit}`.
# shellcheck disable=SC2034  # read by the fragments
RELEASE_TAG_SHA="aaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaa"

# write_gh_release_stub <stubdir> <sandbox>
# Writes <stubdir>/gh. Each call is logged to <sandbox>/gh_calls. `release create`
# touches <sandbox>/gh_called and exits with ghfx/release_create.rc (default 0).
# Every other `gh A B` reads fixtures under <sandbox>/ghfx/ named A_B:
#   A_B.err  copied to stderr     A_B.rc  exit status (default 0)
#   A_B.json the response. The caller's --jq filter is applied with REAL jq, so
#            the production filter (run selection by headSha, the TSV row, the
#            failing-job list) is under test, not echoed back by the stub.
#   A_B.sleep  seconds to sleep before answering, so a case can push a call past
#            RELEASE_VERIFY_CALL_BOUND and exercise the bounded_run timeout path.
# `release download` writes each --pattern as a 1-byte file into --dir, unless
# ghfx/release_download.rc is non-zero (a failed download writes nothing). A
# pattern named in ghfx/release_download.empty is written as a 0-byte file: a
# download that "succeeds" without the bytes.
# Sequenced fixtures: on the Kth call of a key, A_B.K.{json,rc,err,sleep} wins over
# the plain file when it exists. This lets one case script a run that is listed late,
# goes in_progress -> completed, or has gh fail once and then recover.
write_gh_release_stub() {
    local stub="$1" sb="$2"
    command mkdir -p "$stub" "$sb/ghfx"
    command cat >"$stub/gh" <<EOF
#!/bin/sh
fx="$sb/ghfx"
printf '%s\n' "\$*" >>"$sb/gh_calls"
key="\$1_\$2"
if [ "\$key" = release_create ]; then
    touch "$sb/gh_called"
    exit "\$(cat "\$fx/release_create.rc" 2>/dev/null || echo 0)"
fi
q="" prev="" dir="" pats=""
for a in "\$@"; do
    [ "\$prev" = "--jq" ] && q="\$a"
    [ "\$prev" = "--dir" ] && dir="\$a"
    [ "\$prev" = "--pattern" ] && pats="\$pats \$a"
    prev="\$a"
done
if [ "\$key" = release_download ]; then
    [ -f "\$fx/release_download.err" ] && cat "\$fx/release_download.err" >&2
    rc="\$(cat "\$fx/release_download.rc" 2>/dev/null || echo 0)"
    [ "\$rc" = 0 ] || exit "\$rc"
    for p in \$pats; do
        if grep -Fx "\$p" "\$fx/release_download.empty" >/dev/null 2>&1; then : >"\$dir/\$p"; else printf x >"\$dir/\$p"; fi
    done
    exit 0
fi
n="\$(cat "\$fx/\$key.count" 2>/dev/null || echo 0)"
n=\$((n + 1))
echo "\$n" >"\$fx/\$key.count"
pick() { if [ -f "\$fx/\$key.\$n.\$1" ]; then echo "\$fx/\$key.\$n.\$1"; else echo "\$fx/\$key.\$1"; fi; }
s="\$(pick sleep)"
[ -f "\$s" ] && sleep "\$(cat "\$s")"
[ -f "\$(pick err)" ] && cat "\$(pick err)" >&2
rc="\$(cat "\$(pick rc)" 2>/dev/null || echo 0)"
[ "\$rc" = 0 ] || exit "\$rc"
# gh >= 2.106 hints on stderr even on success, the only place seen; no parse may read it (#1302).
printf 'hint: use this instead of polling:\n    gh event listen --resource x\n' >&2
body="\$(pick json)"
[ -f "\$body" ] || exit 0
if [ -n "\$q" ]; then jq -r "\$q" "\$body"; else cat "\$body"; fi
EOF
    command chmod +x "$stub/gh"
}

# gh_fixture_run <sandbox> <status> <conclusion> [sha] [createdAt]
# One release.yml run (id 42) at <sha> (default RELEASE_TAG_SHA), served by both
# `run list` and `run view`. createdAt defaults to 2099-01-01, which is always
# after the push, so it clears verify_ci_release's creation floor. Pass a past
# date for a run left over from an earlier push. A failed conclusion gives it a failed `validate`
# job and a skipped `publish` job, which is the v0.15.0 shape.
gh_fixture_run() {
    local sb="$1" st="$2" concl="$3" sha="${4:-$RELEASE_TAG_SHA}" created="${5:-2099-01-01T00:00:00Z}"
    local jobs='[{"name":"validate","conclusion":"success"},{"name":"publish","conclusion":"success"}]'
    [ "$concl" = success ] || [ -z "$concl" ] ||
        jobs='[{"name":"Validate tagged tree (10-portability)","conclusion":"'"$concl"'"},{"name":"Publish GitHub Release","conclusion":"skipped"}]'
    local run='{"databaseId":42,"headSha":"'"$sha"'","createdAt":"'"$created"'","status":"'"$st"'","conclusion":"'"$concl"'","url":"https://github.com/joshjhall/librarian/actions/runs/42","jobs":'"$jobs"'}'
    command mkdir -p "$sb/ghfx"
    command printf '[%s]\n' "$run" >"$sb/ghfx/run_list.json"
    command printf '%s\n' "$run" >"$sb/ghfx/run_view.json"
}

# gh_fixture_release <sandbox> <version> <asset...>
# The Release object for v<version> with exactly the named assets. An asset is
# `name` (size 1024), `name=N` (size N), or `name=` (no size field at all).
gh_fixture_release() {
    local sb="$1" v="$2" assets="" a n sz
    shift 2
    for a in "$@"; do
        n="${a%%=*}" sz=1024
        case "$a" in *=*) sz="${a#*=}" ;; esac
        if [ -n "$sz" ]; then
            assets="$assets${assets:+,}{\"name\":\"$n\",\"size\":$sz}"
        else
            assets="$assets${assets:+,}{\"name\":\"$n\"}"
        fi
    done
    command mkdir -p "$sb/ghfx"
    command printf '{"tagName":"v%s","assets":[%s]}\n' "$v" "$assets" >"$sb/ghfx/release_view.json"
}

# gh_fixture_published <sandbox> <version>
# The happy path: a green run at the tag's commit plus both signed assets.
gh_fixture_published() {
    gh_fixture_run "$1" completed success
    gh_fixture_release "$1" "$2" "librarian-$2.tar.gz" "librarian-$2.tar.gz.sigstore.json"
}

# write_cosign_stub <stubdir> <sandbox>
# Writes <stubdir>/cosign. Each call's arguments go to <sandbox>/cosign_calls.
# It sleeps ghfx/cosign.sleep seconds if present, prints ghfx/cosign.out (default
# "Verified OK") to stderr like the real cosign, and exits ghfx/cosign.rc
# (default 0).
write_cosign_stub() {
    local stub="$1" sb="$2"
    command mkdir -p "$stub" "$sb/ghfx"
    command cat >"$stub/cosign" <<EOF
#!/bin/sh
fx="$sb/ghfx"
printf '%s\n' "\$*" >>"$sb/cosign_calls"
[ -f "\$fx/cosign.sleep" ] && sleep "\$(cat "\$fx/cosign.sleep")"
if [ -f "\$fx/cosign.out" ]; then cat "\$fx/cosign.out" >&2; else echo "Verified OK" >&2; fi
exit "\$(cat "\$fx/cosign.rc" 2>/dev/null || echo 0)"
EOF
    command chmod +x "$stub/cosign"
}

# use_fake_clock — make verify-publish.sh's deadline independent of real time
# (#1852). Call it after sourcing that file, in the same subshell. An unset
# SECONDS loses its special meaning, so it stays still until _vp_pause moves it:
# the number of polls before the deadline depends only on the two knobs, however
# slow the machine is. A deadline that never fires would now spin instead of
# wait, so the guard ends the run with a status no case expects.
use_fake_clock() {
    unset SECONDS
    SECONDS=0
    FAKE_PAUSES=0
    _vp_pause() {
        SECONDS=$((SECONDS + $1))
        FAKE_PAUSES=$((FAKE_PAUSES + 1))
        [ "$FAKE_PAUSES" -lt 20 ] && return 0
        command echo "fake clock: still polling after $FAKE_PAUSES pauses (${SECONDS}s), the deadline never fired" >&2
        exit 99
    }
}

# run_verify <sandbox> [timeout]
# Sources verify-publish.sh in a subshell with stub gh/git first on PATH and runs
# verify_ci_release 9.9.9. Echoes stdout+stderr and keeps the exit code.
# A sandbox file named `no_tag` makes the git stub resolve the tag to nothing.
# RV_EPOCH, when set, is passed as the push epoch (the creation floor's base).
# RV_COSIGN=stub points RELEASE_VERIFY_COSIGN at write_cosign_stub's stub;
# otherwise it names a command that does not exist, so the real cosign a host
# may have on PATH never runs against stub data (cosign absent).
# The deadline and the polls run on use_fake_clock. RV_CLOCK=real keeps the real
# one: only for a case that ends on its fixtures, never on the deadline.
run_verify() {
    local sb="$1" tmo="${2:-2}" stub="$1/stubbin" cosign="cosign-absent-in-tests"
    write_gh_release_stub "$stub" "$sb"
    if [ "${RV_COSIGN:-}" = stub ]; then
        write_cosign_stub "$stub" "$sb"
        cosign="$stub/cosign"
    fi
    command cat >"$stub/git" <<EOF
#!/bin/sh
[ -e "$sb/no_tag" ] && exit 128
[ "\$1" = rev-parse ] && echo "$RELEASE_TAG_SHA"
exit 0
EOF
    command chmod +x "$stub/git"
    (
        PATH="$stub:$PATH" GH_REPO="joshjhall/librarian"
        RELEASE_VERIFY_TIMEOUT="$tmo" RELEASE_VERIFY_INTERVAL="${RV_INTERVAL:-1}"
        RELEASE_VERIFY_COSIGN="$cosign"
        export PATH GH_REPO RELEASE_VERIFY_TIMEOUT RELEASE_VERIFY_INTERVAL RELEASE_VERIFY_COSIGN
        # shellcheck source=bin/lib/release/verify-publish.sh
        source "$REPO_ROOT/bin/lib/release/verify-publish.sh"
        [ "${RV_CLOCK:-fake}" = real ] || use_fake_clock
        verify_ci_release 9.9.9 "${RV_EPOCH:-}"
    ) 2>&1
}

# need_jq — skip the case when jq is absent. CI installs it (ci.yml).
need_jq() {
    command -v jq >/dev/null 2>&1 && return 0
    skip_test "jq not installed (the gh stub applies the real --jq filters)"
    return 1
}
