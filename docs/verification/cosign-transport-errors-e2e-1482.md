# cosign transport errors vs verdict strings — #1482

**Verdict: not reproducible. No transport failure carries a verdict string, so
the classifier in `bin/lib/release/verify-publish.sh` is unchanged.**

## Question

`verify_ci_release` reads a non-zero `cosign verify-blob` as **exit 1** (bad
release) only when the output contains one of these strings:

- `failed to verify signature`
- `failed to verify certificate identity`
- `bundle does not contain cert`

Anything else is **exit 2** (not verified). A review finding on PR #1478 asked
whether cosign could wrap a transport, Rekor or tlog failure in an outer
`failed to verify signature: …`. If it could, an offline host would report a good
release as FAILED.

## Setup

- cosign `v3.1.6` (`cosign version` → `GitVersion: v3.1.6`), Linux, 2026-12-21.
- The real `v0.22.0` assets: `librarian-0.22.0.tar.gz` and its `.sigstore.json`,
  fetched with `gh release download`.
- A **tampered** copy: the tarball with one byte appended.
- The README recipe's identity and issuer, pinned to
  `release.yml@refs/tags/v0.22.0`.
- TUF cache at `~/.sigstore/root`, populated by run A. Its `lastTimestamp` was
  only seconds old for every later run.
- To see and block hosts selectively: a short Python CONNECT proxy, set as
  `HTTPS_PROXY`. It logs every `CONNECT host:port`, and answers
  `403 Forbidden` for any host whose name ends in a suffix on its block list.

```bash
v() { HTTPS_PROXY=$1 cosign verify-blob --bundle librarian-0.22.0.tar.gz.sigstore.json \
  --certificate-identity https://github.com/joshjhall/librarian/.github/workflows/release.yml@refs/tags/v0.22.0 \
  --certificate-oidc-issuer https://token.actions.githubusercontent.com "$2"; echo "rc=$?"; }
```

## Results

The first `Error:` line is verbatim. cosign repeats it after
`error during command execution:`.

| # | Network | Blob | rc | Output / hosts contacted |
| --- | --- | --- | --- | --- |
| A | open (no proxy) | good | 0 | `Verified OK` |
| B | open (no proxy) | tampered | 1 | `Error: failed to verify signature: could not verify message: invalid signature when validating ASN.1 encoded signature` |
| E | logging proxy, nothing blocked | good | 0 | `Verified OK`; **only** `CONNECT tuf-repo-cdn.sigstore.dev:443` |
| F | `rekor.sigstore.dev`, `fulcio.sigstore.dev`, `timestamp.sigstore.dev` blocked | good | 0 | `Verified OK`; only the TUF CDN contacted |
| G | same three blocked | tampered | 1 | same verdict line as B |
| C | dead proxy `127.0.0.1:9`, fresh TUF cache | good | 1 | `Error: setting trusted material: getting trusted root from TUF for new bundle verification: error getting live trusted root: failed to create TUF client failed to load metadata: tuf refresh failed: Get "https://tuf-repo-cdn.sigstore.dev/17.root.json": proxyconnect tcp: dial tcp 127.0.0.1:9: connect: connection refused` |
| D | dead proxy, fresh TUF cache | tampered | 1 | identical to C |
| K | TUF CDN blocked (proxy 403) | good | 1 | `… tuf refresh failed: Get "https://tuf-repo-cdn.sigstore.dev/17.root.json": Forbidden` |
| L | TUF CDN blocked (proxy 403) | tampered | 1 | identical to K |
| M | proxy host `nonexistent.invalid` (DNS fails) | good | 1 | `… tuf refresh failed: Get "https://tuf-repo-cdn.sigstore.dev/17.root.json": proxyconnect tcp: dial tcp: lookup nonexistent.invalid on 127.0.0.11:53: no such host` |
| N | same | tampered | 1 | identical to M |
| H | Rekor/Fulcio/TSA blocked, `--offline=true` | good | 0 | `Flag --offline has been deprecated …`, then `Verified OK` |
| I/J | dead proxy, `--offline=true` | good / tampered | 1 | deprecation warning, then the same line as C |

## Findings

1. **Rekor is never contacted.** With a Sigstore bundle, cosign v3 verifies the
   tlog entry inside the bundle. The same goes for Fulcio and the TSA. Blocking
   all three changes nothing (F, G), so no Rekor or tlog transport error exists
   to be wrapped.
2. **The TUF refresh runs every time and comes first.** cosign refreshes TUF
   online even when the cache is seconds old, and `--offline` does not stop it.
   The refresh happens in `setting trusted material`, before any signature
   check. Offline, a tampered blob and a good blob print the same line (C/D,
   K/L, M/N). No verdict is ever reached, so none can wrap a transport error.
3. **None of the transport messages contains a verdict string.** All three
   measured variants (connection refused, `Forbidden`, `no such host`) fall
   through to exit 2, which is the intended "not verified".

The three transport lines are pinned as fixtures in
`tests/release/46-release-verify-cosign.sh`
(`test_release_verify_cosign_network_error_unverified`). Each asserts exit 2,
and asserts the output never says "signature verification FAILED".

## Limits

- One cosign version (v3.1.6). A future cosign could change the order or the
  wording. If the classifier ever misreads an offline host, re-run this matrix.
- "Expired TUF cache with no network" was not built separately. Finding 2 makes
  it the same case: the refresh is unconditional, so a fresh cache fails offline
  exactly as an expired one would.
