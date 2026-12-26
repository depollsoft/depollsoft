//
//  WatchFaceView.swift
//  PitchPerfectWatch
//

import SwiftUI

/// The Laboratory Instrument's palette, as on Wear OS (the phone's dark plate).
private enum Plate {
    static let ground = Color(hex: 0x0E0F10)
    static let surface = Color(hex: 0x16181A)
    static let ink = Color(hex: 0xD9DBDD)
    static let inkSecondary = Color(hex: 0x898D92)
    static let hairline = Color(hex: 0x2C2F33)
    static let lit = Color(hex: 0xF2EFE6)
    static let onLit = Color(hex: 0x101214)

    static func display(_ size: CGFloat) -> Font { .custom("Oswald-Medium", fixedSize: size) }
    static func music(_ size: CGFloat) -> Font { .custom("NoteHedz", fixedSize: size) }
    static func mono(_ size: CGFloat) -> Font { .system(size: size, design: .monospaced) }
}

private extension Color {
    init(hex: UInt32) {
        self.init(.sRGB, red: Double(hex >> 16 & 0xFF) / 255, green: Double(hex >> 8 & 0xFF) / 255,
                  blue: Double(hex & 0xFF) / 255)
    }
}

/// The watch app's one screen: the radial pitch pipe, filling the display.
struct WatchFaceView: View {
    let model: WatchPitchPipeModel
    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    /// Where the crown stands: 0 for C to C, 1 for F to F.
    @State private var crown = 0.0
    @FocusState private var focused: Bool
    /// Whether a finger is on the face. It resets even when the system cancels the
    /// gesture, which `onEnded` doesn't report.
    @GestureState private var isTouched = false

    var body: some View {
        GeometryReader { proxy in
            let geometry = WatchFaceGeometry(bounds: proxy.size, count: model.notes.count)
            ZStack {
                WatchPanel()
                face(geometry)
                // A layer of its own: a gesture on the face would be dropped, its note
                // left sounding, when the face changes to its breathing form.
                Color.clear
                    .contentShape(Rectangle())
                    .gesture(fingers)
                accessibilityElements(geometry)
            }
            .onAppear { model.geometry = geometry }
            .onChange(of: geometry) { _, new in model.geometry = new }
        }
        .onChange(of: isTouched) { _, touched in
            if !touched { model.liftAll() }
        }
        .ignoresSafeArea()
        // The face is drawn and touched in fixed coordinates.
        .environment(\.layoutDirection, .leftToRight)
        .focusable()
        .focused($focused)
        .digitalCrownRotation(detent: $crown, from: 0, through: 1, by: 1, sensitivity: .low)
        .onChange(of: crown) { _, new in
            let high = new >= 0.5
            if high != model.isHighRange { model.selectRange(high: high, ticks: false) }
        }
        .onChange(of: model.isHighRange, initial: true) { _, high in crown = high ? 1 : 0 }
        .onAppear { focused = true }
    }

    private var fingers: some Gesture {
        SpatialEventGesture()
            .updating($isTouched) { _, touched, _ in touched = true }
            .onChanged { events in
                for event in events {
                    if event.phase == .active {
                        model.touch(event.id, at: event.location)
                    } else {
                        model.lift(event.id)
                    }
                }
            }
    }

    /// The face, its glow breathing once every four seconds while a note sounds.
    @ViewBuilder
    private func face(_ geometry: WatchFaceGeometry) -> some View {
        if !model.sounding.isEmpty, !reduceMotion {
            TimelineView(.animation(minimumInterval: 1 / 30)) { timeline in
                let seconds = timeline.date.timeIntervalSinceReferenceDate
                canvas(geometry, glow: sin(seconds.truncatingRemainder(dividingBy: 4) / 4 * 2 * .pi))
            }
        } else {
            canvas(geometry, glow: 0)
        }
    }

    private func canvas(_ geometry: WatchFaceGeometry, glow: Double) -> some View {
        let painter = WatchFacePainter(geometry: geometry, notes: model.notes, sounding: model.sounding,
                                       isHighRange: model.isHighRange, readout: model.readout, glow: glow)
        return Canvas { context, _ in painter.draw(in: context) }
            .accessibilityHidden(true)
    }

