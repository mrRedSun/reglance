import ChatCore
import SwiftUI

/// Renders a model's provider logo with a knocked-out corner badge for its model tier/variant.
/// Monochrome by design: inherits the caller's `.foregroundStyle`, so it adapts to light/dark
/// mode, Liquid Glass, and selected-row accent tinting without relying on colour alone.
struct ModelIconView: View {
    let icon: ModelIcon
    var size: CGFloat = 20

    private var badgeSymbol: String? {
        icon.provider == .other ? nil : Self.badgeSymbol(for: icon.variant)
    }

    var body: some View {
        let hasBadge = badgeSymbol != nil
        let markSize = hasBadge ? size * 0.775 : size * 0.8
        let badgeSize = size * 0.45
        let knockoutSize = size * 0.575

        ZStack {
            providerMark(size: markSize)
                .frame(width: markSize, height: markSize)
                .padding(hasBadge ? size * 0.025 : 0)
                .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: hasBadge ? .topLeading : .center)

            if hasBadge {
                // Punch a clean transparent halo through the provider mark behind the badge
                // so Liquid Glass shows through the gap instead of an opaque sticker.
                Circle()
                    .fill(.black)
                    .frame(width: knockoutSize, height: knockoutSize)
                    .frame(width: badgeSize, height: badgeSize)
                    .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .bottomTrailing)
                    .blendMode(.destinationOut)
            }
        }
        .compositingGroup()
        .overlay(alignment: .bottomTrailing) {
            if let badgeSymbol {
                Image(systemName: badgeSymbol)
                    .font(.system(size: badgeSize * 0.9, weight: .bold))
                    .frame(width: badgeSize, height: badgeSize)
            }
        }
        .frame(width: size, height: size)
        .accessibilityHidden(true)
    }

    @ViewBuilder
    private func providerMark(size markSize: CGFloat) -> some View {
        if icon.provider == .other {
            Image(systemName: "sparkles")
                .font(.system(size: markSize * 0.92, weight: .medium))
        } else {
            ProviderLogoShape(provider: icon.provider).fill()
        }
    }

    /// SF Symbol for each non-standard model variant; nil leaves the provider mark unbadged.
    static func badgeSymbol(for variant: ModelIcon.Variant) -> String? {
        switch variant {
        case .standard: nil
        case .fast: "bolt.fill"
        case .pro: "crown.fill"
        case .reasoning: "lightbulb.fill"
        case .coding: "terminal.fill"
        case .creative: "book.closed.fill"
        case .neon: "sun.max.fill"
        case .carbon: "hexagon.fill"
        case .hydrogen: "circle.inset.filled"
        case .orchestrator: "square.grid.2x2.fill"
        }
    }
}

