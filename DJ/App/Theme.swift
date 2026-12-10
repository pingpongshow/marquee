import DJEngine
import SwiftUI

/// Each colour means one thing (plan 4.8): gold = AI and suggestions; deck A blue, deck B pink;
/// red only for clipping and a track's last 30 seconds; keys in Camelot colours, with the code.
enum Theme {
    static let gold = Color(red: 0.96, green: 0.74, blue: 0.27)
    static let deckA = Color(red: 0.30, green: 0.68, blue: 1.0)
    static let deckB = Color(red: 1.0, green: 0.42, blue: 0.70)
    static let red = Color(red: 1.0, green: 0.27, blue: 0.23)
    static let background = Color(red: 0.055, green: 0.06, blue: 0.07)
    static let panel = Color(red: 0.095, green: 0.10, blue: 0.115)
    static let panel2 = Color(red: 0.13, green: 0.135, blue: 0.15)
    static let line = Color.white.opacity(0.08)
    static let muted = Color.white.opacity(0.55)

    static let deckC = Color(red: 0.45, green: 0.85, blue: 0.50)
    static let deckD = Color(red: 1.0, green: 0.70, blue: 0.30)
    static func deck(_ i: Int) -> Color { [deckA, deckB, deckC, deckD][min(max(i, 0), 3)] }
    static func deckName(_ i: Int) -> String { ["A", "B", "C", "D"][min(i, 3)] }
    /// A colour per stem (DJ-10), the same everywhere.
    static func stem(_ s: Stem) -> Color {
        switch s {
        case .vocals: Color(red: 0.98, green: 0.45, blue: 0.62)
        case .other: Color(red: 0.55, green: 0.62, blue: 1.0)
        case .bass: Color(red: 0.98, green: 0.72, blue: 0.25)
        case .drums: Color(red: 0.35, green: 0.85, blue: 0.6)
        }
    }

    /// Camelot wheel colour.
    static func key(_ code: String?) -> Color {
        guard let h = Camelot.hue(code) else { return muted }
        let minor = code?.last == "A"
        return Color(hue: h, saturation: minor ? 0.55 : 0.7, brightness: minor ? 0.85 : 0.95)
    }

    /// The key's colour lightened for text, so every key reads on the dark background
    /// (blues and purples are dark at full saturation).
    static func keyText(_ code: String?) -> Color {
        guard let h = Camelot.hue(code) else { return muted }
        return Color(hue: h, saturation: 0.38, brightness: 1)
    }

    static func section(_ kind: String) -> Color {
        switch kind {
        case "intro", "outro": Color(white: 0.55)
        case "build": Color(red: 0.55, green: 0.75, blue: 0.95)
        case "drop": Color(red: 0.95, green: 0.55, blue: 0.35)
        case "breakdown": Color(red: 0.6, green: 0.55, blue: 0.9)
        default: Color(white: 0.35)
        }
    }

    /// Hot cue pad colours (8 pads).
    static let pads: [Color] = [
        Color(red: 0.95, green: 0.33, blue: 0.33), Color(red: 0.98, green: 0.6, blue: 0.2), Color(red: 0.95, green: 0.85, blue: 0.3),
        Color(red: 0.4, green: 0.85, blue: 0.4), Color(red: 0.3, green: 0.8, blue: 0.85), Color(red: 0.35, green: 0.55, blue: 0.95),
        Color(red: 0.65, green: 0.45, blue: 0.95), Color(red: 0.95, green: 0.45, blue: 0.8),
    ]
}

/// The waveform styles: three-band, colour-blind-safe, single colour.
enum WaveformStyle: String, CaseIterable, Identifiable {
    case threeBand, colourBlind, mono
    var id: String { rawValue }
    var name: String {
        switch self {
        case .threeBand: "Three-band"
        case .colourBlind: "Colour-blind safe"
        case .mono: "Single colour"
        }
    }

    var colours: (low: Color, mid: Color, high: Color) {
        switch self {
        case .threeBand: (Color(red: 0.36, green: 0.42, blue: 1.0), Color(red: 0.2, green: 0.78, blue: 0.68), Color(white: 0.92))
        case .colourBlind: (Color(red: 0.0, green: 0.45, blue: 0.7), Color(red: 0.9, green: 0.6, blue: 0.0), Color(white: 0.95))
        case .mono: (Color(white: 0.55), Color(white: 0.75), Color(white: 0.95))
        }
    }
}

/// A rotary knob: drag up or down, double-click to reset. −1…1 or 0…1.
struct Knob: View {
    let label: String
    @Binding var value: Double
    var range: ClosedRange<Double> = -1...1
    var reset: Double = 0
    var colour: Color = .white
    var size: CGFloat = 34
    var onTouch: () -> Void = {}
    @State private var start: Double?

