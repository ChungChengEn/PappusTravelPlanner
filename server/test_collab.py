"""Run with python3 -B -m unittest discover -s server -v."""

from concurrent.futures import ThreadPoolExecutor
from contextlib import closing
import http.client
import json
from pathlib import Path
import socket
import sqlite3
import tempfile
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
                    self.assertIn("default-src 'none'", response.headers["Content-Security-Policy"])
                    return raw.decode()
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
        self.assertNotIn("<script", page)
        self.assertNotIn(TRIP["title"], page)
