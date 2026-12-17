// SPDX-License-Identifier: GPL-3.0-or-later
// Obsidian & Wine design system for blackwine.app (Apple Design springs, materials, optical typography, reduced-motion).

import AppKit
import BlackwineCore
import CoreGraphics
import SwiftUI

/// Quiet obsidian-graphite palette with refined blackwine ruby accent.
enum BWTheme {
    static let obsidianBase = Color(red: 0.063, green: 0.067, blue: 0.078)      // #101114
    static let obsidianElevated = Color(red: 0.094, green: 0.098, blue: 0.114)  // #18191D
    static let obsidianCard = Color(red: 0.110, green: 0.118, blue: 0.137)      // #1C1E23
    static let obsidianSidebar = Color(red: 0.055, green: 0.059, blue: 0.071)   // #0E0F12

    static let wine = Color(red: 0.624, green: 0.071, blue: 0.224)              // #9F1239
    static let crimson = Color(red: 0.745, green: 0.094, blue: 0.302)           // #BE184D
    static let ember = Color(red: 0.882, green: 0.114, blue: 0.282)             // #E11D48
    static let emberBright = Color(red: 0.957, green: 0.247, blue: 0.369)       // #F43F5E

    static let metalCyan = Color(red: 0.220, green: 0.741, blue: 0.973)         // #38BDF8
    static let liveGreen = Color(red: 0.133, green: 0.773, blue: 0.369)         // #22C55E
    static let warnAmber = Color(red: 0.961, green: 0.620, blue: 0.043)         // #F59E0B

    static var accentGradient: LinearGradient {
        LinearGradient(
            colors: [crimson, wine],
            startPoint: .top,
            endPoint: .bottom
        )
    }

    static var selectionGradient: LinearGradient {
        LinearGradient(
            colors: [Color.white.opacity(0.12), Color.white.opacity(0.08)],
            startPoint: .top,
            endPoint: .bottom
        )
    }
}

/// Physical motion parameters aligned with Apple's *Designing Fluid Interfaces*.
enum BWMotion {
    /// Critically damped default (damping 1.0, response 0.35s): zero overshoot, fully interruptible.
    static let uiSpring = Animation.spring(response: 0.35, dampingFraction: 1.0)

    /// Instant pointer-down tactile feedback (damping 1.0, response 0.18s).
    static let pressSpring = Animation.spring(response: 0.18, dampingFraction: 1.0)

    /// Crisp hover response (damping 1.0, response 0.22s).
    static let hoverSpring = Animation.spring(response: 0.22, dampingFraction: 1.0)

    /// Momentum/gesture release spring (damping 0.8, response 0.35s): reserved strictly for drag/drop & gestures.
    static let gestureSpring = Animation.spring(response: 0.35, dampingFraction: 0.8)

    /// Gentle cross-fade equivalent for `accessibilityReduceMotion`.
    static let reducedMotion = Animation.easeInOut(duration: 0.18)

    static func ui(reduceMotion: Bool) -> Animation {
        reduceMotion ? reducedMotion : uiSpring
    }

    static func gesture(reduceMotion: Bool) -> Animation {
        reduceMotion ? reducedMotion : gestureSpring
    }

    static func press(reduceMotion: Bool) -> Animation {
        reduceMotion ? reducedMotion : pressSpring
    }

    static func hover(reduceMotion: Bool) -> Animation {
        reduceMotion ? reducedMotion : hoverSpring
    }
}

/// Optical SF Pro typography scale with size-specific tracking and leading.
enum BWTypography {
    static let heroTitle = Font.system(size: 22, weight: .bold, design: .default)
    static let display = Font.system(size: 26, weight: .semibold, design: .default)
    static let title = Font.system(size: 18, weight: .semibold, design: .default)
    static let headline = Font.system(size: 14, weight: .semibold, design: .default)
    static let body = Font.system(size: 13, weight: .regular, design: .default)
    static let subheadline = Font.system(size: 12, weight: .regular, design: .default)
    static let caption = Font.system(size: 11, weight: .medium, design: .default)
    static let eyebrow = Font.system(size: 10, weight: .bold, design: .default)
    static let mono = Font.system(size: 11.5, weight: .regular, design: .monospaced)
    static let monoMicro = Font.system(size: 9.5, weight: .semibold, design: .monospaced)

