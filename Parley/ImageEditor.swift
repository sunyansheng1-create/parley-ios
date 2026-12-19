import SwiftUI
import UIKit

struct EditTarget: Identifiable {
    let id = UUID()
    let image: UIImage
}

extension ImageCompressor {
    /// Re-draw at (at most) maxSide pixels on the long edge; also bakes in EXIF orientation.
    static func downscaled(_ img: UIImage, maxSide: CGFloat = 2000) -> UIImage {
        let px = CGSize(width: img.size.width * img.scale, height: img.size.height * img.scale)
        let r = min(1, maxSide / max(px.width, px.height))
        let target = CGSize(width: (px.width * r).rounded(), height: (px.height * r).rounded())
        let fmt = UIGraphicsImageRendererFormat.default()
        fmt.scale = 1
        return UIGraphicsImageRenderer(size: target, format: fmt).image { _ in
            img.draw(in: CGRect(origin: .zero, size: target))
        }
    }
}

/// Quick edit before sending: draw with a finger, add text labels (drag to move), undo.
struct ImageEditorView: View {
    let image: UIImage
    var onSend: (UIImage) -> Void
    @Environment(\.dismiss) private var dismiss

    struct Stroke { var points: [CGPoint]; var color: Color; var width: CGFloat }   // all normalised 0...1
    struct TextTag: Identifiable { let id = UUID(); var text: String; var pos: CGPoint; var color: Color }

    private static let palette: [Color] = [.red, .yellow, .green, .blue, .white, .black]
    private static let penWidth: CGFloat = 0.008
    private static let textScale: CGFloat = 0.06

    @State private var strokes: [Stroke] = []
    @State private var current: Stroke?
    @State private var labels: [TextTag] = []
    @State private var drawing = true
    @State private var color: Color = .red
    @State private var askText = false
    @State private var newText = ""
    @State private var history: [Bool] = []        // true = stroke, false = label (for undo order)

    var body: some View {
        VStack(spacing: 0) {
            HStack {
                Button("取消") { dismiss() }
                Spacer()
                Button { undo() } label: { Image(systemName: "arrow.uturn.backward") }
                    .disabled(history.isEmpty)
            }
            .padding(.horizontal, 16).padding(.vertical, 10)

            GeometryReader { geo in
                let fit = Self.fitted(image.size, in: geo.size)
                ZStack(alignment: .topLeading) {
                    Image(uiImage: image).resizable().frame(width: fit.width, height: fit.height)
                    Canvas { ctx, size in
                        for s in strokes + (current.map { [$0] } ?? []) {
                            var p = Path()
                            for (i, pt) in s.points.enumerated() {
                                let q = CGPoint(x: pt.x * size.width, y: pt.y * size.height)
                                if i == 0 { p.move(to: q); if s.points.count == 1 { p.addLine(to: q) } } else { p.addLine(to: q) }
                            }
                            ctx.stroke(p, with: .color(s.color),
                                       style: StrokeStyle(lineWidth: s.width * size.width, lineCap: .round, lineJoin: .round))
                        }
                    }
                    .frame(width: fit.width, height: fit.height)
                    .allowsHitTesting(false)
                    ForEach($labels) { $l in
                        Text(l.text)
                            .font(.system(size: fit.width * Self.textScale, weight: .bold))
                            .foregroundColor(l.color)
                            .shadow(color: .black.opacity(0.6), radius: 2)
                            .position(x: l.pos.x * fit.width, y: l.pos.y * fit.height)
                            .gesture(DragGesture(coordinateSpace: .named("img")).onChanged { v in
                                l.pos = CGPoint(x: min(1, max(0, v.location.x / fit.width)),
                                                y: min(1, max(0, v.location.y / fit.height)))
                            })
                    }
                    if drawing {
                        Color.clear.contentShape(Rectangle())
                            .frame(width: fit.width, height: fit.height)
                            .gesture(DragGesture(minimumDistance: 0, coordinateSpace: .named("img"))
                                .onChanged { v in
                                    let pt = CGPoint(x: min(1, max(0, v.location.x / fit.width)),
                                                     y: min(1, max(0, v.location.y / fit.height)))
                                    if current == nil { current = Stroke(points: [pt], color: color, width: Self.penWidth) }
                                    else { current?.points.append(pt) }
                                }
                                .onEnded { _ in
                                    if let c = current { strokes.append(c); history.append(true) }
                                    current = nil
                                })
                    }
                }
                .coordinateSpace(name: "img")
                .frame(width: fit.width, height: fit.height)
                .clipped()
                .position(x: geo.size.width / 2, y: geo.size.height / 2)
            }

            VStack(spacing: 12) {
                HStack(spacing: 14) {
                    ForEach(Array(Self.palette.enumerated()), id: \.offset) { _, c in
                        Circle().fill(c).frame(width: 28, height: 28)
                            .overlay(Circle().stroke(Color.white, lineWidth: color == c ? 3 : 1))
                            .onTapGesture { color = c }
                    }
                }
                HStack {
                    Button { drawing = true } label: {
                        Label("涂画", systemImage: "pencil.tip").padding(.horizontal, 10).padding(.vertical, 6)
                            .background(drawing ? Color.accentColor.opacity(0.35) : .clear, in: Capsule())
                    }
                    Button { newText = ""; askText = true } label: {
                        Label("文字", systemImage: "textformat").padding(.horizontal, 10).padding(.vertical, 6)
                    }
                    Spacer()
                    Button { onSend(render()); dismiss() } label: {
                        Text("发送").bold().padding(.horizontal, 22).padding(.vertical, 8)
                            .background(Color.accentColor, in: Capsule()).foregroundStyle(.white)
                    }
                }
            }
            .padding(.horizontal, 16).padding(.vertical, 12)
        }
        .foregroundStyle(.white)
        .background(Color.black.ignoresSafeArea())
        .preferredColorScheme(.dark)
        .alert("添加文字", isPresented: $askText) {
            TextField("输入文字", text: $newText)
            Button("取消", role: .cancel) {}
            Button("添加") {
                let t = newText.trimmingCharacters(in: .whitespacesAndNewlines)
                if !t.isEmpty {
                    labels.append(TextTag(text: t, pos: CGPoint(x: 0.5, y: 0.5), color: color))
                    history.append(false)
                    drawing = false          // so the new text can be dragged right away
                }
            }
        }
    }

