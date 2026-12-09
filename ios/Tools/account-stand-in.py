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
Every request is printed, so you can see exactly what the phone sent.
"""
import base64, json, re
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
            status, out = (200, {"org": {"id": "o1", "name": "Test Org"}}) if authed else (401, {})
        elif method == "GET" and path == "/api/device/projects":
            status, out = (200, [{"id": "p1", "name": "Nikxel app"}, {"id": "p2", "name": "Website"}]) if authed else (401, {})
        elif method == "POST" and re.fullmatch(r"/api/projects/[^/]+/meetings", path):
            status, out = (200, {"ok": True}) if authed else (401, {})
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
    def log_message(self, *a): pass

if __name__ == "__main__":
    print("Stand-in for nikxel-api on port 8787. Ctrl-C to stop.")
    ThreadingHTTPServer(("0.0.0.0", 8787), H).serve_forever()
