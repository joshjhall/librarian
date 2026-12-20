#!/usr/bin/env bash
# Confirm that release.yml actually published a tag's signed GitHub Release (#1065).
#
# Sourced by bin/lib/release/git-automation.sh, which calls this on --full-auto
# after it pushes the tag. Handing the publish to CI is deliberate: only CI can
# keyless-sign. Until #1065 the script never checked that CI did it. It printed
# "release.yml will publish the signed GitHub release" and exited 0. For v0.15.0
# that was false: validate timed out, publish was skipped, and no Release
# existed. This file replaces that guess with an observation.
#
# Expected variables from the parent script:
#   GH_REPO  (e.g. joshjhall/librarian)
#
# Tunables (environment; integer seconds):
#   RELEASE_VERIFY_TIMEOUT     overall deadline   (default 2700 = validate 20m
#                              + publish 10m + runner queue)
#   RELEASE_VERIFY_INTERVAL    pause between polls (default 20)
#   RELEASE_VERIFY_CALL_BOUND  bound on ONE gh call (default 60)
#   RELEASE_VERIFY_SKEW        clock-skew allowance on the creation floor (default 60)
#
# verify_ci_release <version> [pushed_epoch] — exit status:
#   0  the run succeeded AND the Release exists with both expected assets
#   1  a failure was OBSERVED: the run failed, was cancelled, or timed out, or it
#      was green but the Release or an asset is missing
#   2  the outcome could NOT be observed: gh is absent, the deadline passed while
#      the run was still running, or gh never answered. This is not a pass and
#      not a fail, and the message says which case it is.
#
# Every gh call is bounded with bin/bounded-run.sh, never GNU timeout (CLAUDE.md
# § Runtime policy). bash-3.2 clean.

