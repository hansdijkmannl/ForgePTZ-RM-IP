#!/usr/bin/env python3
"""Fake vMix for testing the vMix destination without vMix.

Serves the parts of vMix's HTTP Web API the app uses: GET /api/ returns the
state as XML (inputs, preview, active), and GET /api/?Function=... handles
PreviewInput and SetOutput2/3/4 (Value=Input), printing every change.

    python3 tools/mock_vmix.py                 # 127.0.0.1:8088
    python3 tools/mock_vmix.py --port 8089     # then use 127.0.0.1:8089 as the vMix address
"""
import argparse
from http.server import BaseHTTPRequestHandler, ThreadingHTTPServer
from urllib.parse import parse_qs, urlparse
from xml.sax.saxutils import quoteattr

INPUTS = {i: f"CAM {i}" for i in range(1, 9)}
state = {"preview": 1, "active": 2, "outputs": {2: None, 3: None, 4: None}}


def xml():
    inputs = "".join(
        f'<input key="mock-{n}" number="{n}" type="Capture" title={quoteattr(t)} shortTitle={quoteattr(t)} state="Running">{t}</input>'
        for n, t in INPUTS.items())
    return (f"<vmix><version>27.0.0.0</version><edition>Mock</edition><inputs>{inputs}</inputs>"
            f"<overlays></overlays><preview>{state['preview']}</preview><active>{state['active']}</active></vmix>")


class Handler(BaseHTTPRequestHandler):
    def do_GET(self):
        url = urlparse(self.path)
        if url.path.rstrip("/") != "/api":
            self.send_error(404)
            return
        q = {k.lower(): v[0] for k, v in parse_qs(url.query).items()}
        function = q.get("function")
        if not function:
            body = xml().encode()
            self.send_response(200)
            self.send_header("Content-Type", "text/xml")
            self.send_header("Content-Length", str(len(body)))
            self.end_headers()
            self.wfile.write(body)
            return
        try:
            number = int(q.get("input", ""))
        except ValueError:
            number = None
        ok = number in INPUTS
        if ok and function == "PreviewInput":
            state["preview"] = number
            print(f"Preview -> input {number} ({INPUTS[number]})", flush=True)
        elif ok and function in ("SetOutput2", "SetOutput3", "SetOutput4") and q.get("value") == "Input":
            out = int(function[-1])
            state["outputs"][out] = number
            print(f"Output {out} -> input {number} ({INPUTS[number]})", flush=True)
        else:
            ok = False
            print(f"refused: {self.path}", flush=True)
        body = (b"Function completed successfully." if ok else b"Function not found or invalid input.")
        self.send_response(200 if ok else 500)
        self.send_header("Content-Length", str(len(body)))
        self.end_headers()
        self.wfile.write(body)

    def log_message(self, *args):
        pass


def main():
    ap = argparse.ArgumentParser()
    ap.add_argument("--host", default="127.0.0.1")
    ap.add_argument("--port", type=int, default=8088)
    args = ap.parse_args()
    print(f"Fake vMix on http://{args.host}:{args.port}/api/", flush=True)
    ThreadingHTTPServer((args.host, args.port), Handler).serve_forever()


if __name__ == "__main__":
    main()