    private func accessibilityElements(_ geometry: WatchFaceGeometry) -> some View {
        ZStack(alignment: .topLeading) {
            ForEach(Array(model.notes.enumerated()), id: \.offset) { index, note in
                element(geometry.cellTarget(index), label: note.spoken, selected: model.sounding.contains(index)) {
                    model.activate(index)
                }
            }
            Color.clear
                .frame(width: geometry.readoutTarget.width, height: geometry.readoutTarget.height)
                .offset(x: geometry.readoutTarget.minX, y: geometry.readoutTarget.minY)
                .accessibilityElement()
                .accessibilityLabel("Sounding")
                .accessibilityValue(model.spokenReadout)
                .accessibilityAddTraits(.updatesFrequently)
            element(geometry.rangeLowTarget, label: "Octave range C to C", selected: !model.isHighRange) {
                model.selectRange(high: false)
            }
            element(geometry.rangeHighTarget, label: "Octave range F to F", selected: model.isHighRange) {
                model.selectRange(high: true)
            }
        }
        .frame(width: geometry.bounds.width, height: geometry.bounds.height, alignment: .topLeading)
        .allowsHitTesting(false)
    }

    private func element(_ rect: CGRect, label: String, selected: Bool, action: @escaping () -> Void) -> some View {
        Color.clear
            .frame(width: rect.width, height: rect.height)
            .offset(x: rect.minX, y: rect.minY)
            .accessibilityElement()
            .accessibilityLabel(label)
            .accessibilityAddTraits(selected ? [.isButton, .isSelected] : .isButton)
            .accessibilityAction { action() }
    }
}

/// The panel under the face: brushed grain and the engraved score. It never changes,
/// so the breathing glow doesn't redraw it.
private struct WatchPanel: View {
    var body: some View {
        Canvas(opaque: true) { context, size in
            context.fill(Path(CGRect(origin: .zero, size: size)), with: .color(Plate.ground))
            for y in stride(from: 0, to: Int(size.height), by: 2) {
                let alpha = Double(8 + (y * 2 * 31) % 14) / 255
                context.fill(Path(CGRect(x: 0, y: CGFloat(y), width: size.width, height: 0.5)),
                             with: .color(Plate.hairline.opacity(alpha)))
            }
            guard let artwork = UIImage(named: "panobackground.png") else { return }
            var score = context.resolve(Image(uiImage: artwork).renderingMode(.template))
            score.shading = .color(Plate.inkSecondary)
            let height = size.width * score.size.height / score.size.width
            context.opacity = 0.11
            for top in stride(from: 0, to: size.height, by: height) {
                context.draw(score, in: CGRect(x: 0, y: top, width: size.width, height: height))
            }
        }
        .accessibilityHidden(true)
    }
}

/// Draws the cells, readout and range selector as the Wear OS app does
/// (WearInstrumentRenderer.kt). The sounding cells are the only lights on the face.
struct WatchFacePainter {
    let geometry: WatchFaceGeometry
    let notes: [WatchNote]
    let sounding: Set<Int>
    let isHighRange: Bool
    let readout: WatchPitchPipeModel.Readout?
    /// The breathing glow, -1 to 1.
    let glow: Double

    func draw(in context: GraphicsContext) {
        guard geometry.size > 0 else { return }
        // The bloom goes under the glass, so light appears to leak across the panel.
        for index in sounding {
            let center = geometry.cellCenters[index]
            let radius = geometry.cellRadius * 2.4
            let light = Gradient(colors: [Plate.lit.opacity(0.59 * (0.82 + 0.18 * glow)), Plate.lit.opacity(0)])
            context.fill(circle(center, radius),
                         with: .radialGradient(light, center: center, startRadius: 0, endRadius: radius))
        }
        for (index, note) in notes.enumerated() {
            drawCell(note, at: geometry.cellCenters[index], isSounding: sounding.contains(index), in: context)
        }
        drawReadout(in: context)
        drawRangeSelector(in: context)
    }

    private func drawCell(_ note: WatchNote, at center: CGPoint, isSounding: Bool, in context: GraphicsContext) {
        let radius = geometry.cellRadius
        let glass = circle(center, radius)
        context.fill(glass, with: .color(isSounding ? Plate.lit.opacity(0.9 + 0.1 * glow) : Plate.surface))
        context.stroke(glass, with: .color(isSounding ? Plate.lit : Plate.hairline), lineWidth: isSounding ? 1.5 : 0.75)
        // The anode ring: the fine inner rim every cell carries.
        context.stroke(circle(center, radius * 0.86),
                       with: .color(isSounding ? Plate.onLit.opacity(0.43) : Plate.inkSecondary.opacity(0.27)),
                       lineWidth: 0.5)
        let color = isSounding ? Plate.onLit : note.isNatural ? Plate.ink : Plate.inkSecondary
        let label = note.isNatural
            ? Text(note.letter).font(Plate.display(radius * 0.95))
            : Self.accidentals(size: radius * 0.8)
        context.draw(label.foregroundStyle(color), at: center)
    }

