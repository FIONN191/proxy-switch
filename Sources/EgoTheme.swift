import SwiftUI

extension Color {
    init(hex: UInt32, alpha: Double = 1.0) {
        let r = Double((hex >> 16) & 0xFF) / 255.0
        let g = Double((hex >> 8) & 0xFF) / 255.0
        let b = Double(hex & 0xFF) / 255.0
        self.init(.sRGB, red: r, green: g, blue: b, opacity: alpha)
    }
}

enum EgoTheme {
    // Page & surface palette from https://lite.ego.app/
    static let pageBg = Color(hex: 0xE5E5E5)
    static let surface1 = Color(hex: 0xFFFFFF)
    static let surface2 = Color(hex: 0xF7F7F7)
    static let surface3 = Color(hex: 0xF5F5F5)
    static let surface4 = Color(hex: 0xEDEDED)
    static let surfaceCardAlpha = Color.white.opacity(0.75)

    // Hairline borders
    static let hairline = Color.black.opacity(0.08)
    static let hairlineStrong = Color.black.opacity(0.12)

    // Typography inks
    static let text0 = Color.black
    static let text1 = Color.black.opacity(0.90)
    static let text2 = Color.black.opacity(0.70)
    static let text3 = Color.black.opacity(0.48)
    static let text4 = Color.black.opacity(0.28)

    // Blue ramp from lite.ego.app
    static let blue0 = Color(hex: 0xF7FAFF)
    static let blue1 = Color(hex: 0xCFE2FF)
    static let blue3 = Color(hex: 0x7EB3FE)
    static let blue5 = Color(hex: 0x0880F7)
    static let blue6 = Color(hex: 0x1D6BD5)
    static let blue8 = Color(hex: 0x204493)
    static let blue9 = Color(hex: 0x1C3274)
    static let blue10 = Color(hex: 0x152256)
    static let activeTint = Color(hex: 0xE3ECFD)

    // Semantic statuses
    static let green = Color(hex: 0x33B467)
    static let greenDark = Color(hex: 0x289657)
    static let red = Color(hex: 0xEE4A3E)
    static let amber = Color(hex: 0xDCAF00)

    static let heroGradient = LinearGradient(
        stops: [
            .init(color: Color(hex: 0x152256), location: 0.0),
            .init(color: Color(hex: 0x1C3274), location: 0.45),
            .init(color: Color(hex: 0x204493), location: 0.78),
            .init(color: Color(hex: 0x0880F7), location: 1.0),
        ],
        startPoint: .topLeading,
        endPoint: .bottomTrailing
    )

    static let primaryCtaGradient = LinearGradient(
        stops: [
            .init(color: Color(hex: 0x152256), location: 0.0),
            .init(color: Color(hex: 0x152256), location: 0.58),
            .init(color: Color(hex: 0x0880F7), location: 0.98),
        ],
        startPoint: .leading,
        endPoint: .trailing
    )

    static func cardShape(_ radius: CGFloat = 10) -> RoundedRectangle {
        RoundedRectangle(cornerRadius: radius, style: .continuous)
    }

    static func verdictColor(_ verdict: SwitchVerdict) -> Color {
        switch verdict {
        case .claudeSafe: return green
        case .generalProtected: return blue5
        case .generalUnprotected: return amber
        case .directClean: return text3
        case .conflict, .attention: return red
        }
    }
}

struct EgoPrimaryPillButtonStyle: ButtonStyle {
    var compact: Bool = false

    func makeBody(configuration: Configuration) -> some View {
        EgoPrimaryPillLabel(configuration: configuration, compact: compact)
    }

    private struct EgoPrimaryPillLabel: View {
        let configuration: Configuration
        let compact: Bool
        @State private var isHovered = false

