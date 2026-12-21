#!/usr/bin/env python3
"""Fake vMix for testing the vMix destination without vMix.

Serves the parts of vMix's HTTP Web API the app uses: GET /api/ returns the
state as XML (inputs, preview, active), and GET /api/?Function=... handles
PreviewInput and SetOutput2/3/4 (Value=Input), printing every change. The TCP
API on port 8099 answers SUBSCRIBE TALLY with "TALLY OK 0120…" on every change.

    python3 tools/mock_vmix.py                 # 127.0.0.1:8088 and 8099
    python3 tools/mock_vmix.py --port 8089     # then use 127.0.0.1:8089 as the vMix address
    python3 tools/mock_vmix.py --cycle 4       # program moves to the next input every 4 s
"""
import argparse
import socketserver
import threading
import time
from http.server import BaseHTTPRequestHandler, ThreadingHTTPServer
from urllib.parse import parse_qs, urlparse
from xml.sax.saxutils import quoteattr

INPUTS = {i: f"CAM {i}" for i in range(1, 9)}
state = {"preview": 2, "active": 1, "outputs": {2: None, 3: None, 4: None}}
subscribers = []
lock = threading.Lock()


def tally_line():
    digits = "".join("1" if n == state["active"] else "2" if n == state["preview"] else "0" for n in INPUTS)
    return f"TALLY OK {digits}\r\n".encode()


def push_tally():
    with lock:
        for conn in list(subscribers):
            try:
                conn.sendall(tally_line())
            except OSError:
                subscribers.remove(conn)


class TcpApi(socketserver.StreamRequestHandler):
    """vMix TCP API: only SUBSCRIBE TALLY and TALLY."""

    def handle(self):
        for raw in self.rfile:
            line = raw.decode("utf-8", "replace").strip()
            if line == "SUBSCRIBE TALLY":
                self.wfile.write(b"SUBSCRIBE OK TALLY\r\n" + tally_line())
                with lock:
                    subscribers.append(self.connection)
                print("tally subscriber connected", flush=True)
            elif line == "TALLY":
                self.wfile.write(tally_line())
        with lock:
            if self.connection in subscribers:
                subscribers.remove(self.connection)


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
            push_tally()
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
    ap.add_argument("--cycle", type=float, default=0, help="seconds between cuts; 0 = never")
    ap.add_argument("--inputs", type=int, default=3, help="inputs the cycle runs through")
    args = ap.parse_args()
    socketserver.ThreadingTCPServer.allow_reuse_address = True
    tcp = socketserver.ThreadingTCPServer((args.host, 8099), TcpApi)
    threading.Thread(target=tcp.serve_forever, daemon=True).start()

    def cycle():
        while True:
            time.sleep(args.cycle)
            state["active"] = state["active"] % args.inputs + 1
            state["preview"] = state["active"] % args.inputs + 1
            print(f"Program {state['active']}, preview {state['preview']}", flush=True)
            push_tally()

    if args.cycle:
        threading.Thread(target=cycle, daemon=True).start()
    print(f"Fake vMix on http://{args.host}:{args.port}/api/ and TCP {args.host}:8099", flush=True)
    ThreadingHTTPServer((args.host, args.port), Handler).serve_forever()


if __name__ == "__main__":
    main()
