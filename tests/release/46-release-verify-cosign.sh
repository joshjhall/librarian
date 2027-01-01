# shellcheck shell=bash
# Group D3 — verify-publish.sh asset and signature integrity (#1470), and the
# RELEASE_VERIFY_REQUIRE_COSIGN knob (#1480).
#
# Split out of 45-release-verify.sh (#1481). 45- pins how verify_ci_release finds
# and polls the release run; these cases pin what it checks once the Release
# exists: non-zero asset sizes, the cosign verify-blob verdict (verified, rejected,
# offline, unknown, timed out), the asset download, and the sanitising and capping
# of quoted cosign output.
#
# Sourced by tests/validate-release.sh after tests/lib/release-sandbox.sh, which
# provides run_verify, need_jq, write_cosign_stub and the gh_fixture_* helpers.

# --- asset sizes and the sigstore bundle (#1470) ------------------------------

# The two zero-size shapes: a 0-byte tarball and a 0-byte bundle. Each carries
# the right NAME, which is all the check looked at before #1470.
test_release_verify_zero_size_asset() {
    need_jq || return 0
    local sb out rc which
    for which in tarball bundle; do
        make_bin_sandbox sb
        gh_fixture_run "$sb" completed success
        if [ "$which" = tarball ]; then
            gh_fixture_release "$sb" 9.9.9 "librarian-9.9.9.tar.gz=0" "librarian-9.9.9.tar.gz.sigstore.json"
        else
            gh_fixture_release "$sb" 9.9.9 "librarian-9.9.9.tar.gz" "librarian-9.9.9.tar.gz.sigstore.json=0"
        fi
        rc=0
        out="$(RV_COSIGN=stub run_verify "$sb")" || rc=$?
        assert_exit 1 "$rc" "zero-size $which → exit 1"
        assert_contains "$out" "assets are empty:" "$which: states an asset is empty"
        assert_contains "$out" "(0 bytes)" "$which: names the size"
        assert_not_contains "$out" "Release v9.9.9 published:" "$which: never claims success"
        assert_true "[ ! -e '$sb/cosign_calls' ]" "$which: an empty asset fails before cosign runs"
    done
}

test_release_verify_size_field_absent() {
    need_jq || return 0
    local sb out rc=0
    make_bin_sandbox sb
    gh_fixture_run "$sb" completed success
    # No size field at all: unknown is not "non-empty".
    gh_fixture_release "$sb" 9.9.9 "librarian-9.9.9.tar.gz=" "librarian-9.9.9.tar.gz.sigstore.json"
    out="$(run_verify "$sb")" || rc=$?
    assert_exit 1 "$rc" "an asset with no size → exit 1"
    assert_contains "$out" "librarian-9.9.9.tar.gz (- bytes)" "names the sizeless asset"
}

test_release_verify_cosign_verified() {
    need_jq || return 0
    local sb out rc=0
    make_bin_sandbox sb
    gh_fixture_published "$sb" 9.9.9
    out="$(RV_COSIGN=stub run_verify "$sb")" || rc=$?
    assert_exit 0 "$rc" "cosign accepts the bundle → exit 0"
    assert_contains "$out" "signature verified with cosign verify-blob" "states the signature was verified"
    assert_true "grep -q 'release download v9.9.9' '$sb/gh_calls'" "both assets were downloaded"
    # The README § "Verifying a release" recipe, with the concrete tag.
    assert_true "grep -F -- '--certificate-identity https://github.com/joshjhall/librarian/.github/workflows/release.yml@refs/tags/v9.9.9 ' '$sb/cosign_calls' >/dev/null" \
        "pins release.yml at the exact tag as the signer"
    assert_true "grep -F -- '--certificate-oidc-issuer https://token.actions.githubusercontent.com ' '$sb/cosign_calls' >/dev/null" \
        "pins the GitHub Actions OIDC issuer"
    assert_true "grep -E -- '--bundle [^ ]*/librarian-9\\.9\\.9\\.tar\\.gz\\.sigstore\\.json .*/librarian-9\\.9\\.9\\.tar\\.gz\$' '$sb/cosign_calls' >/dev/null" \
        "verifies the downloaded tarball against the downloaded bundle"
}

