import SwiftUI
import AppKit

struct ProviderIcon: View {
    let provider: AIProviderID
    var color: Color
    var size: CGFloat = 14

    var body: some View {
        icon
        .frame(width: size, height: size)
        .fixedSize(horizontal: true, vertical: true)
        .layoutPriority(2)
        .accessibilityLabel(provider.displayName)
    }

    @ViewBuilder
    private var icon: some View {
        if let image = ProviderIconLoader.image(for: provider) {
            Image(nsImage: image)
                .renderingMode(.template)
                .resizable()
                .aspectRatio(contentMode: .fit)
                .foregroundStyle(color)
        } else if provider == .claude {
            ClaudeMark().fill(color)
        } else if provider == .codex {
            CodexMark().stroke(color, style: StrokeStyle(lineWidth: max(1.15, size * 0.105), lineCap: .round, lineJoin: .round))
        } else if provider == .grok {
            GrokMark().stroke(color, style: StrokeStyle(lineWidth: max(1.2, size * 0.11), lineCap: .round, lineJoin: .round))
        } else if provider == .kimi {
            KimiMark().stroke(color, style: StrokeStyle(lineWidth: max(1.2, size * 0.11), lineCap: .round, lineJoin: .round))
        } else {
            GeminiMark().fill(color)
        }
    }
}

private enum ProviderIconLoader {
    static func image(for provider: AIProviderID) -> NSImage? {
        guard let url = Bundle.module.url(
            forResource: provider.rawValue,
            withExtension: "png",
            subdirectory: "ProviderIcons"
        ), let image = NSImage(contentsOf: url) else { return nil }
        image.isTemplate = true
        return image
    }
}

struct GrokMark: Shape {
    func path(in rect: CGRect) -> Path {
        var path = Path()
        let inset = min(rect.width, rect.height) * 0.12
        let circle = rect.insetBy(dx: inset, dy: inset)
        path.addEllipse(in: circle)
        path.move(to: CGPoint(x: circle.minX + circle.width * 0.18, y: circle.maxY - circle.height * 0.18))
        path.addLine(to: CGPoint(x: circle.maxX - circle.width * 0.18, y: circle.minY + circle.height * 0.18))
        return path
    }
}

struct CodexMark: Shape {
    func path(in rect: CGRect) -> Path {
        var path = Path()
        let center = CGPoint(x: rect.midX, y: rect.midY)
        let outer = min(rect.width, rect.height) * 0.43
        let inner = outer * 0.48
        for index in 0..<6 {
            let angle = CGFloat(index) * .pi / 3 - .pi / 2
            let next = angle + .pi / 3
            let a = CGPoint(x: center.x + cos(angle) * outer, y: center.y + sin(angle) * outer)
            let b = CGPoint(x: center.x + cos(next) * outer, y: center.y + sin(next) * outer)
            let control = CGPoint(x: center.x + cos(angle + .pi / 6) * inner, y: center.y + sin(angle + .pi / 6) * inner)
            path.move(to: a)
            path.addQuadCurve(to: b, control: control)
        }
        return path
    }
}

struct KimiMark: Shape {
    func path(in rect: CGRect) -> Path {
        var path = Path()
        let stem = rect.minX + rect.width * 0.2
        path.move(to: CGPoint(x: stem, y: rect.minY + rect.height * 0.08))
        path.addLine(to: CGPoint(x: stem, y: rect.maxY - rect.height * 0.08))
        path.move(to: CGPoint(x: rect.maxX - rect.width * 0.14, y: rect.minY + rect.height * 0.08))
        path.addLine(to: CGPoint(x: stem, y: rect.midY))
        path.addLine(to: CGPoint(x: rect.maxX - rect.width * 0.14, y: rect.maxY - rect.height * 0.08))
        return path
    }
}

struct GeminiMark: Shape {
    func path(in rect: CGRect) -> Path {
        let c = CGPoint(x: rect.midX, y: rect.midY)
        var path = Path()
        path.move(to: CGPoint(x: c.x, y: rect.minY))
        path.addLine(to: CGPoint(x: rect.maxX, y: c.y))
        path.addLine(to: CGPoint(x: c.x, y: rect.maxY))
        path.addLine(to: CGPoint(x: rect.minX, y: c.y))
        path.closeSubpath()
        return path
    }
}
