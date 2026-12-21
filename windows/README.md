# ForgePTZ RM-IP for Windows

The Windows version of [ForgePTZ RM-IP](../README.md): the same two pages, in
the same ForgePTZ look.

- **Setup** (main function): finds Sony RM-IP500 controllers and VISCA-over-IP
  cameras on the network, changes their name, IP address, subnet mask and
  gateway, and reads and edits the camera table (which camera sits on which
  button). The panel has to be in **Update Mode** (Maintenance › Update Mode)
  to accept anything; the app says so.
- **Bridge** (second function): sees which camera is selected on the RM-IP500
  and routes that camera's input to an **ATEM AUX**, to **vMix** (Preview or
  Output 2–4, beta) or to a **Ross Carbonite** aux bus (beta). It can also
  light the **cameras' own tally lamps** from the ATEM or vMix (beta): red on
  program, green on preview, shown in the app as well.

How both work, the protocols and the wiring are described in the main
[README](../README.md). This page covers what is different on Windows.

> **Beta.** Tested in a Windows 11 virtual machine against the mocks in
> `tools/`: Setup (search, network upload, camera table read and write), the
> Bridge (capture over the Npcap loopback adapter, routing to ATEM, vMix and
> Carbonite) and camera tally (lamps following ATEM and vMix cuts, off on
> quit). Not yet with a real RM-IP500, camera, ATEM, vMix or Carbonite on
> Windows.

Camera tally works as on the Mac: see *Camera tally* in the main
[README](../README.md). Set **Tally Control** to **External** in each camera.

## Install

1. Download `ForgePTZ-RM-IP-Windows-<version>.zip` from
   [Releases](https://github.com/hansdijkmannl/ForgePTZ-RM-IP/releases) and unzip it.
   It is one file, `ForgePTZ RM-IP.exe`: no installer, no .NET to install.
2. The exe is not code-signed, so Windows SmartScreen may say *"Windows protected
   your PC"* the first time. Choose **More info › Run anyway**.
3. The first time the app searches or connects, Windows Firewall asks whether it
   may use the network. Allow it on **private networks**: Setup needs the
   devices' broadcast answers to come in, the Bridge needs to reach your switcher.

Needs Windows 10 or 11, 64-bit (x64).

## One-time step for the Bridge: Npcap

Setup works without it. The Bridge reads the panel's traffic with
[Npcap](https://npcap.com), the packet capture driver Wireshark uses. Install
it once from [npcap.com](https://npcap.com/#download) with the default options.
Without it the Bridge says so and offers a **Get Npcap** button.

The app does not include Npcap. Npcap's free edition is free to install on up to
five computers, which is what its authors recommend for apps like this one
("ask your users to download and install Npcap themselves"). Using it on more
computers, or inside an organization beyond that, needs one of Npcap's own
licences: see the [Npcap licence](https://github.com/nmap/npcap/blob/master/LICENSE).

## Wiring on Windows

**Switch port mirror** (recommended): mirror the RM-IP500's switch port (in
and out) to the port this PC is on, and choose that adapter under *Mirror port*.

**PC as a bridge (two adapters)**: the app can't make the bridge itself on
Windows. Plug the RM-IP500 into adapter A and adapter B into the switch, open
**Network Connections** (the app has a button for it), select both adapters,
right-click and choose **Bridge Connections**. Then choose the *Network Bridge*
adapter in the app. While bridged, the panel only reaches its cameras through
this PC.

## Build

Needs the [.NET 10 SDK](https://dotnet.microsoft.com/download) on Windows,
macOS or Linux. From this folder:

```bash
dotnet publish ForgePTZRMIP/ForgePTZRMIP.csproj -c Release -r win-x64 -o publish
```

That makes `publish/ForgePTZ RM-IP.exe`, one self-contained file (about 50 MB).
`dotnet run --project ForgePTZRMIP` runs it on the machine you build on; on macOS
and Linux the UI and Setup work too, the Bridge uses libpcap there.

Made with [Avalonia](https://avaloniaui.net) (UI),
[SharpPcap](https://github.com/dotpcap/sharppcap) (capture) and
[CommunityToolkit.Mvvm](https://github.com/CommunityToolkit/dotnet).

## Testing without hardware

The Python mocks in `../tools/` run on Windows too. Install Python, or unzip the
"embeddable" Python from python.org, then:

```powershell
python ..\tools\mock_rmip.py        # Setup: fake RM-IP500 and two cameras
python ..\tools\mock_atem.py        # Bridge: fake ATEM on 127.0.0.1:9910
python ..\tools\mock_vmix.py        # Bridge: fake vMix on 127.0.0.1:8088
python ..\tools\mock_carbonite.py   # Bridge: fake Carbonite on 127.0.0.1:7788
python ..\tools\mock_panel.py       # Bridge: fake RM-IP500 traffic to 127.0.0.11–14
python ..\tools\mock_camera.py      # Tally: fake cameras on 127.0.0.11–14 that print their lamps
```

`mock_atem.py --cycle 4` and `mock_vmix.py --cycle 4` cut every 4 seconds, so
the tally lamps change.

`mock_panel.py` sends over the loopback interface. Install Npcap with **Support
loopback traffic** ticked, and let the app offer the loopback adapter: close the
app, set `"ShowLoopback": true` in `%APPDATA%\ForgePTZ RM-IP\settings.json`,
start it again and choose *Loopback · testing (Npcap)* under *Mirror port*.

Settings are kept in `%APPDATA%\ForgePTZ RM-IP\settings.json`.

## Files

| Path | What |
|---|---|
| `ForgePTZRMIP/Setup/` | Sony network setting protocol (UDP 52380), device search, camera table |
| `ForgePTZRMIP/Bridge/` | capture with Npcap, selection detection, camera → input table, routing |
| `ForgePTZRMIP/Net/` | ATEM, vMix and RossTalk clients |
| `ForgePTZRMIP/Views/`, `App.axaml` | the ForgePTZ look: tiles, section bars, amber accent |

MIT, see [LICENSE](../LICENSE). © 2026 HansDijkman.nl / ForgePTZ.com
