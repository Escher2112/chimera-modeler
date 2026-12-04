#!/usr/bin/env python3
"""Chimera Modeler server. Python 3 standard library only, no installs.

Serves the page in web/ and keeps scenes as JSON files in scenes/ (or --scenes DIR).
  GET  /api/scenes              list of saved scenes
  GET  /api/scenes/<name>       one scene
  PUT  /api/scenes/<name>       save (the old version of a named scene goes to scenes/.history/ first)
  POST /api/autosave            the page's last state when the tab closes (same as PUT _autosave)
  POST /api/log/<bench|selftest> append a test result to logs/<kind>.jsonl

Remote control (agents and scripts drive the open page; see API.md):
  POST /api/cmd                 {"cmd": ..., "args": {...}, "timeout": s}: run one command in the open modeler page and
                                return its result. 503 if no page is open.
  GET  /api/status              is a page connected?
  GET  /api/viewer/next         (the page) wait for the next command
  POST /api/viewer/result       (the page) hand back a command's result
  POST /api/renders             (the page) store a rendered PNG in renders/; GET /renders/<file> serves it
Every response is sent with Cache-Control: no-store, so a browser never runs a stale copy of the page.

Run:  python3 serve.py                      then open http://127.0.0.1:8830
      python3 serve.py --host 0.0.0.0        to reach it from other machines on your network (no login: trusted networks only)
"""
import argparse
import collections
import json
import os
import re
import shutil
import sys
import threading
import time
import uuid
from http.server import SimpleHTTPRequestHandler, ThreadingHTTPServer
from pathlib import Path
from urllib.parse import unquote, urlparse

HERE = Path(__file__).resolve().parent
WEB = HERE / "web"
SCENES = HERE / "scenes"          # replaced by --scenes
HISTORY = SCENES / ".history"
LOGS = HERE / "logs"
RENDERS = HERE / "renders"

# The command relay. A page long-polls for commands; /api/cmd queues one and waits for the page's answer.
COND = threading.Condition()
PENDING = collections.deque()
JOBS = {}
LAST_POLL = [0.0]
ACTIVE = [None]             # the page that takes commands: the most recent one to say hello (newest tab wins)
VIEWER_GRACE = 60           # seconds since the page last asked for work before we call it gone
MAX_WAIT = 900
NAME_RE = re.compile(r"^[A-Za-z0-9][A-Za-z0-9 _.-]{0,63}$")
MAX_BODY = 32 * 1024 * 1024
LOG_KINDS = {"bench", "selftest"}


def scene_path(name):
    if name == "_autosave":
        return SCENES / "_autosave.json"
    if not NAME_RE.match(name) or name.endswith(".") or ".." in name:
        return None
    return SCENES / (name + ".json")


