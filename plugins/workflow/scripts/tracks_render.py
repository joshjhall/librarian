"""tracks_render — the text form of `tracks.sh report` (#1645).

It reads only the report that `tracks_report.build` returns, so everything it
prints is also in the JSON.
"""

from __future__ import annotations

from collections.abc import Iterable


def refs(issues: Iterable[int]) -> str:
    return ", ".join(f"#{i}" for i in issues) or "none"


def _head_text(row: dict) -> str:
    head = f"#{row['head']}"
    if row["stage"] == "pending":
        return f"{head} not dispatched"
    if row["stage"] == "no-pr":
        return f"{head} no PR yet"
    if row["stage"] == "closed":
        return f"{head} closed, waiting for advance"
    if row["stage"] == "merged":
        return f"{head} PR #{row['pr']} merged, waiting for advance"
    cycle = row["review_cycle"]
    review = "no review-cycle commit" if cycle is None else f"review cycle {cycle}"
    draft = "draft " if row["draft"] else ""
    return f"{head} {draft}PR #{row['pr']}, CI {row['ci']}, {review}"


def _flow_text(name: str, trend: dict) -> str:
    return (
        f"  by {name}: {trend['verdict']}"
        f" ({trend['finished']} finished, {trend['added']} added,"
        f" net {trend['per_hour']:+g} per hour)"
    )


def _eta_text(eta: dict) -> str:
    if eta["reason"]:
        return f"ETA: none ({eta['reason']})"
    # `at` is None when the estimate runs past the last date Python can hold.
    when = f", {eta['at']}" if eta["at"] else ""
    return f"ETA: about {eta['hours']:g} h{when} (rough)"


def _family_text(family: dict) -> str:
    parts = [
        f"gen {row['generation']}: {len(row['open'])} of {row['count']} open,"
        f" weight {row['open_weight']}, severity {'/'.join(row['open_severities'])}"
        for row in family["generations"]
        if row["open"]
    ]
    if len(family["generations"]) > 1:
        before, last = family["generations"][-2:]
        parts.append(
            f"gen {before['generation']} -> {last['generation']}:"
            f" {before['count']} -> {last['count']} filed,"
            f" weight {before['weight']} -> {last['weight']}"
        )
    outside = "" if family["in_plan"] else " (not in the plan)"
    return f"  #{family['root']}{outside} {family['verdict']}: {'; '.join(parts)}"


def render(report: dict) -> str:
    top, eta, uneven = report["headline"], report["eta"], report["imbalance"]
    window = f"{report['window_hours']:g} h"
    lines = [f"queue report {report['generated_at']}, window {window}"]
    share = ", ".join(f"{k} {v}" for k, v in top["by_verdict"].items())
    lines.append(
        f"headline: {top['verdict']} (open weight {top['open_weight']}: {share})"
    )
    for row in report["lanes"]:
        lines.append(
            f"lane {row['lane']}: {_head_text(row)}; {row['remaining_count']} queued,"
            f" {row['open_issues']} issue(s) open, weight {row['open_weight']}"
        )
        if row["unlabelled"]:
            lines.append(
                f"  no effort label, counted as medium: {refs(row['unlabelled'])}"
            )
    done, new = report["throughput"], report["inflow"]
    lines.append(f"merged: {len(done['merged'])} PR(s), {done['per_hour']:g} per hour")
    lines.append(
        f"added: {len(new['issues'])} issue(s), weight {new['weight']};"
        f" {new['total']} since the run began"
    )
    lines.append("net flow:")
    lines += [_flow_text(k, report["flow"][k]) for k in ("count", "weight")]
    lines.append(_eta_text(eta))
    if uneven["last_lane"] is not None:
        lines.append(
            f"finishes last: lane {uneven['last_lane']} (weight"
            f" {uneven['last_weight']}); lightest: lane {uneven['lightest_lane']}"
            f" ({uneven['lightest_weight']}); spread {uneven['spread']}"
        )
    moves = report["rebalance"]
    for move in moves["moves"]:
        lines.append(
            f"rebalance would move {refs(move['issues'])} from lane {move['from']}"
            f" to lane {move['to']}: {move['reason']}"
        )
    lines += [f"rebalance: {note}" for note in moves["notes"]]
    if moves["blocked_lanes"]:
        lanes = ", ".join(str(n) for n in moves["blocked_lanes"])
        lines.append(f"rebalance: a stored policy is blocked for lane {lanes}")
    lines += _lineage_lines(report["lineages"])
    return "\n".join(lines + [f"note: {note}" for note in report["notes"]])


def _lineage_lines(families: list[dict]) -> list[str]:
    live = [f for f in families if f["verdict"] != "done"]
    plain = [f for f in live if [g["generation"] for g in f["generations"]] == [0]]
    lines = [f"lineages: {len(live)} open, {len(families) - len(live)} done"]
    lines += [_family_text(f) for f in live if f not in plain]
    if plain:
        lines.append(f"  no follow-ups: {refs(f['root'] for f in plain)}")
    return lines