    static let displayTracking: CGFloat = -0.52 // ~ -0.02em at 26pt
    static let titleTracking: CGFloat = -0.28
    static let captionTracking: CGFloat = 0.22
    static let eyebrowTracking: CGFloat = 0.9
}

/// Dominant-color aura extracted from an app or game icon, cached in memory on MainActor.
struct BWIconAura: Equatable, Sendable {
    let primary: Color
    let secondary: Color
}

@MainActor
enum BWIconPaletteCache {
    private static var cache: [String: BWIconAura] = [:]

    private struct HueBucket {
        var count: Int = 0
        var rSum: Double = 0
        var gSum: Double = 0
        var bSum: Double = 0
        var satSum: Double = 0
    }

    static func aura(for pngPath: URL?, kind: AppKind) -> BWIconAura {
        let fallback = kind == .game
            ? BWIconAura(primary: BWTheme.crimson, secondary: BWTheme.ember)
            : BWIconAura(primary: Color(red: 0.23, green: 0.51, blue: 0.96), secondary: Color(red: 0.39, green: 0.40, blue: 0.95))

        guard let pngPath else { return fallback }
        let key = pngPath.path
        if let cached = cache[key] {
            return cached
        }
        guard let nsImage = NSImage(contentsOf: pngPath),
              let extracted = extractVibrantColors(from: nsImage, kind: kind) else {
            cache[key] = fallback
            return fallback
        }
        cache[key] = extracted
        return extracted
    }

    private static func extractVibrantColors(from image: NSImage, kind: AppKind) -> BWIconAura? {
        let sampleSize = 14
        guard let cgImage = image.cgImage(forProposedRect: nil, context: nil, hints: nil) else {
            return nil
        }
        let colorSpace = CGColorSpaceCreateDeviceRGB()
        var pixels = [UInt8](repeating: 0, count: sampleSize * sampleSize * 4)
        guard let ctx = CGContext(
            data: &pixels,
            width: sampleSize,
            height: sampleSize,
            bitsPerComponent: 8,
            bytesPerRow: sampleSize * 4,
            space: colorSpace,
            bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue
        ) else {
            return nil
        }
        ctx.interpolationQuality = .medium
        ctx.draw(cgImage, in: CGRect(x: 0, y: 0, width: sampleSize, height: sampleSize))

        var buckets = Array(repeating: HueBucket(), count: 12)

        for i in stride(from: 0, to: pixels.count, by: 4) {
            let a = Double(pixels[i + 3]) / 255.0
            guard a > 0.35 else { continue }
            let r = min(1.0, (Double(pixels[i]) / 255.0) / a)
            let g = min(1.0, (Double(pixels[i + 1]) / 255.0) / a)
            let b = min(1.0, (Double(pixels[i + 2]) / 255.0) / a)

            let nsColor = NSColor(srgbRed: r, green: g, blue: b, alpha: 1.0)
            var h: CGFloat = 0
            var s: CGFloat = 0
            var br: CGFloat = 0
            var al: CGFloat = 0
            nsColor.getHue(&h, saturation: &s, brightness: &br, alpha: &al)

            guard br > 0.14, s > 0.18 else { continue }
            let idx = min(11, max(0, Int(h * 12.0)))
            buckets[idx].count += 1
            buckets[idx].rSum += r
            buckets[idx].gSum += g
            buckets[idx].bSum += b
            buckets[idx].satSum += Double(s)
        }

        let ranked = buckets.enumerated()
            .filter { $0.element.count > 0 }
            .sorted {
                let s0 = 0.6 + $0.element.satSum / Double($0.element.count)
                let s1 = 0.6 + $1.element.satSum / Double($1.element.count)
                return (Double($0.element.count) * s0) > (Double($1.element.count) * s1)
            }

        guard let top = ranked.first else { return nil }
        let c1 = tunedAccentColor(from: top.element)

        let secondBucket = ranked.dropFirst().first { candidate in
            let diff = abs(candidate.offset - top.offset)
            let circular = min(diff, 12 - diff)
            return circular >= 2
        }?.element

        let c2: Color
        if let secondBucket {
            c2 = tunedAccentColor(from: secondBucket)
        } else {
            c2 = darkerCompanionColor(from: top.element)
        }
        return BWIconAura(primary: c1, secondary: c2)
    }

