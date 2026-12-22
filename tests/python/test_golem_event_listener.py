"""Unit tests for plugins/workflow/scripts/golem-event-listener.py (#1414).

Event shaping and path resolution are pure functions. The HTTP cases talk to a
server on a loopback port the OS picks, in a thread, and every wait is bounded.
The shell suite owns the real process: the shim, signals, and the gate-watch
reader on the other end of the feed.
"""

from __future__ import annotations

import http.client
import json
import re
import signal
import subprocess
import threading
from concurrent.futures import ThreadPoolExecutor
from pathlib import Path
from types import SimpleNamespace

import pytest
from conftest import load_tool

listener = load_tool("plugins/workflow/scripts/golem-event-listener.py")

TS = "2026-07-21T10:00:00Z"
NOW = "2026-07-22T00:00:00Z"
MAX_BODY = 256
WAIT = 5


@pytest.fixture(autouse=True)
def clean_env(monkeypatch):
    """No operator setting, and no git hook's repository, reaches a case."""
    for name in (
        "GOLEM_STATUS_DIR",
        "GOLEM_WORKTREE_DIR",
        "GOLEM_EVENT_LISTEN_ADDR",
        "GOLEM_EVENT_LISTEN_PORT",
        "GOLEM_EVENT_LISTEN_VERBOSE",
        "GOLEM_EVENT_MAX_BODY",
        "GIT_DIR",
        "GIT_INDEX_FILE",
        "GIT_WORK_TREE",
        "GIT_COMMON_DIR",
        "GIT_PREFIX",
        "GIT_OBJECT_DIRECTORY",
    ):
        monkeypatch.delenv(name, raising=False)


# --- the timestamp -------------------------------------------------------------


@pytest.mark.parametrize(
    ("ts", "valid"),
    [
        (TS, True),
        ("2024-02-29T23:59:59Z", True),
        ("2026-02-29T00:00:00Z", False),
        ("2026-07-21T10:00:00.123456Z", False),
        ("2026-07-21T10:00:00+00:00", False),
        ("2026-07-21T10:00:00", False),
        ("2026-07-21 10:00:00Z", False),
        ("2026-07-21T10:00:00Z\n", False),
        ("2026-7-1T1:2:3Z", False),
        # strptime takes both of these; jq's fromdateiso8601 takes neither, and
        # one such line would blank the whole BLOCKED list.
        ("2026-07-21t10:00:00z", False),
        ("\u0662\u0660\u0662\u0666-07-21T10:00:00Z", False),
        # jq reads the second before the epoch as mktime's error value, and some
        # platforms refuse every earlier time.
        ("1970-01-01T00:00:00Z", True),
        ("1969-12-31T23:59:59Z", False),
        ("0001-01-01T00:00:00Z", False),
        ("9999-12-31T23:59:59Z", True),
        ("", False),
        (None, False),
    ],
)
def test_valid_ts_is_the_exact_shape_the_readers_parse(ts, valid):
    assert listener._valid_ts(ts) is valid


def test_the_local_stamp_is_valid():
    assert listener._valid_ts(listener._iso_now())


# --- normalizing an event ------------------------------------------------------


@pytest.fixture
def frozen_now(monkeypatch):
    monkeypatch.setattr(listener, "_iso_now", lambda: NOW)


def event(**fields) -> dict:
    return {"ts": TS, "golem": "golem-5", "event": "gate", "message": "m", **fields}


def test_a_complete_event_is_unchanged():
    sent = event(orchestrator="orch-a", repo="proj-111")
    assert listener.normalize_event(sent) == sent
    assert list(listener.normalize_event(sent)) == list(sent)


@pytest.mark.usefixtures("frozen_now")
@pytest.mark.parametrize(
    ("sent", "expected"),
    [
        # The emitter classified it already, so its kind is kept whatever it is.
        ({"event": "escalation"}, {"event": "escalation"}),
        ({"event": "idle"}, {"event": "idle"}),
        ({"event": ""}, {"event": "gate"}),
        ({"event": "  "}, {"event": "gate"}),
        # The kind "None" is no block, so the gate would never surface.
        ({"event": None}, {"event": "gate"}),
        ({"message": ""}, {"message": "awaiting decision"}),
        # Not the literal string "None".
        ({"message": None}, {"message": "awaiting decision"}),
        ({"message": 0}, {"message": "0"}),
        ({"golem": " golem-5 "}, {}),
        ({"ts": f" {TS} "}, {}),
        ({"ts": "2026-07-21T10:00:00.123456Z"}, {"ts": NOW}),
        ({"ts": None}, {"ts": NOW}),
        ({"unknown": "field"}, {}),
    ],
)
def test_a_field_is_normalized(sent, expected):
    assert listener.normalize_event(event(**sent)) == event(**expected)