        var body: some View {
            configuration.label
                .font(.system(size: compact ? 11.5 : 12.5, weight: .medium))
                .fontWidth(.expanded)
                .foregroundColor(EgoTheme.blue1)
                .padding(.horizontal, compact ? 11 : 14)
                .padding(.vertical, compact ? 5.5 : 7)
                .background(
                    Capsule(style: .circular)
                        .fill(EgoTheme.primaryCtaGradient)
                )
                .overlay(
                    Capsule(style: .circular)
                        .strokeBorder(
                            isHovered ? Color.white.opacity(0.55) : Color.black.opacity(0.12),
                            lineWidth: isHovered ? 1 : 0.5
                        )
                )
                .clipShape(Capsule(style: .circular))
                .shadow(color: isHovered ? EgoTheme.blue5.opacity(0.42) : .clear, radius: 8, y: 1)
                .scaleEffect(configuration.isPressed ? 0.97 : 1.0)
                .animation(.easeOut(duration: 0.16), value: isHovered)
                .onHover { isHovered = $0 }
        }
    }
}

struct EgoOutlinePillButtonStyle: ButtonStyle {
    var compact: Bool = false
    var danger: Bool = false

    func makeBody(configuration: Configuration) -> some View {
        EgoOutlinePillLabel(configuration: configuration, compact: compact, danger: danger)
    }

    private struct EgoOutlinePillLabel: View {
        let configuration: Configuration
        let compact: Bool
        let danger: Bool
        @State private var isHovered = false

        var body: some View {
            let stroke = danger ? EgoTheme.red : EgoTheme.blue8
            configuration.label
                .font(.system(size: compact ? 11.5 : 12.5, weight: .medium))
                .fontWidth(.expanded)
                .foregroundColor(stroke)
                .padding(.horizontal, compact ? 11 : 13)
                .padding(.vertical, compact ? 5 : 6.5)
                .background(
                    Capsule(style: .circular)
                        .fill(isHovered ? stroke.opacity(0.08) : Color.clear)
                )
                .overlay(
                    Capsule(style: .circular)
                        .strokeBorder(stroke, lineWidth: 1)
                )
                .clipShape(Capsule(style: .circular))
                .scaleEffect(configuration.isPressed ? 0.97 : 1.0)
                .animation(.easeOut(duration: 0.15), value: isHovered)
                .onHover { isHovered = $0 }
        }
    }
}

struct EgoHeroInvertedPillStyle: ButtonStyle {
    func makeBody(configuration: Configuration) -> some View {
        EgoHeroInvertedLabel(configuration: configuration)
    }

    private struct EgoHeroInvertedLabel: View {
        let configuration: Configuration
        @State private var isHovered = false

        var body: some View {
            configuration.label
                .font(.system(size: 12.5, weight: .medium))
                .fontWidth(.expanded)
                .foregroundColor(EgoTheme.blue8)
                .padding(.horizontal, 14)
                .padding(.vertical, 6.5)
                .background(
                    Capsule(style: .circular)
                        .fill(EgoTheme.blue0.opacity(isHovered ? 0.88 : 1.0))
                )
                .clipShape(Capsule(style: .circular))
                .scaleEffect(configuration.isPressed ? 0.97 : 1.0)
                .animation(.easeOut(duration: 0.15), value: isHovered)
                .onHover { isHovered = $0 }
        }
    }
}

struct EgoStatusChip: View {
    let text: String
    let color: Color
    var filled: Bool = false

    var body: some View {
        HStack(spacing: 5) {
            Circle()
                .fill(color)
                .frame(width: 6.5, height: 6.5)
            Text(text)
                .font(.system(size: 11, weight: .medium))
                .foregroundColor(filled ? .white : EgoTheme.text1)
        }
        .padding(.horizontal, 9)
        .padding(.vertical, 4)
        .background(
            Capsule(style: .circular)
                .fill(filled ? color.opacity(0.24) : color.opacity(0.10))
        )
        .overlay(
            Capsule(style: .circular)
                .strokeBorder(color.opacity(0.25), lineWidth: 0.5)
        )
        .clipShape(Capsule(style: .circular))
    }
}
