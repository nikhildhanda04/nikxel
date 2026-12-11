#!/usr/bin/env python3
"""A stand-in for nikxel-api, for testing the iPhone's Nikxel account in a Debug build
while the real server is down. Test use only: it accepts anyone.

    python3 ios/Tools/account-stand-in.py          # listens on port 8787, every interface

Then launch the Debug app with  -accountServer http://<this Mac's local hostname>:8787
(Xcode: Product > Scheme > Edit Scheme > Run > Arguments). The hostname ends in .local:
System Settings > General > Sharing, "Local hostname". iPhone and Mac on the same Wi-Fi;
allow Local Network if iOS asks. Remove the argument afterwards to use the real server.

Pairing code 123456 works, any other is refused. Google sign-in: Google's page is real,
the code swap is faked; the first try says "not in an organization", then Start it / Join works.
Signed in, it plays a three-person team with two projects, shared minutes and a sent day, for the
Organization pages, Send my day and the chat (ask it what Riya did yesterday).
Every request is printed, so you can see exactly what the phone sent.
"""
import base64, datetime, json, re
from http.server import BaseHTTPRequestHandler, ThreadingHTTPServer

TOKEN = "test-device-token"

def b64(d):
    return base64.urlsafe_b64encode(json.dumps(d).encode()).decode().rstrip("=")

FAKE_ID = b64({"alg": "none"}) + "." + b64({"email": "tester@example.com", "name": "Test User"}) + ".sig"
SCOPES = " ".join([
    "openid", "email", "profile",
    "https://www.googleapis.com/auth/calendar.readonly",
    "https://www.googleapis.com/auth/calendar.events",
    "https://www.googleapis.com/auth/tasks",
])

# A small team for the Organization pages, Send my day and the chat's team context (same shapes as the real routes).
def day(n):
    return (datetime.date.today() - datetime.timedelta(days=n)).isoformat()
MEMBERS = [
    {"user_id": "u-me", "role": "owner", "email": "tester@example.com", "name": "Test User"},
    {"user_id": "u-ri", "role": "member", "email": "riya@example.com", "name": "Riya Shah"},
    {"user_id": "u-ka", "role": "admin", "email": "karan@example.com", "name": "Karan Mehta"},
]
def person(uid):
    u = next(m for m in MEMBERS if m["user_id"] == uid)
    return {"user_id": uid, "name": u["name"], "email": u["email"]}
PROJECTS = [
    {"id": "p1", "name": "Nikxel app", "description": "The phone apps", "members": [person("u-me"), person("u-ri"), person("u-ka")]},
    {"id": "p2", "name": "Website", "description": "", "members": [person("u-me"), person("u-ka")]},
]
SHARES = [
    {"id": "s1", "project_id": "p1", "meeting_id": "mac-1", "user_id": "u-ri", "title": "Client kickoff", "date": day(0), "body": "# Client kickoff\n\n## Summary\nAgreed scope and a two-week first milestone.\n\n## Action items\n- [ ] Riya: send the plan by Friday"},
    {"id": "s2", "project_id": "p1", "meeting_id": "mac-2", "user_id": "u-ka", "title": "Design review", "date": day(1), "body": "# Design review\n\n## Summary\nNew onboarding screens approved with two changes."},
    {"id": "s3", "project_id": "p2", "meeting_id": "ios-x", "user_id": "u-me", "title": "Weekly sync", "date": day(2), "body": "# Weekly sync\n\nAll on track."},
]
DAYS = [{"user_id": "u-ri", "date": day(1), "notes": "Shipped the login fix and planned the client demo.", "stats": {"coding": 180},
         "items": [{"what": "Fixed the login redirect bug", "section": "what you worked on", "project": "Nikxel app", "project_id": "p1", "type": "coding", "minutes": 95}]}]

def name_of(uid):
    return next((m["name"] for m in MEMBERS if m["user_id"] == uid), None)