@pytest.mark.usefixtures("frozen_now")
def test_only_a_golem_is_required():
    assert listener.normalize_event({"golem": "golem-3"}) == {
        "ts": NOW,
        "golem": "golem-3",
        "event": "gate",
        "message": "awaiting decision",
    }


@pytest.mark.parametrize(
    "payload",
    [{}, {"golem": ""}, {"golem": " "}, {"golem": None}, {"golem": "golem-?"}],
)
def test_an_event_with_no_golem_is_dropped(payload):
    assert listener.normalize_event({"event": "gate", **payload}) is None


@pytest.mark.parametrize(
    ("key", "raw", "kept"),
    [
        ("orchestrator", 'orch-a" x', "orch-ax"),
        ("orchestrator", "host.local:1_2", "host.local:1_2"),
        ("orchestrator", '" "', None),
        ("orchestrator", "", None),
        ("orchestrator", None, None),
        ("repo", 'x"},y z', "xyz"),
        ("repo", "my_proj-111", "my_proj-111"),
        # golem_repo_id's alphabet has no dot or colon; the owner's has both.
        ("repo", "a.b:c", "abc"),
        ("repo", "!!!", None),
        ("repo", "", None),
        ("repo", None, None),
        # A non-string would be an invented key, not the client's.
        ("repo", {"a": 1}, None),
        ("repo", 123, None),
    ],
)
def test_an_identity_key_is_sanitized_or_left_out(key, raw, kept):
    expected = event() if kept is None else event(**{key: kept})
    assert listener.normalize_event(event(**{key: raw})) == expected


# --- the feed ------------------------------------------------------------------


def test_append_writes_one_compact_line_per_record(tmp_path):
    feed = tmp_path / "status" / "feed.jsonl"
    listener.append_feed_line(str(feed), {"golem": "golem-5", "message": "é\n"})
    listener.append_feed_line(str(feed), {"golem": "golem-6"})
    assert feed.read_bytes().decode() == (
        '{"golem":"golem-5","message":"é\\n"}\n{"golem":"golem-6"}\n'
    )


@pytest.fixture
def git_says(monkeypatch):
    """Replace the git call: a string is its stdout, an exception is raised."""

    def install(answer):
        def run(*_args, **_kwargs):
            if isinstance(answer, Exception):
                raise answer
            return SimpleNamespace(stdout=answer)

        monkeypatch.setattr(listener.subprocess, "run", run)

    return install


@pytest.mark.parametrize(
    ("env", "expected"),
    [
        ({}, "/repo/.worktrees/.status/feed.jsonl"),
        ({"GOLEM_WORKTREE_DIR": "wt"}, "/repo/wt/.status/feed.jsonl"),
        ({"GOLEM_STATUS_DIR": "st"}, "/repo/st/feed.jsonl"),
        ({"GOLEM_STATUS_DIR": "st", "GOLEM_WORKTREE_DIR": "wt"}, "/repo/st/feed.jsonl"),
        ({"GOLEM_STATUS_DIR": "/abs/st"}, "/abs/st/feed.jsonl"),
        ({"GOLEM_STATUS_DIR": " "}, "/repo/.worktrees/.status/feed.jsonl"),
    ],
)
def test_feed_path_follows_the_readers_settings(monkeypatch, git_says, env, expected):
    git_says("/repo/.git\n")
    for name, value in env.items():
        monkeypatch.setenv(name, value)
    assert listener.resolve_feed_path() == expected


