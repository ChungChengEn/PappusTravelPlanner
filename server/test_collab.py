"""Run with python3 -B -m unittest discover -s server -v."""

import base64
from concurrent.futures import ThreadPoolExecutor
from contextlib import closing
from datetime import datetime, timezone
import hashlib
import http.client
import json
from pathlib import Path
import shutil
import socket
import sqlite3
import subprocess
import tempfile
from threading import Barrier
from types import SimpleNamespace
import unittest
from unittest.mock import patch

from collab import Handler, Store


KEY = "test-only-create-key-not-for-deployment"
ORIGIN = "https://planner.example.org"
STOP = {"day": 1, "title": "三峽老街", "time": "09:00", "location": "新北市"}
TRIP = {"name": "A", "title": "週末小旅行", "items": [STOP]}


class CollaborationTest(unittest.TestCase):
    def setUp(self):
        folder = tempfile.TemporaryDirectory()
        self.addCleanup(folder.cleanup)
        self.db = Path(folder.name) / "trip.sqlite"
        self.server = SimpleNamespace(store=Store(self.db, KEY), origins={ORIGIN})
        created = self.call("create", KEY, TRIP)
        self.owner = created["token"]
        self.assertEqual(created["state"]["rev"], 1)

    def call(self, path, key="", data=None, status=200, *, origin=None, method=None):
        # Exercise real HTTP parsing over a local socket pair, with no TCP listener.
        method = method or ("GET" if data is None else "POST")
        body = json.dumps(data).encode() if data is not None else b""
        target = "/" if path == "/" else "/v1/" + path
        headers = [f"{method} {target} HTTP/1.1", "Host: localhost",
                   f"Content-Length: {len(body)}", "Content-Type: application/json"]
        if key:
            headers.append(f"Authorization: Bearer {key}")
        if origin:
            headers.append(f"Origin: {origin}")
        client, peer = socket.socketpair()
        with client, peer:
            client.settimeout(5)
            client.sendall(("\r\n".join(headers) + "\r\n\r\n").encode() + body)
            Handler(peer, ("127.0.0.1", 0), self.server)
            with http.client.HTTPResponse(client) as response:
                response.begin()
                raw = response.read()
                if status is not None:
                    self.assertEqual(response.status, status, raw)
                self.assertEqual(response.headers["Cache-Control"], "no-store")
                self.assertEqual(response.headers.get("Access-Control-Allow-Origin"),
                                 ORIGIN if origin == ORIGIN else None)
                if path == "/":
                    self.assertEqual(response.headers["Referrer-Policy"], "no-referrer")
                    policy = response.headers["Content-Security-Policy"]
                    self.assertIn("default-src 'none'", policy)
                    self.assertIn("frame-ancestors 'none'", policy)
                    self.assertNotIn("unsafe-inline", policy)
                    self.assertEqual(raw.count(b"<script"), 1)
                    script = raw.split(b"<script>")[1].split(b"</script>")[0]
                    digest = base64.b64encode(hashlib.sha256(script).digest()).decode()
                    self.assertIn(f"script-src 'sha256-{digest}'", policy)
                    return raw.decode()
                self.assertNotIn("script-src", response.headers["Content-Security-Policy"])
                return json.loads(raw) if raw else None

    def invite(self, role="editor"):
        return self.call("invite", self.owner, {"role": role})["token"]

    def join(self, role="editor"):
        return self.call("join", self.invite(role), {"name": "B"})

    def test_invite_once_role_and_revocation(self):
        link = self.invite("viewer")
        member = self.call("join", link, {"name": "旅伴"})
        key, uid = member["token"], member["state"]["me"]
        self.assertEqual(len(key), 43)
        self.call("join", link, {"name": "C"}, 401)
        self.call("state?since=2", key, status=204)
        self.call("invite", key, {"role": "editor"}, 403)
        change = {"op": "add", "item": STOP, "rev": 2}
        self.call("change", key, change, 403)
        self.call("change", self.owner, {"op": "role", "id": uid, "role": "editor", "rev": 2})
        self.assertEqual(self.call("state?since=2", key)["members"][-1]["role"], "editor")
        self.call("change", key, dict(change, rev=3))
        self.call("change", self.owner, {"op": "role", "id": uid, "role": "viewer", "rev": 4})
        self.call("change", key, dict(change, rev=4), 403)  # Access before revision.
        self.call("change", self.owner, {"op": "remove", "id": uid, "rev": 5})
        self.call("state?since=6", key, status=401)
        self.call("change", key, dict(change, rev=6), 401)
        self.assertEqual(len(self.call("state", self.owner)["items"]), 2)

    def test_join_is_atomic_and_expiring(self):
        with patch("collab.time.time", return_value=100):
            link = self.invite()
            second = self.invite()
        with patch("collab.time.time", return_value=100 + 86400 - 1):
            self.call("join", link, {"name": ""}, 400)
            self.call("join", link, {"name": "B"})
        with patch("collab.time.time", return_value=100 + 86400):
            self.call("join", second, {"name": "B"}, 401)

    def test_concurrent_redemption_and_updates(self):
        link = self.invite()
        with ThreadPoolExecutor(max_workers=2) as pool:
            results = list(pool.map(lambda n: self.call("join", link, {"name": n}, None),
                                    ["B", "C"]))
            self.assertCountEqual([r.get("error") for r in results], [None, "invalid_invite"])
            winner = next(r["token"] for r in results if "token" in r)
            change = {"op": "add", "item": STOP, "rev": 2}
            results = list(pool.map(lambda key: self.call("change", key, change, None),
                                    [self.owner, winner]))
            self.assertCountEqual([r.get("error") for r in results], [None, "conflict"])
        self.server.store = Store(self.db, KEY)
        state = self.call("state", winner)
        self.assertEqual(state["rev"], 3)
        self.assertEqual(len(state["items"]), 2)

    def test_legacy_trip_and_last_content_edit_survive_restart(self):
        original = self.call("state", self.owner)
        self.assertNotIn("lastEdit", original)
        # Reproduce the previous trips table while retaining the member's key.
        with closing(sqlite3.connect(self.db)) as db, db:
            db.execute("CREATE TABLE old_trips(id TEXT PRIMARY KEY, title TEXT NOT NULL, "
                       "rev INTEGER NOT NULL, items TEXT NOT NULL)")
            db.execute("INSERT INTO old_trips SELECT id, title, rev, items FROM trips")
            db.execute("DROP TABLE trips")
            db.execute("ALTER TABLE old_trips RENAME TO trips")
        self.server.store = Store(self.db, KEY)
        self.assertEqual(self.call("state", self.owner), original)
        member = self.join()
        self.assertNotIn("lastEdit", member["state"])
        state = self.call("change", member["token"], {"op": "add", "item": STOP, "rev": 2})
        edit = state["lastEdit"]
        self.assertEqual(set(edit), {"name", "at"})
        self.assertEqual(edit["name"], "B")
        self.assertEqual(datetime.fromisoformat(edit["at"]).tzinfo, timezone.utc)
        self.call("change", self.owner, {"op": "role", "id": member["state"]["me"],
                                         "role": "viewer", "rev": 3})
        self.call("change", self.owner, {"op": "edit", "id": state["items"][0]["id"],
                                         "item": STOP, "rev": 4})  # Unchanged content.
        self.server.store = Store(self.db, KEY)
        self.assertEqual(self.call("state", self.owner)["lastEdit"], edit)
        self.assertEqual(self.join("viewer")["state"]["lastEdit"], edit)

    def test_concurrent_edits_to_different_stops_on_same_and_different_days(self):
        key = self.join()["token"]
        stops = [STOP, dict(STOP, title="午餐"), dict(STOP, day=2)]
        for rev, stop in enumerate(stops[1:], 2):
            state = self.call("change", key, {"op": "add", "item": stop, "rev": rev})
        edits = [{"op": "edit", "rev": state["rev"], "id": entry["id"], "baseItem": stop,
                  "item": dict(stop, time=f"1{i}:00")}
                 for i, (entry, stop) in enumerate(zip(state["items"], stops))]
        with ThreadPoolExecutor(max_workers=3) as pool:
            results = list(pool.map(lambda token, edit: self.call("change", token, edit),
                                    [self.owner, key, self.owner], edits))
        self.assertCountEqual([s["rev"] for s in results], [5, 6, 7])
        final = self.call("state", key)
        self.assertEqual(final["items"], [dict(e["item"], id=e["id"]) for e in edits])

    def test_eight_editors_and_unchanged_foreground_polls(self):
        stops = [dict(STOP, day=1 + i // 2, title=str(i)) for i in range(8)]
        for same_stop, conditional in [(False, False), (True, False), (True, True), (False, True)]:
            with self.subTest(same_stop=same_stop, conditional=conditional):
                self.owner = self.call("create", KEY, dict(TRIP, items=stops))["token"]
                keys = [self.call("join", self.invite(), {"name": str(i)})["token"]
                        for i in range(8)]
                barrier = Barrier(8, timeout=10)

                def edit(i):
                    state = self.call("state", keys[i])
                    index = 0 if same_stop else i
                    data = {"op": "edit", "rev": state["rev"], "id": state["items"][index]["id"],
                            "item": dict(stops[index], time=f"12:0{i}")}
                    if conditional:
                        data["baseItem"] = stops[index]
                    barrier.wait()
                    return self.call("change", keys[i], data, status=None)

                with ThreadPoolExecutor(max_workers=8) as pool:
                    replies = list(pool.map(edit, range(8)))
                expected = 8 if conditional and not same_stop else 1
                self.assertCountEqual([r.get("error") for r in replies],
                                      [None] * expected + ["conflict"] * (8 - expected))
                final = self.call("state", self.owner)
                self.assertEqual(final["rev"], 9 + expected)
                for i, reply in enumerate(replies):
                    if "error" not in reply:
                        self.assertEqual(final["items"][0 if same_stop else i]["time"], f"12:0{i}")

        # One minute of foreground polling per client without real-time sleeps.
        def poll(key):
            for _ in range(15):
                barrier.wait()
                self.assertIsNone(self.call("state?since=17", key, status=204))

        with ThreadPoolExecutor(max_workers=8) as pool:
            list(pool.map(poll, keys))
        self.assertEqual(self.call("state", self.owner), final)

    def test_same_stop_changed_or_removed_rejects_original_form(self):
        member = self.join()
        target = member["state"]["items"][0]["id"]
        edit = {"op": "edit", "rev": 2, "id": target, "baseItem": STOP,
                "item": dict(STOP, time="10:00")}
        other = dict(edit, item=dict(STOP, location="集合點"))
        with ThreadPoolExecutor(max_workers=2) as pool:
            results = list(pool.map(lambda token, data: self.call("change", token, data, None),
                                    [self.owner, member["token"]], [edit, other]))
        self.assertCountEqual([s.get("error") for s in results], [None, "conflict"])
        state = self.call("state", self.owner)
        winner = 0 if "rev" in results[0] else 1
        self.assertEqual(state["items"], [dict([edit, other][winner]["item"], id=target)])
        self.assertEqual(state["lastEdit"]["name"], ["A", "B"][winner])
        # A newer poll must not make a stale form valid.
        self.call("change", self.owner, dict(edit, rev=3), 409)
        self.assertEqual(self.call("state", self.owner), state)
        deleted = self.call("change", self.owner, {"op": "delete", "id": target, "rev": 3})
        self.call("change", member["token"], edit, 409)
        self.assertEqual(self.call("state", self.owner), deleted)

    def test_only_same_day_conditional_edits_can_cross_a_join(self):
        target = self.call("state", self.owner)["items"][0]["id"]
        edit = {"op": "edit", "rev": 1, "id": target, "baseItem": STOP,
                "item": dict(STOP, time="10:00")}
        member = self.join()
        for invalid in (dict(STOP, notes="private"), dict(STOP, day=True), None):
            self.call("change", self.owner, dict(edit, baseItem=invalid), 400)
        for rejected in (dict(edit, item=dict(STOP, day=2)), dict(edit, rev=3),
                         dict(edit, rev=0), dict(edit, baseItem=dict(STOP, title="其他")),
                         {"op": "edit", "rev": 1, "id": target, "item": edit["item"]},
                         dict(edit, op="move"), dict(edit, op="delete"), dict(edit, op="add"),
                         dict(edit, op="role", id=member["state"]["me"], role="viewer"),
                         dict(edit, op="remove", id=member["state"]["me"]), dict(edit, op="close")):
            self.call("change", self.owner, rejected, 409)
        state = self.call("change", self.owner, edit)
        self.assertEqual(state["rev"], 3)
        self.assertEqual(state["members"], member["state"]["members"])
        self.assertEqual(state["items"][0]["time"], "10:00")

    def test_conditional_edit_rechecks_membership_before_baseline(self):
        member = self.join()
        uid, key = member["state"]["me"], member["token"]
        edit = {"op": "edit", "rev": 2, "id": member["state"]["items"][0]["id"],
                "baseItem": STOP, "item": dict(STOP, time="10:00")}
        self.call("change", self.owner, {"op": "role", "id": uid, "role": "viewer", "rev": 2})
        self.call("change", key, edit, 403)
        self.call("change", self.owner, {"op": "remove", "id": uid, "rev": 3})
        self.call("change", key, edit, 401)
        self.assertNotIn("lastEdit", self.call("state", self.owner))

    def test_edit_move_delete(self):
        member = self.join()
        key = member["token"]
        state = self.call("change", key, {"op": "add", "item": dict(STOP, title="午餐"), "rev": 2})
        first, last = [entry["id"] for entry in state["items"]]
        state = self.call("change", key, {"op": "move", "id": last, "before": first, "rev": 3})
        self.assertEqual(state["items"][0]["id"], last)
        state = self.call("change", key, {"op": "move", "id": last, "before": None, "rev": 4})
        self.assertEqual(state["items"][-1]["id"], last)
        state = self.call("change", key, {"op": "edit", "rev": 5, "id": first,
                                         "item": dict(STOP, day=2, time="")})
        self.assertEqual([entry["day"] for entry in state["items"]], [1, 2])
        self.call("change", key, {"op": "move", "id": last, "before": first, "rev": 6}, 400)
        self.call("change", key, {"op": "delete", "id": first, "rev": 6})
        self.assertEqual(self.call("state", self.owner)["items"][0]["id"], last)

    def test_isolation_leave_and_close(self):
        joined = self.join()
        key, uid = joined["token"], joined["state"]["me"]
        other = self.call("create", KEY, TRIP)["token"]
        self.call("change", other, {"op": "remove", "id": uid, "rev": 1}, 404)
        self.call("change", key, {"op": "close", "rev": 2}, 403)
        self.call("change", self.owner, {"op": "leave", "rev": 2}, 403)
        self.call("change", key, {"op": "leave", "rev": 2})
        self.call("state", key, status=401)
        invite = self.invite()
        self.call("change", self.owner, {"op": "close", "rev": 3})
        self.call("join", invite, {"name": "B"}, 401)
        self.call("state", self.owner, status=401)
        self.assertEqual(self.call("state", other)["rev"], 1)

    def test_no_secret_or_private_fields_in_shared_data(self):
        invite = self.invite()
        state = self.call("state", self.owner)
        self.assertEqual(set(state["members"][0]), {"id", "name", "role"})
        self.assertEqual(set(state["items"][0]), set(STOP) | {"id"})
        with closing(sqlite3.connect(self.db)) as db:
            dump = "\n".join(db.iterdump())
        for secret in (KEY, self.owner, invite):
            self.assertNotIn(secret, dump)
        self.call("create", KEY, dict(TRIP, attachments=["x"]), 400)
        for invalid in (dict(STOP, notes="private"), dict(STOP, day=True),
                        dict(STOP, day=0), dict(STOP, time="24:15"), dict(STOP, title="")):
            self.call("change", self.owner, {"op": "add", "rev": 1, "item": invalid}, 400)
        self.assertEqual(self.call("state", self.owner), state)

    def test_auth_and_origins(self):
        self.call("create", "", TRIP, 401)
        self.call("create", self.owner, TRIP, 401)
        self.call("state", KEY, status=401)
        self.call("state", self.invite(), status=401)
        self.call("invite", self.owner, {"role": "owner"}, 400)
        self.call("state", self.owner, origin=ORIGIN)
        self.call("state", self.owner, origin=ORIGIN + ".invalid", status=403)
        self.call("join", origin=ORIGIN, method="OPTIONS", status=204)
        self.call("state?since=x", self.owner, status=400)

    def test_title_limit_and_static_invitation_instructions(self):
        self.call("create", KEY, dict(TRIP, title="🌳" * 60))
        self.call("create", KEY, dict(TRIP, title="🌳" * 60 + "A"), 400)
        title = "三峽　老街"
        created = self.call("create", KEY, dict(TRIP, title=title))
        self.assertEqual(created["state"]["title"], title)
        page = self.call("/")
        self.assertIn("Pappus", page)
        self.assertIn("共編行程", page)
        self.assertIn('id="launch" hidden', page)
        self.assertNotIn(self.owner, page)
        self.assertNotIn(TRIP["title"], page)

    @unittest.skipUnless(shutil.which("node"), "Node.js required for the browser script test")
    def test_only_explicit_click_can_forward_an_https_invite(self):
        page = self.call("/")
        script = page.split("<script>")[1].split("</script>")[0]
        # Run the exact shipped script with a fake browser. No outgoing requests.
        harness = """
const assert = require('node:assert/strict');
const token = 'a'.repeat(43);
const link = 'https://trips.example.org:8443/#pappus-invite=' + token;
const location = new URL(link);
const sent = [];
location.assign = value => sent.push(value);
const handlers = {};
const window = {addEventListener: (name, fn) => handlers[name] = fn};
const section = {hidden: true};
const document = {getElementById: id => id === 'launch' ? section : window};
"""
        checks = """
assert.equal(section.hidden, false);
assert.deepEqual(sent, []);
handlers.click();
assert.deepEqual(sent, [link.replace('https:', 'pappus-invite:')]);
for (const invalid of [link.replace('invite', 'access'), link.replace('https:', 'http:'),
                       link.replace('/#', '/?q=x#'), link.replace('//', '//user@'),
                       link.slice(0, -1), link + 'a', link + '#pappus-access=' + token]) {
  location.href = invalid;
  handlers.click(); // Also check at click time, before the hashchange event.
  handlers.hashchange();
  assert.equal(section.hidden, true);
}
assert.equal(sent.length, 1);
"""
        subprocess.run(["node"], input=harness + script + checks, text=True, check=True, timeout=10)
