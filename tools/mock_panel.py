#!/usr/bin/env python3
"""Fake RM-IP500 traffic for testing without a panel.

Sends VISCA-over-IP commands (UDP 52381) the way a panel does: a dense stream
to the selected camera, a slow poll to the others. The packets go over the
loopback interface (127.x addresses), so nothing leaves this Mac.

    python3 tools/mock_panel.py                # cycles through the cameras every 5 s
    python3 tools/mock_panel.py --hold 2       # always camera 2
    python3 tools/mock_panel.py --cameras 127.0.0.21 127.0.0.22

Then set the app's listening adapter to lo0 (see README, "Testing without hardware").
"""
import argparse
import itertools
import socket
import time

PORT = 52381


def visca_packet(seq):
    # VISCA over IP header: payload type (command), length, sequence number,
    # then an inquiry (CAM_PowerInq) as the payload.
    payload = bytes([0x81, 0x09, 0x04, 0x00, 0xFF])
    return bytes([0x01, 0x00, 0x00, len(payload)]) + seq.to_bytes(4, "big") + payload


def main():
    ap = argparse.ArgumentParser()
    ap.add_argument("--cameras", nargs="+", default=["127.0.0.11", "127.0.0.12", "127.0.0.13", "127.0.0.14"])
    ap.add_argument("--every", type=float, default=5.0, help="seconds per camera when cycling")
    ap.add_argument("--hold", type=int, help="keep this camera (1-based) selected")
    ap.add_argument("--rate", type=float, default=10.0, help="commands per second to the selected camera")
    args = ap.parse_args()

    s = socket.socket(socket.AF_INET, socket.SOCK_DGRAM)
    seq = itertools.count(1)
    selected = (args.hold or 1) - 1
    switched = time.time()
    last_poll = 0.0
    print(f"Selected: {args.cameras[selected]}", flush=True)
    while True:
        now = time.time()
        if args.hold is None and now - switched >= args.every:
            selected = (selected + 1) % len(args.cameras)
            switched = now
            print(f"Selected: {args.cameras[selected]}", flush=True)
        s.sendto(visca_packet(next(seq)), (args.cameras[selected], PORT))
        if now - last_poll >= 2.0:
            for i, cam in enumerate(args.cameras):
                if i != selected:
                    s.sendto(visca_packet(next(seq)), (cam, PORT))
            last_poll = now
        time.sleep(1.0 / args.rate)


if __name__ == "__main__":
    main()