@pytest.mark.parametrize(
    ("answer", "warns"),
    [
        ("", False),
        (FileNotFoundError("git"), False),
        (subprocess.TimeoutExpired("git", 5), False),
        # Before 2.31 git echoes the option it does not know, and exits 0.
        ("--path-format=absolute\n.git\n", True),
        ("/repo/.git\n/other\n", True),
    ],
)
def test_feed_path_falls_back_to_the_cwd(
    tmp_path, monkeypatch, git_says, capsys, answer, warns
):
    git_says(answer)
    monkeypatch.chdir(tmp_path)
    expected = Path.cwd() / ".worktrees/.status/feed.jsonl"
    assert listener.resolve_feed_path() == str(expected)
    assert ("git too old" in capsys.readouterr().err) is warns


def test_feed_path_in_a_linked_worktree_is_the_main_checkouts(tmp_path, monkeypatch):
    main = tmp_path.resolve() / "main"
    linked = tmp_path / "linked"
    identity = ["-c", "user.name=T", "-c", "user.email=t@example.com"]
    for args in (
        ["init", "-q", str(main)],
        ["-C", str(main), *identity, "-c", "commit.gpgsign=false"]
        + ["commit", "-q", "--allow-empty", "-m", "seed"],
        ["-C", str(main), "worktree", "add", "-q", str(linked)],
    ):
        subprocess.run(["git", *args], check=True, capture_output=True, timeout=30)
    monkeypatch.chdir(linked)
    expected = main / ".worktrees/.status/feed.jsonl"
    assert listener.resolve_feed_path() == str(expected)


# --- the repo root -------------------------------------------------------------


@pytest.mark.parametrize(
    ("common_dir", "dot_git", "root"),
    [
        pytest.param("repo/.git", None, "repo", id="checkout"),
        pytest.param("a.git", None, "a.git", id="bare"),
        pytest.param("hub/.bare", b"gitdir: ./.bare\n", "hub", id="hub"),
        pytest.param("hub/.bare", b"gitdir: ./.bare\r\n", "hub", id="hub-crlf"),
        pytest.param("hub/.bare", b"gitdir: %(common)s\n", "hub", id="hub-absolute"),
        pytest.param(
            "hub/b.git", b"gitdir: ./.bare\n", "hub/b.git", id="link-leads-elsewhere"
        ),
        pytest.param("nul/n.git", b"gitdir: x\0y\n", "nul/n.git", id="link-has-a-nul"),
        pytest.param("super/.git/modules/m", None, "super/.git/modules", id="module"),
    ],
)
def test_root_of_common_dir(tmp_path, common_dir, dot_git, root):
    common = tmp_path / common_dir
    common.mkdir(parents=True)
    if dot_git is not None:
        (common.parent / ".bare").mkdir(exist_ok=True)
        link = common.parent / ".git"
        link.write_bytes(dot_git.replace(b"%(common)s", bytes(common)))
    assert listener.root_of_common_dir(str(common)) == str(tmp_path / root)


def test_a_dot_git_symlink_to_the_bare_repo_makes_its_parent_the_root(tmp_path):
    common = tmp_path / ".bare"
    common.mkdir()
    (tmp_path / ".git").symlink_to(".bare")
    assert listener.root_of_common_dir(str(common)) == str(tmp_path)


def test_a_bare_repo_inside_a_checkout_is_its_own_root(tmp_path):
    common = tmp_path / "x.git"
    common.mkdir()
    (tmp_path / ".git").mkdir()
    assert listener.root_of_common_dir(str(common)) == str(common)


def test_feed_path_of_a_bare_repo_is_inside_it(tmp_path, monkeypatch):
    bare = tmp_path.resolve() / "a.git"
    subprocess.run(
        ["git", "init", "-q", "--bare", str(bare)],
        check=True,
        capture_output=True,
        timeout=30,
    )
    monkeypatch.chdir(bare)
    expected = bare / ".worktrees/.status/feed.jsonl"
    assert listener.resolve_feed_path() == str(expected)


# --- over HTTP -----------------------------------------------------------------


@pytest.fixture
def server(tmp_path):
    """A live receiver, on a port the OS picked."""
    feed = tmp_path / "status" / "feed.jsonl"
    httpd = listener.make_server("127.0.0.1", 0, str(feed), MAX_BODY)
    thread = threading.Thread(target=httpd.serve_forever, args=(0.01,), daemon=True)
    thread.start()
    yield SimpleNamespace(port=httpd.server_address[1], feed=feed)
    httpd.shutdown()
    httpd.server_close()
    thread.join(WAIT)
    assert not thread.is_alive()


