#!/usr/bin/env python3
"""Fake RM-IP500 controller and two cameras for testing the Setup tab.

Answers the VISCA over IP network inquiry on UDP 52380 and accepts network
settings for writable devices (ACK), refusing the rest (NAK). Replies are
broadcast, as the real devices do.

    python3 tools/mock_rmip.py [--locked]

--locked starts the controller with update mode off.
"""
import argparse
import socket

PORT = 52380

devices = [
    {"MAC": "08-00-46-AA-00-01", "INFO": "", "MODEL": "RM-IP500", "SOFTVERSION": "2.10",
     "IPADR": "192.0.2.50", "MASK": "255.255.255.0", "GATEWAY": "192.0.2.1",
     "NAME": "RMIP1", "WRITE": "on"},
    {"MAC": "08-00-46-BB-00-11", "INFO": "", "MODEL": "ILME-FR7", "SOFTVERSION": "3.00",
     "IPADR": "192.0.2.11", "MASK": "255.255.255.0", "GATEWAY": "192.0.2.1",
     "NAME": "CAM1", "WRITE": "on"},
    {"MAC": "08-00-46-BB-00-12", "INFO": "", "MODEL": "ILME-FR7", "SOFTVERSION": "3.00",
     "IPADR": "192.0.2.12", "MASK": "255.255.255.0", "GATEWAY": "192.0.2.1",
     "NAME": "CAM2", "WRITE": "off"},
]


# Camera table of the fake RM-IP500: 112 slots of (mac, ip, name).
camtable = {n: ("", "", "") for n in range(1, 113)}
camtable[1] = ("08-00-46-BB-00-11", "192.0.2.11", "CAM1")
camtable[2] = ("08-00-46-BB-00-12", "192.0.2.12", "CAM2")


def encode(fields):
    return b"\x02" + b"".join(f"{k}:{v}".encode() + b"\xff" for k, v in fields) + b"\x03"


def decode(data):
    body = data[1:].split(b"\x03")[0]
    out = []
    for chunk in body.split(b"\xff"):
        if chunk:
            k, _, v = chunk.decode("latin-1").partition(":")
            out.append((k.upper(), v))
    return out


def main():
    ap = argparse.ArgumentParser()
    ap.add_argument("--locked", action="store_true")
    ap.add_argument("--broadcast", default="255.255.255.255")
    ap.add_argument("--reply-to-sender", action="store_true",
                    help="answer the sender directly instead of broadcasting (local tests)")
    args = ap.parse_args()
    if args.locked:
        devices[0]["WRITE"] = "off"

    s = socket.socket(socket.AF_INET, socket.SOCK_DGRAM)
    s.setsockopt(socket.SOL_SOCKET, socket.SO_REUSEADDR, 1)
    if hasattr(socket, "SO_REUSEPORT"):  # not on Windows
        s.setsockopt(socket.SOL_SOCKET, socket.SO_REUSEPORT, 1)
    s.setsockopt(socket.SOL_SOCKET, socket.SO_BROADCAST, 1)
    s.bind(("", PORT))
    print(f"Fake RM-IP500 + cameras on UDP {PORT}", flush=True)

    while True:
        try:
            data, addr = s.recvfrom(4096)
        except ConnectionResetError:  # Windows: ICMP "port unreachable" from a host that went away
            continue
        target = addr if args.reply_to_sender else (args.broadcast, PORT)
        if not data.startswith(b"\x02"):
            continue
        fields = decode(data)
        keys = [k for k, _ in fields]
        if keys and keys[0] == "ENQ" and fields[0][1] == "network":
            for d in devices:
                s.sendto(encode(d.items()), target)
            print(f"inquiry from {addr[0]} -> {len(devices)} replies", flush=True)
        elif keys and keys[0] == "ENQ" and fields[0][1].startswith("camtable"):
            part = int(fields[0][1][-1])
            first = (part - 1) * 28 + 1
            slots = [(f"CAM{n:03d}", ":".join(camtable[n])) for n in range(first, first + 28)]
            reply = [("MAC", devices[0]["MAC"]), ("INFO", f"camtable{part}")] + slots
            s.sendto(encode(reply), target)
            print(f"camtable{part} read", flush=True)
        # A camera-table write: the panel's MAC and CAMxxx fields only.
        elif (keys and keys[0] == "MAC" and fields[0][1].lower() == devices[0]["MAC"].lower()
              and len(keys) > 1 and all(k.startswith("CAM") for k in keys[1:])):
            mac = devices[0]["MAC"]
            if devices[0]["WRITE"] != "on":
                s.sendto(encode([("NAK", f"{mac} Remote Controller does not setup mode now")]), target)
                print("camtable write refused (not in update mode)", flush=True)
                continue
            for k, v in fields[1:]:
                parts = (v.split(":", 2) + ["", "", ""])[:3]
                camtable[int(k[3:])] = tuple(parts)
            s.sendto(encode([("ACK", mac)]), target)
            print(f"camtable write: {dict(fields[1:])} -> ACK", flush=True)
        # A setting carries IPADR but no MODEL; replies (ours or other
        # devices') carry MODEL and must be ignored.
        elif keys and keys[0] == "MAC" and "IPADR" in keys and "MODEL" not in keys:
            mac = fields[0][1]
            device = next((d for d in devices if d["MAC"].lower() == mac.lower()), None)
            if device is None:
                continue
            if device["WRITE"] != "on":
                s.sendto(encode([("NAK", mac)]), target)
                print(f"set for {mac}: refused (not writable)", flush=True)
                continue
            for k, v in fields[1:]:
                if k in ("IPADR", "MASK", "GATEWAY", "NAME"):
                    device[k] = v
            s.sendto(encode([("ACK", mac)]), target)
            print(f"set for {mac}: {dict(fields[1:])} -> ACK", flush=True)


if __name__ == "__main__":
    main()
