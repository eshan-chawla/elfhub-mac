//
//  ScreenAnnotationLayerView.swift
//  elfhub
//
//  Draws one annotation on the overlay with the Elf's pen (brand chapter 06):
//  Annotation Orange, a light outer edge and a soft shadow so every mark
//  reads on any background, one clean round-ended stroke, a soft 20% wash for
//  highlights, labels as white text on an orange pill, and notes as a small
//  white card with an orange edge. While a reply is spoken, the pen draws
//  each mark stroke by stroke as its sentence is said (`drawProgress`, from
//  ScreenMarkTimeline: the design rule's "Pen draws" exception); a mark that
//  comes whole fades in with the brand's one entrance — a calm hand, not a
//  show. With Reduce Motion nothing moves: marks appear at once.
//

import SwiftUI

struct ScreenAnnotationShapeView: View {
    let placedAnnotation: PlacedAnnotation
    let screenFrame: CGRect
    /// False when redrawing saved marks in chat: drawn fully at once, so they
    /// don't replay every time a row scrolls into view.
    var animatesAppearance: Bool = true
    /// Above 1 where the marks are shown scaled down (a lesson's replay
    /// card): labels and notes are drawn this much bigger, so their words
    /// stay readable while the strokes shrink with the picture.
    var textScale: CGFloat = 1

    /// 0 → 1 as a mark that comes whole fades in (the brand's one entrance).
    /// A mark the pen draws stroke by stroke is at 1 from the start.
    @State private var appearanceOpacity: CGFloat = 0
    @Environment(\.accessibilityReduceMotion) private var reduceMotion

    /// A label goes on whole once the pen has finished its mark.
    static func labelOpacity(drawProgress: Double) -> Double {
        drawProgress >= 1 ? 1 : 0
    }

    /// A note's text goes on whole when the pen reaches it.
    static func noteOpacity(drawProgress: Double) -> Double {
        drawProgress > 0 ? 1 : 0
    }

    /// How much of the mark's line the pen has drawn.
    private var drawnFraction: CGFloat {
        CGFloat(max(0, min(1, placedAnnotation.drawProgress)))
    }

    private let annotationColor = DS.Colors.elfPen

    /// A follow-up can make a mark stand out with a heavier or dashed line;
    /// never another colour (the pen is Annotation Orange only).
    private var strokeLineWidth: CGFloat {
        placedAnnotation.emphasis == .bold ? DS.Pen.boldLineWidth : DS.Pen.lineWidth
    }

    private var strokeDashPattern: [CGFloat] {
        placedAnnotation.emphasis == .dashed ? DS.Pen.dashPattern : []
    }