def request(server, method="POST", path="/", body=b"", length=None, headers=True):
    """Send one request and return (status, body). ``length`` overrides the header."""
    conn = http.client.HTTPConnection("127.0.0.1", server.port, timeout=WAIT)
    try:
        conn.putrequest(method, path)
        if headers:
            conn.putheader(
                "Content-Length", str(len(body) if length is None else length)
            )
        conn.endheaders(body or None)
        reply = conn.getresponse()
        return reply.status, reply.read().decode()
    finally:
        conn.close()


def post(server, payload):
    return request(server, body=json.dumps(payload).encode())


def feed_lines(server) -> list[dict]:
    if not server.feed.exists():
        return []
    return [json.loads(line) for line in server.feed.read_text().splitlines()]


def test_a_posted_event_reaches_the_feed(server):
    assert post(server, event(repo="proj-111")) == (204, "")
    assert post(server, event(repo="proj-222", event="escalation")) == (204, "")
    assert feed_lines(server) == [
        event(repo="proj-111"),
        event(repo="proj-222", event="escalation"),
    ]


def test_an_orphan_is_acknowledged_and_not_recorded(server):
    assert post(server, event(golem="golem-?")) == (204, "")
    assert feed_lines(server) == []


@pytest.mark.parametrize(
    ("sent", "status", "reason"),
    [
        ({"body": b"not json"}, 400, "invalid json\n"),
        ({"body": b""}, 400, "invalid json\n"),
        ({"body": b'{"golem": "\xff"}'}, 400, "invalid json\n"),
        ({"body": b"[1, 2, 3]"}, 400, "expected a json object\n"),
        ({"body": b"null"}, 400, "expected a json object\n"),
        ({"headers": False}, 411, "length required\n"),
        ({"length": "ten"}, 400, "bad content-length\n"),
        ({"length": -1}, 400, "bad content-length\n"),
        # Refused on the header alone: none of the body is read.
        ({"length": MAX_BODY + 1}, 413, "payload too large\n"),
    ],
)
def test_a_bad_request_is_refused_and_the_server_lives(server, sent, status, reason):
    assert request(server, **sent) == (status, reason)
    assert feed_lines(server) == []
    assert post(server, event()) == (204, "")
    assert feed_lines(server) == [event()]


def test_a_body_of_exactly_the_limit_is_accepted(server):
    padding = MAX_BODY - len(json.dumps(event(message="")))
    body = json.dumps(event(message="x" * padding)).encode()
    assert len(body) == MAX_BODY
    assert request(server, body=body) == (204, "")


@pytest.mark.parametrize(
    ("path", "expected"),
    [
        ("/healthz", (200, "ok\n")),
        ("/healthz/", (200, "ok\n")),
        ("/", (200, "ok\n")),
        ("/nope", (404, "not found\n")),
    ],
)
def test_get(server, path, expected):
    assert request(server, "GET", path) == expected


def test_an_unwritable_feed_is_a_server_error(server):
    # A file where the status directory should be.
    server.feed.parent.write_text("")
    status, reason = post(server, event())
    assert status == 500
    assert reason.startswith("feed write failed: ")


def test_two_writers_are_never_inside_the_append_at_once(tmp_path, monkeypatch):
    # Whole lines alone prove nothing: a short append is atomic without the lock.
    # Each writer waits here for the other, so they meet only if both got in.
    both_inside = threading.Barrier(2)
    met = []

    def meeting_open(*args, **kwargs):
        try:
            both_inside.wait(timeout=0.5)
            met.append(True)
        except threading.BrokenBarrierError:
            pass
        return open(*args, **kwargs)

    monkeypatch.setattr(listener, "open", meeting_open, raising=False)
    feed = tmp_path / "feed.jsonl"
    with ThreadPoolExecutor(2) as pool:
        list(pool.map(lambda n: listener.append_feed_line(str(feed), {"n": n}), [1, 2]))
    assert met == []
    assert len(feed.read_text().splitlines()) == 2


