"""Opt-in itinerary collaboration. Run behind an HTTPS reverse proxy."""

import argparse
import base64
from contextlib import closing
from datetime import datetime, timezone
import hashlib
import hmac
from http.server import BaseHTTPRequestHandler, ThreadingHTTPServer
import json
import os
from pathlib import Path
import re
import secrets
import sqlite3
import time
import unicodedata
from urllib.parse import urlsplit


class Problem(Exception):
    def __init__(self, status, code):
        self.status = status
        self.code = code


def require(condition, status=400, code="invalid_request"):
    if not condition:
        raise Problem(status, code)


def text(value, limit, *, optional=False):
    require(isinstance(value, str))
    value = value.strip()
    require((value or optional) and len(value) <= limit)
    # Allow names with emoji joiners and places using full-width spaces.
    require(all(c.isprintable() or c == "\u200d" or unicodedata.category(c) == "Zs"
                for c in value))
    return value


def item(data, item_id):
    # Construct from explicit fields; a full Pappus row may contain private data.
    require(isinstance(data, dict) and set(data) == {"day", "title", "time", "location"})
    day, clock = data["day"], data["time"]
    require(type(day) is int and 1 <= day <= 3650)
    require(isinstance(clock, str) and
            (not clock or re.fullmatch(r"(?:[01][0-9]|2[0-3]):[0-5][0-9]", clock)))
    return {"id": item_id, "day": day, "title": text(data["title"], 240),
            "time": clock, "location": text(data["location"], 500, optional=True)}


def new_id():
    return secrets.token_urlsafe(16)


def digest(token):
    return hashlib.sha256(token.encode("utf-8")).digest()


def edit_items(items, op, data, *, stale):
    if op == "add":
        require(len(items) < 1000, 422, "item_limit")
        items.append(item(data.get("item"), new_id()))
    else:
        by_id = {entry["id"]: entry for entry in items}
        target_id = text(data.get("id"), 64)
        target = by_id.get(target_id)
        if op == "edit" and "baseItem" in data:
            # Compare the original form values even if a poll advanced the client's rev.
            require(target == item(data["baseItem"], target_id), 409, "conflict")
        require(target, 404, "item_not_found")
        if op == "edit":
            updated = item(data.get("item"), target_id)
            require(not stale or updated["day"] == target["day"], 409, "conflict")
            target.update(updated)
        elif op == "delete":
            items.remove(target)
        else:
            before = data.get("before")
            if before is None:
                items.remove(target)
                items.append(target)
            else:
                anchor = by_id.get(text(before, 64))
                require(anchor and anchor != target and anchor["day"] == target["day"])
                items.remove(target)
                items.insert(items.index(anchor), target)
    # Stable grouping preserves the explicit slot order within each day.
    items.sort(key=lambda entry: entry["day"])