    var body: some View {
        VStack(spacing: 2) {
            ZStack {
                Circle().fill(Theme.panel2)
                Circle().stroke(Theme.line, lineWidth: 1)
                Circle()
                    .trim(from: 0.125, to: 0.125 + 0.75 * fraction)
                    .stroke(colour.opacity(0.9), style: StrokeStyle(lineWidth: 3, lineCap: .round))
                    .rotationEffect(.degrees(90))
                    .padding(3)
                Capsule().fill(.white).frame(width: 2, height: size * 0.32)
                    .offset(y: -size * 0.2)
                    .rotationEffect(.degrees(-135 + 270 * fraction))
            }
            .frame(width: size, height: size)
            .contentShape(Circle())
            .gesture(DragGesture(minimumDistance: 0).onChanged { g in
                if start == nil { start = value; onTouch() }
                let span = range.upperBound - range.lowerBound
                value = ((start ?? value) - Double(g.translation.height) / 150 * span).clamped(range.lowerBound, range.upperBound)
            }.onEnded { _ in start = nil })
            .onTapGesture(count: 2) { onTouch(); value = reset }
            Text(label).font(.system(size: 9, weight: .medium)).foregroundStyle(Theme.muted)
                .lineLimit(1).fixedSize()
        }
        .frame(minWidth: max(size, 36))
        .accessibilityElement()
        .accessibilityLabel(label)
        .accessibilityValue(String(format: "%.0f%%", fraction * 100))
        .accessibilityAdjustableAction { dir in
            onTouch()
            let step = (range.upperBound - range.lowerBound) / 20
            value = (value + (dir == .increment ? step : -step)).clamped(range.lowerBound, range.upperBound)
        }
        .help(label)
    }

    private var fraction: Double { (value - range.lowerBound) / (range.upperBound - range.lowerBound) }
}

/// A vertical fader with a meter beside it.
struct Fader: View {
    let label: String
    @Binding var value: Double
    var colour: Color
    /// Read by the meter alone, so a level changing 30 times a second redraws only the meter.
    var level: () -> Double = { 0 }
    var height: CGFloat = 120
    var onTouch: () -> Void = {}
    @State private var touching = false

    var body: some View {
        VStack(spacing: 4) {
            HStack(alignment: .bottom, spacing: 4) {
                GeometryReader { geo in
                    ZStack(alignment: .bottom) {
                        Capsule().fill(Theme.panel2).frame(width: 6).frame(maxWidth: .infinity)
                        Capsule().fill(colour.opacity(0.7)).frame(width: 6, height: geo.size.height * value).frame(maxWidth: .infinity)
                        RoundedRectangle(cornerRadius: 3).fill(.white)
                            .frame(width: 26, height: 12)
                            .shadow(radius: 2)
                            .offset(y: -(geo.size.height - 12) * value)
                    }
                    .contentShape(Rectangle())
                    .gesture(DragGesture(minimumDistance: 0).onChanged { g in
                        if !touching { touching = true; onTouch() }
                        value = (1 - g.location.y / geo.size.height).clamped(0, 1)
                    }.onEnded { _ in touching = false })
                }
                .frame(width: 30)
                LiveMeter(level: level).frame(width: 4)
            }
            .frame(height: height)
            Text(label).font(.system(size: 9, weight: .medium)).foregroundStyle(Theme.muted)
        }
        .accessibilityElement()
        .accessibilityLabel(label)
        .accessibilityValue(String(format: "%.0f%%", value * 100))
        .accessibilityAdjustableAction { dir in
            onTouch()
            value = (value + (dir == .increment ? 0.05 : -0.05)).clamped(0, 1)
        }
    }
}

/// A meter that reads its level itself (see Fader.level).
struct LiveMeter: View {
    let level: () -> Double
    var body: some View { Meter(level: level()) }
}

struct Meter: View {
    var level: Double
    var body: some View {
        GeometryReader { geo in
            let db = level > 0 ? 20 * log10(level) : -60
            let f = ((db + 48) / 48).clamped(0, 1)
            ZStack(alignment: .bottom) {
                Rectangle().fill(Theme.panel2)
                Rectangle()
                    .fill(LinearGradient(colors: [.green, .green, .yellow, Theme.red], startPoint: .bottom, endPoint: .top))
                    .mask(alignment: .bottom) { Rectangle().frame(height: geo.size.height * f) }
            }
        }
        .accessibilityHidden(true)
    }
}

/// A key shown in its Camelot colour with its code.
struct KeyChip: View {
    let code: String?
    var estimated = false
    /// A key shift in semitones, shown beside the key it gives.
    var shift = 0
    var body: some View {
        Text((code ?? "—") + (shift == 0 ? "" : String(format: " %+d", shift)))
            .font(.system(size: 11, weight: .semibold).monospacedDigit())
            .padding(.horizontal, 5).padding(.vertical, 1)
            .background(RoundedRectangle(cornerRadius: 4).fill(code == nil ? Color.clear : Theme.key(code).opacity(0.3)))
            .foregroundStyle(code == nil ? Theme.muted : Theme.keyText(code))
            .opacity(estimated ? 0.6 : 1)
            .help(estimated ? "Estimated from an excerpt until the DJ analysis is done" : "Key (Camelot)")
    }
}

extension View {
    func panel() -> some View { background(Theme.panel).clipShape(RoundedRectangle(cornerRadius: 8)) }
}

