#!/usr/bin/env python3
"""Fake ATEM switcher for testing the AUX routing without hardware.

Speaks just enough of the ATEM UDP protocol (port 9910): handshake, pings,
product name, input names, aux sources and tally (program/preview), and
accepts "set aux source" (CAuS), printing every change.

    python3 tools/mock_atem.py                 # 127.0.0.1:9910
    python3 tools/mock_atem.py --port 9911     # then use 127.0.0.1:9911 as the ATEM address
    python3 tools/mock_atem.py --cycle 4       # program moves to the next input every 4 s
"""
import argparse
import socket
import struct
import time

INPUTS = {i: f"CAM {i}" for i in range(1, 9)}
AUX_COUNT = 4


def command(name, body):
    return struct.pack(">HH", 8 + len(body), 0) + name.encode() + body


class Client:
    def __init__(self, addr, session):
        self.addr = addr
        self.session = session
        self.packet_id = 0
        self.ready = False


def main():
    ap = argparse.ArgumentParser()
    ap.add_argument("--host", default="127.0.0.1")
    ap.add_argument("--port", type=int, default=9910)
    ap.add_argument("--cycle", type=float, default=0, help="seconds between cuts (program 1, 2, 3 …); 0 = never")
    ap.add_argument("--inputs", type=int, default=3, help="inputs the cycle runs through")
    args = ap.parse_args()

    aux = {i: 1 for i in range(AUX_COUNT)}
    tally = {"program": 1, "preview": 2}
    clients = {}
    next_session = 0x8001
    s = socket.socket(socket.AF_INET, socket.SOCK_DGRAM)
    s.bind((args.host, args.port))
    s.settimeout(0.5)
    print(f"Fake ATEM on {args.host}:{args.port}", flush=True)

    def send_reliable(c, payload=b""):
        c.packet_id = (c.packet_id + 1) & 0x7FFF
        length = 12 + len(payload)
        header = struct.pack(">BBHHHHH", 0x08 | (length >> 8), length & 0xFF, c.session, 0, 0, 0, c.packet_id)
        s.sendto(header + payload, c.addr)

    def state():
        body = command("_pin", b"Fake ATEM".ljust(44, b"\0"))
        for i, name in INPUTS.items():
            body += command("InPr", struct.pack(">H", i) + name.encode().ljust(20, b"\0") + b"\0" * 14)
        for i, src in aux.items():
            body += command("AuxS", struct.pack(">BBH", i, 0, src))
        return body + tally_command()

    def tally_command():
        # Tally by source: count, then source id and state (bit 0 program, bit 1 preview).
        body = struct.pack(">H", len(INPUTS))
        for i in INPUTS:
            flags = (1 if i == tally["program"] else 0) | (2 if i == tally["preview"] else 0)
            body += struct.pack(">HB", i, flags)
        return command("TlSr", body)

    last_cut = time.time()

    last_ping = time.time()
    while True:
        try:
            data, addr = s.recvfrom(2048)
        except socket.timeout:
            data, addr = None, None
        except ConnectionResetError:
            # Windows: an ICMP "port unreachable" from a client that went away.
            data, addr = None, None
        if data and len(data) >= 12:
            flags = data[0] >> 3
            if flags & 0x02:  # hello
                c = Client(addr, next_session)
                next_session += 1
                clients[addr] = c
                hello = bytes([0x10, 0x14]) + data[2:4] + bytes(8) + bytes([0x02]) + bytes(7)
                s.sendto(hello, addr)
                print(f"client {addr[0]}:{addr[1]} connecting", flush=True)
            elif addr in clients:
                c = clients[addr]
                if not c.ready:
                    c.ready = True
                    send_reliable(c, state())
                    print(f"client {addr[0]}:{addr[1]} connected", flush=True)
                if flags & 0x01:  # reliable: acknowledge, then read its commands
                    remote_id = struct.unpack(">H", data[10:12])[0]
                    s.sendto(struct.pack(">BBHHHHH", 0x80, 12, c.session, remote_id, 0, 0, 0), addr)
                    length = ((data[0] & 0x07) << 8) | data[1]
                    i = 12
                    while i + 8 <= length:
                        size = struct.unpack(">H", data[i:i + 2])[0]
                        if size < 8:
                            break
                        name, body = data[i + 4:i + 8].decode("latin-1"), data[i + 8:i + size]
                        if name == "CAuS" and len(body) >= 4:
                            index, src = body[1], struct.unpack(">H", body[2:4])[0]
                            changed = aux.get(index) != src
                            aux[index] = src
                            print(f"AUX {index + 1} -> input {src} ({INPUTS.get(src, '?')})"
                                  + ("" if changed else " (unchanged)"), flush=True)
                            for other in clients.values():
                                if other.ready:
                                    send_reliable(other, command("AuxS", struct.pack(">BBH", index, 0, src)))
                        i += size
        if args.cycle and time.time() - last_cut >= args.cycle:
            last_cut = time.time()
            tally["program"] = tally["program"] % args.inputs + 1
            tally["preview"] = tally["program"] % args.inputs + 1
            print(f"Program {tally['program']}, preview {tally['preview']}", flush=True)
            for c in list(clients.values()):
                if c.ready:
                    send_reliable(c, tally_command())
        if time.time() - last_ping >= 0.5:
            last_ping = time.time()
            for c in list(clients.values()):
                if c.ready:
                    send_reliable(c)


if __name__ == "__main__":
    main()