class Store:
    def __init__(self, path, create_key):
        self.path = path
        self.create_digest = digest(create_key)
        with closing(sqlite3.connect(path)) as db, db:
            db.executescript("""
                CREATE TABLE IF NOT EXISTS trips(
                    id TEXT PRIMARY KEY, title TEXT NOT NULL,
                    rev INTEGER NOT NULL, items TEXT NOT NULL, last_edit TEXT
                );
                CREATE TABLE IF NOT EXISTS members(
                    id TEXT PRIMARY KEY, trip TEXT REFERENCES trips ON DELETE CASCADE,
                    name TEXT NOT NULL, role TEXT NOT NULL, key BLOB UNIQUE NOT NULL
                );
                CREATE INDEX IF NOT EXISTS members_trip ON members(trip);
                CREATE TABLE IF NOT EXISTS invites(
                    key BLOB PRIMARY KEY, trip TEXT REFERENCES trips ON DELETE CASCADE,
                    role TEXT NOT NULL, expires INTEGER NOT NULL
                );
                CREATE INDEX IF NOT EXISTS invites_trip ON invites(trip);
            """)
            db.execute("BEGIN IMMEDIATE")
            if not any(col[1] == "last_edit" for col in db.execute("PRAGMA table_info(trips)")):
                db.execute("ALTER TABLE trips ADD COLUMN last_edit TEXT")

    def request(self, route, token, data, since=None):
        with closing(sqlite3.connect(self.path)) as db, db:
            db.row_factory = sqlite3.Row
            db.execute("PRAGMA foreign_keys=ON")
            # Lock before checking permissions, consuming invitations or checking
            # a revision. Each conditional edit must see the previous writer's result.
            db.execute("BEGIN" if route == "/v1/state" else "BEGIN IMMEDIATE")
            key = digest(token)
            if route in ("/v1/create", "/v1/join"):
                if route == "/v1/create":
                    require(hmac.compare_digest(key, self.create_digest), 401, "unauthorized")
                    require(set(data) == {"name", "title", "items"})
                    trip, role = new_id(), "owner"
                    title = text(data["title"], 120)
                    # Dart String.length counts UTF-16 code units.
                    require(len(title.encode("utf-16-le")) <= 240)
                    require(isinstance(data["items"], list) and len(data["items"]) <= 1000)
                    items = [item(entry, new_id()) for entry in data["items"]]
                    items.sort(key=lambda entry: entry["day"])
                    db.execute("INSERT INTO trips (id, title, rev, items) VALUES (?, ?, 1, ?)",
                               (trip, title, json.dumps(items)))
                else:
                    require(set(data) == {"name"})
                    invite = db.execute("SELECT * FROM invites WHERE key=?", (key,)).fetchone()
                    require(invite and invite["expires"] > time.time(), 401, "invalid_invite")
                    trip, role = invite["trip"], invite["role"]
                    count = db.execute("SELECT count(*) FROM members WHERE trip=?", (trip,))
                    require(count.fetchone()[0] < 100, 422, "member_limit")
                    db.execute("DELETE FROM invites WHERE key=?", (key,))
                    db.execute("UPDATE trips SET rev=rev+1 WHERE id=?", (trip,))
                member, secret = new_id(), secrets.token_urlsafe(32)
                db.execute("INSERT INTO members VALUES (?, ?, ?, ?, ?)",
                           (member, trip, text(data.get("name"), 80), role, digest(secret)))
                return {"token": secret, "state": self.state(db, trip, member)}

            user = db.execute("SELECT * FROM members WHERE key=?", (key,)).fetchone()
            require(user, 401, "unauthorized")
            trip, member = user["trip"], user["id"]
            owner = user["role"] == "owner"
            if route == "/v1/state":
                return self.state(db, trip, member, since)
            if route == "/v1/invite":
                require(owner, 403, "forbidden")
                require(set(data) == {"role"} and data["role"] in ("editor", "viewer"))
                now, secret = int(time.time()), secrets.token_urlsafe(32)
                db.execute("DELETE FROM invites WHERE trip=? AND expires<=?", (trip, now))
                db.execute("INSERT INTO invites VALUES (?, ?, ?, ?)",
                           (digest(secret), trip, data["role"], now + 86400))
                return {"token": secret}

            op = data.get("op")
            if op in ("role", "remove", "close"):
                require(owner, 403, "forbidden")
            elif op == "leave":
                require(not owner, 403, "forbidden")
            else:
                require(op in ("add", "edit", "delete", "move"))
                require(owner or user["role"] == "editor", 403, "forbidden")
            row = db.execute("SELECT rev, items FROM trips WHERE id=?", (trip,)).fetchone()
            rev = data.get("rev")
            require(type(rev) is int)
            stale = rev != row["rev"]
            if stale:
                require(0 < rev < row["rev"] and op == "edit" and "baseItem" in data,
                        409, "conflict")
            if op == "close":
                db.execute("DELETE FROM trips WHERE id=?", (trip,))
                return {}
            if op in ("role", "remove", "leave"):
                target = member if op == "leave" else text(data.get("id"), 64)
                if op == "role":
                    require(data.get("role") in ("editor", "viewer"))
                    changed = db.execute(
                        "UPDATE members SET role=? WHERE trip=? AND id=? AND role!='owner'",
                        (data["role"], trip, target))
                else:
                    changed = db.execute(
                        "DELETE FROM members WHERE trip=? AND id=? AND role!='owner'",
                        (trip, target))
                require(changed.rowcount == 1, 404, "member_not_found")
            else:
                items = json.loads(row["items"])
                edit_items(items, op, data, stale=stale)
                encoded = json.dumps(items)
                if encoded != row["items"]:
                    last_edit = {"name": user["name"],
                                 "at": datetime.now(timezone.utc).isoformat().replace("+00:00", "Z")}
                    db.execute("UPDATE trips SET items=?, last_edit=? WHERE id=?",
                               (encoded, json.dumps(last_edit), trip))
            db.execute("UPDATE trips SET rev=rev+1 WHERE id=?", (trip,))
            return {} if op == "leave" else self.state(db, trip, member)

    @staticmethod
    def state(db, trip, member, since=None):
        # Let SQLite skip reading the itinerary JSON for unchanged polls.
        row = db.execute("SELECT * FROM trips WHERE id=? AND rev IS NOT ?",
                         (trip, since)).fetchone()
        if row is None:
            return None
        members = db.execute(
            "SELECT id, name, role FROM members WHERE trip=? ORDER BY rowid", (trip,))
        state = {"id": trip, "title": row["title"], "rev": row["rev"], "me": member,
                 "members": [dict(m) for m in members], "items": json.loads(row["items"])}
        if row["last_edit"] is not None:
            state["lastEdit"] = json.loads(row["last_edit"])
        return state