# Each recognised verdict, verbatim from cosign v3 run against a real release
# (v0.22.0) with a tampered blob, a wrong identity, a wrong issuer, and a
# cert-less bundle. Each must read as an OBSERVED failure: exit 1.
test_release_verify_cosign_rejects() {
    need_jq || return 0
    local sb out rc msg i=0
    # A leading warning line must not displace the verdict in the message.
    for msg in \
        'Error: failed to verify signature: could not verify message: invalid signature when validating ASN.1 encoded signature' \
        'Error: failed to verify certificate identity: no matching CertificateIdentity found, last error: expected SAN value "https://github.com/joshjhall/librarian/.github/workflows/release.yml@refs/tags/v9.9.9", got "https://github.com/joshjhall/librarian/.github/workflows/release.yml@refs/tags/v0.22.0"' \
        'Error: failed to verify certificate identity: no matching CertificateIdentity found, last error: expected issuer value "https://token.actions.githubusercontent.com", got "https://accounts.google.com"' \
        'Error: bundle does not contain cert for verification, please provide public key'; do
        i=$((i + 1))
        make_bin_sandbox sb
        gh_fixture_published "$sb" 9.9.9
        command printf 'WARNING: Skipping tlog verification is an insecure practice\n%s\nerror during command execution: …\n' "$msg" >"$sb/ghfx/cosign.out"
        command printf '1\n' >"$sb/ghfx/cosign.rc"
        rc=0
        out="$(RV_COSIGN=stub run_verify "$sb")" || rc=$?
        assert_exit 1 "$rc" "verdict $i: a recognised cosign rejection → exit 1"
        assert_contains "$out" "signature verification FAILED" "verdict $i: states the signature failed"
        assert_contains "$out" "cosign said: $msg" "verdict $i: quotes the verdict line, not the warning before it"
        assert_not_contains "$out" "Release v9.9.9 published:" "verdict $i: never claims success"
    done
}

# cosign exits 1 when it cannot reach the TUF CDN too, with the same rc as a
# tampered blob. That is "could not check" (2), never "the release is bad" (1).
# Each message is verbatim from cosign v3.1.6 against the real v0.22.0 (#1482):
# a dead proxy, a 403 from the TUF CDN, and a proxy whose name does not resolve.
# A good blob and a TAMPERED blob printed the same line in every case: the TUF
# refresh runs before signature verification, so offline no verdict is reached.
# With a bundle cosign contacts only the TUF CDN (never Rekor, Fulcio or the
# TSA), so no other transport error exists to be wrapped in a verdict string.
# docs/verification/cosign-transport-errors-e2e-1482.md holds the matrix.
test_release_verify_cosign_network_error_unverified() {
    need_jq || return 0
    local sb out rc msg i=0
    local pfx='Error: setting trusted material: getting trusted root from TUF for new bundle verification: error getting live trusted root: failed to create TUF client failed to load metadata: tuf refresh failed: Get "https://tuf-repo-cdn.sigstore.dev/17.root.json": '
    for msg in \
        "${pfx}proxyconnect tcp: dial tcp 127.0.0.1:9: connect: connection refused" \
        "${pfx}Forbidden" \
        "${pfx}proxyconnect tcp: dial tcp: lookup nonexistent.invalid on 127.0.0.11:53: no such host"; do
        i=$((i + 1))
        make_bin_sandbox sb
        gh_fixture_published "$sb" 9.9.9
        command printf 'WARNING: something unrelated\n%s\nerror during command execution: …\n' "$msg" >"$sb/ghfx/cosign.out"
        command printf '1\n' >"$sb/ghfx/cosign.rc"
        rc=0
        out="$(RV_COSIGN=stub run_verify "$sb")" || rc=$?
        assert_exit 2 "$rc" "transport $i: cosign offline → exit 2, not a failed release"
        assert_contains "$out" "could not reach a verdict (exit 1), so the signature was NOT verified" "transport $i: states the signature was not checked"
        # The whole line, variant suffix included: the shared prefix alone
        # would pass all three cases even if the quote dropped the tail.
        assert_contains "$out" "NOT verified: $msg" "transport $i: quotes cosign's full Error line past a leading warning"
        assert_not_contains "$out" "signature verification FAILED" "transport $i: a network error never reads as a bad signature"
    done
}

test_release_verify_cosign_unknown_error_unverified() {
    need_jq || return 0
    local sb out rc=0
    make_bin_sandbox sb
    gh_fixture_published "$sb" 9.9.9
    # An unrecognised message at an unexpected rc: no verdict was observed.
    command printf 'Error: something new\n' >"$sb/ghfx/cosign.out"
    command printf '3\n' >"$sb/ghfx/cosign.rc"
    out="$(RV_COSIGN=stub run_verify "$sb")" || rc=$?
    assert_exit 2 "$rc" "an unrecognised cosign failure → exit 2"
    assert_contains "$out" "could not reach a verdict (exit 3)" "names cosign's exit code"
}

