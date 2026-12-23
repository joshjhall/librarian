"""Unit tests for plugins/workflow/scripts/tracks_store.py (#1647)."""

from __future__ import annotations

import copy
import json
import os

import pytest
from conftest import load_tool

ts = load_tool("plugins/workflow/scripts/tracks_store.py")

GOOD = {
    "tracks": [
        {"lane": 0, "issues": [1, 2], "head": 1, "dispatched": True},
        {"lane": 1, "issues": [3]},
    ],
    "batches": {"2": [2, 9]},
    "lineage": {"2": 1},
    "policies": [{"id": 1, "on_drain": [1], "from": 0, "issues": [2]}],
}


def broken(**changes):
    doc = copy.deepcopy(GOOD)
    doc.update(changes)
    return doc


def test_valid_plan_passes():
    assert ts.validate(GOOD, "plan") is GOOD


@pytest.mark.parametrize(
    ("doc", "message"),
    [
        ([], "expected object"),
        ({}, "missing 'tracks'"),
        (broken(extra=1), "unknown field 'extra'"),
        (broken(tracks=[{"lane": 0}]), "missing 'issues'"),
        (broken(tracks=[{"lane": 0, "issues": []}]), "at least 1"),
        (broken(tracks=[]), "at least 1"),
        (broken(tracks=[{"lane": 0, "issues": ["2"]}]), "expected integer"),
        (broken(tracks=[{"lane": True, "issues": [2]}]), "expected integer"),
        (broken(tracks=[{"lane": -1, "issues": [2]}]), "below 0"),
        (broken(tracks=[{"lane": 0, "issues": [2], "autonomy_level": 5}]), "above 4"),
        (broken(orchestrator="a b"), "does not match"),
        (broken(batches={"x": [2]}), "does not match"),
        (broken(lineage={"2": "1"}), "expected integer"),
        (broken(policies=[{"id": 1}]), "missing 'on_drain'"),
        (broken(tracks=[{"lane": 0, "issues": [2, 2]}]), "#2 is in lane 0"),
        (
            broken(tracks=[{"lane": 0, "issues": [2]}, {"lane": 0, "issues": [3]}]),
            "lane 0 appears twice",
        ),
        (broken(tracks=[{"lane": 0, "issues": [2], "head": 7}]), "head #7"),
        (broken(batches={"7": [7, 9]}), "anchor #7 is in no lane"),
        (broken(batches={"2": [2, 3]}), "#3 is batched under #2 but still"),
        (broken(batches={"1": [9], "2": [9]}), "in two batches"),
        (broken(policies=GOOD["policies"] * 2), "policy id 1 is used twice"),
    ],
)
def test_malformed_plan_is_named(doc, message):
    with pytest.raises(ts.StoreError, match=message):
        ts.validate(doc, "plan")


def test_unknown_schema_keyword_is_an_error():
    with pytest.raises(ts.StoreError, match="unsupported keyword 'maxItems'"):
        ts.check_schema([], {"type": "array", "maxItems": 1})


def test_load_missing_and_corrupt(tmp_path):
    path = tmp_path / "tracks.json"
    with pytest.raises(ts.StoreError, match="no plan at"):
        ts.load(path)
    path.write_text('{"tracks": [')
    with pytest.raises(ts.StoreError, match="not valid JSON"):
        ts.load(path)


def test_save_round_trips_and_keeps_mode(tmp_path):
    path = tmp_path / "tracks.json"
    path.write_text("{}")
    os.chmod(path, 0o600)
    ts.save(path, GOOD)
    assert ts.load(path) == GOOD
    assert path.stat().st_mode & 0o777 == 0o600
    assert [p.name for p in tmp_path.iterdir()] == ["tracks.json"]


def test_malformed_result_is_never_written(tmp_path):
    path = tmp_path / "tracks.json"
    ts.save(path, GOOD)
    before = path.read_bytes()
    with pytest.raises(ts.StoreError, match="unchanged"):
        ts.save(path, broken(tracks=[{"lane": 0, "issues": []}]))
    assert path.read_bytes() == before


def test_failed_rename_leaves_the_old_plan_and_no_temp_file(tmp_path, monkeypatch):
    path = tmp_path / "tracks.json"
    ts.save(path, GOOD)
    before = path.read_bytes()

    def fail(*_):
        raise OSError("disk full")

    monkeypatch.setattr(ts.os, "replace", fail)
    with pytest.raises(ts.StoreError, match="disk full"):
        ts.save(path, broken(rationale=["x"]))
    assert path.read_bytes() == before
    assert [p.name for p in tmp_path.iterdir()] == ["tracks.json"]


def test_second_writer_is_refused(tmp_path):
    with ts.locked(tmp_path):
        with pytest.raises(ts.StoreError, match="another tracks.sh"):
            with ts.locked(tmp_path):
                pass
    with ts.locked(tmp_path):
        pass


def test_append_seen(tmp_path):
    path = tmp_path / ".followup-seen"
    assert ts.append_seen(tmp_path, 12)
    assert not ts.append_seen(tmp_path, 12)
    path.write_text("12\n13")  # no trailing newline
    assert ts.append_seen(tmp_path, 1)
    assert path.read_text() == "12\n13\n1\n"


FULL = {
    "tracks": [
        {
            "lane": 0,
            "autonomy_level": 3,
            "issues": [1, 2],
            "head": 1,
            "dispatched": True,
            "orchestrator": "orch-1",
            "deps_honored": ["#1->#2"],
        }
    ],
    "deferred": [5],
    "dispatched": False,
    "rationale": ["why"],
    "orchestrator": "orch-1",
    "batches": {"2": [2, 9]},
    "lineage": {"2": 1},
    "policies": [
        {
            "id": 1,
            "on_drain": [1],
            "from": 0,
            "issues": [2],
            "note": "n",
            "applied": "2026-12-22T00:00:00Z",
        }
    ],
    "cross_track_overlap": 0,
    "updated": "2026-12-22T00:00:00Z",
}


def test_every_schema_field_is_supported():
    """check_schema meets a keyword only in a field the plan has, so fill them all."""
    schema = json.loads(ts.SCHEMA_PATH.read_text())
    props = schema["properties"]
    assert set(FULL) == set(props)
    for name in ("tracks", "policies"):
        assert set(FULL[name][0]) == set(props[name]["items"]["properties"])
    assert ts.validate(FULL, "plan") is FULL


def test_unsupported_schema_type_is_an_error():
    with pytest.raises(ts.StoreError, match="unsupported type 'number'"):
        ts.check_schema(1, {"type": "number"})


def test_unreadable_schema_is_an_error(tmp_path, monkeypatch):
    monkeypatch.setattr(ts, "SCHEMA_PATH", tmp_path / "absent.json")
    with pytest.raises(ts.StoreError, match="cannot read the tracks schema"):
        ts.validate(GOOD, "plan")


def test_unreadable_plan_and_status_dir_are_named(tmp_path):
    with pytest.raises(ts.StoreError, match="cannot read"):
        ts.load(tmp_path)  # a directory, not a file
    with pytest.raises(ts.StoreError, match="cannot lock"):
        with ts.locked(tmp_path / "absent"):
            pass


def test_read_seen(tmp_path):
    assert ts.read_seen(tmp_path) == set()
    ts.append_seen(tmp_path, 7)
    ts.append_seen(tmp_path, 12)
    with open(tmp_path / ".followup-seen", "a", encoding="utf-8") as handle:
        handle.write("#9 junk\n")
    assert ts.read_seen(tmp_path) == {7, 12}
