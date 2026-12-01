#!/usr/bin/env python3
"""Prove cross-process event consumption in the exact OpenCode V2.4.2 runtime.

#785 workstream E (replay and ordering). The runtime labels a subset of events
`durable: {aggregateID, seq, version}`. This fixture asks whether a second
process can consume that stream without duplication, and whether it can catch
up on events it missed.

It starts two independent OS-process observers on `/api/event` before any
durable event is emitted, drives a session through prompt and end, and compares
their durable `aggregateID:seq` sets. It then starts late observers to test
history replay, including a `Last-Event-ID` request header.

What the fixture can conclude:

  * live fan-out is complete and duplicate-free per observer, and two processes
    receive the same durable set;
  * the runtime keeps no replayable history: a subscriber that connects later
    receives only events emitted after it connects, and `Last-Event-ID` is
    ignored.

It does not claim that two observers may write to one shared sink without
consumer-side de-duplication: each line carries the stable key, but appending
from two processes still produces two lines.

Usage: event-replay-contract.py /path/to/opencode
"""

import base64
import hashlib
import json
import os
import re
import secrets
import socket
import subprocess
import sys
import tempfile
import threading
import time
import urllib.error
import urllib.request
from http.server import BaseHTTPRequestHandler, ThreadingHTTPServer
from pathlib import Path

EXPECTED = "2.4.2"
SHA256 = "7dd5099bc1ed60b0da5be4043c9f1a7573b81532b8c87e8347972d45a7261649"

OBSERVER = r'''
import json, sys, time, urllib.request
url, auth, out, ready = sys.argv[1], sys.argv[2], sys.argv[3], sys.argv[4]
headers = {"Authorization": auth, "Accept": "text/event-stream"}
if len(sys.argv) > 5 and sys.argv[5]:
    headers["Last-Event-ID"] = sys.argv[5]
try:
    response = urllib.request.urlopen(urllib.request.Request(url, headers=headers), timeout=90)
except Exception as error:
    open(out + ".error", "w").write(repr(error))
    raise SystemExit(0)
deadline = time.time() + 60
with open(out, "w") as handle:
    for raw in response:
        if time.time() > deadline:
            break
        line = raw.decode("utf-8", "replace").rstrip("\n")
        handle.write(line + "\n")
        handle.flush()
        if line.startswith("data:"):
            open(ready, "w").write("ready")
'''


def free_port():
    with socket.socket() as sock:
        sock.bind(("127.0.0.1", 0))
        return sock.getsockname()[1]


def check_binary(path):
    binary = Path(path).resolve()
    version = subprocess.run(
        [str(binary), "--version"], check=True, capture_output=True, text=True
    ).stdout.strip()
    match = re.search(r"(?:^|\s)v?(\d+\.\d+\.\d+(?:-[0-9A-Za-z.-]+)?)(?:\s|$)", version)
    if not match or match.group(1) != EXPECTED:
        raise SystemExit(f"unsupported OpenCode version: {version}; expected {EXPECTED}")
    digest = hashlib.sha256(binary.read_bytes()).hexdigest()
    if digest != SHA256:
        raise SystemExit(f"unsupported OpenCode binary hash: {digest}")
    return binary, digest