# No recognised verdict and no `Error:` line (a panic, a bare message, or no
# output at all): still unobserved (2), quoting what there is.
test_release_verify_cosign_no_error_line_unverified() {
    need_jq || return 0
    local sb out rc body want
    for body in 'panic: runtime error: index out of range' ''; do
        make_bin_sandbox sb
        gh_fixture_published "$sb" 9.9.9
        command printf '%s' "$body" >"$sb/ghfx/cosign.out"
        command printf '2\n' >"$sb/ghfx/cosign.rc"
        rc=0
        out="$(RV_COSIGN=stub run_verify "$sb")" || rc=$?
        want="${body:-(cosign printed nothing)}"
        assert_exit 2 "$rc" "'$want' → exit 2"
        assert_contains "$out" "could not reach a verdict (exit 2), so the signature was NOT verified: $want" "quotes '$want'"
    done
}

# The verdict line can carry certificate values from the downloaded bundle.
# No terminal control may reach the operator: not an ESC sequence, not a BEL,
# and not the MULTIBYTE ones a byte deny-list misses, a UTF-8 C1 CSI (U+009B,
# bytes C2 9B) or a bidi override (U+202E, bytes E2 80 AE). Every byte outside
# printable ASCII becomes '?'. Literal UTF-8 bytes, never a \xNN escape, so the
# fixture means the same thing under every printf (byte-tool-cannot-strip-multibyte).
test_release_verify_cosign_output_sanitised() {
    need_jq || return 0
    local sb out rc=0 line present ascii
    make_bin_sandbox sb
    gh_fixture_published "$sb" 9.9.9
    command printf 'Error: failed to verify certificate identity: expected SAN value "x", got "\033[2J\033]0;spoofed\007evil\302\2332J\342\200\256lave"\n' >"$sb/ghfx/cosign.out"
    command printf '1\n' >"$sb/ghfx/cosign.rc"
    out="$(RV_COSIGN=stub run_verify "$sb")" || rc=$?
    assert_exit 1 "$rc" "a recognised verdict with controls still exits 1"
    assert_contains "$out" 'got "?[2J?]0;spoofed?evil??2J???lave"' "each non-printable byte is replaced with ?, the text kept"
    # Capture the line first and require it, or an absent line would let the
    # negated grep below pass on empty input.
    line="$(command printf '%s\n' "$out" | command grep '^  cosign said: ')"
    present=no ascii=yes
    [ -n "$line" ] && present=yes
    command printf '%s' "$line" | LC_ALL=C command grep '[^ -~]' >/dev/null && ascii=no
    assert_equals yes "$present" "the quoted cosign line is present"
    assert_equals yes "$ascii" "the quoted line is pure printable ASCII"
}

test_release_verify_cosign_times_out() {
    need_jq || return 0
    local sb out rc=0
    make_bin_sandbox sb
    gh_fixture_published "$sb" 9.9.9
    # Real time: a wide gap to the 1s bound, so a loaded machine cannot close it.
    command printf '30\n' >"$sb/ghfx/cosign.sleep"
    out="$(RV_COSIGN=stub RELEASE_VERIFY_COSIGN_BOUND=1 run_verify "$sb")" || rc=$?
    assert_exit 2 "$rc" "cosign past its bound → exit 2"
    assert_contains "$out" "cosign verify-blob did not finish within 1s" "names the bound"
}

test_release_verify_download_fails_unverified() {
    need_jq || return 0
    local sb out rc=0
    make_bin_sandbox sb
    gh_fixture_published "$sb" 9.9.9
    command printf 'HTTP 502: Bad Gateway\n' >"$sb/ghfx/release_download.err"
    command printf '1\n' >"$sb/ghfx/release_download.rc"
    out="$(RV_COSIGN=stub run_verify "$sb")" || rc=$?
    assert_exit 2 "$rc" "a failed asset download → exit 2"
    assert_contains "$out" "could not be downloaded for cosign verify-blob" "states why it is unverified"
    assert_contains "$out" "HTTP 502" "quotes gh's error"
    assert_true "[ ! -e '$sb/cosign_calls' ]" "cosign never runs without the assets"
}

