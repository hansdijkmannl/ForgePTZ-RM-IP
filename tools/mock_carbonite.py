#!/usr/bin/env python3
"""Fake Ross Carbonite for testing the RossTalk destination.

Listens for RossTalk on TCP (port 7788) and prints every command. Understands
"XPT AUX:<n>:IN:<m>" and keeps the aux state; it sends nothing back, as the
RossTalk documentation describes no reply.

    python3 tools/mock_carbonite.py                # 127.0.0.1:7788
    python3 tools/mock_carbonite.py --port 7789    # then use 127.0.0.1:7789 as the address
"""
import argparse
import re
import socketserver

aux = {}
XPT = re.compile(r"^XPT AUX:(\d+):IN:(\d+)$")


class Handler(socketserver.StreamRequestHandler):
    def handle(self):
        print(f"client {self.client_address[0]}:{self.client_address[1]} connected", flush=True)
        for raw in self.rfile:
            line = raw.decode("latin-1").rstrip("\r\n")
            if not raw.endswith(b"\r\n"):
                print(f"warning: not ended by CR/LF: {line!r}", flush=True)
            match = XPT.match(line)
            if match:
                n, m = int(match.group(1)), int(match.group(2))
                aux[n] = m
                print(f"AUX {n} -> input {m}", flush=True)
            else:
                print(f"unknown command: {line!r}", flush=True)
        print("client disconnected", flush=True)


def main():
    ap = argparse.ArgumentParser()
    ap.add_argument("--host", default="127.0.0.1")
    ap.add_argument("--port", type=int, default=7788)
    args = ap.parse_args()
    socketserver.ThreadingTCPServer.allow_reuse_address = True
    with socketserver.ThreadingTCPServer((args.host, args.port), Handler) as server:
        print(f"Fake Carbonite (RossTalk) on {args.host}:{args.port}", flush=True)
        server.serve_forever()


if __name__ == "__main__":
    main()
