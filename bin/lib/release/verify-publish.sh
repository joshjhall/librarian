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
#   RELEASE_VERIFY_COSIGN_BOUND bound on the cosign verify-blob call (default 120:
#                              a first run also fetches the Sigstore TUF root)
#   RELEASE_VERIFY_COSIGN      the cosign command (default `cosign`). When it is
#                              not found the signature is NOT verified, and the
#                              success line says so (#1470).
#   RELEASE_VERIFY_REQUIRE_COSIGN  0 (default) or 1. The caller reads only the
#                              exit code, so with cosign absent exit 0 cannot
#                              say "NOT verified". Set 1 and a missing cosign
#                              is exit 2 instead (#1480). Any other value fails
#                              loud (exit 2) before the first gh call.
#
# verify_ci_release <version> [pushed_epoch] — exit status:
#   0  the run succeeded AND the Release exists with both expected assets, each
#      non-empty, AND (when cosign is available) `cosign verify-blob` accepts the
#      bundle for the tarball under release.yml's identity (README § "Verifying a
#      release"). Without cosign, exit 0 says the signature was NOT verified,
#      unless RELEASE_VERIFY_REQUIRE_COSIGN=1, which makes that case exit 2.
#   1  a failure was OBSERVED: the run failed, was cancelled, or timed out, or it
#      was green but the Release or an asset is missing or empty, or cosign
#      printed a recognised verification failure (signature, identity, bundle)
#   2  the outcome could NOT be observed: gh is absent, the deadline passed while
#      the run was still running, gh never answered, the assets could not be
#      downloaded for verification, cosign is absent while
#      RELEASE_VERIFY_REQUIRE_COSIGN=1, or cosign hit its bound or failed without
#      a verdict (offline, TUF/Rekor fetch, TLS, anything unrecognised). This is not a pass and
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