    /// The accidental cells' engraving: NoteHedz's sharp and flat either side of a slash.
    private static func accidentals(size: CGFloat) -> Text {
        let sharp = Text(verbatim: "\u{00EC}").font(Plate.music(size * 1.2))
        let slash = Text(verbatim: "/").font(Plate.display(size * 0.8)).baselineOffset(size * 0.15)
        let flat = Text(verbatim: "\u{00ED}").font(Plate.music(size * 1.2))
        return Text("\(sharp)\(slash)\(flat)")
    }

    /// The sounding notes' names. Oswald has no sharp, so NoteHedz engraves it.
    private static func names(_ names: String, size: CGFloat) -> Text {
        names.split(separator: "\u{266F}", omittingEmptySubsequences: false).enumerated()
            .reduce(Text(verbatim: "")) { text, part in
                let letters = Text(verbatim: String(part.element)).font(Plate.display(size))
                guard part.offset > 0 else { return letters }
                let sharp = Text(verbatim: "\u{00EC}").font(Plate.music(size * 1.05)).baselineOffset(size * 0.1)
                return Text("\(text)\(sharp)\(letters)")
            }
    }

    private func drawReadout(in context: GraphicsContext) {
        let size = geometry.size
        let center = geometry.center
        guard let readout else {
            let idle = Text(verbatim: "\u{2014} Hz").font(Plate.mono(size * 0.065))
            context.draw(idle.foregroundStyle(Plate.inkSecondary.opacity(0.55)),
                         at: CGPoint(x: center.x, y: center.y - size * 0.045))
            return
        }
        let ink = GraphicsContext.Shading.color(Plate.ink)
        let namesSize = sounding.count == 1 ? size * 0.15 : size * 0.08
        drawFitted(at: CGPoint(x: center.x, y: center.y - size * 0.125), width: size * 0.5, shading: ink, in: context) {
            Self.names(readout.names, size: namesSize * $0)
        }
        // A chord has a name, not a measurement: it is engraved in the display face.
        drawFitted(at: CGPoint(x: center.x, y: center.y - size * 0.01), width: size * 0.5, shading: ink, in: context) {
            readout.isChord
                ? Text(verbatim: readout.detail).font(Plate.display(size * 0.085 * $0)).kerning(size * 0.01 * $0)
                : Text(verbatim: readout.detail).font(Plate.mono(size * 0.065 * $0))
        }
    }

    /// Draws the text `make` builds at scale 1, or smaller until it fits `width`.
    private func drawFitted(at point: CGPoint, width: CGFloat, shading: GraphicsContext.Shading,
                            in context: GraphicsContext, _ make: (CGFloat) -> Text) {
        let unbounded = CGSize(width: CGFloat.infinity, height: .infinity)
        var text = context.resolve(make(1))
        let natural = text.measure(in: unbounded).width
        if natural > width { text = context.resolve(make(width / natural)) }
        text.shading = shading
        context.draw(text, at: point)
    }

    /// One machined frame contains both range positions.
    private func drawRangeSelector(in context: GraphicsContext) {
        let low = geometry.rangeLowRect
        let high = geometry.rangeHighRect
        let frame = Path(roundedRect: low.union(high), cornerRadius: geometry.size * 0.015)
        context.fill(frame, with: .color(Plate.surface.opacity(0.92)))
        context.drawLayer { layer in
            layer.clip(to: frame)
            layer.fill(Path(isHighRange ? high : low), with: .color(Plate.ink.opacity(0.1)))
        }
        context.stroke(frame, with: .color(Plate.hairline), lineWidth: 0.75)
        var divider = Path()
        divider.move(to: CGPoint(x: low.minX, y: low.maxY))
        divider.addLine(to: CGPoint(x: low.maxX, y: low.maxY))
        context.stroke(divider, with: .color(Plate.hairline.opacity(0.63)), lineWidth: 0.5)
        drawRange("C TO C", in: low, selected: !isHighRange, context)
        drawRange("F TO F", in: high, selected: isHighRange, context)
    }

    private func drawRange(_ label: String, in rect: CGRect, selected: Bool, _ context: GraphicsContext) {
        if selected {
            context.fill(circle(CGPoint(x: rect.minX + rect.height * 0.62, y: rect.midY), rect.height * 0.13),
                         with: .color(Plate.lit))
        }
        let size = rect.height * 0.58
        let text = Text(verbatim: label).font(Plate.display(size)).kerning(size * 0.12)
        context.draw(text.foregroundStyle(selected ? Plate.ink : Plate.inkSecondary.opacity(0.85)),
                     at: CGPoint(x: rect.midX, y: rect.midY))
    }

    private func circle(_ center: CGPoint, _ radius: CGFloat) -> Path {
        Path(ellipseIn: CGRect(x: center.x - radius, y: center.y - radius, width: radius * 2, height: radius * 2))
    }
}