    var body: some View {
        ZStack(alignment: .topLeading) {
            switch placedAnnotation.shape {
            case let .highlight(frame):
                let localFrame = frame.overlayLocalRect(inScreenFrame: screenFrame)
                // A soft orange wash, about 20% strength.
                RoundedRectangle(cornerRadius: DS.CornerRadius.control, style: .continuous)
                    .fill(annotationColor.opacity(0.2 * appearanceOpacity * drawnFraction))
                    .frame(width: localFrame.width, height: localFrame.height)
                    .position(x: localFrame.midX, y: localFrame.midY)
                drawnStroke(Path(roundedRect: localFrame, cornerRadius: DS.CornerRadius.control))
                annotationLabel(atLocalPoint: CGPoint(x: localFrame.minX, y: localFrame.minY - 8))

            case let .circle(center, radius):
                let localCenter = center.overlayLocalPoint(inScreenFrame: screenFrame)
                let circleRect = CGRect(
                    x: localCenter.x - radius,
                    y: localCenter.y - radius,
                    width: radius * 2,
                    height: radius * 2
                )
                drawnStroke(Path(ellipseIn: circleRect))
                annotationLabel(atLocalPoint: CGPoint(x: circleRect.minX, y: circleRect.minY - 8))

            case let .arrow(tail, head):
                let localTail = tail.overlayLocalPoint(inScreenFrame: screenFrame)
                let localHead = head.overlayLocalPoint(inScreenFrame: screenFrame)
                drawnStroke(Self.arrowPath(from: localTail, to: localHead))
                annotationLabel(atLocalPoint: CGPoint(x: localTail.x, y: localTail.y - 8))

            case let .underline(start, end):
                let localStart = start.overlayLocalPoint(inScreenFrame: screenFrame)
                let localEnd = end.overlayLocalPoint(inScreenFrame: screenFrame)
                drawnStroke(Self.linePath(from: localStart, to: localEnd))

            case let .note(anchor, text):
                // Words appear whole, never fading in: only strokes draw.
                ScreenNoteCard(noteText: text, isEmphasized: placedAnnotation.emphasis == .bold)
                    .opacity(Self.noteOpacity(drawProgress: placedAnnotation.drawProgress))
                    .transaction { transaction in transaction.animation = nil }
                    .scaleEffect(textScale)
                .position(anchorForNote(anchor.overlayLocalPoint(inScreenFrame: screenFrame), text: text))
            }
        }
        .frame(width: screenFrame.width, height: screenFrame.height, alignment: .topLeading)
        // A mark that follows its element is cut off at its window's edge,
        // never faded (Show S3).
        .mask(alignment: .topLeading) {
            if let clipFrame = placedAnnotation.clipFrame {
                let localClipFrame = clipFrame.overlayLocalRect(inScreenFrame: screenFrame)
                Rectangle()
                    .frame(width: max(0, localClipFrame.width), height: max(0, localClipFrame.height))
                    .offset(x: localClipFrame.minX, y: localClipFrame.minY)
            } else {
                Rectangle()
            }
        }
        // Between the voice's word steps the pen moves smoothly ("Pen draws");
        // with Reduce Motion it doesn't move at all.
        .animation(DS.Motion.animation(DS.Motion.fast, reduceMotion: reduceMotion), value: placedAnnotation.drawProgress)
        .onAppear {
            // A mark the pen draws doesn't also fade in.
            guard animatesAppearance, !reduceMotion, placedAnnotation.drawProgress >= 1 else {
                appearanceOpacity = 1
                return
            }
            withAnimation(DS.Motion.slow) {
                appearanceOpacity = 1
            }
        }
    }

    /// One clean stroke with round ends, over a light outer edge so the
    /// mark reads on any background (orange content included), fading in.
    private func drawnStroke(_ path: Path) -> some View {
        ZStack {
            path.trim(from: 0, to: drawnFraction)
                .stroke(DS.Colors.elfPenEdge, style: StrokeStyle(lineWidth: strokeLineWidth + DS.Pen.edgeExtraWidth, lineCap: .round, lineJoin: .round, dash: strokeDashPattern))
            path.trim(from: 0, to: drawnFraction)
                .stroke(annotationColor, style: StrokeStyle(lineWidth: strokeLineWidth, lineCap: .round, lineJoin: .round, dash: strokeDashPattern))
        }
        .dsOverlayShadow(.mark)
        .opacity(appearanceOpacity)
    }

    @ViewBuilder
    private func annotationLabel(atLocalPoint localPoint: CGPoint) -> some View {
        if let annotationLabel = placedAnnotation.label, !annotationLabel.isEmpty {
            // A short label beside the mark: white words on the pen's label
            // orange, which reaches 5.2 to 1 where the pen's own orange doesn't.
            Text(annotationLabel)
                .font(DS.Typography.label)
                .foregroundColor(DS.Colors.textOnNight)
                .fixedSize()
                .padding(.horizontal, 8)
                .padding(.vertical, 3)
                // Circular ends, so the outline shows no ticks where it turns.
                .background(Capsule(style: .circular).fill(DS.Colors.elfPenLabel))
                .overlay(Capsule(style: .circular).strokeBorder(DS.Colors.elfPenEdge, lineWidth: 1))
                // Grows from the corner pinned to the mark.
                .scaleEffect(textScale, anchor: .bottomLeading)
                // The label goes on whole once the pen has finished the
                // mark, never fading in: only strokes draw.
                .opacity(Self.labelOpacity(drawProgress: placedAnnotation.drawProgress))
                .transaction { transaction in transaction.animation = nil }
                // A zero-size frame aligned bottom-leading pins the label's
                // bottom-left corner to the anchor point (position() places
                // the frame's center, which for a zero frame is that point).
                .frame(width: 0, height: 0, alignment: .bottomLeading)
                .position(x: min(max(localPoint.x, 4), screenFrame.width - 200), y: max(localPoint.y, 22))
        }
    }

