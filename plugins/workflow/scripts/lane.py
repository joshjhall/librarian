#!/usr/bin/env python3
"""lane — check a finished golem, refill its lane, watch a tracks run (#1777).

Run it through lane.sh, which finds the main checkout, the status dir, the forge
and the merge gate's name. Reference: skills/orchestrate/lane-cli.md.

Exit codes: 0 safe, or done; 1 no, and nothing was changed; 2 usage; 3 unknown,
and nothing was changed; 4 another orchestrator's golem; 5 `refill` stopped part
way with the lane unmoved.
"""

from __future__ import annotations

import argparse
import os
import sys

# The shim runs this file with `python3 -I`, which leaves its directory off sys.path.
_HERE = os.path.dirname(os.path.abspath(__file__))
if _HERE not in sys.path:
    sys.path.insert(0, _HERE)

import lane_check as lc  # noqa: E402
import lane_refill as lr  # noqa: E402
import lane_watch as lw  # noqa: E402
import tracks_meta as tm  # noqa: E402
import tracks_store as ts  # noqa: E402
from lane_env import Env, LaneError, one_line  # noqa: E402

UNKNOWN = 3


def _positive(text: str) -> int:
    value = int(text)
    if value < 1:
        raise ValueError(text)
    return value


def _seconds(text: str) -> int:
    value = int(text)
    if value < 0:
        raise ValueError(text)
    return value


def _add_check_flags(parser: argparse.ArgumentParser) -> None:
    parser.add_argument(
        "--allow-open",
        type=lc.numbers,
        default=frozenset(),
        metavar="N,…",
        help="issues that may stay open: the PR only contributes to them",
    )
    parser.add_argument(
        "--no-ci", action="store_true", help="accept a head without any CI check"
    )
    parser.add_argument(
        "--wait",
        type=_seconds,
        default=0,
        metavar="SECONDS",
        help="after a merge, wait this long for closed issues and an idle golem",
    )


def build_parser() -> argparse.ArgumentParser:
    parser = argparse.ArgumentParser(prog="lane.sh", description=__doc__)
    sub = parser.add_subparsers(dest="command", required=True)
    check = sub.add_parser("check", help="is golem N finished? read-only")
    check.add_argument("issue", type=_positive)
    _add_check_flags(check)
    refill = sub.add_parser(
        "refill", help="start the lane's next issue, once its old golem is torn down"
    )
    refill.add_argument("lane", type=_seconds)
    refill.add_argument("--level", type=int, choices=range(1, 5))
    refill.add_argument(
        "--vetted",
        type=lc.numbers,
        default=frozenset(),
        metavar="N,…",
        help="issues that an operator read, whose author cannot push here",
    )
    refill.add_argument("--dry-run", action="store_true")
    _add_check_flags(refill)
    watch = sub.add_parser("watch", help="one line per event")
    watch.add_argument("--interval", type=_positive, default=60, metavar="SECONDS")
    watch.add_argument("--once", action="store_true", help="one poll, then exit")
    return parser


def dispatch(env: Env, args: argparse.Namespace) -> int:
    forge = tm.GitHub(env.prefix)
    if args.command == "watch":
        return lw.watch(env, forge, args.interval, args.once)
    options = lc.Options(args.allow_open, args.no_ci, args.wait)
    if args.command == "check":
        return lc.report(lc.check(env, forge, args.issue, options))
    want = lr.Request(args.lane, args.level, args.vetted, args.dry_run, options)
    return lr.refill(env, forge, want)


def main(argv: list[str] | None = None) -> int:
    args = build_parser().parse_args(argv)
    try:
        env = Env.read(os.environ)
        if env.forge != "gh":
            raise LaneError("GitLab is not supported; nothing was read or changed")
        return dispatch(env, args)
    except (LaneError, tm.MetaError, ts.StoreError) as exc:
        print(f"lane: {one_line(str(exc))}", file=sys.stderr)
        return UNKNOWN


if __name__ == "__main__":
    try:
        sys.exit(main())
    except KeyboardInterrupt:
        sys.exit(130)