# Pure bash path math (no dirname): this must load even under a stripped PATH,
# so the gh-absent case can still report "not verified" instead of crashing.
_vp_dir="${BASH_SOURCE[0]}"
case "$_vp_dir" in
    */*) _vp_dir="${_vp_dir%/*}" ;;
    *) _vp_dir=. ;; # sourced by a slash-less name: `%/*` would return it unchanged
esac
# shellcheck source=bin/bounded-run.sh
. "$_vp_dir/../../bounded-run.sh"
unset _vp_dir

# Subshell body: the stderr temp file is cleaned up by an EXIT trap scoped to
# this call, and every `exit` below is this function's return status.
verify_ci_release() (
    v="$1"
    pushed_epoch="${2:-}"
    tag="v$v"
    timeout="${RELEASE_VERIFY_TIMEOUT:-2700}"
    interval="${RELEASE_VERIFY_INTERVAL:-20}"
    call_bound="${RELEASE_VERIFY_CALL_BOUND:-60}"
    skew="${RELEASE_VERIFY_SKEW:-60}"
    actions_url="https://github.com/${GH_REPO}/actions/workflows/release.yml"
    release_url="https://github.com/${GH_REPO}/releases/tag/$tag"

    # not_verified <reason...> — the outcome is unknown, not a pass. Always rc 2.
    not_verified() {
        command echo "✗ Tag $tag was pushed, but the release is NOT verified: $*" >&2
        command echo "  Check it yourself: $actions_url" >&2
        command echo "  Then confirm: gh release view $tag   (must list librarian-$v.tar.gz and its .sigstore.json)" >&2
        exit 2
    }

    for knob in "$timeout" "$interval" "$call_bound" "$skew"; do
        case "$knob" in
            '' | *[!0-9]*) not_verified "RELEASE_VERIFY_* must be integer seconds, got '$knob'" ;;
        esac
    done
    command -v gh >/dev/null 2>&1 || not_verified "gh CLI not found, so release.yml's outcome cannot be observed"
    bounded_run_available || not_verified "sleep/mktemp/cat unavailable, so gh calls cannot be bounded"

    # Creation floor. Pinning to the commit (below) does not exclude an OLD run
    # at the SAME commit, which is what a delete-and-re-push of an unchanged tag
    # leaves behind. GitHub may not list the new run yet, so the first poll would
    # return the stale completed run and report its verdict. Only a run created
    # at or after the push (minus a clock-skew allowance) counts. The caller
    # passes the epoch it took just before `git push origin <tag>`. Without it,
    # "now" is the floor.
    [ -n "$pushed_epoch" ] || pushed_epoch="$(command date +%s 2>/dev/null)"
    case "$pushed_epoch" in
        '' | *[!0-9]*) not_verified "no usable push time for the run creation floor (got '$pushed_epoch')" ;;
    esac
    floor=$((pushed_epoch - skew))

    # Pin the run to the tag's COMMIT, not just the tag name. If a tag is deleted
    # and re-pushed (the remedy this file's own failure message suggests), the
    # older run for the same tag name is still listed. Taking the newest run by
    # name could report that stale run's verdict.
    sha="$(git rev-parse "$tag^{commit}" 2>/dev/null)"
    case "$sha" in
        '' | *[!0-9a-f]*) not_verified "cannot resolve $tag to a commit (git rev-parse $tag^{commit})" ;;
    esac

    errf="$(command mktemp)" || not_verified "mktemp failed"
    trap 'command rm -f "$errf"' EXIT

    # gh_call ARGS... — one bounded gh call; stdout to stdout, stderr kept in
    # $errf. A timeout (124) is rewritten into a readable error.
    gh_call() {
        local rc=0
        bounded_run "$call_bound" gh "$@" 2>"$errf" || rc=$?
        [ "$rc" -eq 124 ] && command echo "gh $1 $2 did not answer within ${call_bound}s" >"$errf"
        return "$rc"
    }

    # One TSV row: id, status, conclusion, url. While the run is in progress gh
    # leaves conclusion empty, and `read` would collapse an empty TSV column. So
    # it is printed as "-".
    jq_row='[(.databaseId|tostring), .status, (if (.conclusion // "") == "" then "-" else .conclusion end), .url] | @tsv'

    command echo "Waiting for release.yml to publish $tag (up to ${timeout}s)..."
    start=$SECONDS
    run_id="" status="" conclusion="" run_url="" last_err="" last_ok=false
    while :; do
        row="" rc=0
        if [ -z "$run_id" ]; then
            row="$(gh_call run list --repo "$GH_REPO" --workflow release.yml --branch "$tag" \
                --event push --limit 20 --json databaseId,headSha,createdAt,status,conclusion,url \
                --jq "[.[] | select(.headSha == \"$sha\" and ((.createdAt | fromdateiso8601) >= $floor))][0] | select(. != null) | $jq_row")" || rc=$?
        else
            row="$(gh_call run view "$run_id" --repo "$GH_REPO" \
                --json databaseId,status,conclusion,url --jq "$jq_row")" || rc=$?
        fi
        last_ok=false
        [ "$rc" -eq 0 ] && last_ok=true
        if [ "$rc" -eq 0 ] && [ -n "$row" ]; then
            IFS="$(command printf '\t')" read -r run_id status conclusion run_url <<EOF
$row
EOF
            [ "$status" = "completed" ] && break
        elif [ "$rc" -ne 0 ]; then
            last_err="$(command head -n 3 "$errf" 2>/dev/null)"
        fi
        if [ $((SECONDS - start)) -ge "$timeout" ]; then
            if [ -n "$run_id" ] && [ "$last_ok" = false ]; then
                # The run was found, but the latest polls failed, so its current
                # state is unknown. Do not claim it is still running.
                command echo "✗ Tag $tag was pushed, but the release is NOT verified: gh stopped answering about run $run_id (last observed status: $status)." >&2
                command echo "  Last gh error: ${last_err:-unknown}" >&2
                command echo "  Check it: gh run view $run_id --repo $GH_REPO   ($run_url)" >&2
                exit 2
            fi
            if [ -n "$run_id" ]; then
                command echo "… release.yml run for $tag is STILL RUNNING after ${timeout}s (status: $status). It has NOT failed." >&2
                command echo "  The tag exists. The release is not verified yet." >&2
                command echo "  Watch it: gh run watch $run_id --repo $GH_REPO   ($run_url)" >&2
                exit 2
            fi
            not_verified "no release.yml run for $tag at ${sha}, created since the push, observed within ${timeout}s${last_err:+ (last gh error: $last_err)}"
        fi
        command sleep "$interval"
    done

    if [ "$conclusion" != "success" ]; then
        command echo "✗ release.yml run for $tag concluded '$conclusion'. Tag $tag EXISTS, but the GitHub Release does NOT." >&2
        command echo "  Run: $run_url" >&2
        failed_jobs="$(gh_call run view "$run_id" --repo "$GH_REPO" --json jobs \
            --jq '.jobs[] | select(.conclusion != "success" and .conclusion != "skipped") | "\(.name) (\(.conclusion))"')" ||
            failed_jobs=""
        if [ -n "$failed_jobs" ]; then
            command echo "  Failing job(s):" >&2
            command printf '%s\n' "$failed_jobs" | command sed 's/^/    - /' >&2
        else
            command echo "  Failing job(s): could not be listed. Open the run URL above." >&2
        fi
        command echo "  Fix: if it was transient, gh run rerun $run_id --failed --repo $GH_REPO" >&2
        command echo "       otherwise fix the cause, delete the tag, re-tag the fixed commit, and push it:" >&2
        command echo "       git push --delete origin $tag && git tag -d $tag && git tag -a $tag -m 'Release version $v' && git push origin $tag" >&2
        command echo "  Consumers on releases/latest stay on the previous version until this is fixed." >&2
        exit 1
    fi

    # The run succeeded, but a green run that published nothing is exactly the
    # case #1065 was filed for, so check the Release object and its assets.
    rc=0
    assets="$(gh_call release view "$tag" --repo "$GH_REPO" --json assets --jq '.assets[].name')" || rc=$?
    if [ "$rc" -ne 0 ]; then
        if command grep -i 'not found' "$errf" >/dev/null 2>&1; then
            command echo "✗ release.yml run for $tag succeeded, but NO GitHub Release exists for the tag." >&2
            command echo "  Run: $run_url" >&2
            command echo "  Tag $tag EXISTS; the publish job created nothing. Inspect the run, then re-run it." >&2
            exit 1
        fi
        not_verified "run succeeded but the Release could not be read ($(command head -n 3 "$errf" 2>/dev/null))"
    fi
    missing=""
    for want in "librarian-$v.tar.gz" "librarian-$v.tar.gz.sigstore.json"; do
        found=false
        while IFS= read -r name; do
            [ "$name" = "$want" ] && found=true
        done <<EOF
$assets
EOF
        [ "$found" = true ] || missing="$missing $want"
    done
    if [ -n "$missing" ]; then
        command echo "✗ release.yml run for $tag succeeded and the Release exists, but assets are missing:$missing" >&2
        command echo "  Release: $release_url" >&2
        command echo "  Run: $run_url" >&2
        command echo "  The release is unsigned or incomplete. Re-run the publish job: gh run rerun $run_id --repo $GH_REPO" >&2
        exit 1
    fi

    # Say exactly what was observed. The asset NAMES are checked, not the
    # signature: verifying the bundle is `cosign verify-blob` (README §
    # "Verifying a release"), which this step does not run.
    command echo "✓ Release $tag published and verified: release.yml succeeded and the Release lists librarian-$v.tar.gz + its .sigstore.json"
    command echo "  (asset names checked; the signature itself is not verified here): $release_url"
    exit 0
)