def test_concurrent_posts_each_write_one_whole_line(server):
    golems = [f"golem-{n}" for n in range(24)]
    with ThreadPoolExecutor(8) as pool:
        replies = list(pool.map(lambda g: post(server, event(golem=g)), golems))
    assert replies == [(204, "")] * len(golems)
    assert sorted(line["golem"] for line in feed_lines(server)) == sorted(golems)


# --- one handler, no socket ----------------------------------------------------


def bare_handler(**attributes):
    handler = listener.EventHandler.__new__(listener.EventHandler)
    vars(handler).update(attributes)
    return handler


def test_a_client_that_vanishes_mid_body_is_not_answered():
    class Gone:
        def read(self, _length):
            raise ConnectionResetError

    # With no wfile, any attempt to reply would raise.
    handler = bare_handler(
        headers={"Content-Length": "5"},
        rfile=Gone(),
        server=SimpleNamespace(max_body=MAX_BODY),
    )
    assert handler.do_POST() is None


@pytest.mark.parametrize(
    ("verbose", "logged"),
    [
        (None, ""),
        ("0", ""),
        ("1", "golem-event-listener: GET 200\n"),
        ("true", "golem-event-listener: GET 200\n"),
    ],
)
def test_requests_are_logged_only_when_asked(monkeypatch, capsys, verbose, logged):
    if verbose is not None:
        monkeypatch.setenv("GOLEM_EVENT_LISTEN_VERBOSE", verbose)
    bare_handler().log_message("%s %d", "GET", 200)
    assert capsys.readouterr().err == logged


# --- main ----------------------------------------------------------------------


@pytest.mark.parametrize("name", ["GOLEM_EVENT_LISTEN_PORT", "GOLEM_EVENT_MAX_BODY"])
def test_a_setting_that_is_not_a_number_exits_two(monkeypatch, run_main, name):
    monkeypatch.setenv(name, "many")
    rc, _, err = run_main(listener, [])
    assert rc == 2
    assert f"{name} must be an integer, got 'many'" in err


def test_a_taken_port_exits_one(server, monkeypatch, run_main):
    monkeypatch.setenv("GOLEM_EVENT_LISTEN_PORT", str(server.port))
    rc, _, err = run_main(listener, [])
    assert rc == 1
    assert f"cannot bind 127.0.0.1:{server.port}" in err


@pytest.fixture
def interrupted_server(monkeypatch):
    """Make main() get a real server whose serve loop is interrupted at once."""
    made = []
    build = listener.make_server

    def make_server(*settings):
        httpd = build(settings[0], 0, *settings[2:])
        # What SIGTERM does, minus delivering it to the pytest process.
        httpd.serve_forever = lambda **_: signal.getsignal(signal.SIGTERM)(15, None)
        made.append((settings, httpd))
        return httpd

    monkeypatch.setattr(listener, "make_server", make_server)
    previous = signal.getsignal(signal.SIGTERM)
    yield made
    signal.signal(signal.SIGTERM, previous)


def test_sigterm_closes_the_server_and_exits_zero(
    tmp_path, monkeypatch, run_main, interrupted_server
):
    monkeypatch.setenv("GOLEM_STATUS_DIR", str(tmp_path))
    rc, _, err = run_main(listener, [])
    assert rc == 0
    ((settings, httpd),) = interrupted_server
    assert settings == ("127.0.0.1", 8787, str(tmp_path / "feed.jsonl"), 65_536)
    assert httpd.socket.fileno() == -1
    assert re.search(r"listening on 127\.0\.0\.1:\d+ → .*feed\.jsonl", err)


def test_settings_reach_the_server(tmp_path, monkeypatch, run_main, interrupted_server):
    monkeypatch.setenv("GOLEM_STATUS_DIR", str(tmp_path))
    monkeypatch.setenv("GOLEM_EVENT_LISTEN_ADDR", "localhost")
    monkeypatch.setenv("GOLEM_EVENT_LISTEN_PORT", " 9999 ")
    monkeypatch.setenv("GOLEM_EVENT_MAX_BODY", "10")
    assert run_main(listener, [])[0] == 0
    ((settings, _),) = interrupted_server
    assert settings == ("localhost", 9999, str(tmp_path / "feed.jsonl"), 10)
