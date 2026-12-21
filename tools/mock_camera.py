#!/usr/bin/env python3
"""Fake cameras that show their tally lamps, for testing the camera tally.

Listens for VISCA over IP (UDP 52381) on each camera address and prints when a
tally lamp changes: red (8x 01 7E 01 0A 00 0p FF) or green (8x 01 7E 04 1A 00
0p FF), p = 2 on, 3 off. Other VISCA (the panel's) is ignored.

    python3 tools/mock_camera.py                                # 127.0.0.11-14
    python3 tools/mock_camera.py --cameras 127.0.0.11 127.0.0.12

On Windows any 127.x address works. On macOS the extra loopback addresses have
to exist first: sudo ifconfig lo0 alias 127.0.0.11 (and so on).
"""
import argparse
import selectors
import socket
import time

RED = bytes([0x01, 0x7E, 0x01, 0x0A, 0x00])
GREEN = bytes([0x01, 0x7E, 0x04, 0x1A, 0x00])


def main():
    ap = argparse.ArgumentParser()
    ap.add_argument("--cameras", nargs="+", default=["127.0.0.11", "127.0.0.12", "127.0.0.13", "127.0.0.14"])
    args = ap.parse_args()
    sel = selectors.DefaultSelector()
    lamps = {}
    for ip in args.cameras:
        s = socket.socket(socket.AF_INET, socket.SOCK_DGRAM)
        try:
            s.bind((ip, 52381))
        except OSError as e:
            print(f"can't listen on {ip}: {e}", flush=True)
            continue
        sel.register(s, selectors.EVENT_READ, ip)
        lamps[ip] = {"red": False, "green": False}
    print(f"Fake cameras on {', '.join(lamps)} (UDP 52381)", flush=True)
    while True:
        for key, _ in sel.select():
            ip = key.data
            data, _ = key.fileobj.recvfrom(2048)
            if len(data) < 9:
                continue
            if data[0:2] == b"\x02\x00":
                print(f"{time.strftime('%H:%M:%S')} {ip}: sequence reset", flush=True)
                continue
            payload = data[8:]
            for name, prefix in (("red", RED), ("green", GREEN)):
                if len(payload) >= 8 and payload[1:6] == prefix and payload[7] == 0xFF:
                    on = payload[6] == 0x02
                    if lamps[ip][name] != on:
                        lamps[ip][name] = on
                        state = "RED" if lamps[ip]["red"] else "GREEN" if lamps[ip]["green"] else "off"
                        print(f"{time.strftime('%H:%M:%S')} {ip}: {name} {'on' if on else 'off'} -> lamp {state}", flush=True)


if __name__ == "__main__":
    main()