    private static func darkerCompanionColor(from bucket: HueBucket) -> Color {
        let count = Double(max(1, bucket.count))
        let ns = NSColor(
            srgbRed: bucket.rSum / count,
            green: bucket.gSum / count,
            blue: bucket.bSum / count,
            alpha: 1.0
        )
        var h: CGFloat = 0
        var s: CGFloat = 0
        var br: CGFloat = 0
        var a: CGFloat = 0
        ns.getHue(&h, saturation: &s, brightness: &br, alpha: &a)
        return Color(hue: Double(h), saturation: Double(min(0.85, s * 0.9)), brightness: Double(max(0.22, br * 0.55)))
    }

    private static func tunedAccentColor(from bucket: HueBucket) -> Color {
        let count = Double(max(1, bucket.count))
        let ns = NSColor(
            srgbRed: bucket.rSum / count,
            green: bucket.gSum / count,
            blue: bucket.bSum / count,
            alpha: 1.0
        )
        var h: CGFloat = 0
        var s: CGFloat = 0
        var br: CGFloat = 0
        var a: CGFloat = 0
        ns.getHue(&h, saturation: &s, brightness: &br, alpha: &a)
        let tunedS = min(0.92, max(0.55, s * 1.15))
        let tunedB = min(0.88, max(0.52, br))
        return Color(hue: Double(h), saturation: Double(tunedS), brightness: Double(tunedB))
    }
}

/// Quiet graphite window canvas that lets app icons and content carry the color.
struct BWAmbientBackdrop: View {
    var primaryGlow: Color = .clear
    var secondaryGlow: Color = .clear

    @Environment(\.accessibilityReduceTransparency) private var reduceTransparency

    var body: some View {
        ZStack {
            BWTheme.obsidianBase
            if !reduceTransparency {
                RadialGradient(
                    colors: [Color.white.opacity(0.035), .clear],
                    center: UnitPoint(x: 0.5, y: 0.0),
                    startRadius: 20,
                    endRadius: 520
                )
            }
        }
        .ignoresSafeArea()
    }
}

/// Miniature four-pane obsidian & ruby brand mark matching `scripts/build-app.sh` AppIcon.
struct BWBrandMark: View {
    var size: CGFloat = 18

    var body: some View {
        ZStack {
            RoundedRectangle(cornerRadius: size * 0.24, style: .continuous)
                .fill(
                    LinearGradient(
                        colors: [Color(white: 0.18), Color(white: 0.07)],
                        startPoint: .top,
                        endPoint: .bottom
                    )
                )
                .overlay(
                    RadialGradient(
                        colors: [BWTheme.crimson.opacity(0.55), .clear],
                        center: UnitPoint(x: 0.5, y: 0.72),
                        startRadius: 0,
                        endRadius: size * 0.6
                    )
                    .clipShape(RoundedRectangle(cornerRadius: size * 0.24, style: .continuous))
                )
                .overlay(
                    RoundedRectangle(cornerRadius: size * 0.24, style: .continuous)
                        .strokeBorder(Color.white.opacity(0.22), lineWidth: 0.75)
                )

            let pane = size * 0.20
            let gap = max(1.2, size * 0.07)
            VStack(spacing: gap) {
                HStack(spacing: gap) {
                    paneRect(size: pane)
                    paneRect(size: pane)
                }
                HStack(spacing: gap) {
                    paneRect(size: pane)
                    paneRect(size: pane)
                }
            }
        }
        .frame(width: size, height: size)
    }