# gh says the download succeeded, but a file is empty. cosign must never run on
# it, and the outcome is unobserved (2), not a bad signature.
test_release_verify_download_empty_unverified() {
    need_jq || return 0
    local sb out rc which
    for which in librarian-9.9.9.tar.gz librarian-9.9.9.tar.gz.sigstore.json; do
        make_bin_sandbox sb
        gh_fixture_published "$sb" 9.9.9
        command printf '%s\n' "$which" >"$sb/ghfx/release_download.empty"
        rc=0
        out="$(RV_COSIGN=stub run_verify "$sb")" || rc=$?
        assert_exit 2 "$rc" "$which downloaded empty → exit 2"
        assert_contains "$out" "could not be downloaded for cosign verify-blob (rc 0" "$which: states why it is unverified"
        assert_true "[ ! -e '$sb/cosign_calls' ]" "$which: cosign never runs on an empty download"
    done
}

# The download dir is a later mktemp -d, after errf's mktemp succeeded. Its
# failure is "could not check" (2), and cosign never runs. bounded_run also
# calls mktemp -d once per gh call (run list, release view), so the stub fails
# only the THIRD -d call, which is the verifier's own.
test_release_verify_download_dir_mktemp_fails() {
    need_jq || return 0
    local sb out rc=0 real
    real="$(command -v mktemp)"
    make_bin_sandbox sb
    gh_fixture_published "$sb" 9.9.9
    command mkdir -p "$sb/stubbin"
    command cat >"$sb/stubbin/mktemp" <<EOF
#!/bin/sh
if [ "\$1" = -d ]; then
    n=\$((\$(cat "$sb/mktemp_d.count" 2>/dev/null || echo 0) + 1))
    echo "\$n" >"$sb/mktemp_d.count"
    [ "\$n" -eq 3 ] && exit 1
fi
exec "$real" "\$@"
EOF
    command chmod +x "$sb/stubbin/mktemp"
    out="$(RV_COSIGN=stub run_verify "$sb")" || rc=$?
    assert_exit 2 "$rc" "mktemp -d failing → exit 2"
    assert_contains "$out" "mktemp -d failed, so the assets could not be downloaded for cosign" "names the failure"
    assert_true "grep -q 'release view v9.9.9' '$sb/gh_calls'" "it got past the first mktemp"
    assert_true "[ ! -e '$sb/cosign_calls' ]" "cosign never runs"
}

# printable() also caps the quoted line at 400 characters, so a flooded SAN in
# the certificate cannot flood the operator's terminal.
test_release_verify_cosign_output_capped() {
    need_jq || return 0
    local sb out rc=0 pad line
    pad="$(command printf '%0500d' 0)"
    make_bin_sandbox sb
    gh_fixture_published "$sb" 9.9.9
    command printf 'Error: failed to verify certificate identity: got "%sTAILMARK"\n' "$pad" >"$sb/ghfx/cosign.out"
    command printf '1\n' >"$sb/ghfx/cosign.rc"
    out="$(RV_COSIGN=stub run_verify "$sb")" || rc=$?
    assert_exit 1 "$rc" "an over-long verdict still exits 1"
    assert_not_contains "$out" "TAILMARK" "the line is cut before its tail"
    line="$(command printf '%s\n' "$out" | command grep '^  cosign said: ')"
    # "  cosign said: " is 15 characters; the verdict after it is capped at 400.
    assert_true "[ ${#line} -eq $((15 + 400)) ]" "the quoted verdict is exactly 400 characters (line is ${#line})"
}

# --- RELEASE_VERIFY_REQUIRE_COSIGN (#1480) -------------------------------------

# The --full-auto caller reads only the exit code, so with the knob set a missing
# cosign must be exit 2 (not verified), never the exit 0 that reads as a pass.
test_release_verify_require_cosign_absent() {
    need_jq || return 0
    local sb out rc=0
    make_bin_sandbox sb
    gh_fixture_published "$sb" 9.9.9
    # run_verify's default RELEASE_VERIFY_COSIGN names a command that does not exist.
    out="$(RELEASE_VERIFY_REQUIRE_COSIGN=1 run_verify "$sb")" || rc=$?
    assert_exit 2 "$rc" "knob set + cosign absent → exit 2"
    assert_contains "$out" "RELEASE_VERIFY_REQUIRE_COSIGN=1, but cosign ('cosign-absent-in-tests') was not found" \
        "names the knob and the cosign command that was looked for"
    assert_contains "$out" "the signature was NOT verified" "states the signature was not checked"
    assert_not_contains "$out" "Release v9.9.9 published:" "never prints the success line"
    assert_true "grep -q 'release view v9.9.9' '$sb/gh_calls'" "the asset checks still ran first"
    assert_true "! grep -q 'release download' '$sb/gh_calls'" "nothing is downloaded without cosign"
}