# Only this exact script may run. Never construct a destination from a personal
# access link, an HTTP page or an unexpected path or query string.
_INVITE_SCRIPT = """
const launch = document.getElementById('launch');
function isInvite() {
  return location.protocol === 'https:' &&
    location.href === location.origin + '/' + location.hash &&
    /^#pappus-invite=[A-Za-z0-9_-]{43}$/.test(location.hash);
}
function refresh() {
  launch.hidden = !isInvite();
}
refresh();
window.addEventListener('hashchange', refresh);
document.getElementById('open').addEventListener('click', () => {
  if (isInvite()) location.assign('pappus-invite://' + location.host + '/' + location.hash);
});
"""
_SCRIPT_HASH = base64.b64encode(hashlib.sha256(_INVITE_SCRIPT.encode()).digest()).decode()
CSP = "default-src 'none'; frame-ancestors 'none'; base-uri 'none'; form-action 'none'"

LANDING = f"""<!doctype html><html lang="zh-Hant">
<meta charset="utf-8"><meta name="viewport" content="width=device-width">
<title>Pappus · 共編行程</title><main><h1>Pappus · 共編行程</h1>
<section id="launch" hidden>
<p>手機會把這張單次邀請交給能開啟它的 App。其他 App 也能註冊這種連結。若不確定，請改用下方的手動方式。</p>
<p lang="en">Other apps can also register to receive this one-time invitation.
If in doubt, paste the link into Pappus manually.</p>
<button type="button" id="open">在 Pappus 開啟邀請 · Open invitation in Pappus</button>
</section>
<p>複製網址列中的完整連結，在 Pappus 的「共編行程」中貼上。</p>
<p>請妥善保存個人存取連結，勿轉傳給他人。邀請旅伴時請另外產生邀請連結。</p>
<section lang="en"><h2>Shared trips</h2>
<p>Copy the full URL and paste it into Shared trips in Pappus.</p>
<p>Keep personal access links private. Generate a separate invitation for each traveler.</p>
</section></main><script>{_INVITE_SCRIPT}</script></html>""".encode()


