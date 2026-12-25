# Shard balance after adding `50-lint-parity` (#1772)

Status: **measured.** The first full run of the new split is below.

Figures are stage seconds from full CI runs of 2026-12-24 and 2026-12-25, except
where a section says otherwise. Each leg gets its own runner, so compare legs
within one run, never across two. Job wall clock adds setup on top: usually about
25 s, 108 s at most in these runs.

## Why a fifth shard

`30-scanners` was cancelled at its 1200 s cap in three attempts, with every
finished stage passing:

| Run                 | Finished stages | Job wall clock |
| ------------------- | --------------: | -------------: |
| 51637743183         |            1176 |           1206 |
| 51743142881 att. 1  |            1179 |           1217 |
| 51743142881 att. 2  |             994 |           1214 |

Runner speed is the cause. Over the stages both runs finished, attempts 1 and 2
took 1.53 and 1.60 times as long as main run 51739692281. Attempt 3, the same
commit, passed in 781 s.

Shuffling stages between four shards does not fix it. `40-delivery` already
averages 730 s and reached 882 s, `20-golem` is one 530 s stage plus small ones,
and `10-portability` is one indivisible stage.

## What moved

No stage was changed, only the shard that runs it. Seconds over the 42 passing
runs below:

| Stage                                             | From        | Mean | Min | Max |
| ------------------------------------------------- | ----------- | ---: | --: | --: |
| Pre-scan bash<->python differential               | 30-scanners |  204 | 158 | 264 |
| Lint-gate integrity (resolution + skip reporting) | 40-delivery |  183 | 142 | 231 |
| Shellcheck (bundled shell scripts)                | 30-scanners |  170 | 123 | 215 |
| Python-port contract + bash parity                | 30-scanners |   21 |  16 |  27 |

## Every run, re-summed under the new split

Column names are shard number prefixes. `10` and `20` are unchanged. These are
real stage times added up under the new split, not runs of it.

| Run                |  10 |  20 | 30 before | 30 now | 40 before | 40 now | 50 now | Slowest now |
| ------------------ | --: | --: | --------: | -----: | --------: | -----: | -----: | ----------: |
| 51567839355        | 705 | 571 |      1024 |    520 |       882 |    652 |    734 |         734 |
| 51587036043        | 703 | 601 |       994 |    516 |       806 |    611 |    673 |         703 |
| 51614676447 att. 3 | 458 | 546 |       678 |    363 |       826 |    610 |    531 |         610 |
| 51616967714        | 707 | 540 |       907 |    439 |       754 |    558 |    664 |         707 |
| 51617284708        | 787 | 519 |       765 |    378 |       744 |    563 |    568 |         787 |
| 51618992622        | 615 | 561 |       863 |    464 |       607 |    455 |    551 |         615 |
| 51619695524        | 611 | 552 |       927 |    445 |       734 |    567 |    649 |         649 |
| 51619951967        | 547 | 630 |       647 |    328 |       604 |    448 |    475 |         630 |
| 51620401591        | 707 | 497 |       692 |    344 |       837 |    618 |    567 |         707 |
| 51624302994        | 722 | 589 |       807 |    412 |       606 |    451 |    550 |         722 |
| 51625789567        | 449 | 577 |       796 |    407 |       833 |    618 |    604 |         618 |
| 51627928269        | 530 | 504 |       734 |    401 |       866 |    635 |    564 |         635 |
| 51629488113        | 549 | 573 |       707 |    375 |       588 |    439 |    481 |         573 |
| 51632075285        | 704 | 595 |       794 |    410 |       682 |    529 |    537 |         704 |
| 51634690012        | 502 | 660 |       933 |    467 |       752 |    572 |    646 |         660 |
| 51639410821        | 632 | 592 |       911 |    514 |       662 |    513 |    546 |         632 |
| 51642194559        | 772 | 769 |       874 |    488 |       776 |    579 |    583 |         772 |
| 51643146178        | 667 | 571 |      1107 |    624 |       838 |    620 |    701 |         701 |
| 51643591376        | 607 | 532 |      1070 |    593 |       844 |    622 |    699 |         699 |
| 51643885468        | 711 | 487 |       769 |    453 |       728 |    554 |    490 |         711 |
| 51645613423        | 604 | 661 |       792 |    461 |       614 |    456 |    489 |         661 |
| 51645917212        | 533 | 555 |      1158 |    654 |       738 |    545 |    697 |         697 |
| 51647471478        | 743 | 583 |       927 |    533 |       606 |    450 |    550 |         743 |
| 51647909413        | 611 | 571 |      1082 |    601 |       855 |    634 |    702 |         702 |
| 51648666632        | 711 | 575 |      1091 |    599 |       855 |    631 |    716 |         716 |
| 51650460114        | 616 | 576 |       806 |    466 |       727 |    559 |    508 |         616 |
| 51652704601        | 581 | 640 |      1028 |    592 |       617 |    457 |    596 |         640 |
| 51654836541        | 602 | 634 |       711 |    392 |       755 |    555 |    519 |         634 |
| 51655309734        | 617 | 573 |       753 |    438 |       651 |    509 |    457 |         617 |
| 51656038172        | 612 | 569 |       951 |    532 |       606 |    449 |    576 |         612 |
| 51657329743        | 536 | 581 |       803 |    443 |       739 |    562 |    537 |         581 |
| 51658573175        | 531 | 498 |      1074 |    597 |       673 |    519 |    631 |         631 |
| 51661631526        | 730 | 674 |       890 |    517 |       612 |    455 |    530 |         730 |
| 51663465605        | 725 | 616 |       806 |    450 |       829 |    615 |    570 |         725 |
| 51665602534        | 555 | 553 |       836 |    474 |       618 |    463 |    517 |         555 |
| 51727607270        | 461 | 626 |       803 |    459 |       724 |    550 |    518 |         626 |
| 51729516924        | 497 | 606 |       952 |    550 |       657 |    514 |    545 |         606 |
| 51729974633        | 662 | 494 |       972 |    559 |       717 |    545 |    585 |         662 |
| 51732243372        | 721 | 588 |       758 |    428 |       740 |    559 |    511 |         721 |
| 51737156838        | 712 | 595 |      1061 |    627 |       822 |    608 |    648 |         712 |
| 51739692281        | 613 | 611 |       781 |    454 |       770 |    568 |    529 |         613 |
| 51743142881 att. 3 | 473 | 569 |       781 |    456 |       752 |    556 |    521 |         569 |
| **Mean**           | 622 | 581 |       877 |    482 |       730 |    547 |    578 |             |
| **Max**            | 787 | 769 |      1158 |    654 |       882 |    652 |    734 |         787 |

