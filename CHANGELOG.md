# Changelog

All notable changes to this project will be documented in this file.

The format is based on [Keep a Changelog](https://keepachangelog.com/en/1.0.0/),
and this project adheres to [Semantic Versioning](https://semver.org/spec/v2.0.0.html).

## [0.26.0] - 2027-01-02

### Added

- Read script settings from librarian.toml (#1869)
- Read CI tiering and pre-review settings from librarian.toml (#1878)
- Read the CI-wait checks from the PR's base branch (#1891)
- Reserve repo-chosen paths for a human merge (#1902)
- Configurable branch and merge policy for ship and release (#1920)
- Let a repo forbid closing keywords in merges (#1934)
- Honor human_merge_paths in the GitLab batch merge (#1960)
- Add a guided setup that writes librarian.toml (#1963)
- Honor merge.closing_keywords in the GitLab batch merge (#1965)
- Warn about rule drift in the orchestrator's merge #N (#1971)

### CI/CD

- Upload coverage with GitHub's OIDC login, not a stored token (#1936)

### Changed

- Move the piped quiet-grep check into a fragment (#1865)
- Split validate-ci-full-run.sh into fragments (#1871)
- Split bash-guard.sh and its worktree suite into sourced files (#1972)

### Documentation

- Add seven missing handoff records and correct one (#1857)
- Record how to prepare a host for an overnight golem run (#1858)
- Record the live check of the narrowed-run cancel (#1895)
- Move the merge settings out of librarian-config.md (#1970)

### Fixed

- Keep a stacked golem in plan mode while it plans (#1866)
- Quiet repeated mode-check lines and ignore GIT_DIR (#1872)
- Retry a macOS job with no runner on any run attempt (#1874)
- Keep issue titles and bodies out of shell commands (#1882)
- Count 0 for an unresolvable worktree, quote the launch path (#1892)
- Escape # in tmux launch paths, refuse an empty list --worktree (#1899)
- Bound the golem-status --watch tests by sweeps, and wait for a just-pushed head (#1909)
- Confine the issue agents' writes and keep issue text inert (#1913)
- Follow an attempt that starts while the label step reads the run (#1921)
- Refuse scratch paths whose spelling can hide where they go (#1930)
- Show a human what a release PR adds before --finish merges it (#1940)
- Close three ways past the bash guard (#1944)
- Make every test helper refuse an empty sandbox path (#1941)
- Post plan and escalation comments from a file (#1948)
- Fail a suite that aborts before its report on bash 3.2 (#1952)
- Use the repo's base branch in ship recipes, and quote it (#1947)
- Keep the CI check name out of the dead-end shell command (#1953)
- Close the low-severity gaps left in base-ref.sh (#1955)
- Keep a caller alive when bounded_run's watcher is already gone (#1957)
- Deny review agents copying or linking over live files (#1958)
- Take commit and PR text from files, not the command line (#1961)
- Fix the low-severity setup findings from #1963 (#1967)
- Find a merge queue that no branch rule names (#1973)
- Refuse more hidden writes by review agents in bash-guard (#1975)

### Improved

- Stop the portability check forking per line (#1863)
- Run only affected golem fragments when a push adds a test (#1879)
- Check several files at once in the shellcheck stage (#1881)
- Ignore comments added beside a golem test registration (#1886)
- Cancel an in-flight narrowed run before the full re-run (#1894)
- Map a handoff record to the gate that reads it (#1903)
- Skip real waits in the slowest golem file, rebalance CI legs (#1932)

### Miscellaneous

- Bump containers submodule to v4.24.1 (#1859)

### Testing

- Cover --watch with an unreadable golem beside another (#1877)
- Check the line the shellcheck gate prints when xargs fails (#1887)
- Execute the label re-run step, and make concurrent re-runs safe (#1916)
- Split the bash-guard suite and cover a spaced /dev/null (#1919)
- Run every scan on the differential samples (#1935)
- Run release-verify cases on a fake clock; keep taplo out of containers (#1938)
- Scan comment, note, review and close commands for text (#1968)

## [0.25.0] - 2026-12-29

### Added

- Add the librarian.toml format and loader (#1781)
- Add lane.sh for the post-merge check, lane refill and run watch (#1780)
- Stop a repo librarian.toml from overreaching the host (#1793)
- Tell golems to delete scratch files by exact name (#1800)
- Log an unverified self-exemption to the owner's feed too (#1834)

### Changed

- Split the track sections out of pool-train-protocol.md (#1804)
- Split the staging-guard cases out of validate-harness-stage (#1822)
- Split the list line-ending cases out of the pre-scan differential (#1830)
- Split the librarian.toml loader suite into fragments (#1841)

### Fixed

- Save each review result from Claude Code's run record (#1785)
- Run every plugin python3 launch with -I (#1798)
- Find golem transcripts anywhere, and close two lane.sh gaps (#1797)
- Match question prompts on current Claude Code in the gate-watch (#1801)
- Keep finding text out of shell arguments when filing deferrals (#1802)
- Find pytest modules for hyphenated tools; widen the echoed-text strip (#1806)
- Keep gh stderr out of parsed output (#1810)
- Read quoted hook arguments correctly and floor pygments (#1811)
- Wait for a declared auto-retry before ci-full-run reports fail (#1813)
- Replace C0 controls and DEL in label-vocab-reconcile reports (#1818)
- Stage the audit harness without the workflow plugin (#1819)
- Split pre-scan file lists on LF only in both runtimes (#1823)
- Harden the golem ownership guard's fail-open edges (#1821)
- Strip every invisible Cf character from untrusted text (#1827)
- Strip hidden variation selectors from untrusted text (#1835)
- Refuse every invisible character in config values (#1832)
- Stop three false or silent failures in the test gates (#1805)
- Keep a long list from ending two bash scans early (#1842)
- Limit xargs and find -exec nesting in bash-shape (#1843)
- Show git's error when the containers pin gate fails (#1845)
- Hide variation selectors in three more python scripts (#1844)
- Strip runs of invisible filler characters (#1846)
- Print worktree and preflight steps in the runbook (#1816)

### Improved

- Narrow the docs every next-issue run loads (#1799)

### Miscellaneous

- Bump containers submodule to v4.24.0 (#1778)
- Add the blank lines MD076 wants between list items (#1815)

### Testing

- Cover the start-time boundary and BSD stat arm (#1794)
- Check release.yml's behaviour before a tag runs it (#1803)
- Compare the Python and awk hook readers on generated lines (#1817)
- Pin the CI auto-retry and the wait for it to one answer (#1826)

## [0.24.0] - 2026-12-25

### Added

- Skip narrowed PR legs when pre-push already passed (#1617)
- Gate each orchestrate train merge on the exact head (#1631)
- Make the pre-push record cumulative across a branch's pushes (#1633)
- Refuse a tiered merge without the full CI run (#1640)
- Make tracks.sh the only writer of tracks.json (#1654)
- Report the queue trend of a long tracks run (#1670)
- Batch related small issues into one golem (#1677)
- Cap concurrent pre-push suites per host (#1680)
- Report a test selector pre-push and CI do not share (#1740)
- Check the shape of hook entries and CI jobs (#1745)

### CI/CD

- Run the real pre-push test in CI and check its hook entry (#1711)

### Changed

- Split the awk attribute readers into a fragment (#1641)
- Move the sizing suite's segmenter cases into a fragment (#1673)
- Split tracks_plan.py and check issue authors (#1686)
- Split the split-verify and test-attribute suites into fragments (#1687)
- Split token-boundary cases out of 10-security.sh (#1694)
- Split the pre-push wrapper suite into fragments (#1713)
- Split the sizing-scanner suite into more fragments (#1732)
- Split validate-plan-lens.sh into fragments (#1738)
- Move okf-migrate's apply step into apply.py (#1763)
- Remove the empty workflow-tool coverage fragment (#1765)
- Split the two oversized OKF test files (#1767)
- Split check-repo-baseline and bound its long-line scan (#1770)

### Documentation

- Say which rewritten push drops the pre-push record (#1672)
- Trim CLAUDE.md, move test-run logs out of shared /tmp (#1423) (#1771)

### Fixed

- Keep bounded_run from announcing a KILLed watcher (#1632)
- Read an item on the line that closes a multi-line attribute (#1628)
- Delete the pre-push record with the merged branch (#1650)
- Reject a tab-carrying file-list line in plan-lens (#1649)
- Keep backslash paths and reject malformed size overrides (#1659)
- End the CI wait on a PR that conflicts with its base (#1653)
- Read the split tolerance and headroom floor like Python int() (#1663)
- Read wrapped test attributes with unindented arguments (#1665)
- Record each handoff R row in its own file (#1667)
- Wait for a PR's CI run that has not registered yet (#1675)
- Exclude cfg(all(test, ..)) modules from production LOC (#1678)
- Stop moved inline tests masking a LOC loss in split-verify (#1681)
- Require a left boundary before GitHub and Stripe token prefixes (#1689)
- Keep a pre-push slot while a dead hook's suite runs (#1688)
- Count merged-results pipelines in the GitLab CI wait (#1697)
- Start the pre-push suite on every full-suite path (#1700)
- Tie GitLab merged-results pipelines to the MR head in both waiters (#1704)
- Never count merge-train pipelines in the GitLab CI wait (#1705)
- Start the pre-push suite on a push that only deletes files (#1706)
- Keep recipe scratch lists out of shared host /tmp (#1710)
- Find a follow-up's source when it is bold or italic (#1695)
- Do not read a relation phrase quoted as code (#1696) (#1720)
- Resolve renames with braces, unit-test sizing.py (#1722)
- Size top-level prose paths by their own budgets (#1731)
- Keep a failure when the same test also skips (#1735)
- Golem scripts on a bare repo or a vanished root (#1717)
- Scan top-level agent, skill and CLAUDE.md paths (#1736)
- Keep a concept where its index rule placed it (#1739)
- Repoint every moved link on an index line (#1742)
- Keep every link valid when move-concept moves a file (#1754)
- Give OKF inputs one answer and keep CRLF endings (#1752)
- Keep index links and order right in the OKF tools (#1760)
- Check OKF bundles at every depth (#1766)
- Fix five accepted findings in the hook and CI rules (#1759)
- Run conform in the rendered CI and fix the patch-ID rule (#1769)
- Add the 50-lint-parity shard so no leg nears its cap (#1773)

### Miscellaneous

- Pin tool versions once for the image and CI (#1721)

### Testing

- Pin the delays between mergeability reads (#1669)
- Pin the awk attribute token limit after a dropped attribute (#1668)
- Pin the glab stub's unset-lib branch and field-kind arms (#1693)
- Unit-test both copies of the shared scanner engines (#1719)
- Add pytest unit tests for the OKF tools (#1730)

## [0.23.0] - 2026-12-22

### Added

- Ci-wait.sh dispatches to ci-wait-gitlab.sh on a GitLab remote (#1465)
- One shared, host-only gh/glab platform detector (#1484)
- Verify-publish checks asset sizes and the sigstore bundle (#1478)
- Opt-in RELEASE_VERIFY_REQUIRE_COSIGN refuses an unverified signature (#1487)
- Split-verify verifies test modules holding a helper type (#1533)
- Add bounded waiters for deploys, containers, HTTP and commands (#1550)
- Add sha-pinned batch merger and post-merge verifier for GitLab (#1562)
- Add check-repo-baseline scanner for repo hygiene gaps (#1598)
- Run PR review cycles concurrently with PR CI (#1615)

### Changed

- Split verify-text out of golem-mode-check.sh and its test fragment (#1483)
- Split the cosign cases out of 45-release-verify.sh into a 46- fragment (#1485)
- Split the prompt-line cluster out of golem-gate-watch-classifiers.sh (#1506)
- Move repo-key ghost-filter cases to owner fragment (#1567)
- Split member keying and awk kinds from split-verify (#1580)
- Split the test-attribute cluster out of loc_engine.py (#1613)

### Documentation

- Show GOLEM_REPO in the tmux launch recipe (#1579)
- Re-measure read share with the corrected classifier (#1597)
- Run targeted gates locally and leave full sweeps to CI (#1622)

### Fixed

- Verify release.yml published before --full-auto exits 0 (#1468)
- Repo-scope golem tmux session names; never kill another repo's golem (#1466)
- Treat a directive queued mid-turn as delivered in verify-text (#1475)
- Harden verify-text's queued-echo guard against four edges (#1491)
- Split-verify counts test units on a test-suite split (#1496)
- Split-verify accepts inline Rust tests moved to tests/ (#1505)
- Bounded_run never signals its watcher in the fork window (#1507)
- Split-verify accepts py/Swift test classes moved to top level (#1525)
- Qualify golem-N with a repo key in host-level notify payloads (#1526)
- Bound bounded_run's $ready wait without a pid liveness probe (#1530)
- Key the BLOCKED floor by (repo, golem), not golem alone (#1535)
- Key split-verify nested members by full chain, space/tab only (#1545)
- Keep foreign qualified gates out of the local ghost probe (#1542)
- Demand column-zero statements in a test container span (#1549)
- Reject a git without --path-format in repo_root (#1553)
- Stop reading a failed repo lookup as no golems (#1559)
- Keep self on a nested py method in split-verify (#1556)
- Stop golem-owner of/list answering a failed repo lookup (#1564)
- Stop a repo-less feed line clearing a stamped gate (#1572)
- Explain a --require-deploy failure in wait-merged-batch (#1571)
- Close a py member at the next dedented statement in split-verify (#1568)
- Derive the golem repo key from a main-checkout subdirectory (#1577)
- Stop py string text counting as a unit in split-verify (#1578)
- Read transcripts through one tolerant JSONL reader (#1584)
- Key review scratch dirs by repo (#1583)
- Count sed -i, later lines and redirects as mutations (#1589)
- Stop a test attribute on a use line marking the next Rust unit (#1588)
- Flag a lost module that shares a test module's name (#1602)
- Make a bare repo its own root (#1599)
- Read Swift attribute arguments on a unit header line (#1610)
- Compare shared Python regions with indentation intact (#1621)

### Testing

- Cover verify-publish gh timeout and unlistable-jobs paths (#1473)
- Glab stub refuses fields real GitLab does not return (#1474)
- Merge-queue glab stub refuses fields real GitLab does not return (#1486)
- Split validate-merge-queue.sh, scope python3 skip to glab cases (#1493)
- Pin that REQUIRE_COSIGN=1 keeps a cosign rejection at exit 1 (#1494)
- Root golem-scripts temp copies under the suite WORKDIR (#1512)
- Pin verify-text when the post-send queued-echo read fails (#1524)
- Cover bounded_run's integer-only sleep fallback in the $ready wait (#1534)
- Split validate-bounded-run.sh into ordered fragments (#1541)
- Pin cosign's measured transport errors as not-verified (#1547)
- Pin _local_repo_keys when only the repo_root key resolves (#1548)
- Pin split-verify's vertical-tab-only line as blank (#1555)
- Add a fourth shard and re-measure CI stage timings (#1557)
- Count bounded_run polls instead of timing them (#1565)
- Cover the (repo, golem) key fallbacks (#1573)
- Add pytest unit tests for token attribution (#1574)
- Pin early nested member keying for rs and swift (#1582)
- Pin that a turn keeps its first line's model and timestamp (#1600)
- Unit-test the workflow ops tools with pytest (#1609)

## [0.22.0] - 2026-12-20

### Added

- Pytest harness via uv: gate, CI, coverage, and an untested-tool ratchet (#1420)
- GitLab pipeline waiter with the ci-wait contract (#1444)

### Documentation

- Python tools with no bash twin get pytest unit tests (#1415)

### Fixed

- Golem owner tmux option targets need the =golem-N: form (#1419)
- Run bsd-probe on macOS Intel, name and retry a no-runner abandon (#1439)
- File deferred findings from a unique worktree body, not shared /tmp (#1435)
- Split gh stdout from stderr in ci-wait's gh_bounded (#1421)
- Keep bounded_run stdout and stderr apart so gh hints never parse (#1447)
- Sanitize ci-wait.yml and git excerpts; keep git exit 3, documented (#1454)
- Exact =golem-N: tmux targets so a dead golem never hits a sibling (#1443)
- Validate the REQUIRE_CHECKS_API env before its flag overrides it (#1458)
- Get tiering's full run by re-running the PR's own CI run (#1459)

### Miscellaneous

- Opt librarian into tiered CI via .claude/ci-tiering.yml (#1407)

## [0.21.0] - 2026-12-17

### Added

- Golems record an owning orchestrator; writes need ownership (#1375)
- Tier PR runs — narrowed per push, full suite once per merge (#1366)
- Declare librarian's Merge gate to ci-wait via .claude/ci-wait.yml (#1403)

### CI/CD

- Bump actions/setup-node (#1333)
- Bump github/codeql-action/upload-sarif (#1380)

### Documentation

- Record the adapt-to-repo-policy directive; compact the memory index (#1389)

### Fixed

- Set pipefail inside _frag_lib_expand's transitive grep step (#1353)
- Install the pinned, sha-verified rumdl in CI and release (#1343)
- Bound worktree-new.sh's best-effort base-ref fetch (#1361)
- File the regression-tier issue unlabelled when its labels are gone (#1362)
- Fail an auth-rejected regression-tier create without retrying (#1377)
- Fail closed on declared required checks under the PAT Actions fallback (#1391)
- Strip control chars from the gh error quoted into the tracking issue (#1390)
- Keep the staged harness git-ignored in consumer repos (#1400)
- Harden regression-tier report's create-failure classification (#1398)

### Improved

- Keep 20-worktree-new.sh's credential fixtures off the network (#1359)

### Testing

- Behaviourally pin that an inherited scope list is cleared (#1354)
- Pin worktree-new's fetch env, arguments and stderr routing (#1367)
- Split validate-ci-wait.sh into a thin entry point + fragments (#1376)

## [0.20.0] - 2026-12-07

### Added

- Weekly regression tier with smoke subsets for sweep-heavy gates (#1336)

### Documentation

- Record #1331 AC1 live verification of the weekly regression tier (#1346)

### Fixed

- Diff a rebased force-push from the merge-base, not the old tip (#1334)
- Keep ci-wait pending after gh run rerun on the same head (#1344)

### Improved

- Select golem-scripts fragments per changed path on pre-push (#1335)

### Testing

- Pin that a deleted unmapped path forces the full pre-push suite (#1350)

## [0.19.0] - 2026-12-06

### Added

- Narrow pre-push to the pushed change, run shards in parallel (#1294)
- Preflight recommends additionalDirectories for the plugin root (#1295)
- Standardize tiered, diff-aware test selection in repo-baseline (#1315)
- Rebase-retry merge queue for L3-L4 ship (#1321)

### CI/CD

- Bump the actions group across 1 directory with 2 updates (#1276)

### Documentation

- Parsed output must not merge stderr (gh 2.106 hint) (#1303)

### Fixed

- Judge memory staleness on a schedule, never at commit time (#1264)
- Gate test-script exec bit; unset BASH_ENV + env git config suite-wide (#1275)
- Ci-wait falls back to Actions runs for a fine-grained PAT (#1285)
- Resolve commit scope instead of hardcoding fix(review) (#1283)
- Resolve context-budget transcript by session id for solo golems (#1284)
- Pin every ci-wait verdict to a head SHA (#1293)
- Relay verify-text over a dim suggestion, not just an empty composer (#1305)
- Size planned new files in the plan lens (#1306)
- Dedup re-anchored whole-file review findings in convergence (#1304)
- Detect the forge from origin, not the first remote -v line (#1317)
- Make merge-queue arm and classify work against live GitHub (#1323)

### Miscellaneous

- Consolidated dependency sweep + containers v4.22.1 (#1265)
- Local compose override + containers v4.23.1 (#1273)
- Bump containers submodule to v4.23.2 (#1280)

### Testing

- Pin golem-work's writer identity ladder (salvaged from #890) (#1268)

## [0.18.0] - 2026-10-28

### Added

- Record the shell test-framework decision and fix .shellcheckrc (#1225)
- Add repo-baseline core spec and slice contract (#1224)
- Settle the shell slice's tooling and gate its .shellcheckrc (#1228)
- Add the repo-baseline Python slice (#1231)
- Add repo-baseline scaffold templates and renderer (#1248)
- Cache verified tool downloads in the rendered GitLab CI (#1252)

### Fixed

- Stop gate-watch reporting a busy golem as idle (#1232)
- Add a finish verb to golem-work.sh, refused-free in golem worktrees (#1237)
- Keep git commands out of golem-work register descriptions (#1242)
- Bundle a bounded, worktree-safe CI-wait loop (#1245)
- Record the refused isolated-session shapes and respell the suite capture (#1251)

### Miscellaneous

- Bump containers submodule to v4.21.0 (#1207)
- Allowlist slash-joined prose in gitleaks config (#1227)

## [0.17.0] - 2026-10-08

### Added

- Reap review scratch and work registry on teardown (#1178)

### CI/CD

- Bump actions/setup-node to v7.1.0 and typos to 1.51.1 (#1199)

### Changed

- Collapse the five analyzer-crash guards into a harness helper (#1167)
- Share the status-dir join between golem-work.sh and worktree-rm.sh (#1186)
- Extract golem-launch auth helpers into golem-auth.sh (#1189)

### Documentation

- A private tmux server must be addressed by socket path (#1183)

### Fixed

- Refuse a golem launch whose resolved token cannot be delivered (#1168)
- Deliver the golem base URL through the token file (#1171)
- Stop shipping the .codegraph cache symlink in the tarball (#1169)
- Harden review-result provenance — run nonce, scratch-dir stamp, required flags (#1172)
- Verify a staged review harness is byte-identical before use (#1181)
- Run the golem payload as argv sh -c, never via tmux's default-shell (#1175)
- Warn when claude is missing from the golem session's PATH (#1187)
- Route every hand-built status-dir path through golem_join_status_dir (#1190)
- Deliver the launcher base URL to a golem when no token resolves (#1194)
- Detect the bindfs ghost index.lock in the main checkout (#1195)
- Refuse a golem launch on tmux older than 3.2 (#1200)

### Testing

- Cover post-create.sh's .codegraph link creation (#1180)
- Cover write_auth_file cleanup and tokenless tmux-failure branches (#1184)
- Cover harness-stage.sh's mv-failure refusal with a PATH stub (#1185)
- Cover URL-only auth-file chmod/write failure arms (#1198)
- Split the claude-PATH tests into their own fragment (#1202)
- Pin the tmux -V hang fail-open path; split tmux-version tests out (#1204)

## [0.16.0] - 2026-10-06

### Added

- Pin design-review corpora to SHAs with a citation gate (#1075)
- Back the pane idle check with the #949 work registry (#1108)
- Keep per-worktree uv venvs off the repo mount (#1091) (#1104)
- Post-remove hook in worktree-rm.sh for consumer cleanup (#1122)
- Surface an uncounted handoff R at resume and emit the count directive (#1132)
- Warn before the last full-scope review cycle, stop C3 charging the cap (#1137)
- Remove the per-worktree cargo target dir on teardown (#1152)

### CI/CD

- Bump the actions group with 2 updates (#1083)
- Bump codeql upload-sarif, ruff, typos, and dprint json plugin (#1164)

### Changed

- Split test_unpaired_listener by concern (#1087)
- Extract golem-gate-watch's pane classifiers into a sourced fragment (#1124)
- Split worktree-rm leftover cluster, bound renames (#1126)
- Extract ship-issue's opus-retry path into pure helpers (#1136)
- Share the uv-venv path derive+verify between seed and teardown (#1135)
- Split validate-review-convergence.sh under its LOC budget (#1141)

### Documentation

- No-verify rule covers git push --delete after a merge
- Name /workflow:golem N as the primary /clear resume path (#1116)

### Fixed

- Gate the prose classifier language tables (#1073) (#1076)
- Guard the python3 analyzer capture in five lint gates (#1078) (#1081)
- Use array form for lifecycle commands so Zed runs them (#1085)
- Recognise the ▰▱ Workflow-harness row as own-work pending (#1093)
- Adopt a worktree the plain removal already deregistered (#1095)
- Surface gates already open when gate-watch streams (re)arm (#1102)
- Pin tar.umask so the release tarball is not group-writable (#1103)
- Give each review run its own scratch dir (#1106)
- Stop worktree-new.sh's launch hint asserting --level 4 (#1118)
- Run the budget check on every golem path and relaunch the handoff (#1112)
- Refuse to count an unengaged review dimension as clean (#1127)
- Judge every run when a retried dimension's kept-run filter selects nothing (#1142)
- Refuse uv/cargo cache entries not owned by the current user (#1144)
- Run worktree-rm's post-remove hook unbounded, never skipped, without bounded_run (#1143)
- Reject an unknown `phase` value in the ship-issue review harness (#1149)
- Give security review a must-read checklist and explain its retry (#1147)
- Give the correctness review dimension the bug checklist (#1151)
- Stop golem-launch freezing config.sh defaults into tmux (#1156)
- Refuse a review result file of foreign provenance (#1155)
- Keep the golem auth token out of tmux argv and global env (#1158)

### Miscellaneous

- Bump containers submodule to v4.20.2
- Bump ruff 0.16.8, agnix 0.54.0, dprint json 0.24.0 (#1084)
- Bump containers submodule to v4.20.3

### Testing

- Pin the init-cycle-1 / path-later split in review-scratch recipes (#1110)
- Pin golem's collision-guard auto-resume condition (#1134)
- Pin golem-handoff-relaunch's failed post-/clear stamp write (#1140)
- Drive the real harness body in the engagement-floor AC5 test (#1139)
- Assert the virtiofs attribution at runtime, not in comments (#1148)
- Pin both seed_cache_env refusals through both keys (#1154)

## [0.15.0] - 2026-09-16

### Added

- OKF slice D — the okf-migrate migration engine (#1036)
- OKF slice H — wire the memory domain into codebase-audit (#1045)
- Go unpaired-listener arm, and signal.Notify stops mis-filing (#1046)
- OKF slice J — the move-concept transform (#934) (#1061)

### CI/CD

- Bump github/codeql-action/upload-sarif in the actions group (#1030)

### Changed

- Migrate the memory bundle to top-level `type:` (#991) (#1027)
- Re-derive the context budget on a 1M-era corpus (#1056) (#1060)

### Documentation

- Record three lessons from #934's review (#934) (#1062)

### Fixed

- Verify a brokered text directive was submitted, not just typed (#1025)
- Neutralize bidi overrides in md_safe, and correct its comment (#1023)
- Route workflow apt-get through a hardened installer (#1028)
- Stage review harnesses under cwd so the Workflow tool accepts them (#1029)
- Make the delegation rule evaluable at the decision point (#1034)
- Complete the teardown when a force removal deregisters (#1040)
- Match grep's line model in every ported scanner (#1049)
- Check escalation option premises before the operator sees them (#1052)
- Skip the pre-push suite on a pure branch delete (#1054) (#1055)
- Shard the release validate job so a tag can publish (#1064)

### Improved

- Cap tool-result volume entering context (#786) (#1051)

### Miscellaneous

- Bump containers submodule to v4.20.1

### Testing

- Measure the phantom suggestion — Enter cannot submit it (#1031)
- Guard memory-bundle baselines at pre-commit (#1007) (#1035)

## [0.14.0] - 2026-09-12

### Added

- Seed a per-worktree CARGO_TARGET_DIR off the repo mount (#969)
- Measure investigation-delegation adoption and close the #785 tally (#985)
- Catch malformed memory updates at PR review (#987)
- Reconcile the declared status/* vocabulary against the live repo (#938) (#1008)
- Phase 5 — model Bash across the four check-* scanners (closes the epic) (#1013)
- Package transcript-side token attribution (#788) (#1014)
- OKF slice F — okf-author skill + okf-librarian agent (#696)

### CI/CD

- Promote bsd-probe into merge-gate's needs (#947) (#967)

### Changed

- Phase 3 — audit the TS/JS arms against the language-support contract (#989)
- Phase 4 — audit the Python arms against the language-support contract (#994)

### Documentation

- Verify hookify stays disabled in a fresh container (#887) (#965)
- Re-measure the hookify delta on a clean window (#793) (#975)
- Verify the OWASP epic's acceptance end-to-end (#705) (#976)
- Record three more phantom prompt-buffer instances and the trigger
- Record the checker-defect sub-shape of blocking==[]
- Extend the background-exit-code lesson to a blocked git push
- Identify the phantom prompt-buffer text as the autocomplete suggestion
- Record #867 as the third checker-defect instance (#992)
- Record that the proxy path answers 200 with HTML, not JSON
- Record that adding a memory file bumps the OKF baseline
- Record two lessons from the #870 review cycle (#1009)

### Fixed

- Strip a trailing CR from every pre-scan evidence field (#982)
- Bump the okf-missing-type baseline for the memory added in 6c2ad75
- Register ship-issue's background work (#890) (#1001)
- Bump okf-missing-type to 243 — #1001 added a memory without it
- Distinguish an autocomplete suggestion from queued input in pane readers (#998)
- Narrow multi-question classifier to 2 tab signals (#986) (#1011)
- Detect a multi-question form whose tab bar scrolled off the pane (#1012)
- Accept a worktree name in worktree-rm.sh, not only an issue number (#1021)

### Improved

- Re-balance the CI shards to the Shell-portability floor (#964) (#966)
- Identify the subagent prefix cache-miss cause (#870) (#993)

### Miscellaneous

- Gate the \b-under-sed hazard and retire the drifted site counts (#970)

### Testing

- Gate a suite that FAILs while exiting 0 (#981)
- Gate review-route.sh's extension table against EXT_LANG (#979)
- Unbind the differential gate from the repo's own file shapes (#988)

## [0.13.0] - 2026-09-07

### Added

- Phase 2 — model Swift across the four check-* scanners (#869)
- Map OWASP Top 10 coverage and gate the claim (#888)
- Broker multi-question AskUserQuestion forms from golems (#901)
- OWASP slice B — seven new check-security detectors (#707), plus the #859 suite split (#905)
- Review-routing classifier, inert (part 1 of 2 — #550) (#914)
- Schedule the deterministic ai-config pre-scan (#907) (#917)
- Wire review routing into the harness (part 2 of 2 — #550) (#916)
- Wire check-security into ship-issue's pre-review gates (#708) (#918)
- Deny golem reads into peer worktrees (#630) (#926)
- Map the LLM security checklists to OWASP and add the missing categories (#929)
- OKF slice B — whole-bundle graph + health pass (#669) (#930)
- OKF slice C — semantic pass over the memory bundle (#670) (#937)
- Make pre-review scanner exclusions project-configurable (#894) (#953)
- Gate this repo's own OKF memory bundle in run-all.sh (#697) (#955)
- Golem background-work registry — the explicit half of #890's liveness signal (#957)

### CI/CD

- Bump github/codeql-action/upload-sarif to v4.37.9 (#864)

### Changed

- Extract the duplicated workflow.js prelude into one generated-and-verified source (#883)

### Documentation

- Record that pre-push already runs the full suite
- Record two lessons from shipping #836
- Record two lessons from shipping #767
- Record the #586-prelude vs #806-generator decision (#811) (#879)
- Surface the review-harness args contract at the dispatch site (#884)
- Measure #793's hookify delta — no saving found, plus the container gap (#885)
- Record eight lessons from the parallel orchestration run
- Record that a parse-time failure exits 0
- Record that grep -q under pipefail inverts a match
- Record the BSD wc padding lesson from #932
- Record three #936 lessons and split the test-validity index
- Record two lessons from #890 liveness debugging
- Expand the grep-q pipefail lesson from the #928 sweep
- Record three lessons from the #928/#946 lanes
- Generalize the glob-scoped-survey lesson to extension globs
- Record that an absent env scrub hides a PATH stub

### Fixed

- Basename-anchor check-lifecycle's bash is_test_file (#865)
- Drop host-breaking LSP binary paths from .zed/settings.json
- Seed a git credential helper in new golem worktrees (#810) (#875)
- Preserve an operator-configured credential helper (#877) (#882)
- Fail loud when a pre-scan is handed a diff instead of a file list (#891)
- Surface a run-all.sh failure through a stdout pipe (#854) (#896)
- Resolve extensionless scripts by shebang (#904)
- Report a real credential sharing a line with a placeholder (#915)
- Pick the installed scanner version numerically, not lexically (#919) (#924)
- Make the BSD parity suite parse under bash 3.2 and gate parse errors (#931)
- Cross-check the worktree registry before trusting a .git dir (part 2 of 2 — #630) (#935)
- Add missing status/* labels and make label transitions add-before-remove (#921) (#940)
- Quarantine a wedged worktree so the issue-N path is freed (#936)
- Guard note_skip_in_step_summary's flag read under set -u (#951)
- Stop reporting a background-capable turn-end as idle (#954)
- Unpad the long-function indent probe for BSD wc, and the BSD sweep it exposed (#932)
- Refuse golem dispatch when the plugin is unresolvable (#959)
- Stop `| grep -q` under pipefail inverting a successful match (#928) (#958)

### Improved

- Measure the subagent spawn prefix and correct its cost model (#873)
- Demote the conventions review dimension to a scheduled audit (#912)
- Shard run-all.sh into a CI matrix, and delete the stale timeout guards (#963)

### Miscellaneous

- Bump pinned git-cliff to 2.13.1 (#863)
- Bump containers submodule to v4.19.27

### Testing

- Anchor plant_agnix's default version to the workflow it plants for (#874)
- Pin the duplicated bash ext->lang table across the scanner pair (#889)
- Pin is_test_file basename anchoring across all 10 copies (#892)
- Cover workflow.js result-object construction past ORCH_BOUNDARY (#923)
- Gate the review-harness accepted-key list against its prose copies (#922)
- Cover the #515 ELAPSED mtime fallback's fail-open and cp_sig invariants (#952)
- Re-baseline okf-missing-type 233 -> 236

## [0.12.0] - 2026-08-29

### Added

- Language-support contract for the check-* scanners (#622 Phase 0) (#849)
- Phase 1 — model Rust across the four check-* scanners (#856)

### Changed

- Extract golem-status.sh's per-golem signal families to a sourced fragment (#803)
- Split coverage-python.sh's driver blocks into a fragment (#779) (#804)
- Split ship-issue.mjs per-area; record the workflow.js decline (#807)
- Generate the two largest workflow.js harnesses from editable fragments (#808)
- Record the per-harness workflow.js size decision (#718) (#812)

### Documentation

- Record three test-fixture lessons and correct the release memory
- Add nine memories and refresh four from recent sessions

### Fixed

- Make the golem context-budget check runnable in a worktree (#809) (#814)
- Dispatch mixed-case extensions alike in both runtimes (#818)
- Correct the worktree-refusal boundary, kill the silent eval shape, and gate it (#815) (#821)
- Install agnix with --install-links so the gate stops skipping (#826)
- Check worktree dirtiness before the removal that deregisters it (#848)
- Tolerate a partial leftover removal under bindfs/FUSE, keeping the residue fingerprint (#850)
- Count separate-file tests as production LOC (#851) (#857)

### Miscellaneous

- Bump containers submodule to v4.19.26

### Testing

- Add a TypeScript fixture pair to validate-split-verify.sh (#822)
- Share an allocate-and-retry helper across both listener port sites (#823)
- Cover the #742 cache-staging path's `npm root -g` source (#831)
- Make _cov_start_listener callable and drive both reaps' SIGKILL branch (#832)
- Add assert_file_defines and steer definition assertions to it (#830) (#835)
- Check the language matrix per category cell, not per language (#852)

## [0.11.0] - 2026-08-25

### Added

- OKF conformance validator (epic slice A) (#733)
- Plan-lens file sizing — catch decomposition needs during planning (#763)
- Share bundle seam guidance with the review lens (#729) (#773)
- Token-cost harness over Bifrost /api/logs/stats (#781) (#791)
- Bound session length with a derived context-handoff threshold (#795)
- Route fan-out investigation to subagents on a measured break-even (#785) (#798)

### Changed

- Unify the language split-shape table across both decomposition lenses (#751)
- Split validate-decomposition-detectors.sh into sourced fragments (#769)
- Multi-file shared regions, then decompose the sizing.py/patterns.py pair (#776)
- Bring checker.md under the agent prose budget (#717) (#790)

### Documentation

- Record four review/testing lessons and ignore _notes.md (#750)
- Record that verify-then-refetch is not verified (#759)
- Close the #768 stale-symlink tally — PASS on a live artifact (#775)
- Record seven failure-mode lessons from recent runs
- Apply the hookify fix, capture token baselines, and correct the #782 audit (#796)

### Fixed

- Pin the patterns.py/sizing.py primaries with shared regions (#731)
- Anchor concept-split target to the source file's directory (#735)
- Share prose file-type classification with the review lens (#746)
- Resolve AGENT_ID in golem-notify's identity ladder (#747)
- Model TypeScript as its own language in both decomposition lenses (#753)
- Model Swift as its own language in both decomposition lenses (#761)
- Audit the Rust and Go segmenters in both decomposition lenses (#757)
- Distinguish stale symlink attrs from real work in worktree-rm (#774)
- Measure every shipped Python file, not just patterns.py (#777)
- Keep acronym prefixes whole in family_prefix (#778) (#789)
- Gate hook no-op silence and correct the #782 cost attribution (#794)

### Improved

- Cache agnix's postinstall binary in ci.yml (#765)

### Miscellaneous

- Clear the 10 pre-existing agnix errors reddening every PR (#736)
- Verify agnix package signatures at both npm install sites (#758)
- Record the deliberate decision not to single-source the agnix version (#770)

### Testing

- Add a compensating lint for the CC-SK-006 suppression (#745)
- Unit-test lint-agnix-clean.sh's agnix_ver_lt and agnix_pin_in (#749)
- Key lint-agnix-clean.sh's vacuity guard on files_checked (#752)
- Cover the broken-agnix-binary skip path and surface persistent skips (#764)

## [0.10.1] - 2026-08-19

### Added

- Add a growth-aware decomposition dimension to ship-issue review (#711)

### CI/CD

- Bump github/codeql-action/upload-sarif from 4.37.6 to 4.37.7 (#716)

### Changed

- Anchor prose contracts by id, extract the agnix pre-scan (#719)

### Documentation

- Correct the claim that a go-ahead clears the self-merge block
- Record that a surviving mutation may be a real no-op
- Add two review-lesson memories and index them

### Fixed

- Give a classified file exactly one size verdict (#710)
- Size memory-bundle files by their own budgets, not code thresholds (#714)
- Treat only an unquoted `>` as a redirect in bash-guard (#721)

### Miscellaneous

- Bump ruff 0.16.0 -> 0.16.3
- Bump containers submodule v4.19.22 -> v4.19.24
- Drop SKIP_CASE_CHECK from the compose environment
- Bump containers submodule v4.19.24 -> v4.19.25

### Testing

- Add a ratcheted prose budget for plugins/**/*.md (#715)

## [0.10.0] - 2026-08-16

### Added

- Declare a CLI whose print() IS its output via stdout_is_output (#685)
- Honor stdout_is_output in check-code-health (#690)
- Bank a track composition as a runbook instead of dispatching (#691)

### CI/CD

- Bump github/codeql-action/upload-sarif (#650)

### Documentation

- Refresh the release-process memory after v0.9.0
- Record the GNU-host-cannot-mutate-a-GNU-ism lesson (#679)
- Add the parity-gate and curl-first memory lessons
- Record that a foreground git push here is expected to time out (#694)
- Record that a stop/C6-duplicate verdict can hold a live defect

### Fixed

- Coreutils-free bound, flat-agent frontmatter, two lint gaps (#682)
- Purge GNU-only regex from the shell scanners (#683)
- Name the review harness at every mention, and gate it (#688)

### Miscellaneous

- Ignore the local api-capture scratch tooling
- Finish the BSD-portability pass left open by #679 (#689)

### Testing

- Numeric-guard tracks.json issue numbers and pin the malformed case (#693)
- Close out the disposition-recall measurement (#702)

## [0.9.0] - 2026-08-05

### Added

- Deterministic file-sizing + language-aware decomposition seams (#674)

### Documentation

- Refresh release-process memory after v0.8.4
- Correct golem Phase D teardown to keep-then-prune (#652)
- Record the tmux send-keys exit-status lesson
- Record the copied-guard-is-unreachable variant (#644)
- Record two lessons from the #663 decomposition scanner
- Record the standing authorization for the review harness

### Fixed

- Report the cycle when the manifest agent throws (#651)
- Mechanize the CI-wait bound, gate prose-only env vars (#655)
- Gate the #426 destructive-shell clause across every agent (#658)
- Let the convergence helper own the re-review scope (#657)
- Detect and correct golem plan-mode drift (#660)
- Close the .sh/.py asymmetry in missing-test-file (#666)
- Deny main-session destructive git in a golem worktree (#667)
- Remove status/pr-pending when the PR actually merges (#676)
- Worktree-aware branch cleanup + guard worktree-remove --force (#677)

### Miscellaneous

- Bump containers submodule to v4.19.22

## [0.8.4] - 2026-08-02

### Changed

- Replace the fixed review cycle cap with a convergence predicate (#617)

### Documentation

- Update the release memory for v0.8.3 and the push-timeout trap
- Record the #580 disposition fix and update the blocking==[] memory
- Record the octal-month trap and three #596 testing lessons (#629)
- Prune, merge and re-index .claude/memory into a two-tier index (#633)
- Pin that ship-issue's review step must run the Workflow harness (#645)
- Settle the Workflow opt-in and make a skipped review loud (#647)

### Fixed

- Make the judge's blocking-vs-deferrable disposition satisfiable (#612)
- Reject unknown args keys in the review harness (#615)
- Read the staleness month in base 10, not octal (#627)
- Make the convergence fingerprint injective and validate line_start (#638)
- Stop three gates from silently reporting the wrong thing (#639)
- Drop the debug-arm scanner-pattern-line suppression (#643)
- Stop the review loop's verdict from misreporting why it stopped (#642)

### Testing

- Pin the py-public-symbols cross-plugin pair (#623)
- Pin the maxCycles default and pass the convergence ratio to golems (#625)
- Make disposition-policy recall measurable and seed the tally (#634)

## [0.8.3] - 2026-07-31

### CI/CD

- Bump the actions group with 2 updates (#537)

### Changed

- Re-run generic security/correctness on ci/docker deltas (#565)
- Decompose the oversized test files into per-area modules (#590)

### Documentation

- Record the collect-all assertion contract in memory (#566)
- Record the after-measurement for the review-cost changes (#569)
- Record that 'unreadable' never existed in checker.md (#570)
- Record two lint-gate traps that were costing real time (#577)
- Record why the rumdl gate cannot see scratch notes (#579)
- Record that rumdl's file selection is invocation-dependent (#582)
- Record two testing traps found while building the command-ref gate (#585)
- Use the namespaced /<plugin>:<skill> form for command cross-refs (#583)
- Record two lessons from the #564 test decomposition (#591)
- Record two tautological-test shapes found on #599/#600

### Fixed

- Give just lint the ruff→uvx fallback and refresh the docs (#572)
- Stop splitting pre-scan evidence on ':' (#574)
- Pin the ruff version across every install path (#575)
- Distinguish a genuine kill-session failure from a session-absent no-op (#581)
- Match repo-rooted tests/ for js/ts in pre-review-gates (#592)
- Find cross-directory tests in pre-review-gates discovery (#593)
- Give the pre-scan a shell arm so shell diffs can produce findings (#602)
- Stop the scanners flagging their own pattern literals (#603)
- Give untested-public-api's py/go arms cross-directory test discovery (#607)
- Narrow untested-public-api symbol selection to real public API (#608)

### Testing

- Pin the unconditional Step 3a do-not-read-repo-config posture (#561)

## [0.8.2] - 2026-07-28

### Changed

- Downgrade the 3 fable judge/verify passes to opus (#539)
- Harden the agnix precedence-dedup semantics (#546)

### Fixed

- Make the Python lint gate fail loud instead of passing vacuously (#540)
- Never let agnix read the audited repo's own config (#547)

### Improved

- Bound the review harness with a per-cycle token ceiling (#553) (#554)
- Feed deterministic scan + lint results into the review harness (#556, #557) (#558)

### Miscellaneous

- Bump containers submodule to v4.19.20

## [0.8.1] - 2026-07-24

### Changed

- Default orchestrate monitor to event-driven (#485) (#504)
- Transition-dedup golem-gate-watch --stream-liveness (#489) (#509)
- Collapse per-domain fable verify into one barrier (#490) (#519)
- Merge ship rescore+classify into one fable pass (#491) (#514)
- Move code-reviewer sub-reviewer checklists into the harness (#524)
- Split rarely-used prose to on-demand files + dedup standing-rules (#527)
- Scope ship-issue re-review cycles to the fix delta (#492) (#528)
- Memoize ci-fixer classify across the retry loop (#493) (#534)

### Documentation

- Record v0.8.0 release + semver bump-mismatch note
- Record #489 liveness-dedup + backfill audit-cycle memories
- Record wave-2 batch orchestration memories
- Record wave-2 tail batch memories

### Fixed

- Block golem worktree edits leaking into the main checkout (#475) (#502)
- Resolve coreutils via PATH, not hardcoded /usr/bin paths (#443) (#505)
- Enforce worktree-guard scope in submodule + bare-repo topologies (#501) (#507)
- Re-detect gitlink-poisoned worktree in worktree-guard (#506) (#520)
- ELAPSED worktree-mtime fallback when .started is absent (#515) (#523)
- Kill golem tmux session unconditionally in worktree-rm (#532)
- Exclude own-work-pending golems from idle detection (#517) (#535)

### Miscellaneous

- Bump containers submodule to v4.19.18

## [0.8.0] - 2026-07-22

### Added

- Make next-issue /clear resume worktree-aware (#430)
- Agnix→TSV normalizer for check-ai-config (#433)
- Consume Mode-3 container token usage in golem-status (#440)
- PreToolUse guard blocks destructive subagent shell (#448) (#450)
- Add generic check-lifecycle scanner (#456)
- Push turn-ended/idle-at-prompt stall on pane gate-watch (#447) (#455)
- Multi-sink golem event emitter (GOLEM_EVENT_SINKS) (#468)
- Wire agnix as optional checker pre-scan source (#469)
- Headless-golem idle/error detection via session transcript (#473)
- Orchestrator-push receiver for golem gate events (#407) (#476)
- Build-order-aware orchestrate/tracks lane composition (#483)
- Add GOLEM_MODEL launch knob for golem dispatch (#487) (#496)

### CI/CD

- Bump actions/setup-node in the actions group (#434)
- Add agnix SARIF code-scanning gate (#460)

### Changed

- Rename pool.json `accepting` field to `queue` (#421)
- Resolve golem-notify feed path via GOLEM_STATUS_DIR (#423)
- Agnix precedence dedup matches per issue not per line (#402) (#477)
- Suppress no-op golem-status checkpoint sweeps (#488) (#499)

### Documentation

- Record v0.7.0 release + confirmed PR-then-tag recipe
- Foreground user-directed skills + fix component counts (#437)
- Record 2026-07-19/20 orchestrate session memory learnings
- Record #426 belt+origin-lock ship (PR #449)
- Record #448 PreToolUse bash-guard ship, #426 fully closed
- Verify /golem AC#3 + AC#5 in-session, move live ACs to #451 (#453)
- Cross-link agnix pin to containers#769 companion issue (#463)
- Record session memory learnings (#487 GOLEM_MODEL + backlog)
- Wrap memory prose to satisfy rumdl MD013 (no --no-verify)
- Record no---no-verify directive; fix the lint instead
- Record #488 checkpoint-suppression + grep -c zero-count learnings

### Fixed

- Defer plan mode to Phase 2 so next-issue persists its state file (#425)
- Clear send-keys-resolved plan gates from the BLOCKED list (#431)
- Stub tmux in _run_liveness_snapshot to stop host golem leak (#438)
- Ban destructive shell in read-only review agents (#426) (#449)
- Footer-anchor pane_is_plan_gate/pane_is_gate matchers (#457)
- Clear torn-down golem ghosts + surface API-error deaths in golem-status (#464)

### Miscellaneous

- Bump containers submodule to v4.19.17 (#418)
- Follow-up test coverage + Mode-3 started stamp for #283 (#427)
- Finalize .agnix.toml tools/disable-list/version pin (#461)
- Reset container golem status cache on issue reassignment (#466)

### Testing

- Guard golem-notify default drift + cover composed override (#439)
- Remove fragile group-signal case from validate-golem-watch (#445)
- Timestamped per-stage markers in run-all.sh (#442)
- Add GOLEM_PANE_FOOTER_LINES env-override test for pane matchers (#479)
- Add tail-window boundary cases for footer-anchored pane matchers (#480)
- Cover golem-resolve + _gate_age_suffix fail-safe arms (#482)

## [0.7.0] - 2026-07-19

### Added

- Instrument top-level token counter for the frozen-counter wedge signal (#393)
- Orchestrator-brokered gate resolution inbox (#227 slice 1) (#394)
- Surface brokered-inbox state in golem-status.sh (#395) (#396)
- /golem solo local golem skill + all-mode pre-PR review parity (#410)
- Per-track status+burn checkpoint table in golem-status.sh (#414)

### Changed

- Extract Phase M into monitor-protocol.md companion (#379)
- Keep workflow.js harness prompt prefixes cache-stable (#256) (#404)

### Documentation

- Add Mode 3 container-golem branch to slow-review takeover recipe (#385)
- ADR for agnix + check-ai-config boundary (#403)
- ADR 0001 for golem event bus decision (#343 slice 1) (#408)
- Add session team memories from recent orchestrate work
- Record #283 checkpoint-table session learnings

### Testing

- Readiness-poll golem-watch signal test settle windows (#380)
- Cover fail-loud abort on readonly-tainted GIT_DIR in worktree-new/-rm (#382)
- Drive 3 review-audit ports to 100% + fix missing-api bug (#383)
- Drive 6 dev-core loop-*/drift patterns.py ports to 100% (#389)
- Behavioral + mutation coverage for remaining #355 git-env scrub vars (#386)
- Cover golem-watch readiness-poll starvation path (#388)
- Decouple invalid-bool scrub tests from git's fatal wording (#391)
- Cover golem-status token-signal render paths (#371 follow-up) (#413)

## [0.6.2] - 2026-07-17

### Added

- Auto-run a level-scaled orchestrator status sweep (#315)
- Add check-patterns-coverage.sh deterministic-coverage tool (#340)

### Changed

- Factor shared highestBy reducer (#344)
- Replace degenerate single-item pipeline() with plain awaits (#347)
- Validate feed JSON without eval-embedding untrusted line (#351)
- Single source of truth for the git-env scrub var list (#367)

### Documentation

- Add session team memories from backlog-burndown + 0.6.x releases
- Clarify orchestrate plan-gate broker-then-send flow (#302)

### Fixed

- Repair polluted main-repo core.worktree in worktree-rm.sh (#303)
- Bound Workflow invocations in wall-time at the caller (#307)
- Thread autonomy level through golem-launch.sh (#309)
- Validate id/related_ids in code-reviewer merge output (#313)
- Floor merged-finding severity at highest constituent ref (#316)
- Settle the stale #29 'not agent-drivable' plan-gate hedge (#318)
- Catch AskUserQuestion escalation forks in gate-watch pane channel (#320)
- Surface MAX_REBASES-capped rebase remainder in orchestrate (#326)
- Document classifier as a separate gate from the allow-list (#282) (#322)
- Scrub git-hook env vars in repo_root() to protect the trust guard (#329)
- Clamp planRefill lane pass to freeSlots (#331)
- Filter orphan golem-? sentinel from feed_snapshot BLOCKED set (#333)
- Bound codebase-audit + orchestrate Workflow callers in wall-time (#334)
- Resolve superproject root in repo_root() inside a submodule (#335)
- Mechanize ship-issue review wall-time stop decision (#339)
- Document golem-notify feed can't classify in-turn forks (#342)
- Init submodules in worktree-new so consuming-repo hooks pass (#346)
- Scrub git-hook env process-wide in worktree-new/-rm (#354)
- Recalibrate orchestrator review-wedge takeover heuristic (#369)
- Extend git-env scrub to GIT_CONFIG_* / GIT_CEILING_DIRECTORIES (#375)

### Miscellaneous

- Bump containers submodule to v4.19.14

### Testing

- Drive liveness_snapshot() tmux-pane wiring end-to-end (#305)
- Cover stamp-versions.mjs error paths (#308)
- Cover golem-notify golem-id derivation fallback (#310)
- Pin golem-notify second idle classifier arm (#314)
- Cover ensure_git_cliff install orchestration (#319)
- Cover golem-notify cwd-independence from a subdirectory (#330)
- Assert new_named_sandbox setup succeeds in validate-golem-notify.sh (#332)
- Drive check-docs-* patterns.py ports to 100% line-rate (#349)
- Cover highestBy malformed-input edge case (#350)
- Harden check-patterns-coverage.sh coverage (#353)
- Cover repo_root() super_root relative-path absolutize (#357)
- Cover super_root probe GIT_DIR scrub inside a submodule (#362)
- Assert golem-watch trap arms INT/TERM, not just EXIT (#358)
- Cover worktree-new-from-submodule placement end-to-end (#338) (#364)
- Close the 2×2 taint matrix — readonly GIT_DIR × super_root arm (#366)
- Cover worktree-new submodule placement under a tainted git env (#365) (#373)
- Add assert_valid_json self-test to validate-harness.sh (#374)
- Add setsid-free behavioural INT signal-path test for golem-watch (#377)

## [0.6.1] - 2026-07-15

### Fixed

- Normalize PR comment id comparison in ship-issue triage (#290)
- Anchor pane_liveness_class to the pane footer region (#291)
- Train mode fails closed on an unresolvable PR file list (#292)
- Surface budget-skipped/scan-failed domains in audit report (#294)
- Harden safeRef against traversal, absolute, and leading-dash values (#296)
- Resolve config.sh repo_root() tools via PATH, not /usr/bin (#295)
- Make code-review merge step ref-based to stop finding drift (#297)

### Miscellaneous

- Pin the rebase-agent's worktree context in poll+rebase (#293)

## [0.6.0] - 2026-07-15

### Added

- Route codebase-audit output by artifact type (#223) [**BREAKING**]
- Add 3 check-ai-config detector categories (#255)

### Changed

- Hard-remove deprecated autonomy flags, --level is the sole dial (#226) [**BREAKING**]
- Extract oversized SKILL.md sections into companions (#234)

### Documentation

- Fix stale skill cross-reference in check-docs-staleness (#231)
- Document generate_changelog() contract in release.sh (#232)
- Drop nonexistent check-patterns-coverage.sh reference (#239)

### Fixed

- Make ship-issue auto-merge worktree-aware (#235)
- Hard-abort release when changelog generation fails (#236)
- Fail loud on golem-launch plugin version skew (#237)
- Resolve worktree-new.sh tools via PATH, not /usr/bin (#241)
- Distinguish idle/errored golems from working ones in liveness (#245)
- Reap pane pipeline on golem-watch exit + cover git-cliff/golem-notify/golem-watch (#249)
- Only mark a PR rebased:true on a complete rebase (#274)
- Disqualify budget-truncated review cycles from clean:true (#275)
- Inject ANTHROPIC_AUTH_TOKEN into golem dispatch (#244) (#277)
- Resolve seed-worktree-trust root via cwd-independent repo_root (#276)
- Harden review harnesses against prompt injection (#287)
- Retry ci-fixer on transient agent failure, preserve applied fixes (#286)
- Stop routing the diff through the manifest StructuredOutput round-trip (#285)
- Budget-gate terminal agent awaits so a ceiling cannot throw the run away (#288)

### Miscellaneous

- Bump containers submodule to v4.19.12 (#213)

## [0.5.0] - 2026-07-03

### Added

- Install Python 3.12 for the patterns.sh port (#17) (#154)
- Wire codegraph MCP + track .codegraph cache symlink
- Queue dependencies first for an explicitly-named blocked issue (#160)
- Python-primary check-security pre-scan + bash-3.2 portability (#169)
- Port check-docs-missing-api pre-scan to Python 3.11+ (#170)
- Port check-code-health pre-scan to Python 3.11+ (#172)
- Port high-tier pre-scan tools to Python 3.11+ (phase 2) (#173)
- Port moderate-tier pre-scan tools to Python 3.11+ (phase 2) (#182)
- Port simple-tier pre-scan tools to Python 3.11+ (phase 2)
- Autonomy-level contract & gate taxonomy (L1–L4) (#188)
- Next-issue autonomy_level (1–4) replaces binary autonomous (#191)
- Scope sudo to a command allowlist (drop NOPASSWD:ALL) (#192)
- Mid-flight escalation gate for architectural/directional decisions (#194)
- Ship-issue merge-on-green+clean-review as level-aware routine gate (#195)
- Add Codecov coverage reporting + expand README badges (#196)
- Structured dead-end summary for unresolvable gates (#197)
- Orchestrate tracks composition mode (#178 Part A) (#201)
- Orchestrate setup flow + lone /next-issue L1–L4 prompt (#202)
- Orchestrate lane-aware serial refill (#199 Part C) (#203)
- Extract autonomy-level gate disposition into a resolver script (#207)

### CI/CD

- Add Python (ruff) + shellcheck lint gates across the board (#185)

### Changed

- Retier agents/skills for the 5-gen models (#156)
- Cap critical at L3, remove force-auto-critical overrides (#200)
- Remove deprecated AUTOMERGE auto-merge fast path (#211)

### Documentation

- Document passwordless-sudo + SYS_ADMIN threat model (#158)
- Document tmux launch permission setup for first dispatch (#165)
- Reconcile autonomy language to L1–L4 + bake in never-time-out rule (#210)
- Add session team memories for autonomy/ship-issue work

### Fixed

- Correct 3 latent check-security scanner regex bugs (#171)
- Correct 5 latent pre-scan scanner bugs found during the port (#184)
- Namespace golem launch commands to /workflow:next-issue (#163)
- Make bash/python pre-scans byte-equivalent + add differential gate (#187)
- Guard check-ai-config get_frontmatter against pipefail abort (#208)

### Miscellaneous

- Bump containers to v4.19.10; disable /run tmpfs

### Testing

- Add source-level category-slug parity gate (patterns.sh ↔ patterns.py) (#193)
- Behavioral coverage gate for check-ai-config detectors (#206)

## [0.4.0] - 2026-07-02

### Added

- Sign releases (cosign keyless) + extend empty-handler test coverage (#142)

### Changed

- Rename next-issue-ship skill to ship-issue (#129)
- Dedupe debug-statement scanner via drift guard (#131)
- Unify test-file classification across scanners (#138)
- Gate project audit-* dispatch + mirror gate into checker.md (#151)

### Documentation

- Add typos-gate-blocks-push memory note

### Fixed

- Harden release pipeline (PR #142 follow-ups) (#147)
- SwiftPM/Swift Testing detection + release Group D coverage + release.yml tempfile cleanup (#150)
- Sign releases with cosign 3.x bundle format (--bundle) (#153)

### Testing

- Add positive fixtures for tech-debt-marker and empty-handler (#140)

## [0.3.0] - 2026-07-01

### Added

- Retrofit codebase-audit onto the Workflow tool (#77)

### Changed

- Split oversized SKILL.md files into companion docs (#104)
- Split oversized SKILL.md files into companion docs (#106)
- Document single-file constraint and guard template drift (#109)
- Split orchestrate harness modes into entry-point functions (#114)
- Gate codebase-audit patterns.sh execution by source (#122)
- Gate project check-* SKILL.md content loading (#127)

### Documentation

- Add CI build-status badge to README (#76)
- Add session team memories to .claude/memory (#79)
- Fix golem-gate-watch.sh path in orchestrate skill (#108)
- Fix stale nested-layout refs in agent-author Orchestrator Detection (#111)
- Correct agent count to 3 and drop misattributed issue-writer (#116)
- Replace version-pinned README highlights with CHANGELOG pointer (#118)
- Retitle CLAUDE.md H1 to a neutral developer-guide heading (#119)
- Note namespaced agentType convention; refresh #126 memory

### Fixed

- Verify git-cliff binary checksum before sudo install (#112)
- Pin cargo install git-cliff to GIT_CLIFF_VERSION with --locked (#113)
- Namespace Workflow agentType refs to <plugin>:<name> (#128)

### Miscellaneous

- Align audit-ai-config model to sonnet (#115)

### Testing

- Cover the release toolchain with validate-release.sh (#101)
- Self-test the harness; add assert_not_contains (#102)
- Enforce BUDGET_FLOOR consistency across workflow harnesses (#103)
- Cover inline-flow and multi-value block-list subagent_type forms (#105)
- Cover seed-worktree-trust.sh path validation (#110)
- Cover untested golem/worktree helper scripts (#82) (#117)
- Cover pre-review-gates scan categories and skip policy (#83) (#120)
- Add unit tests for workflow.js pure helpers (#121)

## [0.2.0] - 2026-06-29

### Added

- Pin GitHub Actions to commit SHAs (#46)
- Threshold checkpoints + env-var overrides for long-running ship actions (#62)
- Harden release.yml release-create against expression injection (#61)

### CI/CD

- Restrict fork-PR untrusted script execution in quality-gates (#51)
- Tighten release.yml tag trigger to semver (#54)
- Add per-job timeout-minutes to ci.yml and release.yml (#55)
- Keep pinned-action SHAs and version comments in sync (#57)
- Sandbox fork-PR manifest gate; add action-pin lint and merge-gate (#63)
- Bump the actions group across 1 directory with 2 updates (#60)
- Bump CI and release workflows to Node 24 (#74)

### Changed

- Rename --auto autonomy flag to --autonomous (deprecated alias) (#72)

### Documentation

- Drop removed needs_regen field from rebase-agent doc table (#71)

### Fixed

- Guard null .ts in golem-gate-watch feed filter (#39)

### Miscellaneous

- Allow-list intentional regex stems in typos + add team memory (#37)
- Pin Node 24 for the next devcontainer build (#73)

### Testing

- Add test-framework architecture doc + wire run-all.sh into CI/lefthook (#44)
- Harden gate suite — phase↔meta, agentType, required_tools, and pre-scan robustness (#65)

## [0.1.0] - 2026-06-28

### Added

- Scaffold marketplace + dev-core/review-audit/workflow manifests + CI (#7)
- Migrate general dev + authoring skills/agents (#10)
- Migrate audit/check suite + issue-writer (#11)
- Migrate golem/issue flow + de-just bundled scripts (#13)
- Add semver release flow (VERSION + vX.Y.Z tag + CHANGELOG) (#35)

### Documentation

- Document flat agents/<name>.md layout requirement (#15)

### Fixed

- Flatten plugin agents to agents/<name>.md for discovery (#14)
- Register golem-notify Notification hook + de-scaffold docs (#30)
- Register golem-notify Notification hook + de-scaffold docs (#34)

### Miscellaneous

- Seed repository (README, dual license, gitignore)
- Bootstrap dev environment (#9)

### Testing

- Relocate skill/agent quality gates + fixtures (#12)

[0.26.0]: https://github.com/joshjhall/librarian/compare/v0.25.0...v0.26.0
[0.25.0]: https://github.com/joshjhall/librarian/compare/v0.24.0...v0.25.0
[0.24.0]: https://github.com/joshjhall/librarian/compare/v0.23.0...v0.24.0
[0.23.0]: https://github.com/joshjhall/librarian/compare/v0.22.0...v0.23.0
[0.22.0]: https://github.com/joshjhall/librarian/compare/v0.21.0...v0.22.0
[0.21.0]: https://github.com/joshjhall/librarian/compare/v0.20.0...v0.21.0
[0.20.0]: https://github.com/joshjhall/librarian/compare/v0.19.0...v0.20.0
[0.19.0]: https://github.com/joshjhall/librarian/compare/v0.18.0...v0.19.0
[0.18.0]: https://github.com/joshjhall/librarian/compare/v0.17.0...v0.18.0
[0.17.0]: https://github.com/joshjhall/librarian/compare/v0.16.0...v0.17.0
[0.16.0]: https://github.com/joshjhall/librarian/compare/v0.15.0...v0.16.0
[0.15.0]: https://github.com/joshjhall/librarian/compare/v0.14.0...v0.15.0
[0.14.0]: https://github.com/joshjhall/librarian/compare/v0.13.0...v0.14.0
[0.13.0]: https://github.com/joshjhall/librarian/compare/v0.12.0...v0.13.0
[0.12.0]: https://github.com/joshjhall/librarian/compare/v0.11.0...v0.12.0
[0.11.0]: https://github.com/joshjhall/librarian/compare/v0.10.1...v0.11.0
[0.10.1]: https://github.com/joshjhall/librarian/compare/v0.10.0...v0.10.1
[0.10.0]: https://github.com/joshjhall/librarian/compare/v0.9.0...v0.10.0
[0.9.0]: https://github.com/joshjhall/librarian/compare/v0.8.4...v0.9.0
[0.8.4]: https://github.com/joshjhall/librarian/compare/v0.8.3...v0.8.4
[0.8.3]: https://github.com/joshjhall/librarian/compare/v0.8.2...v0.8.3
[0.8.2]: https://github.com/joshjhall/librarian/compare/v0.8.1...v0.8.2
[0.8.1]: https://github.com/joshjhall/librarian/compare/v0.8.0...v0.8.1
[0.8.0]: https://github.com/joshjhall/librarian/compare/v0.7.0...v0.8.0
[0.7.0]: https://github.com/joshjhall/librarian/compare/v0.6.2...v0.7.0
[0.6.2]: https://github.com/joshjhall/librarian/compare/v0.6.1...v0.6.2
[0.6.1]: https://github.com/joshjhall/librarian/compare/v0.6.0...v0.6.1
[0.6.0]: https://github.com/joshjhall/librarian/compare/v0.5.0...v0.6.0
[0.5.0]: https://github.com/joshjhall/librarian/compare/v0.4.0...v0.5.0
[0.4.0]: https://github.com/joshjhall/librarian/compare/v0.3.0...v0.4.0
[0.3.0]: https://github.com/joshjhall/librarian/compare/v0.2.0...v0.3.0
[0.2.0]: https://github.com/joshjhall/librarian/compare/v0.1.0...v0.2.0
[0.1.0]: https://github.com/joshjhall/librarian/compare/568c46603b0561440d3b1a151780f71d5e4c3e7b...v0.1.0
