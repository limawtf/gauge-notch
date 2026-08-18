import SwiftUI

struct ProviderIcon: View {
    let provider: AIProviderID
    var color: Color
    var size: CGFloat = 14

    var body: some View {
        ZStack {
            switch provider {
            case .claude:
                ClaudeMark().fill(color)
            case .codex:
                CodexMark().stroke(color, style: StrokeStyle(lineWidth: max(1.15, size * 0.105), lineCap: .round, lineJoin: .round))
            case .gemini:
                GeminiMark().fill(color)
            }
        }
        .frame(width: size, height: size)
        .accessibilityLabel(provider.displayName)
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

struct GeminiMark: Shape {
    func path(in rect: CGRect) -> Path {
        let c = CGPoint(x: rect.midX, y: rect.midY)
        var path = Path()
        path.move(to: CGPoint(x: c.x, y: rect.minY))
        path.addCurve(to: CGPoint(x: rect.maxX, y: c.y), control1: CGPoint(x: c.x + rect.width * 0.05, y: c.y - rect.height * 0.12), control2: CGPoint(x: c.x + rect.width * 0.12, y: c.y - rect.height * 0.05))
        path.addCurve(to: CGPoint(x: c.x, y: rect.maxY), control1: CGPoint(x: c.x + rect.width * 0.12, y: c.y + rect.height * 0.05), control2: CGPoint(x: c.x + rect.width * 0.05, y: c.y + rect.height * 0.12))
        path.addCurve(to: CGPoint(x: rect.minX, y: c.y), control1: CGPoint(x: c.x - rect.width * 0.05, y: c.y + rect.height * 0.12), control2: CGPoint(x: c.x - rect.width * 0.12, y: c.y + rect.height * 0.05))
        path.addCurve(to: CGPoint(x: c.x, y: rect.minY), control1: CGPoint(x: c.x - rect.width * 0.12, y: c.y - rect.height * 0.05), control2: CGPoint(x: c.x - rect.width * 0.05, y: c.y - rect.height * 0.12))
        path.closeSubpath()
        return path
    }
}
