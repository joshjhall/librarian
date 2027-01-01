# Shard balance after the portability check got fast (#1862)

Status: **measured.** The first full run of the new split is in § *The first full run*.

Figures are stage seconds from the 15 full `main` runs of 2026-12-31, once the fast
portability check (#1861) and parallel shellcheck (#1881) had merged. Each leg gets
its own runner, so compare legs within one run, never across two. Job wall clock adds
setup on top.

## The slow test file

`tests/golem-scripts/101-mode-check-verify-text.sh` took 123 to 129 s in those runs,
mean 125 s. `golem-mode-check-verify-text.sh` waits 1 s before and after each Enter,
and the cases sat through every wait. Its tmux stub now plants a `sleep` that logs
its argument and returns, found through `PATH`, so the production script is untouched.

In CI the file now takes **17 s** for its 26 cases (run 53057784409), so it saves about
108 s. Run alone on one dev box, it went from 126 s to 12 s.

The new case, `test_mode_verify_text_waits_around_each_enter`, pins the order and
length of the production waits.

**The cases still catch breakage.** Each row is one deliberate break in
`golem-mode-check-verify-text.sh`, run against the old and the new test file. Every
case that failed with the old file also failed with the new one.

| Break                                          | Old: cases failed | New: cases failed |
| ---------------------------------------------- | ----------------: | ----------------: |
| None (control)                                 |                 0 |                 0 |
| No retry after the first Enter                 |                 2 |                 3 |
| Payload and Enter in one send                  |                 3 |                 3 |
| Any composer state read as submitted           |                 4 |                 5 |
| Occupied composer not refused                  |                 1 |                 1 |
| Dim suggestion refused                         |                 4 |                 4 |
| Unreadable pre-send echo ignored               |                 4 |                 4 |
| Unchanged echo accepted                        |                 1 |                 1 |
| Short directive matched by prefix              |                 1 |                 1 |
| Orphan Queued line ignored                     |                 1 |                 1 |
| Queued never counted as delivered              |                12 |                12 |
| No `--` before the payload                     |                 1 |                 1 |
| Unreadable post-send echo accepted             |                 2 |                 2 |
| Echo match always skipped                      |                 4 |                 4 |
| Echo match required after a suggestion         |                 2 |                 2 |
| Waits removed                                  |                 0 |                 1 |
| Waits doubled                                  |                 0 |                 1 |

## What moved

No stage was changed, only the shard that runs it. Means over the same runs:

| Stage                                              | From        | To             | Mean |
| -------------------------------------------------- | ----------- | -------------- | ---: |
| check-repo-baseline hook-entry and CI-config rules | 30-scanners | 10-portability |  137 |
| check-repo-baseline detector fixtures              | 30-scanners | 10-portability |   55 |
| check-repo-baseline test-selector rules            | 30-scanners | 10-portability |   30 |
| CI-wait bounded poll loop                          | 40-delivery | 10-portability |   93 |
| bounded waiters (deploy, container, HTTP, command) | 40-delivery | 10-portability |   88 |
| CI-wait GitLab pipeline waiter                     | 40-delivery | 10-portability |   16 |
| CI-wait ignored checks (tiered CI)                 | 40-delivery | 10-portability |    3 |
| CI-wait stop decision                              | 40-delivery | 10-portability |   <1 |
| bounded_run behavior (capture bound)               | 40-delivery | 30-scanners    |   41 |

`50-lint-parity` gives nothing up. The issue expected it to, but #1881 cut its
shellcheck stage, and it is now the shortest leg of the new split.

## Every run, re-summed under the new split

Column names are shard number prefixes. "Now" columns are real stage times added up
under the new split, not runs of it. `20` is the same in both halves because these
runs predate the faster test file.

| Run | 10 before | 20 before | 30 before | 40 before | 50 before | Slowest before | 10 now | 20 now | 30 now | 40 now | 50 now | Slowest now |
| --- | --: | --: | --: | --: | --: | --: | --: | --: | --: | --: | --: | --: |
| 53045846011 | 74 | 557 | 517 | 818 | 467 | 818 | 450 | 557 | 400 | 559 | 467 | 559 |
| 53044854798 | 50 | 597 | 707 | 721 | 474 | 721 | 468 | 597 | 522 | 488 | 474 | 597 |
| 53033365903 | 85 | 707 | 673 | 865 | 470 | 865 | 535 | 707 | 498 | 590 | 470 | 707 |
| 53031839889 | 52 | 532 | 623 | 859 | 372 | 859 | 484 | 532 | 466 | 584 | 372 | 584 |
| 53009769483 | 74 | 636 | 667 | 667 | 583 | 667 | 469 | 636 | 490 | 449 | 583 | 636 |
| 53005398485 | 88 | 721 | 793 | 633 | 371 | 793 | 532 | 721 | 566 | 416 | 371 | 721 |
| 52912901281 | 71 | 646 | 801 | 739 | 464 | 801 | 550 | 646 | 574 | 487 | 464 | 646 |
| 52909981968 | 52 | 619 | 660 | 788 | 467 | 788 | 492 | 619 | 488 | 520 | 467 | 619 |
| 52909102253 | 84 | 589 | 522 | 625 | 467 | 625 | 425 | 589 | 402 | 404 | 467 | 589 |
| 52902762742 | 75 | 615 | 659 | 683 | 394 | 683 | 488 | 615 | 482 | 447 | 394 | 615 |
| 52896821090 | 83 | 614 | 724 | 616 | 567 | 724 | 498 | 614 | 526 | 399 | 567 | 614 |
| 52892363851 | 85 | 633 | 793 | 765 | 447 | 793 | 542 | 633 | 571 | 530 | 447 | 633 |
| 52891998976 | 87 | 639 | 581 | 712 | 457 | 712 | 463 | 639 | 432 | 485 | 457 | 639 |
| 52888713038 | 82 | 671 | 672 | 858 | 360 | 858 | 527 | 671 | 495 | 590 | 360 | 671 |
| 52868385528 | 84 | 637 | 796 | 700 | 578 | 796 | 536 | 637 | 571 | 473 | 578 | 637 |
| **Mean** | 75 | 628 | 679 | 737 | 463 | 767 | 497 | 628 | 499 | 495 | 463 | 631 |
| **Max** | 88 | 721 | 801 | 865 | 583 | 865 | 550 | 721 | 574 | 590 | 583 | 721 |

The faster file takes about another 108 s off `20-golem` (125 s less the 17 s measured
in CI), for a mean near 520 s. The slowest leg of a run then averages 559 s, down from
767 s. Both figures are old runs re-added, less that one measured saving.

## The first full run

Run 53057784409, the first full run of PR #1932, on commit `239b73c`. Every leg passed.

| Leg            | Stage seconds | Job wall clock |
| -------------- | ------------: | -------------: |
| 10-portability |           445 |            479 |
| 20-golem       |           577 |            603 |
| 30-scanners    |           505 |            526 |
| 40-delivery    |           613 |            636 |
| 50-lint-parity |           453 |            472 |

The slowest leg took 613 s. Before the re-balance, the slowest leg of a run took 625 to
865 s, mean 767 s. This is one run, and each leg's runner differs, so it confirms the
split works but does not replace the means above.

## The cap

`timeout-minutes` stays 20 in both workflows. The highest leg mean is 628 s before
that saving. A slow runner takes about 1.6 times as long as a fast one
(`shard-balance-e2e-1772.md`), so even 628 s becomes 1005 s, under the 1200 s cap.

## Recipe

As in `shard-balance-e2e-1772.md`: for each run, fetch every `Skill/agent quality
gates` job log
(`gh api --allow-escape-sequences repos/{owner}/{repo}/actions/jobs/<id>/logs`)
and sum the `[ok] <stage> (Ns)` lines per shard. A test file's time is the sum of
the gaps between consecutive `PASS` lines that end in its name.