class Handler(SimpleHTTPRequestHandler):
    def __init__(self, *args, **kwargs):
        super().__init__(*args, directory=str(WEB), **kwargs)

    def end_headers(self):
        self.send_header("Cache-Control", "no-store")
        super().end_headers()

    def log_message(self, fmt, *args):
        # keep the log to errors and writes; page loads are noise
        line = fmt % args
        if self.command in ("PUT", "POST") or " 4" in line or " 5" in line:
            sys.stderr.write("%s %s\n" % (time.strftime("%Y-%m-%d %H:%M:%S"), line))

    def _send(self, code, body, ctype="application/json"):
        data = body if isinstance(body, bytes) else body.encode()
        self.send_response(code)
        self.send_header("Content-Type", ctype)
        self.send_header("Content-Length", str(len(data)))
        self.end_headers()
        self.wfile.write(data)

    def _body(self):
        n = int(self.headers.get("Content-Length") or 0)
        if n <= 0 or n > MAX_BODY:
            raise ValueError("body size %d" % n)
        return self.rfile.read(n)

    def do_GET(self):
        path = urlparse(self.path).path
        if path == "/api/scenes":
            out = []
            for f in sorted(SCENES.glob("*.json")):
                try:
                    d = json.loads(f.read_text())
                    parts = len(d.get("parts", []))
                except Exception:
                    parts = -1
                out.append({"name": f.stem, "mtime": int(f.stat().st_mtime), "parts": parts})
            out.sort(key=lambda s: -s["mtime"])
            return self._send(200, json.dumps(out))
        if path.startswith("/api/scenes/"):
            p = scene_path(unquote(path[len("/api/scenes/"):]))
            if p is None:
                return self._send(400, "bad name", "text/plain")
            if not p.exists():
                return self._send(404, "no such scene", "text/plain")
            return self._send(200, p.read_bytes())
        if path == "/api/status":
            age = time.time() - LAST_POLL[0]
            return self._send(200, json.dumps({"viewer": age < VIEWER_GRACE, "last_poll_s": round(age, 1), "pending": len(PENDING)}))
        if path == "/api/viewer/next":
            q = dict(kv.split("=", 1) for kv in urlparse(self.path).query.split("&") if "=" in kv)
            wait = min(float(q.get("wait", 25)), 30)
            if q.get("viewer") != ACTIVE[0]:            # another tab has control: tell this one so, without work
                time.sleep(min(wait, 5))
                self.send_response(204)
                self.send_header("X-Not-Active", "1")
                self.end_headers()
                return
            LAST_POLL[0] = time.time()
            deadline = time.time() + wait
            with COND:
                while not PENDING and time.time() < deadline:
                    COND.wait(max(0.0, deadline - time.time()))
                job = PENDING.popleft() if PENDING else None
            LAST_POLL[0] = time.time()
            if job is None:
                self.send_response(204)
                self.end_headers()
                return
            return self._send(200, json.dumps({"id": job["id"], "cmd": job["cmd"], "args": job["args"]}))
        if path.startswith("/renders/"):
            name = unquote(path[len("/renders/"):])
            f = RENDERS / name
            if "/" in name or ".." in name or not f.is_file():
                return self._send(404, "no such render", "text/plain")
            return self._send(200, f.read_bytes(), "image/png")
        if path.startswith("/api/"):
            return self._send(404, "unknown", "text/plain")
        return super().do_GET()

    def _save(self, name, raw):
        p = scene_path(name)
        if p is None:
            return self._send(400, "bad name", "text/plain")
        try:
            doc = json.loads(raw)
            if not isinstance(doc, dict) or not isinstance(doc.get("parts"), list):
                raise ValueError("not a scene (no parts list)")
        except Exception as e:
            return self._send(400, "not valid: %s" % e, "text/plain")
        SCENES.mkdir(exist_ok=True)
        text = json.dumps(doc, indent=1)
        if name != "_autosave" and p.exists() and p.read_text() != text:
            HISTORY.mkdir(exist_ok=True)
            shutil.copy2(p, HISTORY / ("%s-%s.json" % (p.stem, time.strftime("%Y%m%d-%H%M%S"))))
        tmp = p.with_suffix(".json.tmp")
        tmp.write_text(text)
        os.replace(tmp, p)
        return self._send(200, json.dumps({"saved": p.name}))

    def do_PUT(self):
        path = urlparse(self.path).path
        if not path.startswith("/api/scenes/"):
            return self._send(404, "unknown", "text/plain")
        try:
            raw = self._body()
        except Exception as e:
            return self._send(400, str(e), "text/plain")
        return self._save(unquote(path[len("/api/scenes/"):]), raw)

    def do_POST(self):
        path = urlparse(self.path).path
        try:
            raw = self._body()
        except Exception as e:
            return self._send(400, str(e), "text/plain")
        if path == "/api/autosave":
            return self._save("_autosave", raw)
        if path == "/api/cmd":
            try:
                req = json.loads(raw)
                cmd = str(req["cmd"])
                args = req.get("args") or {}
                timeout = min(float(req.get("timeout", 120)), MAX_WAIT)
            except Exception as e:
                return self._send(400, json.dumps({"ok": False, "error": "bad request: %s" % e}))
            if time.time() - LAST_POLL[0] > VIEWER_GRACE:
                return self._send(503, json.dumps({"ok": False, "error": "no modeler page is open: open the modeler in a browser first"}))
            job = {"id": uuid.uuid4().hex[:12], "cmd": cmd, "args": args, "done": threading.Event(), "result": None}
            JOBS[job["id"]] = job
            with COND:
                PENDING.append(job)
                COND.notify_all()
            finished = job["done"].wait(timeout)
            JOBS.pop(job["id"], None)
            if not finished:
                with COND:
                    if job in PENDING:
                        PENDING.remove(job)
                return self._send(504, json.dumps({"ok": False, "error": "the page did not answer within %d s" % timeout}))
            return self._send(200, json.dumps(job["result"]))
        if path == "/api/viewer/hello":
            try:
                ACTIVE[0] = str(json.loads(raw)["viewer"])[:64]
            except Exception as e:
                return self._send(400, str(e), "text/plain")
            LAST_POLL[0] = time.time()
            return self._send(200, "{}")
        if path == "/api/viewer/result":
            try:
                res = json.loads(raw)
                job = JOBS.get(res.get("id"))
            except Exception as e:
                return self._send(400, str(e), "text/plain")
            if job:
                job["result"] = {k: v for k, v in res.items() if k != "id"}
                job["done"].set()
            return self._send(200, "{}")
        if path == "/api/renders":
            if raw[:8] != b"\x89PNG\r\n\x1a\n":
                return self._send(400, "not a PNG", "text/plain")
            RENDERS.mkdir(exist_ok=True)
            name = "%s-%s.png" % (time.strftime("%Y%m%d-%H%M%S"), uuid.uuid4().hex[:6])
            (RENDERS / name).write_bytes(raw)
            return self._send(200, json.dumps({"path": "/renders/" + name, "file": str(RENDERS / name)}))
        if path.startswith("/api/log/"):
            kind = path[len("/api/log/"):]
            if kind not in LOG_KINDS:
                return self._send(404, "unknown log", "text/plain")
            try:
                entry = json.loads(raw)
            except Exception as e:
                return self._send(400, "not json: %s" % e, "text/plain")
            entry = {"time": time.strftime("%Y-%m-%d %H:%M:%S"), "client": self.client_address[0], "data": entry}
            LOGS.mkdir(exist_ok=True)
            with open(LOGS / ("%s.jsonl" % kind), "a") as f:
                f.write(json.dumps(entry) + "\n")
            return self._send(200, "{}")
        return self._send(404, "unknown", "text/plain")


def main():
    ap = argparse.ArgumentParser(description=__doc__, formatter_class=argparse.RawDescriptionHelpFormatter)
    ap.add_argument("--host", default="127.0.0.1")
    ap.add_argument("--port", type=int, default=8830)
    ap.add_argument("--scenes", default=None, help="folder for saved scenes (default: scenes/ next to this file)")
    a = ap.parse_args()
    global SCENES, HISTORY
    if a.scenes:
        SCENES = Path(a.scenes).expanduser().resolve()
        HISTORY = SCENES / ".history"
    SCENES.mkdir(exist_ok=True)
    srv = ThreadingHTTPServer((a.host, a.port), Handler)
    print("Chimera modeler on http://%s:%d  (web %s, scenes %s)" % (a.host, a.port, WEB, SCENES), flush=True)
    srv.serve_forever()


if __name__ == "__main__":
    main()
