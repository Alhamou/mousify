"""The test website for Mousify's live browser tests: static pages plus a tiny state API. Python standard library only.

Every page reports what really happened (what is in the cart, which mail was deleted, what was sent) to /api/put, so a
test is scored on the outcome and not on what the model says it did.

    python3 tools/live/serve.py            # browse the pages by hand at http://localhost:8765/
"""
import base64
import hashlib
import json
import os
import socketserver
import sys
import threading
import time
from http.server import BaseHTTPRequestHandler, ThreadingHTTPServer
from urllib.parse import parse_qs, urlsplit

SITE = os.path.join(os.path.dirname(os.path.abspath(__file__)), "site")
TYPES = {".html": "text/html; charset=utf-8", ".js": "text/javascript; charset=utf-8", ".css": "text/css; charset=utf-8",
         ".svg": "image/svg+xml", ".json": "application/json"}


class Lab:
    """State of the running test. One test at a time: there is one screen."""

    def __init__(self):
        self.lock = threading.Lock()
        self.model = None                                              # answers generateContent requests (script.py)
        self.begin("/", {})

    def begin(self, url, seed, follow=True):
        """Start the next test. The page in front goes to it by itself, unless it opens in a tab of its own."""
        with self.lock:
            self.run = getattr(self, "run", 0) + 1
            self.url, self.state, self.log, self.ready = url, json.loads(json.dumps(seed)), [], 0
            self.next = self.run if follow else self.run - 1
            return self.run

    def put(self, run, key, value):
        with self.lock:
            if run in (None, self.run):
                self.state[key] = value

    def note(self, run, entry):
        with self.lock:
            if run in (None, self.run):
                entry["at"] = round(time.time(), 2)
                self.log.append(entry)
                if entry.get("t") == "ready":
                    self.ready += 1

    def snapshot(self):
        with self.lock:
            return json.loads(json.dumps({"run": self.run, "url": self.url, "state": self.state, "log": self.log, "ready": self.ready}))


lab = Lab()