    private func paneRect(size: CGFloat) -> some View {
        RoundedRectangle(cornerRadius: max(0.8, size * 0.22), style: .continuous)
            .fill(Color.white.opacity(0.90))
            .frame(width: size, height: size)
    }
}

/// Tactile button style: responds immediately on pointer-down (frame 0), never waiting for release.
struct BWPressButtonStyle: ButtonStyle {
    enum Variant {
        case primary
        case secondary
        case subtle
        case destructive
    }

    var variant: Variant = .secondary
    var fillsWidth: Bool = false
    var minHeight: CGFloat? = nil
    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    @Environment(\.accessibilityReduceTransparency) private var reduceTransparency
    @Environment(\.colorSchemeContrast) private var contrast
    @Environment(\.isEnabled) private var isEnabled

    func makeBody(configuration: Configuration) -> some View {
        let pressed = configuration.isPressed
        configuration.label
            .font(BWTypography.headline)
            .padding(.horizontal, variant == .subtle ? 10 : 14)
            .padding(.vertical, variant == .subtle ? 6 : 8)
            .frame(maxWidth: fillsWidth ? .infinity : nil, minHeight: minHeight)
            .foregroundStyle(foregroundColor)
            .background(backgroundView(pressed: pressed))
            .clipShape(RoundedRectangle(cornerRadius: 10, style: .continuous))
            .contentShape(RoundedRectangle(cornerRadius: 10, style: .continuous))
            .overlay(
                RoundedRectangle(cornerRadius: 10, style: .continuous)
                    .strokeBorder(borderColor(pressed: pressed), lineWidth: contrast == .increased ? 1.25 : 0.75)
            )
            .shadow(
                color: variant == .primary && isEnabled ? BWTheme.ember.opacity(pressed ? 0.2 : 0.36) : .clear,
                radius: pressed ? 4 : 10,
                y: pressed ? 1 : 3
            )
            .scaleEffect(reduceMotion ? 1.0 : (pressed ? 0.97 : 1.0))
            .opacity(isEnabled ? (pressed ? 0.92 : 1.0) : 0.55)
            .animation(BWMotion.press(reduceMotion: reduceMotion), value: pressed)
    }

    private var foregroundColor: Color {
        switch variant {
        case .primary: return .white
        case .destructive: return Color(red: 0.98, green: 0.48, blue: 0.48)
        case .secondary, .subtle: return Color.white.opacity(0.92)
        }
    }

    @ViewBuilder
    private func backgroundView(pressed: Bool) -> some View {
        switch variant {
        case .primary:
            BWTheme.accentGradient
                .opacity(pressed ? 0.86 : 1.0)
        case .destructive:
            Color.red.opacity(pressed ? 0.26 : 0.14)
        case .secondary:
            if reduceTransparency {
                BWTheme.obsidianCard
            } else {
                Color.white.opacity(pressed ? 0.14 : 0.08)
            }
        case .subtle:
            Color.white.opacity(pressed ? 0.10 : 0.0)
        }
    }

    private func borderColor(pressed: Bool) -> Color {
        switch variant {
        case .primary:
            return Color.white.opacity(0.24)
        case .destructive:
            return Color.red.opacity(0.32)
        case .secondary:
            return Color.white.opacity(contrast == .increased ? 0.28 : (pressed ? 0.20 : 0.12))
        case .subtle:
            return .clear
        }
    }
}