    /// Keeps a note fully on screen: anchor is its top-left; position() wants
    /// its center (a scaled note grows around its center, so its scaled size counts).
    private func anchorForNote(_ localAnchor: CGPoint, text: String) -> CGPoint {
        let estimatedNoteWidth = min(CGFloat(text.count) * 11 + 16, 360) * textScale
        let estimatedNoteHeight: CGFloat = 32 * textScale
        let centerX = min(max(localAnchor.x + estimatedNoteWidth / 2, estimatedNoteWidth / 2), screenFrame.width - estimatedNoteWidth / 2)
        let centerY = min(max(localAnchor.y + estimatedNoteHeight / 2, estimatedNoteHeight / 2), screenFrame.height - estimatedNoteHeight / 2)
        return CGPoint(x: centerX, y: centerY)
    }

    static func linePath(from start: CGPoint, to end: CGPoint) -> Path {
        var linePath = Path()
        linePath.move(to: start)
        linePath.addLine(to: end)
        return linePath
    }

    /// A line from tail to head with a two-stroke arrowhead at the head. The
    /// shaft is drawn first so the arrowhead appears last as the stroke animates.
    static func arrowPath(from tail: CGPoint, to head: CGPoint) -> Path {
        let arrowheadLength: CGFloat = 16
        let arrowheadSpreadRadians: CGFloat = .pi / 7
        let shaftAngle = atan2(head.y - tail.y, head.x - tail.x)

        let firstBarb = CGPoint(
            x: head.x - arrowheadLength * cos(shaftAngle - arrowheadSpreadRadians),
            y: head.y - arrowheadLength * sin(shaftAngle - arrowheadSpreadRadians)
        )
        let secondBarb = CGPoint(
            x: head.x - arrowheadLength * cos(shaftAngle + arrowheadSpreadRadians),
            y: head.y - arrowheadLength * sin(shaftAngle + arrowheadSpreadRadians)
        )

        var arrowPath = Path()
        arrowPath.move(to: tail)
        arrowPath.addLine(to: head)
        arrowPath.move(to: firstBarb)
        arrowPath.addLine(to: head)
        arrowPath.addLine(to: secondBarb)
        return arrowPath
    }
}

// MARK: - Note card

/// A longer note an Elf leaves on the screen: a small white card with an
/// orange left edge, rounded corners and a soft shadow, set in the
/// interface font (SF Pro). It's the same in light and dark appearance,
/// since it sits on whatever the screen shows. Text appears whole — no
/// typing effect on text people read.
struct ScreenNoteCard: View {
    let noteText: String
    /// A follow-up made it stand out: a heavier orange edge.
    var isEmphasized: Bool = false

    var body: some View {
        Text(noteText)
            .font(DS.Typography.interface(size: 14, weight: .medium))
            .foregroundColor(DS.Colors.overlayNoteText)
            .lineSpacing(2)
            .padding(.horizontal, 12)
            .padding(.vertical, 8)
            .padding(.leading, DS.Pen.noteEdgeWidth)
            .frame(maxWidth: 360, alignment: .leading)
            .fixedSize(horizontal: false, vertical: true)
            .background(DS.Colors.overlayNoteSurface)
            .overlay(alignment: .leading) {
                Rectangle()
                    .fill(DS.Colors.elfPen)
                    .frame(width: isEmphasized ? DS.Pen.boldNoteEdgeWidth : DS.Pen.noteEdgeWidth)
            }
            .clipShape(RoundedRectangle(cornerRadius: DS.CornerRadius.medium, style: .continuous))
            .dsOverlayShadow(.panel)
    }
}
