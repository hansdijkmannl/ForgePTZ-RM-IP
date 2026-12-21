import SwiftUI

/// Simple drawing of the cabling, with live link lights on the Mac's ports.
struct WiringDiagram: View {
    let rm: RMSelection

    private struct Box {
        let title: String
        let detail: String
        let rect: CGRect
        var highlight = false
    }

    /// One cable: from, to, label, and whether its link is up (nil = not ours to know).
    private struct Cable {
        let from: CGPoint
        let to: CGPoint
        let label: String
        let link: Bool?
        var labelOffset = CGSize(width: 0, height: -9)
    }

    var body: some View {
        // Drawn on a 640 × 230 grid, scaled to the space there is.
        GeometryReader { geometry in
            let scale = min(geometry.size.width / 640, geometry.size.height / 230)
            let (boxes, cables) = layout
            ZStack(alignment: .topLeading) {
                Canvas { context, _ in
                    for cable in cables {
                        var path = Path()
                        let a = cable.from, b = cable.to
                        path.move(to: a)
                        if a.y == b.y || a.x == b.x {
                            path.addLine(to: b)
                        } else {
                            // Right-angled run, like a cable along a desk.
                            let mid = CGPoint(x: b.x, y: a.y)
                            path.addLine(to: mid)
                            path.addLine(to: b)
                        }
                        let color: Color = cable.link == false ? Theme.dim : cable.link == true ? Theme.online : Theme.label
                        context.stroke(path, with: .color(color),
                                       style: StrokeStyle(lineWidth: 2.5, lineCap: .round, lineJoin: .round,
                                                          dash: cable.link == false ? [5, 4] : []))
                        context.fill(Path(ellipseIn: CGRect(x: a.x - 3.5, y: a.y - 3.5, width: 7, height: 7)), with: .color(color))
                        context.fill(Path(ellipseIn: CGRect(x: b.x - 3.5, y: b.y - 3.5, width: 7, height: 7)), with: .color(color))
                    }
                }
                ForEach(Array(cables.enumerated()), id: \.offset) { _, cable in
                    Text(cable.label)
                        .font(Theme.labelFont(8.5))
                        .foregroundStyle(cable.link == true ? Theme.online : Theme.label)
                        .fixedSize()
                        .position(x: (cable.from.x + cable.to.x) / 2 + cable.labelOffset.width,
                                  y: cable.from.y + cable.labelOffset.height)
                }
                ForEach(Array(boxes.enumerated()), id: \.offset) { _, box in
                    VStack(spacing: 2) {
                        Text(box.title).font(Theme.labelFont(10.5)).foregroundStyle(box.highlight ? Color.black : Theme.value)
                        Text(box.detail).font(.system(size: 9)).foregroundStyle(box.highlight ? Color.black.opacity(0.7) : Theme.label)
                            .multilineTextAlignment(.center)
                    }
                    .frame(width: box.rect.width, height: box.rect.height)
                    .background(box.highlight ? Theme.accent : Theme.tile, in: RoundedRectangle(cornerRadius: 4))
                    .overlay(RoundedRectangle(cornerRadius: 4).strokeBorder(box.highlight ? Color.clear : Theme.border))
                    .position(x: box.rect.midX, y: box.rect.midY)
                }
            }
            .frame(width: 640, height: 230)
            .scaleEffect(scale, anchor: .topLeading)
            .frame(width: 640 * scale, height: 230 * scale)
            .frame(maxWidth: .infinity)
        }
    }

    private func active(_ device: String) -> Bool? {
        guard !device.isEmpty else { return false }
        return rm.interface(device)?.active ?? false
    }

    private func name(_ device: String, _ fallback: String) -> String { device.isEmpty ? fallback : device }

    private var layout: ([Box], [Cable]) {
        let panel = CGRect(x: 6, y: 60, width: 100, height: 54)
        let switchBox = CGRect(x: 442, y: 50, width: 86, height: 120)
        let cameras = CGRect(x: 562, y: 20, width: 72, height: 82)
        let atem = CGRect(x: 562, y: 128, width: 72, height: 42)

        if rm.tap == .bridge {
            let mac = CGRect(x: 200, y: 40, width: 120, height: 150)
            let boxes = [
                Box(title: "RM-IP500", detail: "camera panel", rect: panel),
                Box(title: "THIS MAC", detail: "\(AppInfo.name)\nbridge \(rm.bridgeActive ? "on" : "off")", rect: mac, highlight: rm.bridgeActive),
                Box(title: "SWITCH", detail: "network", rect: switchBox),
                Box(title: "CAMERAS", detail: "VISCA over IP", rect: cameras),
                Box(title: "SWITCHER", detail: "ATEM · vMix · Ross", rect: atem),
            ]
            let cables = [
                Cable(from: CGPoint(x: panel.maxX, y: 87), to: CGPoint(x: mac.minX, y: 87),
                      label: "adapter A · \(name(rm.panelSide, "spare"))", link: active(rm.panelSide)),
                Cable(from: CGPoint(x: mac.maxX, y: 87), to: CGPoint(x: switchBox.minX, y: 87),
                      label: "adapter B · \(name(rm.networkSide, "spare"))", link: active(rm.networkSide)),
                Cable(from: CGPoint(x: mac.maxX, y: 150), to: CGPoint(x: switchBox.minX, y: 150),
                      label: "Mac's own LAN, as now", link: nil, labelOffset: CGSize(width: 0, height: 10)),
                Cable(from: CGPoint(x: switchBox.maxX, y: 70), to: CGPoint(x: cameras.minX, y: 70),
                      label: "", link: nil),
                Cable(from: CGPoint(x: switchBox.maxX, y: 150), to: CGPoint(x: atem.minX, y: 150),
                      label: "", link: nil),
            ]
            return (boxes, cables)
        } else {
            let mac = CGRect(x: 200, y: 160, width: 120, height: 56)
            let boxes = [
                Box(title: "RM-IP500", detail: "camera panel", rect: panel),
                Box(title: "SWITCH", detail: "mirror: RM port\n→ Mac port", rect: switchBox),
                Box(title: "THIS MAC", detail: AppInfo.name, rect: mac, highlight: active(rm.panelSide) == true),
                Box(title: "CAMERAS", detail: "VISCA over IP", rect: cameras),
                Box(title: "SWITCHER", detail: "ATEM · vMix · Ross", rect: atem),
            ]
            let cables = [
                Cable(from: CGPoint(x: panel.maxX, y: 87), to: CGPoint(x: switchBox.minX, y: 87),
                      label: "RM port (mirrored)", link: nil),
                Cable(from: CGPoint(x: mac.maxX, y: mac.midY), to: CGPoint(x: switchBox.midX, y: switchBox.maxY),
                      label: "Mac port · \(name(rm.panelSide, "?"))", link: active(rm.panelSide),
                      labelOffset: CGSize(width: -40, height: -9)),
                Cable(from: CGPoint(x: switchBox.maxX, y: 70), to: CGPoint(x: cameras.minX, y: 70),
                      label: "", link: nil),
                Cable(from: CGPoint(x: switchBox.maxX, y: 150), to: CGPoint(x: atem.minX, y: 150),
                      label: "", link: nil),
            ]
            return (boxes, cables)
        }
    }
}