The slowest leg of any passing run falls from 1158 s to 787 s, and that 787 s is
`10-portability`, which no split can shorten.

## Measured after the move

The first full run of the five-leg split, 51752764653 attempt 1 (PR #1773, commit
`2c81c7b`). Every leg passed. Stage time includes the shard partition check, which
every leg runs.

| Leg              | Stage seconds | Job wall clock |
| ---------------- | ------------: | -------------: |
| `10-portability` |           604 |            626 |
| `20-golem`       |           662 |            722 |
| `30-scanners`    |           466 |            506 |
| `40-delivery`    |           656 |            687 |
| `50-lint-parity` |           495 |            517 |

The slowest leg finished 478 s under the cap. This is one run, not a slow-runner
case: the section below covers that.

## The slow runner

- **The cancelled attempts.** Re-summed, attempt 1 of run 51743142881 gives 686 s
  for `30-scanners` and 689 s for `50-lint-parity`. The first leaves out about 15 s
  of stages that never ran. Run 51637743183 gives 650 s and 726 s.
- **Every leg slow at once.** Main run 51739692281's legs (613 / 611 / 454 / 568 /
  529 s) times 1.6 are 981 / 978 / 726 / 909 / 846 s. The slowest is 219 s under
  the cap before setup. No observed run was that slow on `10-portability` or
  `20-golem`: their maxima are 787 s and 769 s.

`timeout-minutes` stays 20 in both workflows.

## Nothing dropped

The 168 stage labels collected from `tests/shards/` are the same before and after
the move. `tests/validate-shards.sh` passes, including its check that the `ci.yml`
and `release.yml` matrices both equal `SHARDS`.

## Recipe

For each run, list the jobs of every attempt, fetch each `Skill/agent quality
gates` job log
(`gh api --allow-escape-sequences repos/{owner}/{repo}/actions/jobs/<id>/logs`),
and sum the `[ok] <stage> (Ns)` lines per shard. Without that flag, `gh` refuses
to print these logs and the sums silently read zero.