/// Vector paths for each provider's logo in a 24×24 viewBox, scaled to fit `rect`.
///
/// Sources (all CC0, from https://github.com/simple-icons/simple-icons):
/// - `.anthropic`: `icons/claude.svg` (develop) — Claude starburst mark
/// - `.openAI`: `icons/openai.svg` (v13.21.0) — OpenAI blossom mark
/// - `.googleGemini`: `icons/googlegemini.svg` (develop) — Google Gemini star mark
/// - `.zai`: `icons/zdotai.svg` (develop) — Z.ai geometric Z mark
nonisolated struct ProviderLogoShape: Shape {
    let provider: ModelIcon.Provider

    func path(in rect: CGRect) -> Path {
        let ops: [PathOp] = switch provider {
        case .anthropic: Self.claude
        case .openAI: Self.openAI
        case .googleGemini: Self.googleGemini
        case .zai: Self.zai
        case .other: []
        }
        let scale = min(rect.width, rect.height) / 24
        let dx = rect.midX - 12 * scale
        let dy = rect.midY - 12 * scale
        func point(_ x: CGFloat, _ y: CGFloat) -> CGPoint {
            CGPoint(x: dx + x * scale, y: dy + y * scale)
        }

        var path = Path()
        for op in ops {
            switch op {
            case let .m(x, y):
                path.move(to: point(x, y))
            case let .l(x, y):
                path.addLine(to: point(x, y))
            case let .q(cx, cy, x, y):
                path.addQuadCurve(to: point(x, y), control: point(cx, cy))
            case let .c(c1x, c1y, c2x, c2y, x, y):
                path.addCurve(to: point(x, y), control1: point(c1x, c1y), control2: point(c2x, c2y))
            case .z:
                path.closeSubpath()
            }
        }
        return path
    }

    private enum PathOp: Sendable {
        case m(CGFloat, CGFloat)
        case l(CGFloat, CGFloat)
        case q(CGFloat, CGFloat, CGFloat, CGFloat)
        case c(CGFloat, CGFloat, CGFloat, CGFloat, CGFloat, CGFloat)
        case z
    }

    // Simple Icons (develop) icons/claude.svg — 24×24
    private static let claude: [PathOp] = [
        .m(4.714, 15.956), .l(9.432, 13.308), .l(9.511, 13.078), .l(9.432, 12.95), .l(9.201, 12.95),
        .l(8.412, 12.902), .l(5.716, 12.829), .l(3.379, 12.732), .l(1.114, 12.61), .l(0.543, 12.489),
        .l(0.009, 11.785), .l(0.064, 11.432), .l(0.543, 11.111), .l(1.229, 11.171), .l(2.747, 11.275),
        .l(5.024, 11.432), .l(6.675, 11.53), .l(9.122, 11.785), .l(9.511, 11.785), .l(9.565, 11.627),
        .l(9.432, 11.53), .l(9.329, 11.432), .l(6.973, 9.836), .l(4.423, 8.148), .l(3.087, 7.176),
        .l(2.365, 6.684), .l(2.001, 6.223), .l(1.843, 5.215), .l(2.498, 4.493), .l(3.379, 4.553),
        .l(3.603, 4.614), .l(4.496, 5.3), .l(6.402, 6.776), .l(8.892, 8.609), .l(9.256, 8.913),
        .l(9.402, 8.809), .l(9.42, 8.737), .l(9.256, 8.463), .l(7.902, 6.017), .l(6.457, 3.527),
        .l(5.813, 2.495), .l(5.643, 1.876), .c(5.583, 1.621, 5.54, 1.409, 5.54, 1.147), .l(6.287, 0.134),
        .l(6.7, 0), .l(7.695, 0.134), .l(8.114, 0.498), .l(8.734, 1.913), .l(9.735, 4.141), .l(11.29, 7.17),
        .l(11.745, 8.069), .l(11.988, 8.901), .l(12.079, 9.156), .l(12.237, 9.156), .l(12.237, 9.01),
        .l(12.364, 7.304), .l(12.601, 5.209), .l(12.832, 2.514), .l(12.911, 1.755), .l(13.287, 0.844),
        .l(14.034, 0.352), .l(14.617, 0.631), .l(15.096, 1.317), .l(15.03, 1.761), .l(14.744, 3.612),
        .l(14.186, 6.515), .l(13.821, 8.457), .l(14.034, 8.457), .l(14.277, 8.215), .l(15.26, 6.909),
        .l(16.912, 4.845), .l(17.64, 4.025), .l(18.49, 3.121), .l(19.037, 2.69), .l(20.069, 2.69),
        .l(20.828, 3.819), .l(20.488, 4.985), .l(19.425, 6.332), .l(18.545, 7.474), .l(17.282, 9.174),
        .l(16.493, 10.534), .l(16.566, 10.643), .l(16.754, 10.625), .l(19.607, 10.018), .l(21.149, 9.738),
        .l(22.989, 9.423), .l(23.821, 9.811), .l(23.912, 10.206), .l(23.584, 11.013), .l(21.617, 11.499),
        .l(19.31, 11.961), .l(15.874, 12.774), .l(15.831, 12.805), .l(15.88, 12.865), .l(17.428, 13.011),
        .l(18.09, 13.047), .l(19.711, 13.047), .l(22.728, 13.272), .l(23.517, 13.794), .l(23.991, 14.432),
        .l(23.912, 14.917), .l(22.698, 15.537), .l(21.058, 15.148), .l(17.233, 14.237), .l(15.922, 13.909),
        .l(15.74, 13.909), .l(15.74, 14.019), .l(16.833, 15.087), .l(18.836, 16.897), .l(21.344, 19.228),
        .l(21.471, 19.805), .l(21.15, 20.26), .l(20.81, 20.212), .l(18.606, 18.554), .l(17.756, 17.807),
        .l(15.831, 16.186), .l(15.704, 16.186), .l(15.704, 16.356), .l(16.147, 17.006), .l(18.49, 20.527),
        .l(18.612, 21.608), .l(18.442, 21.96), .l(17.835, 22.173), .l(17.167, 22.051), .l(15.795, 20.127),
        .l(14.38, 17.959), .l(13.239, 16.016), .l(13.099, 16.095), .l(12.425, 23.35), .l(12.109, 23.721),
        .l(11.381, 24), .l(10.774, 23.539), .l(10.452, 22.792), .l(10.774, 21.316), .l(11.162, 19.392),
        .l(11.478, 17.862), .l(11.763, 15.961), .l(11.933, 15.33), .l(11.921, 15.288), .l(11.781, 15.306),
        .l(10.349, 17.273), .l(8.169, 20.218), .l(6.445, 22.063), .l(6.032, 22.227), .l(5.316, 21.857),
        .l(5.382, 21.195), .l(5.783, 20.606), .l(8.169, 17.57), .l(9.608, 15.688), .l(10.537, 14.602),
        .l(10.531, 14.444), .l(10.476, 14.444), .l(4.138, 18.56), .l(3.008, 18.706), .l(2.523, 18.25),
        .l(2.583, 17.504), .l(2.814, 17.261), .l(4.721, 15.949), .z,
    ]

    // Simple Icons (v13.21.0) icons/openai.svg — 24×24 (elliptical arcs converted to cubics)
    private static let openAI: [PathOp] = [
        .m(22.282, 9.821), .c(22.825, 8.186, 22.637, 6.397, 21.766, 4.91),
        .c(20.457, 2.632, 17.826, 1.46, 15.256, 2.01), .c(13.808, 0.4, 11.611, -0.317, 9.492, 0.131),
        .c(7.373, 0.579, 5.653, 2.123, 4.981, 4.182), .c(3.293, 4.528, 1.836, 5.585, 0.983, 7.082),
        .c(-0.34, 9.357, -0.04, 12.227, 1.726, 14.178), .c(1.181, 15.812, 1.367, 17.602, 2.237, 19.089),
        .c(3.547, 21.369, 6.18, 22.541, 8.751, 21.989), .c(9.895, 23.277, 11.538, 24.01, 13.26, 24),
        .c(15.894, 24.002, 18.227, 22.302, 19.032, 19.794),
        .c(20.719, 19.447, 22.176, 18.391, 23.029, 16.894),
        .c(24.337, 14.623, 24.035, 11.769, 22.282, 9.821), .z, .m(13.26, 22.429),
        .c(12.209, 22.431, 11.19, 22.062, 10.384, 21.388), .l(10.525, 21.308), .l(15.304, 18.55),
        .c(15.546, 18.408, 15.695, 18.149, 15.696, 17.869), .l(15.696, 11.132), .l(17.716, 12.3),
        .c(17.737, 12.31, 17.751, 12.33, 17.754, 12.352), .l(17.754, 17.935),
        .c(17.749, 20.415, 15.74, 22.424, 13.26, 22.429), .z, .m(3.599, 18.304),
        .c(3.072, 17.393, 2.883, 16.326, 3.065, 15.29), .l(3.207, 15.375), .l(7.99, 18.134),
        .c(8.231, 18.275, 8.529, 18.275, 8.77, 18.134), .l(14.613, 14.765), .l(14.613, 17.097),
        .c(14.612, 17.122, 14.6, 17.145, 14.58, 17.159), .l(9.74, 19.95),
        .c(7.589, 21.189, 4.842, 20.452, 3.599, 18.304), .z, .m(2.341, 7.896),
        .c(2.872, 6.979, 3.71, 6.281, 4.706, 5.923), .l(4.706, 11.6),
        .c(4.703, 11.879, 4.851, 12.139, 5.094, 12.277), .l(10.909, 15.631), .l(8.889, 16.799),
        .c(8.866, 16.811, 8.84, 16.811, 8.818, 16.799), .l(3.987, 14.013),
        .c(1.841, 12.769, 1.105, 10.023, 2.341, 7.872), .z, .m(18.937, 11.751), .l(13.104, 8.364),
        .l(15.119, 7.2), .c(15.141, 7.188, 15.168, 7.188, 15.19, 7.2), .l(20.02, 9.991),
        .c(21.528, 10.861, 22.398, 12.523, 22.253, 14.258),
        .c(22.108, 15.993, 20.975, 17.488, 19.344, 18.096), .l(19.344, 12.418),
        .c(19.335, 12.14, 19.181, 11.886, 18.937, 11.751), .z, .m(20.948, 8.728), .l(20.806, 8.643),
        .l(16.032, 5.861), .c(15.79, 5.719, 15.489, 5.719, 15.247, 5.861), .l(9.409, 9.23), .l(9.409, 6.897),
        .c(9.406, 6.873, 9.417, 6.85, 9.437, 6.836), .l(14.268, 4.049),
        .c(15.779, 3.179, 17.657, 3.26, 19.088, 4.258), .c(20.518, 5.256, 21.243, 6.99, 20.948, 8.709), .z,
        .m(8.306, 12.863), .l(6.287, 11.699), .c(6.266, 11.687, 6.252, 11.666, 6.248, 11.643),
        .l(6.248, 6.074), .c(6.251, 4.33, 7.26, 2.745, 8.84, 2.005),
        .c(10.419, 1.266, 12.283, 1.506, 13.624, 2.62), .l(13.482, 2.701), .l(8.704, 5.459),
        .c(8.462, 5.601, 8.313, 5.86, 8.311, 6.14), .z, .m(9.404, 10.498), .l(12.006, 8.998),
        .l(14.613, 10.498), .l(14.613, 13.497), .l(12.016, 14.997), .l(9.409, 13.497), .z,
    ]

    // Simple Icons (develop) icons/googlegemini.svg — 24×24
    private static let googleGemini: [PathOp] = [
        .m(11.04, 19.32), .q(12, 21.51, 12, 24), .q(12, 21.51, 12.93, 19.32), .q(13.89, 17.13, 15.51, 15.51),
        .q(17.13, 13.89, 19.32, 12.96), .q(21.51, 12, 24, 12), .q(21.51, 12, 19.32, 11.07),
        .c(17.899, 10.457, 16.606, 9.582, 15.51, 8.49), .c(14.418, 7.394, 13.543, 6.101, 12.93, 4.68),
        .q(12, 2.49, 12, 0), .q(12, 2.49, 11.04, 4.68), .q(10.11, 6.87, 8.49, 8.49),
        .c(7.394, 9.582, 6.101, 10.457, 4.68, 11.07), .q(2.49, 12, 0, 12), .q(2.49, 12, 4.68, 12.96),
        .q(6.87, 13.89, 8.49, 15.51), .q(10.11, 17.13, 11.04, 19.32), .z,
    ]

    // Simple Icons (develop) icons/zdotai.svg — 24×24
    private static let zai: [PathOp] = [
        .m(12.606, 1.806), .l(10.929, 4.194), .c(10.671, 4.568, 10.232, 4.8, 9.768, 4.8), .l(0.606, 4.8),
        .l(0.606, 1.794), .c(0.594, 1.806, 12.606, 1.806, 12.606, 1.806), .z, .m(24, 1.806), .l(9.6, 22.206),
        .l(0, 22.206), .l(14.4, 1.806), .z, .m(11.394, 22.206), .l(13.084, 19.806),
        .c(13.342, 19.432, 13.781, 19.2, 14.245, 19.2), .l(23.394, 19.2), .l(23.394, 22.206),
        .l(11.394, 22.206), .z,
    ]
}
