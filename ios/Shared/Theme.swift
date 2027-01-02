import SwiftUI

/// アイコンと同じ、アンバーと墨色
enum Theme {
    static let action = Color(uiColor: UIColor { traits in
        traits.userInterfaceStyle == .dark ? UIColor(red: 1, green: 0.75, blue: 0.28, alpha: 1)
                                           : UIColor(red: 0.53, green: 0.29, blue: 0.015, alpha: 1)
    })
    static let amber = Color(red: 0.98, green: 0.70, blue: 0.16)
    static let ink = Color(red: 0.086, green: 0.098, blue: 0.122)
}

/// 音量に合わせて伸び縮みする波形（アイコンと同じ 7 本）
struct Waveform: View {
    var level: Float
    var color: Color = Theme.ink
    private static let shape: [CGFloat] = [0.19, 0.48, 0.78, 1, 0.70, 0.37, 0.15]

    var body: some View {
        GeometryReader { g in
            HStack(spacing: g.size.width * 0.08) {
                ForEach(Self.shape.indices, id: \.self) { i in
                    Capsule().fill(color)
                        .frame(height: max(4, g.size.height * Self.shape[i] * (0.35 + 0.65 * CGFloat(min(1, level)))))
                }
            }
            .frame(width: g.size.width, height: g.size.height)
        }
        .animation(.easeOut(duration: 0.12), value: level)
        .accessibilityHidden(true)
    }
}