# An observed failure still outranks "could not check": a missing asset is exit
# 1 even with the knob set and cosign absent.
test_release_verify_require_cosign_observed_failure_wins() {
    need_jq || return 0
    local sb out rc=0
    make_bin_sandbox sb
    gh_fixture_run "$sb" completed success
    gh_fixture_release "$sb" 9.9.9 "librarian-9.9.9.tar.gz"
    out="$(RELEASE_VERIFY_REQUIRE_COSIGN=1 run_verify "$sb")" || rc=$?
    assert_exit 1 "$rc" "missing bundle with the knob set → still exit 1"
    assert_contains "$out" "assets are missing: librarian-9.9.9.tar.gz.sigstore.json" "names the missing asset"
    assert_not_contains "$out" "RELEASE_VERIFY_REQUIRE_COSIGN=1, but cosign" "the knob's message never replaces the observed failure"
}

# Unset, empty, and 0 keep today's behaviour: exit 0 with the "NOT verified" line.
# release-sandbox.sh unsets the knob at load, so "unset" here is the verifier's
# default rather than whatever the operator's shell exported.
test_release_verify_require_cosign_off_unchanged() {
    need_jq || return 0
    local sb out rc mode
    for mode in unset empty 0; do
        make_bin_sandbox sb
        gh_fixture_published "$sb" 9.9.9
        rc=0
        out="$(
            case "$mode" in
                unset) unset RELEASE_VERIFY_REQUIRE_COSIGN && run_verify "$sb" ;;
                empty) RELEASE_VERIFY_REQUIRE_COSIGN='' run_verify "$sb" ;;
                *) RELEASE_VERIFY_REQUIRE_COSIGN="$mode" run_verify "$sb" ;;
            esac
        )" || rc=$?
        assert_exit 0 "$rc" "knob $mode + cosign absent → exit 0, as before"
        assert_contains "$out" "cosign not found, so the signature was NOT verified" "knob $mode: still says not verified"
    done
}

test_release_verify_require_cosign_present() {
    need_jq || return 0
    local sb out rc=0
    make_bin_sandbox sb
    gh_fixture_published "$sb" 9.9.9
    out="$(RELEASE_VERIFY_REQUIRE_COSIGN=1 RV_COSIGN=stub run_verify "$sb")" || rc=$?
    assert_exit 0 "$rc" "knob set + cosign accepts the bundle → exit 0"
    assert_contains "$out" "signature verified with cosign verify-blob" "states the signature was verified"
}

# The knob governs only a MISSING cosign. A cosign that ran and rejected the
# bundle is an observed failure: exit 1 exactly as without the knob, never the
# knob's "could not check" exit 2 (#1492).
test_release_verify_require_cosign_rejected() {
    need_jq || return 0
    local sb out rc=0
    make_bin_sandbox sb
    gh_fixture_published "$sb" 9.9.9
    command printf '%s\n' 'Error: failed to verify signature: could not verify message: invalid signature when validating ASN.1 encoded signature' >"$sb/ghfx/cosign.out"
    command printf '1\n' >"$sb/ghfx/cosign.rc"
    out="$(RELEASE_VERIFY_REQUIRE_COSIGN=1 RV_COSIGN=stub run_verify "$sb")" || rc=$?
    assert_exit 1 "$rc" "knob set + cosign rejects the bundle → still exit 1"
    assert_contains "$out" "signature verification FAILED" "states the signature failed"
    assert_not_contains "$out" "RELEASE_VERIFY_REQUIRE_COSIGN=1, but cosign" "the knob's message never replaces the rejection"
    assert_not_contains "$out" "Release v9.9.9 published:" "never claims success"
}

# Only 0 and 1 are accepted. A typo must not silently read as "off".
test_release_verify_require_cosign_bad_value() {
    local sb out rc val
    for val in yes true 2 ' 1' 01; do
        make_bin_sandbox sb
        rc=0
        out="$(RELEASE_VERIFY_REQUIRE_COSIGN="$val" run_verify "$sb")" || rc=$?
        assert_exit 2 "$rc" "RELEASE_VERIFY_REQUIRE_COSIGN='$val' → exit 2"
        assert_contains "$out" "RELEASE_VERIFY_REQUIRE_COSIGN must be 0 or 1, got '$val'" "'$val': names the bad value"
        assert_true "[ ! -e '$sb/gh_calls' ]" "'$val': fails before any gh call"
    done
}