    private func undo() {
        guard let last = history.popLast() else { return }
        if last { _ = strokes.popLast() } else { _ = labels.popLast() }
    }

    private static func fitted(_ img: CGSize, in box: CGSize) -> CGSize {
        guard img.width > 0, img.height > 0, box.width > 0, box.height > 0 else { return .zero }
        let r = min(box.width / img.width, box.height / img.height)
        return CGSize(width: img.width * r, height: img.height * r)
    }

    private func render() -> UIImage {
        let size = CGSize(width: image.size.width * image.scale, height: image.size.height * image.scale)
        let fmt = UIGraphicsImageRendererFormat.default()
        fmt.scale = 1
        return UIGraphicsImageRenderer(size: size, format: fmt).image { ctx in
            image.draw(in: CGRect(origin: .zero, size: size))
            let cg = ctx.cgContext
            for s in strokes where !s.points.isEmpty {
                cg.setStrokeColor(UIColor(s.color).cgColor)
                cg.setLineWidth(s.width * size.width)
                cg.setLineCap(.round)
                cg.setLineJoin(.round)
                let pts = s.points.map { CGPoint(x: $0.x * size.width, y: $0.y * size.height) }
                cg.move(to: pts[0])
                if pts.count == 1 { cg.addLine(to: pts[0]) }
                for p in pts.dropFirst() { cg.addLine(to: p) }
                cg.strokePath()
            }
            for l in labels {
                let shadow = NSShadow()
                shadow.shadowColor = UIColor.black.withAlphaComponent(0.6)
                shadow.shadowBlurRadius = size.width * 0.004
                shadow.shadowOffset = .zero
                let attrs: [NSAttributedString.Key: Any] = [
                    .font: UIFont.boldSystemFont(ofSize: size.width * Self.textScale),
                    .foregroundColor: UIColor(l.color),
                    .shadow: shadow,
                ]
                let str = NSAttributedString(string: l.text, attributes: attrs)
                let sz = str.size()
                str.draw(at: CGPoint(x: l.pos.x * size.width - sz.width / 2, y: l.pos.y * size.height - sz.height / 2))
            }
        }
    }
}
