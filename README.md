# ForgePTZ RM-IP

A small native macOS app to set up the **Sony RM-IP500** remote controller and
its cameras, as an alternative to Sony's Windows-only setup tool:

- **Setup** (main function): finds RM-IP500 controllers and VISCA-over-IP
  cameras on the network, and changes their name, IP address, subnet mask and
  gateway. The camera table (which camera sits on which button) can be read and
  edited too.
- **Bridge** (second function): sees which camera is selected on the RM-IP500
  and routes that camera's input to an **ATEM AUX** output, so a monitor on the
  AUX always shows the camera the operator is controlling. **vMix** (Preview or
  Output 2–4) and **Ross Carbonite** (aux bus) are in beta. It can also light
  the **cameras' own tally lamps** from the ATEM or vMix (beta).

Part of the ForgePTZ family, but it runs on its own: no other software needed.

![Setup: RM-IP500 controllers and cameras on the network](docs/setup.png)

| Camera table | Update Mode | Bridge |
|---|---|---|
| ![Camera table](docs/camera-table.png) | ![Update Mode](docs/update-mode.png) | ![Bridge](docs/bridge.png) |

*Screenshots made with the test tools in `tools/`, so the addresses are test addresses.*

## Download

Get the DMG from [Releases](https://github.com/hansdijkmannl/ForgePTZ-RM-IP/releases),
open it and drag the app to Applications. It is signed and notarized by Apple.
Needs macOS 14 or later.

The first time the app runs, macOS asks whether it may find devices on your
local network. Allow it: both Setup and the switcher connection need it.

## Support

ForgePTZ RM-IP is free. If it saves you a trip to a Windows PC or a long
evening of cabling, a gift keeps it going:

[![Buy Me a Coffee](https://img.shields.io/badge/Buy%20Me%20a%20Coffee-support-F9A821?logo=buymeacoffee&logoColor=black)](https://buymeacoffee.com/hansdijkmannl)

The app has the same link under **Support** in its header and in the Help menu.

> Not affiliated with Sony, Blackmagic Design, StudioCoast or Ross Video. RM-IP500, ATEM, vMix, Carbonite and the other
> product names belong to their owners.

## Setup

**Search** sends Sony's network inquiry (UDP 52380) to every broadcast address
of the Mac, and to every address in the Mac's own subnets (up to a /22),
because the RM-IP500 only answers an inquiry sent straight to it. Every device
that answers is listed with name, IP, mask, gateway, MAC, model and software
version.

Settings can only be uploaded while a device accepts them. On an RM-IP500,
turn on **Maintenance › Update Mode** on the panel, then press **Check Again**.
Until then the app shows the panel as *Locked* and says so in an amber bar.
The controller leaves Update Mode after every accepted network change, so turn
it on again before the next one. Every change is shown for confirmation before
it is uploaded. The device answers ACK or NAK.

The **Camera Table** lists the ten groups of ten buttons. Pick a camera found
on the network for each button and upload the changes (Update Mode needed
here too). The table's messages use the same UDP 52380 framing. They were
worked out by watching the network traffic between a controller and Sony's
setup tool, and have been tested against the mock in `tools/`.

**Export CSV** saves the device list.

## Bridge

The second tab follows the panel: whichever camera the operator selects on the
RM-IP500 is put on an output of your switcher.

### How it works

The RM-IP500 talks to its cameras with VISCA over IP (UDP port 52381). It
sends a steady stream of commands to the camera it has selected, and only an
occasional poll to the others. The app listens to that traffic with
`tcpdump`, picks the busiest camera per panel, and waits until the selection
has held for 0.8 s before it acts. It never sends anything to the panel or the
cameras.

The selected camera's IP address is looked up in the **Cameras → inputs**
table, and the app puts that input on the chosen destination. It sends once per
change of selection, input, destination or connection, so a source you switch
by hand on the switcher stays put until the panel selects another camera.

### Destinations

| Destination | Connection | What the app sends | Status |
|---|---|---|---|
| **ATEM** | the switcher's own UDP protocol, port 9910 | "set AUX source" to the chosen AUX | tested |
| **vMix** | vMix Web API, `http://<vmix>:8088/api/` | `PreviewInput`, or `SetOutput2`/`3`/`4` with `Value=Input` | beta |
| **Ross Carbonite** | RossTalk, TCP port 7788 | `XPT AUX:<aux>:IN:<input>` | beta |

Each sends nothing else. The ATEM and vMix report their input names, which the
camera table then shows. RossTalk has no documented way to ask the Carbonite
anything, so for a Carbonite the app can only send: set the input numbers
yourself (1 = input 1).

The vMix and Carbonite destinations have only been tested against the mocks in
`tools/`. If you use one with a real vMix or Carbonite, please say in an issue
whether it works.

### Camera tally (beta)

With **Camera tally** on, each camera's own tally lamp follows the switcher:
red when its input is on program, green on preview. The input is the one in
the **Cameras → inputs** table; the app shows the same lamp in that table, and
PGM or PVW next to the selected camera.

- Program and preview come from the ATEM (tally by source) or from vMix's TCP
  API (port 8099, `SUBSCRIBE TALLY`). RossTalk can't report them, so a
  Carbonite can't drive the lamps.
- The lamps are set over VISCA over IP (UDP 52381), no camera password
  needed: red `8x 01 7E 01 0A 00 0p FF`, green `8x 01 7E 04 1A 00 0p FF`
  (p = 2 on, 3 off). A camera turns a lamp off after 15 s without "on", so lit
  lamps are sent again every 10 s. Turning Camera tally off, or quitting, puts
  out what the app lit.
- In each camera, set **Tally Control** to **External** (FR7: Technical ›
  Tally › Tally Control), and make sure VISCA over IP is on.
- The app's own VISCA goes out from one fixed port and is left out of the
  RM-IP500 selection.

Not yet tested on real cameras: please say in an issue whether it works on
yours.

### Wiring

A Mac normally doesn't see traffic between two other devices, so the panel's
traffic has to pass through it. Choose one of two setups in the app:

**1. Mac as a bridge (two spare USB-Ethernet adapters)**

```
RM-IP500 ── adapter A ─┐
                       Mac (bridge) ── adapter B ── switch ── cameras, ATEM
Mac's own network ─────────────────────────────────┘
```

Choose both adapters and press **Create Bridge**. macOS asks for an
administrator password: the bridge is made with `ifconfig` (named `bridge7`,
so a Thunderbolt Bridge is left alone). While bridged, the panel only reaches
its cameras through the Mac. If the Mac sleeps or restarts, the panel loses
them. The bridge doesn't survive a restart; create it again in the app.

**2. Switch port mirror**

```
RM-IP500 ── switch port 1 (mirrored) ── switch ── cameras, ATEM
                                          └── port 3 → Mac
```

On a managed switch, mirror the RM-IP500's port (ingress and egress) to the
port the Mac is on, and choose that Mac port in the app. Nothing else in the
wiring changes.

### One-time step: let the app capture packets

Only the Bridge needs this; Setup works without it. `tcpdump` needs read
access to `/dev/bpf*`. Without it the app shows an error
and doesn't listen. Do one of these once, then log out and in again:

- Install Wireshark and its **ChmodBPF** package (Wireshark's installer offers
  it). It creates the `access_bpf` group and adds you to it at every boot.
- Or add yourself to an existing `access_bpf` group:

  ```bash
  sudo dseditgroup -o edit -a "$USER" -t user access_bpf
  ```

## Build

Needs macOS 14 or later, Xcode, and [XcodeGen](https://github.com/yonaskolb/XcodeGen)
(`brew install xcodegen`).

```bash
./build.sh
```

This generates the Xcode project, builds a Release version and installs it
as `~/Applications/ForgePTZ RM-IP.app`.

The app is signed ad hoc by default. Then macOS may ask for the Local Network
permission again after every rebuild. To sign with your own Developer ID
instead, create a file `local.env` (it is git-ignored) with:

```bash
TEAM_ID=ABCDE12345
```

`tools/make_dmg.sh` makes a signed, notarized DMG in `dist/`. It needs
`TEAM_ID` and `NOTARY_PROFILE` in `local.env`; the script explains how to make
the notarization profile.

On an exFAT or network volume, macOS writes `._*` files next to every file,
and those break the build. `build.sh` deletes them first, and keeps build
products on the internal disk.

## Testing without hardware

Everything runs on this Mac. Nothing is sent to real devices.

```bash
python3 tools/mock_rmip.py      # Setup: fake RM-IP500 and two cameras (--locked: Update Mode off)
python3 tools/mock_panel.py     # Bridge: fake RM-IP500 traffic on the loopback interface
python3 tools/mock_atem.py      # Bridge: fake ATEM on 127.0.0.1:9910 (--cycle 4: cuts every 4 s)
python3 tools/mock_vmix.py      # Bridge: fake vMix on 127.0.0.1:8088 and TCP 8099 (--cycle 4)
python3 tools/mock_carbonite.py # Bridge: fake Ross Carbonite (RossTalk) on 127.0.0.1:7788
python3 tools/mock_camera.py    # Tally: fake cameras on 127.0.0.11-14 that print their lamps
```

`mock_camera.py` needs the extra loopback addresses on macOS
(`sudo ifconfig lo0 alias 127.0.0.11`, and so on); on Windows they just work.
Without it, `tcpdump -i lo0 -x udp dst port 52381` shows the tally commands too.

The fake panel sends to 127.0.0.11–14 over the loopback interface `lo0`.
The app only offers `lo0` as an adapter after this, with the app closed:

```bash
defaults write io.github.hansdijkmannl.forgeptz-rmip rm.showLoopback -bool true
```

Then choose **Switch port mirror**, pick *Loopback · testing (lo0)*, press
**Listen**, pick a destination, set its address to `127.0.0.1` and give the
cameras 127.0.0.11–14 an input. Each mock prints every change it receives.

## Files

| Path | What |
|---|---|
| `Sources/Net/NetworkSetting.swift`, `Sources/Model/DeviceFinder.swift` | Setup: Sony network setting protocol (UDP 52380) |
| `Sources/Model/CameraTable.swift` | Setup: RM-IP500 camera table |
| `Sources/Model/RMSelection.swift` | Bridge: listening with `tcpdump`, bridge and mirror setup, selection detection |
| `Sources/Net/ATEMSwitcher.swift` | Bridge: minimal ATEM client (input names, AUX sources, set AUX) |
| `Sources/Net/VMixClient.swift` | Bridge: vMix Web API client (input names, preview, set preview or output) |
| `Sources/Net/RossTalkClient.swift` | Bridge: RossTalk client for a Ross Carbonite (set aux) |
| `Sources/Net/ViscaTally.swift` | Bridge: the cameras' tally lamps over VISCA |
| `Sources/Model/AppModel.swift` | Bridge: selection → camera table → destination |
| `tools/` | mock panel, ATEM, vMix, Carbonite, cameras and RM-IP500 for testing; `make_icon.sh` draws the app icon |

## License

MIT, see [LICENSE](LICENSE). © 2026 HansDijkman.nl / ForgePTZ.com