class Handler(BaseHTTPRequestHandler):
    timeout = 15
    server_version = "Pappus"
    sys_version = ""

    def log_message(self, *args):
        # Never log request targets, headers, member names or itineraries.
        pass

    def reply(self, status, result):
        if result is LANDING:
            body, content_type = LANDING, "text/html"
        else:
            body = b"" if result is None else json.dumps(result, ensure_ascii=False).encode()
            content_type = "application/json"
        self.send_response(status)
        self.send_header("Cache-Control", "no-store")
        policy = CSP + (f"; script-src 'sha256-{_SCRIPT_HASH}'" if result is LANDING else "")
        self.send_header("Content-Security-Policy", policy)
        self.send_header("Referrer-Policy", "no-referrer")
        self.send_header("X-Content-Type-Options", "nosniff")
        self.send_header("Vary", "Origin")
        origin = self.headers.get("Origin")
        if origin in self.server.origins:
            self.send_header("Access-Control-Allow-Origin", origin)
            self.send_header("Access-Control-Allow-Headers", "Authorization, Content-Type")
            self.send_header("Access-Control-Allow-Methods", "GET, POST, OPTIONS")
        if status != 204:
            self.send_header("Content-Type", content_type + "; charset=utf-8")
            self.send_header("Content-Length", str(len(body)))
        self.end_headers()
        self.wfile.write(body)

    def dispatch(self):
        try:
            if self.command == "GET" and self.path == "/":
                return self.reply(200, LANDING)
            origin = self.headers.get("Origin")
            require(origin is None or origin in self.server.origins, 403, "origin_denied")
            url = urlsplit(self.path)
            read = url.path == "/v1/state"
            require(read or url.path in ("/v1/create", "/v1/join", "/v1/invite", "/v1/change"),
                    404, "not_found")
            if self.command == "OPTIONS":
                return self.reply(204, None)
            require(self.command == ("GET" if read else "POST"), 405, "method_not_allowed")
            auth = self.headers.get("Authorization", "")
            require(re.fullmatch(r"Bearer [!-~]{1,512}", auth), 401, "unauthorized")
            since, data = None, {}
            if url.query:
                require(read and re.fullmatch(r"since=[0-9]{1,19}", url.query))
                since = int(url.query[6:])
            if not read:
                require(self.headers.get_content_type() == "application/json", 415, "json_required")
                require("Transfer-Encoding" not in self.headers)
                length = int(self.headers.get("Content-Length", "0"))
                require(0 < length <= 2 * 1024 * 1024, 413, "invalid_length")
                data = json.loads(self.rfile.read(length).decode("utf-8"))
                require(isinstance(data, dict))
            result = self.server.store.request(url.path, auth[7:], data, since)
            self.reply(204 if result is None else 200, result)
        except Problem as error:
            self.reply(error.status, {"error": error.code})
        except (ValueError, RecursionError):
            self.reply(400, {"error": "invalid_request"})
        except sqlite3.Error:
            self.reply(503, {"error": "storage_unavailable"})

    do_GET = do_POST = do_OPTIONS = dispatch


def main():
    parser = argparse.ArgumentParser(description=__doc__)
    parser.add_argument("--db", type=Path, default=Path.home() / ".pappus" / "collab.sqlite")
    parser.add_argument("--port", type=int, default=8787)
    args = parser.parse_args()
    key = os.environ.get("PAPPUS_CREATE_KEY", "")
    if not re.fullmatch(r"[!-~]{24,512}", key):
        parser.error("Set PAPPUS_CREATE_KEY to a random secret (24–512 printable ASCII characters without spaces).")
    os.umask(0o077)
    args.db.parent.mkdir(parents=True, exist_ok=True)
    with ThreadingHTTPServer(("127.0.0.1", args.port), Handler) as http:
        http.store = Store(args.db, key)
        http.origins = {s.strip() for s in os.getenv("PAPPUS_ORIGINS", "").split(",") if s.strip()}
        print(f"Pappus listening at http://127.0.0.1:{http.server_port}", flush=True)
        http.serve_forever()


if __name__ == "__main__":
    main()