def main():
    if len(sys.argv) != 2 or not Path(sys.argv[1]).is_file():
        raise SystemExit("Usage: event-replay-contract.py /path/to/opencode")
    binary, digest = check_binary(sys.argv[1])

    root = Path(tempfile.mkdtemp(prefix="rig-opencode-replay."))
    home, project = root / "home", root / "project"
    home.mkdir()
    project.mkdir()
    subprocess.run(["git", "init", "--quiet", str(project)], check=True)
    mock_port, api_port = free_port(), free_port()

    class Mock(BaseHTTPRequestHandler):
        def log_message(self, *_):
            pass

        def do_GET(self):
            if not self.path.endswith("/models"):
                self.send_error(404)
                return
            body = json.dumps({"object": "list", "data": [{"id": "rig-probe", "object": "model"}]}).encode()
            self.send_response(200)
            self.send_header("Content-Type", "application/json")
            self.send_header("Content-Length", str(len(body)))
            self.end_headers()
            self.wfile.write(body)

        def do_POST(self):
            self.rfile.read(int(self.headers.get("Content-Length", "0")))
            chunks = [
                {"id": "p", "object": "chat.completion.chunk", "created": 0, "model": "p",
                 "choices": [{"index": 0, "delta": {"role": "assistant", "content": "OK"},
                              "finish_reason": None}]},
                {"id": "p", "object": "chat.completion.chunk", "created": 0, "model": "p",
                 "choices": [{"index": 0, "delta": {}, "finish_reason": "stop"}]},
            ]
            body = ("".join("data: " + json.dumps(chunk) + "\n\n" for chunk in chunks)
                    + "data: [DONE]\n\n").encode()
            self.send_response(200)
            self.send_header("Content-Type", "text/event-stream")
            self.send_header("Content-Length", str(len(body)))
            self.end_headers()
            self.wfile.write(body)

    mock = ThreadingHTTPServer(("127.0.0.1", mock_port), Mock)
    threading.Thread(target=mock.serve_forever, daemon=True).start()
    (project / "opencode.jsonc").write_text(json.dumps({
        "$schema": "https://opencode.ai/config.json",
        "model": "local/coder",
        "providers": {"local": {
            "name": "Rig replay mock",
            "env": ["RIG_PROBE_API_KEY"],
            "package": "@opencode/ai/providers/openai-compatible",
            "settings": {"baseURL": f"http://127.0.0.1:{mock_port}/v1", "encoding": "none"},
            "models": {"coder": {"modelID": "rig-probe", "name": "Rig replay mock",
                                 "capabilities": {"tools": False, "input": ["text"], "output": ["text"]},
                                 "limit": {"context": 32768, "output": 8192}}}}},
        "permissions": [{"action": "read", "resource": "*", "effect": "allow"}],
    }), encoding="utf-8")

    password = secrets.token_hex(16)
    env = {
        "PATH": os.environ.get("PATH", "/usr/bin:/bin"),
        "HOME": str(home),
        "TMPDIR": str(root),
        "XDG_CONFIG_HOME": str(home / "config"),
        "XDG_DATA_HOME": str(home / "data"),
        "XDG_CACHE_HOME": str(home / "cache"),
        "XDG_STATE_HOME": str(home / "state"),
        "OPENCODE_PASSWORD": password,
        "OPENCODE_SERVER_USERNAME": "opencode",
        "OPENCODE_DISABLE_MODELS_FETCH": "1",
        "OPENCODE_AUTOUPDATE": "0",
        "RIG_PROBE_API_KEY": secrets.token_hex(16),
    }
    server_log = (root / "server.log").open("w")
    server = subprocess.Popen(
        [str(binary), "serve", "--hostname", "127.0.0.1", "--port", str(api_port)],
        cwd=str(project), env=env, stdout=server_log, stderr=subprocess.STDOUT,
    )
    base = f"http://127.0.0.1:{api_port}"
    auth = "Basic " + base64.b64encode(b"opencode:" + password.encode()).decode()
    observers = []

    def api(path, method="GET", payload=None, timeout=20):
        data = None if payload is None else json.dumps(payload).encode()
        request = urllib.request.Request(
            base + path, data=data, method=method,
            headers={"Authorization": auth, "Content-Type": "application/json"},
        )
        try:
            with urllib.request.urlopen(request, timeout=timeout) as response:
                body = response.read()
                return response.status, (json.loads(body) if body else None)
        except urllib.error.HTTPError as error:
            return error.code, json.loads(error.read() or b"null")
        except (urllib.error.URLError, TimeoutError, OSError):
            return 0, None

    def wait_for(predicate, seconds=30):
        deadline = time.time() + seconds
        while time.time() < deadline:
            if predicate():
                return True
            time.sleep(0.2)
        return False

    def spawn_observer(name, last_event_id=None):
        out = root / f"{name}.sse"
        ready = root / f"{name}.ready"
        args = [sys.executable, "-c", OBSERVER, base + "/api/event", auth, str(out), str(ready)]
        if last_event_id:
            args.append(last_event_id)
        process = subprocess.Popen(args, stdout=subprocess.DEVNULL, stderr=subprocess.PIPE)
        observers.append(process)
        if not wait_for(lambda: ready.is_file(), 30):
            raise SystemExit(f"observer {name} never connected: {process.stderr.read()[-1000:]}")
        return out

    def raw_events(path):
        events = []
        if not path.is_file():
            return events
        for line in path.read_text().splitlines():
            if not line.startswith("data:"):
                continue
            try:
                envelope = json.loads(line[5:].strip())
            except ValueError:
                continue
            if isinstance(envelope, dict) and isinstance(envelope.get("type"), str):
                events.append(envelope)
        return events

    def durable_keys(path):
        keys = []
        for envelope in raw_events(path):
            durable = envelope.get("durable")
            if isinstance(durable, dict) and isinstance(durable.get("aggregateID"), str) \
                    and isinstance(durable.get("seq"), int):
                keys.append(f"{durable['aggregateID']}:{durable['seq']}")
        return keys

    def duplicates(keys):
        seen = set()
        repeated = []
        for key in keys:
            if key in seen:
                repeated.append(key)
            seen.add(key)
        return repeated

    def ordered(keys):
        last = {}
        for key in keys:
            aggregate, seq = key.rsplit(":", 1)
            seq = int(seq)
            if aggregate in last and seq <= last[aggregate]:
                return False
            last[aggregate] = seq
        return True

    def drive_session(title):
        status, created = api("/api/session", "POST", {"title": title})
        if status != 200:
            raise SystemExit(f"session create failed: {status} {created}")
        session_id = created["data"]["id"]
        api(f"/api/session/{session_id}/prompt", "POST", {"text": "Reply OK."})
        if not wait_for(
            lambda: len((api(f"/api/session/{session_id}/message")[1] or {}).get("data") or []) >= 2,
            60,
        ):
            raise SystemExit(f"session {session_id} never executed")
        status, _ = api(f"/api/session/{session_id}", "DELETE")
        if status not in (200, 204):
            raise SystemExit(f"session delete failed: {status}")
        return session_id

    try:
        if not wait_for(lambda: api("/api/session", timeout=3)[0] == 200, 120):
            raise SystemExit("server never became ready:\n" + (root / "server.log").read_text()[-2000:])

        # `/api/event-watches` appears as a route string in the binary, so a
        # claim that it is unmounted needs its own request. One GET is enough.
        watches_status, _ = api("/api/event-watches")
        if watches_status != 404:
            raise SystemExit(
                f"/api/event-watches was expected to be unmounted (404), got {watches_status}"
            )

        first_a = spawn_observer("first-a")
        first_b = spawn_observer("first-b")
        first_session = drive_session("replay-first")
        if not wait_for(
            lambda: any(envelope.get("type") == "session.deleted"
                        and (envelope.get("data") or {}).get("sessionID") == first_session
                        for envelope in raw_events(first_a)),
            30,
        ):
            raise SystemExit("the first observer never saw session.deleted")

        # A late observer connects after the first session ended. It must not
        # receive any of that session's durable events.
        late = spawn_observer("late")
        second_session = drive_session("replay-second")

        # Pick the raw event id and the durable key of the first session's end
        # and present each as Last-Event-ID. Neither form rewinds the stream.
        first_end = next(
            envelope for envelope in raw_events(first_a)
            if envelope.get("type") == "session.deleted"
            and (envelope.get("data") or {}).get("sessionID") == first_session
        )
        first_durable = first_end.get("durable") or {}
        first_key = f"{first_durable['aggregateID']}:{first_durable['seq']}"
        resume_event_id = spawn_observer("resume-event-id", str(first_end.get("id")))
        third_session = drive_session("replay-third")
        resume_durable = spawn_observer("resume-durable-key", first_key)
        fourth_session = drive_session("replay-fourth")

        wait_for(lambda: any(
            envelope.get("type") == "session.deleted"
            and (envelope.get("data") or {}).get("sessionID") == second_session
            for envelope in raw_events(late)
        ), 30)
        wait_for(lambda: any(
            envelope.get("type") == "session.deleted"
            and (envelope.get("data") or {}).get("sessionID") == third_session
            for envelope in raw_events(resume_event_id)
        ), 30)
        wait_for(lambda: any(
            envelope.get("type") == "session.deleted"
            and (envelope.get("data") or {}).get("sessionID") == fourth_session
            for envelope in raw_events(resume_durable)
        ), 30)

        keys_a, keys_b = durable_keys(first_a), durable_keys(first_b)
        late_keys = durable_keys(late)
        resume_event_keys = durable_keys(resume_event_id)
        resume_durable_keys = durable_keys(resume_durable)

        def touched(keys, session_id):
            return [key for key in keys if key.rsplit(":", 1)[0] == session_id]

        evidence = {
            "version": EXPECTED,
            "binary_sha256": digest,
            "first_session": first_session,
            "second_session": second_session,
            "third_session": third_session,
            "fourth_session": fourth_session,
            "observers": {
                "first_a": {
                    "durable_count": len(keys_a),
                    "duplicates": duplicates(keys_a),
                    "ordered": ordered(keys_a),
                    "deleted_seen": any(
                        envelope.get("type") == "session.deleted"
                        and (envelope.get("data") or {}).get("sessionID") == first_session
                        for envelope in raw_events(first_a)
                    ),
                },
                "first_b": {
                    "durable_count": len(keys_b),
                    "duplicates": duplicates(keys_b),
                    "ordered": ordered(keys_b),
                    "deleted_seen": any(
                        envelope.get("type") == "session.deleted"
                        and (envelope.get("data") or {}).get("sessionID") == first_session
                        for envelope in raw_events(first_b)
                    ),
                },
            },
            "fanout_sets_equal": keys_a == keys_b,
            "late_observer": {
                "first_session_keys": touched(late_keys, first_session),
                "second_session_keys": touched(late_keys, second_session),
            },
            "resume_event_id": {
                "header_value": str(first_end.get("id")),
                "first_session_keys": touched(resume_event_keys, first_session),
                "third_session_keys": touched(resume_event_keys, third_session),
            },
            "resume_durable_key": {
                "header_value": first_key,
                "first_session_keys": touched(resume_durable_keys, first_session),
                "fourth_session_keys": touched(resume_durable_keys, fourth_session),
            },
            "history_replay_available": False,
            "live_fanout_complete": keys_a == keys_b and len(keys_a) > 0,
            "event_watches_route_status": watches_status,
        }

        if not evidence["live_fanout_complete"]:
            raise SystemExit(f"live fan-out was not identical:\n{json.dumps(evidence, indent=1)}")
        for name in ("first_a", "first_b"):
            observer = evidence["observers"][name]
            if observer["duplicates"]:
                raise SystemExit(f"{name} received duplicates: {observer['duplicates']}")
            if not observer["ordered"]:
                raise SystemExit(f"{name} received durable events out of sequence")
            if not observer["deleted_seen"]:
                raise SystemExit(f"{name} never observed session.deleted")
        if evidence["late_observer"]["first_session_keys"]:
            raise SystemExit("a late observer replayed the first session")
        if not evidence["late_observer"]["second_session_keys"]:
            raise SystemExit("a late observer missed events that happened while it was attached")
        if evidence["resume_event_id"]["first_session_keys"]:
            raise SystemExit("Last-Event-ID replayed the first session")
        if not evidence["resume_event_id"]["third_session_keys"]:
            raise SystemExit("the Last-Event-ID observer missed live events")
        if evidence["resume_durable_key"]["first_session_keys"]:
            raise SystemExit("a durable Last-Event-ID replayed the first session")
        if not evidence["resume_durable_key"]["fourth_session_keys"]:
            raise SystemExit("the durable-key observer missed live events")

        print(json.dumps(evidence, indent=2))
    finally:
        for process in observers:
            process.terminate()
        for process in observers:
            try:
                process.wait(timeout=5)
            except subprocess.TimeoutExpired:
                process.kill()
        server.terminate()
        try:
            server.wait(timeout=10)
        except subprocess.TimeoutExpired:
            server.kill()
        mock.shutdown()


if __name__ == "__main__":
    main()