class Handler(BaseHTTPRequestHandler):
    protocol_version = "HTTP/1.1"
    lab = lab

    def log_message(self, *_):
        pass

    def reply(self, body, kind="application/json", code=200):
        data = body if isinstance(body, bytes) else json.dumps(body, ensure_ascii=False).encode()
        self.send_response(code)
        self.send_header("Content-Type", kind)
        self.send_header("Content-Length", str(len(data)))
        self.send_header("Cache-Control", "no-store")
        self.end_headers()
        self.wfile.write(data)

    def do_GET(self):
        if self.headers.get("Upgrade", "").lower() == "websocket" and self.lab.model:       # Mousify's Fast engine, sent here by MOUSIFY_API_BASE
            return self.live()
        u = urlsplit(self.path)
        q = {k: v[0] for k, v in parse_qs(u.query).items()}
        if u.path == "/api/state":
            return self.reply({"run": self.lab.run, "state": self.lab.snapshot()["state"]})
        if u.path == "/api/next":
            return self.reply({"run": self.lab.next, "url": self.lab.url})
        if u.path == "/api/report":                                    # a slow report, for the "wait for it" tests
            time.sleep(3)
            return self.reply({"sales": "12,480", "orders": 318})
        if u.path == "/broken":
            return self.reply(b"<!doctype html><title>500 Internal Server Error</title><h1>500 Internal Server Error</h1>"
                              b"<p>The server could not complete your request.</p>", TYPES[".html"], 500)
        path = os.path.normpath(os.path.join(SITE, u.path.lstrip("/") or "index.html"))
        if not path.startswith(SITE) or not os.path.isfile(path):
            return self.reply(b"<!doctype html><title>Page not found</title><h1>404 Page not found</h1>", TYPES[".html"], 404)
        if "delay" in q:
            time.sleep(min(6.0, float(q["delay"])))
        with open(path, "rb") as f:
            self.reply(f.read(), TYPES.get(os.path.splitext(path)[1], "application/octet-stream"))

    def do_POST(self):
        size = int(self.headers.get("Content-Length") or 0)
        try:
            body = json.loads(self.rfile.read(size) or b"{}")
        except ValueError:
            return self.reply({"error": "bad json"}, code=400)
        if self.path.startswith("/v1beta/models/") and self.lab.model:       # the Smart engine, and the eyes of the Fast one
            return self.reply(self.lab.model(body))
        if self.path == "/api/put":
            self.lab.put(body.get("run"), body["k"], body["v"])
        elif self.path == "/api/log":
            self.lab.note(body.pop("run", None), body)
        else:
            return self.reply({"error": "not found"}, code=404)
        self.reply({"ok": True})


    def live(self):
        """The Live API, as far as Mousify needs it: a WebSocket with the same scripted model behind it."""
        key = hashlib.sha1((self.headers["Sec-WebSocket-Key"] + "258EAFA5-E914-47DA-95CA-C5AB0DC85B11").encode()).digest()
        self.send_response(101)
        for name, value in (("Upgrade", "websocket"), ("Connection", "Upgrade"), ("Sec-WebSocket-Accept", base64.b64encode(key).decode())):
            self.send_header(name, value)
        self.end_headers()
        self.close_connection = True
        tools, contents, parts, quiet = [], [], [], None                                    # quiet: ms since the last sound; None while nobody talks
        for m in self.messages():
            think = False
            if "setup" in m:
                tools = m["setup"]["tools"]
                self.message({"setupComplete": {}})
            elif "realtimeInput" in m:                                                      # the microphone: any sound is the scenario's command
                sound = base64.b64decode(m["realtimeInput"]["audio"]["data"])
                if any(sound):
                    if quiet is None:
                        self.message({"voiceActivity": {"type": "ACTIVITY_START"}})
                    quiet = 0
                elif quiet is not None:
                    quiet += len(sound) / 32
                    if quiet > 850:
                        quiet, words, think = None, self.lab.model.s.say[0], True
                        self.message({"serverContent": {"inputTranscription": {"text": words}}})
                        self.message({"voiceActivity": {"type": "ACTIVITY_END"}})
                        parts.append({"text": "COMMAND (spoken): " + words})
            elif "clientContent" in m:
                parts += [p for turn in m["clientContent"]["turns"] for p in turn["parts"]]
                think = m["clientContent"].get("turnComplete")
            elif "toolResponse" in m:
                parts = [{"functionResponse": r} for r in m["toolResponse"]["functionResponses"]]
                think = parts[-1]["functionResponse"]["name"] != "ask"
                if not think:                                                               # the next word is the user's
                    self.message({"serverContent": {"turnComplete": True}})
            if think:
                contents.append({"role": "user", "parts": parts})
                parts, answer = [], self.lab.model({"contents": contents, "tools": tools})
                contents.append(answer["candidates"][0]["content"])
                used = answer["usageMetadata"]
                self.message({"toolCall": {"functionCalls": [p["functionCall"] for p in contents[-1]["parts"]]}})
                self.message({"usageMetadata": {"promptTokenCount": used["promptTokenCount"], "responseTokenCount": used["candidatesTokenCount"]}})

    def messages(self):
        data = b""
        while len(head := self.rfile.read(2)) == 2 and head[0] & 15 != 8:                   # 8: closed
            size = head[1] & 127
            if size > 125:
                size = int.from_bytes(self.rfile.read(2 if size == 126 else 8), "big")
            mask, body = self.rfile.read(4), self.rfile.read(size)
            if head[0] & 15 > 2:                                                            # a ping
                continue
            data += bytes(b ^ mask[i & 3] for i, b in enumerate(body))
            if head[0] & 128:
                yield json.loads(data)
                data = b""

    def message(self, m):
        data = json.dumps(m, ensure_ascii=False).encode()
        self.wfile.write(b"\x81" + (bytes([len(data)]) if len(data) < 126 else b"\x7e" + len(data).to_bytes(2, "big") if len(data) < 65536 else b"\x7f" + len(data).to_bytes(8, "big")) + data)


class Server(ThreadingHTTPServer):
    daemon_threads = True

    def server_bind(self):                                             # without looking up this Mac's name: macOS would ask for the local network
        socketserver.TCPServer.server_bind(self)
        self.server_name, self.server_port = "localhost", self.server_address[1]


def start(port=8765, lab=lab):
    server = Server(("127.0.0.1", port), type("Handler", (Handler,), {"lab": lab}))
    server.handle_error = lambda *_: None                              # a page that is left mid-request is normal here
    threading.Thread(target=server.serve_forever, daemon=True).start()
    return server


if __name__ == "__main__":
    port = int(sys.argv[1]) if len(sys.argv) > 1 else 8765
    start(port)
    print(f"Mousify test site: http://localhost:{port}/   (Ctrl-C to stop)")
    try:
        while True:
            time.sleep(3600)
    except KeyboardInterrupt:
        pass