# _vp_pause <seconds> — the wait between two polls. Its own function so a test
# can advance a fake clock here instead of waiting (run_verify in
# tests/lib/release-sandbox.sh, #1852).
_vp_pause() { command sleep "$1"; }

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
    cosign_bound="${RELEASE_VERIFY_COSIGN_BOUND:-120}"
    cosign="${RELEASE_VERIFY_COSIGN:-cosign}"
    require_cosign="${RELEASE_VERIFY_REQUIRE_COSIGN:-0}"
    actions_url="https://github.com/${GH_REPO}/actions/workflows/release.yml"
    release_url="https://github.com/${GH_REPO}/releases/tag/$tag"

    # not_verified <reason...> — the outcome is unknown, not a pass. Always rc 2.
    not_verified() {
        command echo "✗ Tag $tag was pushed, but the release is NOT verified: $*" >&2
        command echo "  Check it yourself: $actions_url" >&2
        command echo "  Then confirm: gh release view $tag   (must list librarian-$v.tar.gz and its .sigstore.json)" >&2
        exit 2
    }

    for knob in "$timeout" "$interval" "$call_bound" "$skew" "$cosign_bound"; do
        case "$knob" in
            '' | *[!0-9]*) not_verified "RELEASE_VERIFY_* must be integer seconds, got '$knob'" ;;
        esac
    done
    case "$require_cosign" in
        0 | 1) ;;
        *) not_verified "RELEASE_VERIFY_REQUIRE_COSIGN must be 0 or 1, got '$require_cosign'" ;;
    esac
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
    dl=""
    trap 'command rm -f "$errf"; [ -z "$dl" ] || command rm -rf "$dl"' EXIT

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
        _vp_pause "$interval"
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
    # One `name<TAB>size` row per asset. A missing size prints "-" (an empty
    # TSV column would collapse under read) and is treated as not-positive.
    assets="$(gh_call release view "$tag" --repo "$GH_REPO" --json assets \
        --jq '.assets[] | "\(.name)\t\(.size // "-")"')" || rc=$?
    if [ "$rc" -ne 0 ]; then
        if command grep -i 'not found' "$errf" >/dev/null 2>&1; then
            command echo "✗ release.yml run for $tag succeeded, but NO GitHub Release exists for the tag." >&2
            command echo "  Run: $run_url" >&2
            command echo "  Tag $tag EXISTS; the publish job created nothing. Inspect the run, then re-run it." >&2
            exit 1
        fi
        not_verified "run succeeded but the Release could not be read ($(command head -n 3 "$errf" 2>/dev/null))"
    fi
    tarball="librarian-$v.tar.gz"
    bundle="$tarball.sigstore.json"
    missing="" empty=""
    for want in "$tarball" "$bundle"; do
        found=false size=""
        while IFS="$(command printf '\t')" read -r name sz; do
            [ "$name" = "$want" ] && found=true size="$sz"
        done <<EOF
$assets
EOF
        if [ "$found" != true ]; then
            missing="$missing $want"
            continue
        fi
        # A zero-byte asset (a misconfigured publish, or a hand upload) carries
        # the right name and nothing else. Any size that is not a positive
        # integer counts as empty: the name alone proves nothing (#1470).
        case "$size" in
            '' | *[!0-9]* | 0) empty="$empty $want ($size bytes)" ;;
        esac
    done
    if [ -n "$missing" ]; then
        command echo "✗ release.yml run for $tag succeeded and the Release exists, but assets are missing:$missing" >&2
        command echo "  Release: $release_url" >&2
        command echo "  Run: $run_url" >&2
        command echo "  The release is unsigned or incomplete. Re-run the publish job: gh run rerun $run_id --repo $GH_REPO" >&2
        exit 1
    fi
    if [ -n "$empty" ]; then
        command echo "✗ release.yml run for $tag succeeded and the Release exists, but assets are empty:$empty" >&2
        command echo "  Release: $release_url" >&2
        command echo "  Run: $run_url" >&2
        command echo "  The release is unsigned or incomplete. Re-run the publish job: gh run rerun $run_id --repo $GH_REPO" >&2
        exit 1
    fi

    published="✓ Release $tag published: release.yml succeeded and the Release lists non-empty $tarball + its .sigstore.json"

    # Without cosign the bundle cannot be checked. Say so: the names and sizes
    # are all that was observed, and exit 0 must not read as a verified signature.
    # With RELEASE_VERIFY_REQUIRE_COSIGN=1 the caller has said exit 0 must mean
    # a verified signature, so a missing cosign is "could not check" (2) (#1480).
    if ! command -v "$cosign" >/dev/null 2>&1; then
        [ "$require_cosign" = 1 ] &&
            not_verified "RELEASE_VERIFY_REQUIRE_COSIGN=1, but cosign ('$cosign') was not found, so the signature was NOT verified (the assets exist and are non-empty)"
        command echo "$published"
        command echo "  (asset names and sizes checked; cosign not found, so the signature was NOT verified): $release_url"
        exit 0
    fi

    # Verify the bundle exactly as README § "Verifying a release" tells a
    # consumer to: same identity (release.yml at this tag) and OIDC issuer.
    dl="$(command mktemp -d)" || {
        dl=""
        not_verified "mktemp -d failed, so the assets could not be downloaded for cosign"
    }
    rc=0
    gh_call release download "$tag" --repo "$GH_REPO" --dir "$dl" \
        --pattern "$tarball" --pattern "$bundle" >/dev/null || rc=$?
    if [ "$rc" -ne 0 ] || [ ! -s "$dl/$tarball" ] || [ ! -s "$dl/$bundle" ]; then
        not_verified "the assets could not be downloaded for cosign verify-blob (rc $rc: $(command head -n 3 "$errf" 2>/dev/null))"
    fi
    identity="https://github.com/${GH_REPO}/.github/workflows/release.yml@refs/tags/$tag"
    rc=0
    bounded_run "$cosign_bound" "$cosign" verify-blob \
        --bundle "$dl/$bundle" \
        --certificate-identity "$identity" \
        --certificate-oidc-issuer https://token.actions.githubusercontent.com \
        "$dl/$tarball" >"$errf" 2>&1 || rc=$?
    if [ "$rc" -eq 124 ]; then
        not_verified "cosign verify-blob did not finish within ${cosign_bound}s"
    fi
    # cosign exits 1 for a bad signature AND for a network failure (no TUF
    # root, no Rekor, a proxy or TLS error), so the exit code cannot tell a
    # tampered release from an offline host. Only a message cosign prints for a
    # verification verdict is an observed failure; anything else is "could not
    # check". Messages measured on cosign v3 against a real release (#1470):
    #   tampered blob   failed to verify signature: … invalid signature …
    #   wrong identity  failed to verify certificate identity: no matching CertificateIdentity found …
    #   wrong issuer    (same line, "expected issuer value …")
    #   cert-less bundle  bundle does not contain cert for verification …
    #   offline         … tuf refresh failed: Get "https://tuf-repo-cdn…": … connection refused
    #                   (or "…: Forbidden", or "…: no such host")
    # No transport error can arrive wrapped in a verdict (#1482, cosign v3.1.6).
    # With a bundle, cosign contacts only the TUF CDN, never Rekor, Fulcio or the
    # TSA. It refreshes TUF on every run, even with a fresh cache, in "setting
    # trusted material", BEFORE it checks the signature. So offline, a tampered
    # blob prints the same tuf line as a good one: docs/verification/
    # cosign-transport-errors-e2e-1482.md.
    # Quote the line that decided it, not line 1: cosign may print a warning
    # before its error. `grep -m 1` reads a file, so no SIGPIPE/pipefail risk.
    # The quoted line can carry values from the downloaded certificate (the
    # `got "<SAN>"` of an identity mismatch), so it is reduced to printable
    # ASCII before it reaches the operator's terminal. An allow-list, not a
    # deny-list: a byte tool cannot strip a MULTIBYTE control (a UTF-8 C1 CSI
    # such as U+009B, a bidi override such as U+202E), but it can replace every
    # byte outside 0x20-0x7E with '?'. Pure ASCII also keeps the 400 cap from
    # splitting a character.
    printable() { LC_ALL=C command tr -d '\n' | LC_ALL=C command tr -c '\040-\176' '?' | command cut -c 1-400; }
    if [ "$rc" -ne 0 ]; then
        verdict="$(command grep -F -m 1 \
            -e 'failed to verify signature' \
            -e 'failed to verify certificate identity' \
            -e 'bundle does not contain cert' \
            "$errf" 2>/dev/null | printable)"
        if [ -z "$verdict" ]; then
            reason="$(command grep -m 1 '^Error:' "$errf" 2>/dev/null | printable)"
            [ -n "$reason" ] || reason="$(command head -n 1 "$errf" 2>/dev/null | printable)"
            [ -n "$reason" ] || reason="(cosign printed nothing)"
            not_verified "cosign verify-blob could not reach a verdict (exit $rc), so the signature was NOT verified: $reason"
        fi
        command echo "✗ release.yml run for $tag succeeded and both assets exist, but signature verification FAILED (cosign verify-blob exit $rc)." >&2
        command echo "  cosign said: $verdict" >&2
        command echo "  Expected signer: $identity" >&2
        command echo "  Release: $release_url" >&2
        command echo "  Run: $run_url" >&2
        command echo "  Do NOT announce this release: its bundle does not verify the tarball." >&2
        exit 1
    fi
    command echo "$published"
    command echo "  (signature verified with cosign verify-blob against $identity): $release_url"
    exit 0
)
