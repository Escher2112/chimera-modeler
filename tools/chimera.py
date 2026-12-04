#!/usr/bin/env python3
"""Drive the Chimera Modeler from a script or an AI agent. Python 3 standard library only.

  python3 tools/chimera.py help
  python3 tools/chimera.py get_scene
  python3 tools/chimera.py add_part '{"type": "sphere", "pos": [0, 0.5, 0], "size": [0.4, 0.4, 0.4], "preset": "chrome"}'
  python3 tools/chimera.py update_part '{"id": "p1a2b3c", "pos": [0.3, 0.5, 0], "mat": {"rough": 0.1}}'
  python3 tools/chimera.py render '{"samples": 256}' --out shot.png
  python3 tools/chimera.py batch - < commands.json        # {"commands": [{"cmd": "add_part", "args": {...}}, ...]}

The server address comes from --url, or the CHIMERA_URL environment variable, or http://127.0.0.1:8830.
A modeler page must be open in a browser: the page does the drawing, so it is what runs the commands.
Every edit goes on the page's undo list, like an edit by hand. All commands and fields: API.md and SCENE-FORMAT.md.
"""
import argparse
import json
import os
import sys
import urllib.error
import urllib.request


def main():
    ap = argparse.ArgumentParser(description=__doc__, formatter_class=argparse.RawDescriptionHelpFormatter)
    ap.add_argument("cmd", help="the command, e.g. help, get_scene, add_part, render, batch")
    ap.add_argument("args", nargs="?", default="{}", help="JSON arguments, or - to read them from stdin")
    ap.add_argument("--url", default=os.environ.get("CHIMERA_URL", "http://127.0.0.1:8830"))
    ap.add_argument("--timeout", type=float, default=600, help="seconds to wait for the page (renders can take a while)")
    ap.add_argument("--out", help="with render: also save the PNG here")
    a = ap.parse_args()
    try:
        args = json.loads(sys.stdin.read() if a.args == "-" else a.args)
    except json.JSONDecodeError as e:
        sys.exit("the arguments are not valid JSON: %s" % e)
    base = a.url.rstrip("/")
    body = json.dumps({"cmd": a.cmd, "args": args, "timeout": a.timeout}).encode()
    req = urllib.request.Request(base + "/api/cmd", data=body, headers={"Content-Type": "application/json"})
    try:
        out = json.load(urllib.request.urlopen(req, timeout=a.timeout + 15))
    except urllib.error.HTTPError as e:
        try:
            out = json.loads(e.read() or b"{}")
        except json.JSONDecodeError:
            out = {"ok": False, "error": "HTTP %d" % e.code}
    except urllib.error.URLError as e:
        sys.exit("cannot reach the modeler server at %s: %s" % (base, e.reason))
    res = out.get("result")
    if a.out and out.get("ok") and isinstance(res, dict) and res.get("image"):
        with open(a.out, "wb") as f:
            f.write(urllib.request.urlopen(base + res["image"], timeout=60).read())
        res["saved"] = os.path.abspath(a.out)
    print(json.dumps(out, indent=1))
    sys.exit(0 if out.get("ok") else 1)


if __name__ == "__main__":
    main()