/// Obsidian glass card surface with specular top highlight and optional accent glow.
struct BWSurfaceCard<Content: View>: View {
    var emphasis: Emphasis = .regular
    var cornerRadius: CGFloat = 14
    var glowTint: Color? = nil
    @ViewBuilder var content: () -> Content

    enum Emphasis {
        case regular
        case elevated
    }

    @Environment(\.accessibilityReduceTransparency) private var reduceTransparency
    @Environment(\.colorSchemeContrast) private var contrast

    var body: some View {
        content()
            .background {
                if reduceTransparency {
                    BWTheme.obsidianElevated
                } else {
                    ZStack {
                        BWTheme.obsidianElevated.opacity(emphasis == .elevated ? 0.84 : 0.72)
                        Rectangle().fill(emphasis == .elevated ? .thinMaterial : .regularMaterial)
                            .opacity(0.35)
                    }
                }
            }
            .clipShape(RoundedRectangle(cornerRadius: cornerRadius, style: .continuous))
            .overlay {
                RoundedRectangle(cornerRadius: cornerRadius, style: .continuous)
                    .strokeBorder(
                        LinearGradient(
                            colors: [
                                (glowTint ?? Color.white).opacity(glowTint != nil ? 0.55 : 0.17),
                                Color.white.opacity(contrast == .increased ? 0.22 : 0.07),
                            ],
                            startPoint: .top,
                            endPoint: .bottom
                        ),
                        lineWidth: glowTint != nil ? 1.25 : (contrast == .increased ? 1.2 : 0.75)
                    )
            }
            .shadow(
                color: (glowTint ?? .black).opacity(glowTint != nil ? 0.24 : 0.36),
                radius: emphasis == .elevated ? 18 : 10,
                y: emphasis == .elevated ? 7 : 3
            )
    }
}

struct BWStatusPill: View {
    let text: String
    let tint: Color
    var icon: String? = nil
    var isPulsing: Bool = false

    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    @Environment(\.controlActiveState) private var controlActiveState
    @State private var isAppActive = NSApplication.shared.isActive

    private var shouldPulse: Bool {
        isPulsing && !reduceMotion && isAppActive && controlActiveState != .inactive
    }

    var body: some View {
        HStack(spacing: 5) {
            if let icon {
                if shouldPulse {
                    BWPulsingStatusIcon(systemName: icon)
                } else {
                    Image(systemName: icon)
                        .font(.system(size: 8.5, weight: .bold))
                }
            }
            Text(text)
                .font(BWTypography.caption)
                .tracking(BWTypography.captionTracking)
        }
        .foregroundStyle(tint)
        .padding(.horizontal, 9)
        .padding(.vertical, 4)
        .background(tint.opacity(0.16), in: Capsule())
        .overlay(Capsule().strokeBorder(tint.opacity(0.32), lineWidth: 0.75))
        .onAppear {
            isAppActive = NSApplication.shared.isActive
        }
        .onReceive(NotificationCenter.default.publisher(for: NSApplication.didBecomeActiveNotification)) { _ in
            isAppActive = true
        }
        .onReceive(NotificationCenter.default.publisher(for: NSApplication.didResignActiveNotification)) { _ in
            isAppActive = false
        }
    }
}

/// Separate view so SwiftUI tears down the `repeatForever` CoreAnimation transaction
/// completely when `BWStatusPill` stops pulsing (e.g. when the app resigns active
/// behind a running game), avoiding continuous 60 Hz display-cycle wakeups.
private struct BWPulsingStatusIcon: View {
    let systemName: String
    @State private var pulse = false

    var body: some View {
        Image(systemName: systemName)
            .font(.system(size: 8.5, weight: .bold))
            .opacity(pulse ? 0.45 : 1.0)
            .onAppear {
                withAnimation(.easeInOut(duration: 1.1).repeatForever(autoreverses: true)) {
                    pulse = true
                }
            }
    }
}