def project_days(p):
    by = {}
    for d in DAYS:
        for i in d["items"]:
            if i.get("project_id") == p["id"]:
                by.setdefault(d["date"], {"date": d["date"], "meetings": [], "items": []})["items"].append(dict(i, user_id=d["user_id"], name=name_of(d["user_id"])))
    for s in SHARES:
        if s["project_id"] == p["id"]:
            by.setdefault(s["date"], {"date": s["date"], "meetings": [], "items": []})["meetings"].append({"id": s["id"], "title": s["title"], "body": s["body"], "user_id": s["user_id"], "name": name_of(s["user_id"])})
    return sorted(by.values(), key=lambda d: d["date"], reverse=True)

class H(BaseHTTPRequestHandler):
    def _go(self, method):
        n = int(self.headers.get("Content-Length") or 0)
        raw = self.rfile.read(n).decode("utf-8", "replace") if n else ""
        path = self.path.split("?")[0]
        authed = self.headers.get("Authorization") == "Bearer " + TOKEN
        status, out = 200, {}
        if method == "POST" and path == "/api/pair":
            if json.loads(raw or "{}").get("code") == "123456": out = {"deviceToken": TOKEN}
            else: status, out = 400, {"error": "bad code"}
        elif method == "POST" and path in ("/api/google/token", "/api/google/refresh"):
            out = {"id_token": FAKE_ID, "access_token": "x", "refresh_token": "r", "expires_in": 3600, "scope": SCOPES}
        elif method == "POST" and path == "/api/auth/app":
            body = json.loads(raw or "{}")
            if body.get("org_name") or body.get("invite"): out = {"deviceToken": TOKEN, "org": body.get("org_name") or "Test Org"}
            else: status, out = 403, {"error": "no org"}
        elif method == "GET" and path == "/api/org":
            status, out = (200, {"org": {"id": "o1", "name": "Test Org"}, "me": {"user_id": "u-me", "name": "Test User", "email": "tester@example.com", "role": "owner", "perms": []}}) if authed else (401, {})
        elif method == "GET" and path == "/api/device/projects":
            status, out = (200, [{"id": "p1", "name": "Nikxel app"}, {"id": "p2", "name": "Website"}]) if authed else (401, {})
        elif method == "POST" and re.fullmatch(r"/api/projects/[^/]+/meetings", path) and authed:
            body = json.loads(raw or "{}")
            SHARES[:] = [x for x in SHARES if not (x["meeting_id"] == body.get("meeting_id") and x["user_id"] == "u-me")]
            SHARES.append({"id": "s" + str(len(SHARES) + 10), "project_id": path.split("/")[3], "meeting_id": body.get("meeting_id"), "user_id": "u-me", "title": body.get("title", ""), "date": body.get("date", day(0)), "body": body.get("body", "")})
            out = {"ok": True}
        elif not authed and path.startswith("/api/"):
            status, out = 401, {"error": "unauthenticated"}
        elif method == "GET" and path == "/api/members":
            out = MEMBERS
        elif method == "GET" and path == "/api/roles":
            out = [{"key": "owner", "name": "Owner", "perms": [], "fixed": True, "people": 1}, {"key": "admin", "name": "Admin", "perms": [], "people": 1}, {"key": "member", "name": "Member", "perms": [], "people": 1}]
        elif method == "GET" and path == "/api/projects":
            out = [dict(p, archived=False, last_activity=(project_days(p) or [{}])[0].get("date")) for p in PROJECTS]
        elif method == "GET" and re.fullmatch(r"/api/projects/[^/]+", path):
            p = next((p for p in PROJECTS if p["id"] == path.split("/")[3]), None)
            if p: out = {"project": dict(p, archived=False, can_edit=True, can_manage=True, can_remove=True), "days": project_days(p)}
            else: status, out = 404, {"error": "not found"}
        elif method == "DELETE" and re.fullmatch(r"/api/projects/[^/]+/meetings/[^/]+", path):
            pid, mid = path.split("/")[3], path.split("/")[5]
            before = len(SHARES)
            SHARES[:] = [s for s in SHARES if not (s["project_id"] == pid and (s["id"] == mid or (s["meeting_id"] == mid and s["user_id"] == "u-me")))]
            status, out = (200, {"ok": True}) if len(SHARES) < before else (404, {"error": "not found"})
        elif method == "GET" and path == "/api/shared/mine":
            out = {"meetings": [{"project_id": s["project_id"], "project_name": next(p["name"] for p in PROJECTS if p["id"] == s["project_id"]), "meeting_id": s["meeting_id"], "title": s["title"], "date": s["date"], "created_at": 0} for s in SHARES if s["user_id"] == "u-me"],
                   "days": [{"date": d["date"], "created_at": 0} for d in DAYS if d["user_id"] == "u-me"]}
        elif method == "POST" and path == "/api/summaries":
            body = json.loads(raw or "{}")
            if body.get("kind") != "day" or not re.fullmatch(r"\d{4}-\d{2}-\d{2}", str(body.get("date"))) or not isinstance(body.get("items"), list):
                status, out = 400, {"error": "bad summary"}
            else:
                for i in body["items"]:
                    i["project_id"] = next((p["id"] for p in PROJECTS if p["name"].lower() == (i.get("project") or "").lower()), None)
                DAYS[:] = [d for d in DAYS if not (d["user_id"] == "u-me" and d["date"] == body["date"])]
                DAYS.insert(0, {"user_id": "u-me", "date": body["date"], "notes": body.get("headline", ""), "items": body["items"], "stats": body.get("stats")})
                out = {"ok": True}
        elif method == "DELETE" and path.startswith("/api/summaries/mine/"):
            before = len(DAYS)
            DAYS[:] = [d for d in DAYS if not (d["user_id"] == "u-me" and d["date"] == path.rsplit("/", 1)[1])]
            status, out = (200, {"ok": True}) if len(DAYS) < before else (404, {"error": "not found"})
        elif method == "GET" and path == "/api/device/projects/feed":
            out = [{"id": p["id"], "name": p["name"], "days": [{"date": d["date"], "meetings": [{k: m[k] for k in ("title", "body", "name")} for m in d["meetings"]],
                    "items": [{"what": i["what"], "section": i.get("section", ""), "name": i["name"]} for i in d["items"]]} for d in project_days(p)]} for p in PROJECTS]
        elif method == "GET" and path == "/api/device/team":
            out = {"org": "Test Org", "days": 14, "people": [{"name": u["name"], "email": u["email"], "role": u["role"],
                   "projects": [p["name"] for p in PROJECTS if any(m["user_id"] == u["user_id"] for m in p["members"])],
                   "last_sent": next((d["date"] for d in DAYS if d["user_id"] == u["user_id"]), None),
                   "days": [{"date": d["date"], "headline": d["notes"], "stats": d.get("stats"), "items": d["items"]} for d in DAYS if d["user_id"] == u["user_id"]]} for u in MEMBERS]}
        elif method == "POST" and path == "/api/device/logout":
            out = {"ok": True}
        else:
            status, out = 404, {"error": "not found"}
        print(f"{method} {path} auth={'yes' if self.headers.get('Authorization') else 'no'} -> {status}")
        if raw: print("  body:", raw[:1500])
        data = json.dumps(out).encode()
        self.send_response(status)
        self.send_header("Content-Type", "application/json")
        self.send_header("Content-Length", str(len(data)))
        self.end_headers()
        self.wfile.write(data)

    def do_GET(self): self._go("GET")
    def do_POST(self): self._go("POST")
    def do_DELETE(self): self._go("DELETE")
    def log_message(self, *a): pass

if __name__ == "__main__":
    print("Stand-in for nikxel-api on port 8787. Ctrl-C to stop.")
    ThreadingHTTPServer(("0.0.0.0", 8787), H).serve_forever()
