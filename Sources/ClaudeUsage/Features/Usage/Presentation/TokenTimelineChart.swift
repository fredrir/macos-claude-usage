import AppKit
import SwiftUI
import UsageCore

struct TokenTimelineChart: View {
    let timeline: TokenTimeline?
    let window: TokenWindow
    var initialHoveredIndex: Int? = nil

    @State private var hoveredIndex: Int?
    @Environment(\.colorScheme) private var colorScheme

    private enum Layout {
        static let plotHeight: CGFloat = 76
        static let axisHeight: CGFloat = 13
        static let horizontalInset: CGFloat = 8
        static let topInset: CGFloat = 15
        static let bottomInset: CGFloat = 7
        static let cornerRadius: CGFloat = 8
    }

    private var activeIndex: Int? {
        hoveredIndex ?? initialHoveredIndex
    }

    private var hoveredBucket: TokenTimeline.Bucket? {
        guard let timeline, let index = activeIndex, timeline.buckets.indices.contains(index) else { return nil }
        return timeline.buckets[index]
    }

    private var lineColor: Color {
        Color(nsColor: .systemBlue)
    }

    private var activeAccentColor: Color {
        guard let timeline, let index = activeIndex, timeline.buckets.count > 1 else {
            return lineColor
        }
        let fraction = CGFloat(index) / CGFloat(timeline.buckets.count - 1)
        return Self.blendedAccentColor(at: fraction, isDark: colorScheme == .dark)
    }

    private var subtleLabelColor: Color {
        MenuMetrics.secondaryLabel.opacity(colorScheme == .dark ? 0.78 : 0.82)
    }

    var body: some View {
        VStack(alignment: .leading, spacing: 6) {
            headerView
            VStack(alignment: .leading, spacing: 3) {
                chartWell
                axisRow
            }
        }
        .accessibilityElement(children: .combine)
        .accessibilityLabel(accessibilitySummary)
    }

    private var headerView: some View {
        HStack(alignment: .firstTextBaseline, spacing: 6) {
            HStack(alignment: .firstTextBaseline, spacing: 4) {
                Text(primaryValueText)
                    .font(.system(size: 13.5, weight: .semibold))
                    .monospacedDigit()
                    .foregroundStyle(.primary)
                if !primaryUnitText.isEmpty {
                    Text(primaryUnitText)
                        .font(.system(size: 11.5))
                        .foregroundStyle(MenuMetrics.secondaryLabel)
                }
            }
            .lineLimit(1)

            Spacer(minLength: 6)

            Text(timeHeaderText)
                .font(.system(size: 11, weight: hoveredBucket == nil ? .regular : .medium))
                .monospacedDigit()
                .foregroundStyle(hoveredBucket == nil ? MenuMetrics.secondaryLabel : activeAccentColor)
                .lineLimit(1)
                .fixedSize()
        }
    }

    private var chartWell: some View {
        GeometryReader { geometry in
            let size = geometry.size
            ZStack(alignment: .topTrailing) {
                RoundedRectangle(cornerRadius: Layout.cornerRadius, style: .continuous)
                    .fill(colorScheme == .dark ? Color.white.opacity(0.045) : Color.black.opacity(0.03))
                    .overlay {
                        RoundedRectangle(cornerRadius: Layout.cornerRadius, style: .continuous)
                            .strokeBorder(
                                colorScheme == .dark ? Color.white.opacity(0.08) : Color.black.opacity(0.07),
                                lineWidth: 0.5
                            )
                    }

                Canvas { context, canvasSize in
                    drawChart(in: &context, size: canvasSize)
                }

                if let timeline, timeline.maxBucketTokens > 0 {
                    let ceiling = Self.niceCeiling(for: timeline.maxBucketTokens)
                    Text(TokenFormatter.short(Int(ceiling.rounded())))
                        .font(.system(size: 9.5, weight: .medium))
                        .monospacedDigit()
                        .foregroundStyle(subtleLabelColor)
                        .opacity(hoveredBucket == nil ? 0.92 : 0.55)
                        .padding(.top, 2.5)
                        .padding(.trailing, Layout.horizontalInset)
                        .allowsHitTesting(false)
                }

                if let timeline, !timeline.buckets.isEmpty {
                    PlotHoverOverlay { location in
                        guard let location else {
                            if hoveredIndex != nil { hoveredIndex = nil }
                            return
                        }
                        let nearest = Self.nearestBucketIndex(
                            forX: location.x,
                            bucketCount: timeline.buckets.count,
                            width: size.width
                        )
                        if hoveredIndex != nearest {
                            hoveredIndex = nearest
                        }
                    }
                }
            }
        }
        .frame(height: Layout.plotHeight)
    }

    private var axisRow: some View {
        let labels = axisLabels
        return HStack(spacing: 4) {
            Text(labels.leading)
                .frame(maxWidth: .infinity, alignment: .leading)
            Text(labels.middle)
                .frame(maxWidth: .infinity, alignment: .center)
            Text(labels.trailing)
                .frame(maxWidth: .infinity, alignment: .trailing)
        }
        .font(.system(size: 9.5))
        .monospacedDigit()
        .foregroundStyle(subtleLabelColor)
        .lineLimit(1)
        .padding(.horizontal, 2)
        .frame(height: Layout.axisHeight)
    }

    private var primaryValueText: String {
        if let bucket = hoveredBucket {
            return TokenFormatter.short(bucket.usage.total)
        }
        if let timeline {
            return TokenFormatter.totalHeadline(timeline.total)
        }
        return "—"
    }

    private var primaryUnitText: String {
        timeline == nil ? "" : "tokens"
    }

    private var timeHeaderText: String {
        if let timeline, let bucket = hoveredBucket {
            return TokenFormatter.bucketLabel(for: bucket, in: timeline)
        }
        return TokenFormatter.title(for: window)
    }

    private var axisLabels: (leading: String, middle: String, trailing: String) {
        guard let timeline else { return (" ", " ", " ") }
        return TokenFormatter.axisLabels(for: timeline)
    }

    private var accessibilitySummary: String {
        guard let timeline else {
            return "Token usage chart for \(TokenFormatter.title(for: window)), loading"
        }
        let totalText = TokenFormatter.totalHeadline(timeline.total)
        return "\(totalText) tokens in \(TokenFormatter.title(for: window))"
    }

    private func drawChart(in context: inout GraphicsContext, size: CGSize) {
        let minX = Layout.horizontalInset
        let maxX = max(minX, size.width - Layout.horizontalInset)
        let topY = Layout.topInset
        let baselineY = max(topY, size.height - Layout.bottomInset)
        let midY = (topY + baselineY) / 2

        let gridColor = colorScheme == .dark ? Color.white : Color.black

        // Reference gridlines: top ceiling, midpoint, and zero baseline.
        let dashStyle = StrokeStyle(lineWidth: 0.5, dash: [2, 3])
        var topLine = Path()
        topLine.move(to: CGPoint(x: minX, y: topY))
        topLine.addLine(to: CGPoint(x: maxX, y: topY))
        context.stroke(topLine, with: .color(gridColor.opacity(colorScheme == .dark ? 0.11 : 0.09)), style: dashStyle)

        var midLine = Path()
        midLine.move(to: CGPoint(x: minX, y: midY))
        midLine.addLine(to: CGPoint(x: maxX, y: midY))
        context.stroke(midLine, with: .color(gridColor.opacity(colorScheme == .dark ? 0.07 : 0.06)), style: dashStyle)

        var baseLine = Path()
        baseLine.move(to: CGPoint(x: minX, y: baselineY))
        baseLine.addLine(to: CGPoint(x: maxX, y: baselineY))
        context.stroke(
            baseLine,
            with: .color(gridColor.opacity(colorScheme == .dark ? 0.15 : 0.12)),
            style: StrokeStyle(lineWidth: 0.5)
        )

        guard let timeline, !timeline.buckets.isEmpty else { return }

        let maxTokens = timeline.maxBucketTokens
        let ceiling = maxTokens > 0 ? Self.niceCeiling(for: maxTokens) : 1.0
        let points = Self.chartPoints(
            for: timeline.buckets,
            ceiling: ceiling,
            minX: minX,
            maxX: maxX,
            topY: topY,
            baselineY: baselineY
        )

        let linePath = Self.monotoneCurvePath(through: points)

        if maxTokens > 0, let first = points.first, let last = points.last {
            var areaPath = linePath
            areaPath.addLine(to: CGPoint(x: last.x, y: baselineY))
            areaPath.addLine(to: CGPoint(x: first.x, y: baselineY))
            areaPath.closeSubpath()

            let topOpacity = colorScheme == .dark ? 0.28 : 0.21
            let midOpacity = colorScheme == .dark ? 0.08 : 0.055
            context.fill(
                areaPath,
                with: .linearGradient(
                    Gradient(stops: [
                        .init(color: lineColor.opacity(topOpacity), location: 0),
                        .init(color: lineColor.opacity(midOpacity), location: 0.72),
                        .init(color: lineColor.opacity(0.0), location: 1),
                    ]),
                    startPoint: CGPoint(x: 0, y: topY),
                    endPoint: CGPoint(x: 0, y: baselineY)
                )
            )
        }

        let startColor = Self.blendedAccentColor(at: 0, isDark: colorScheme == .dark)
        let endColor = Self.blendedAccentColor(at: 1, isDark: colorScheme == .dark)

        context.stroke(
            linePath,
            with: maxTokens > 0
                ? .linearGradient(
                    Gradient(colors: [startColor, endColor]),
                    startPoint: CGPoint(x: minX, y: 0),
                    endPoint: CGPoint(x: maxX, y: 0)
                )
                : .color(lineColor.opacity(0.45)),
            style: StrokeStyle(lineWidth: maxTokens > 0 ? 1.85 : 1.25, lineCap: .round, lineJoin: .round)
        )

        let dotBorderColor = colorScheme == .dark ? Color(white: 0.14) : Color.white

        if let index = activeIndex, points.indices.contains(index) {
            let point = points[index]
            let accent = activeAccentColor

            // Vertical crosshair rule anchored to the active bucket.
            var rule = Path()
            rule.move(to: CGPoint(x: point.x, y: topY - 2))
            rule.addLine(to: CGPoint(x: point.x, y: baselineY))
            context.stroke(
                rule,
                with: .linearGradient(
                    Gradient(stops: [
                        .init(color: accent.opacity(0.18), location: 0),
                        .init(color: accent.opacity(0.68), location: 0.5),
                        .init(color: accent.opacity(0.28), location: 1),
                    ]),
                    startPoint: CGPoint(x: point.x, y: topY - 2),
                    endPoint: CGPoint(x: point.x, y: baselineY)
                ),
                style: StrokeStyle(lineWidth: 1)
            )

            // Faint horizontal value guide to left edge when non-zero.
            if timeline.buckets[index].usage.total > 0 {
                var guide = Path()
                guide.move(to: CGPoint(x: minX, y: point.y))
                guide.addLine(to: CGPoint(x: point.x, y: point.y))
                context.stroke(
                    guide,
                    with: .color(accent.opacity(0.32)),
                    style: StrokeStyle(lineWidth: 0.75, dash: [2, 2.5])
                )
            }

            // Layered soft glow halo + crisp inner dot.
            let outerHalo = CGRect(x: point.x - 7.5, y: point.y - 7.5, width: 15, height: 15)
            context.fill(Path(ellipseIn: outerHalo), with: .color(accent.opacity(0.16)))

            let innerHalo = CGRect(x: point.x - 5.25, y: point.y - 5.25, width: 10.5, height: 10.5)
            context.fill(Path(ellipseIn: innerHalo), with: .color(accent.opacity(0.24)))

            let dotRect = CGRect(x: point.x - 3.5, y: point.y - 3.5, width: 7, height: 7)
            context.fill(Path(ellipseIn: dotRect), with: .color(accent))
            context.stroke(Path(ellipseIn: dotRect), with: .color(dotBorderColor), lineWidth: 1.5)
        } else if maxTokens > 0, let last = points.last {
            // Subtle terminal anchor dot at "Now".
            let haloRect = CGRect(x: last.x - 4.5, y: last.y - 4.5, width: 9, height: 9)
            context.fill(Path(ellipseIn: haloRect), with: .color(endColor.opacity(0.20)))

            let dotRect = CGRect(x: last.x - 2.25, y: last.y - 2.25, width: 4.5, height: 4.5)
            context.fill(Path(ellipseIn: dotRect), with: .color(endColor))
            context.stroke(Path(ellipseIn: dotRect), with: .color(dotBorderColor), lineWidth: 1)
        }
    }

    private static func blendedAccentColor(at fraction: CGFloat, isDark: Bool) -> Color {
        let t = min(max(fraction, 0), 1)
        // Interpolates smoothly from Apple systemCyan to systemBlue for the given appearance.
        let start = isDark ? (r: 0.392, g: 0.824, b: 1.0) : (r: 0.196, g: 0.678, b: 0.902)
        let end = isDark ? (r: 0.039, g: 0.518, b: 1.0) : (r: 0.0, g: 0.478, b: 1.0)
        return Color(
            red: start.r + (end.r - start.r) * Double(t),
            green: start.g + (end.g - start.g) * Double(t),
            blue: start.b + (end.b - start.b) * Double(t)
        )
    }

    static func niceCeiling(for maxValue: Int) -> Double {
        guard maxValue > 0 else { return 1 }
        let target = Double(maxValue) * 1.1
        let magnitude = pow(10, floor(log10(target)))
        let normalized = target / magnitude
        let steps: [Double] = [1.0, 1.2, 1.5, 2.0, 2.5, 3.0, 4.0, 5.0, 6.0, 8.0, 10.0]
        let step = steps.first { $0 >= normalized } ?? 10.0
        return max(1, step * magnitude)
    }

    static func chartPoints(
        for buckets: [TokenTimeline.Bucket],
        ceiling: Double,
        minX: CGFloat,
        maxX: CGFloat,
        topY: CGFloat,
        baselineY: CGFloat
    ) -> [CGPoint] {
        guard !buckets.isEmpty else { return [] }
        let usableWidth = maxX - minX
        let usableHeight = baselineY - topY

        if buckets.count == 1 {
            let fraction = min(max(Double(buckets[0].usage.total) / ceiling, 0), 1)
            let y = baselineY - CGFloat(fraction) * usableHeight
            return [CGPoint(x: minX, y: y), CGPoint(x: maxX, y: y)]
        }

        let denominator = CGFloat(buckets.count - 1)
        return buckets.enumerated().map { index, bucket in
            let x = minX + (CGFloat(index) / denominator) * usableWidth
            let fraction = min(max(Double(bucket.usage.total) / ceiling, 0), 1)
            let y = baselineY - CGFloat(fraction) * usableHeight
            return CGPoint(x: x, y: y)
        }
    }

    static func nearestBucketIndex(forX x: CGFloat, bucketCount: Int, width: CGFloat) -> Int {
        guard bucketCount > 1 else { return 0 }
        let minX = Layout.horizontalInset
        let maxX = max(minX, width - Layout.horizontalInset)
        let usableWidth = max(1, maxX - minX)
        let normalized = min(max((x - minX) / usableWidth, 0), 1)
        return Int((normalized * CGFloat(bucketCount - 1)).rounded())
    }

    /// Fritsch-Carlson monotone cubic Hermite spline: smooth curves guaranteed never to overshoot extrema or dip below zero.
    static func monotoneCurvePath(through points: [CGPoint]) -> Path {
        var path = Path()
        guard let first = points.first else { return path }
        path.move(to: first)

        let count = points.count
        if count == 1 {
            path.addLine(to: first)
            return path
        }
        if count == 2 {
            path.addLine(to: points[1])
            return path
        }

        var dx = [CGFloat](repeating: 0, count: count - 1)
        var dy = [CGFloat](repeating: 0, count: count - 1)
        var secant = [CGFloat](repeating: 0, count: count - 1)

        for i in 0..<(count - 1) {
            dx[i] = points[i + 1].x - points[i].x
            dy[i] = points[i + 1].y - points[i].y
            secant[i] = dx[i] > 0 ? dy[i] / dx[i] : 0
        }

        var tangent = [CGFloat](repeating: 0, count: count)
        tangent[0] = secant[0]
        tangent[count - 1] = secant[count - 2]

        for i in 1..<(count - 1) {
            if secant[i - 1] * secant[i] <= 0 {
                tangent[i] = 0
            } else {
                let w1 = 2 * dx[i] + dx[i - 1]
                let w2 = dx[i] + 2 * dx[i - 1]
                tangent[i] = (w1 + w2) / (w1 / secant[i - 1] + w2 / secant[i])
            }
        }

        for i in 0..<(count - 1) {
            if secant[i] == 0 {
                tangent[i] = 0
                tangent[i + 1] = 0
            } else {
                let alpha = tangent[i] / secant[i]
                let beta = tangent[i + 1] / secant[i]
                if alpha < 0 { tangent[i] = 0 }
                if beta < 0 { tangent[i + 1] = 0 }
                let radiusSquared = alpha * alpha + beta * beta
                if radiusSquared > 9 {
                    let scale = 3 / sqrt(radiusSquared)
                    tangent[i] = scale * alpha * secant[i]
                    tangent[i + 1] = scale * beta * secant[i]
                }
            }
        }

        for i in 0..<(count - 1) {
            let step = dx[i] / 3
            let control1 = CGPoint(x: points[i].x + step, y: points[i].y + tangent[i] * step)
            let control2 = CGPoint(x: points[i + 1].x - step, y: points[i + 1].y - tangent[i + 1] * step)
            path.addCurve(to: points[i + 1], control1: control1, control2: control2)
        }

        return path
    }
}

private struct PlotHoverOverlay: NSViewRepresentable {
    var onHover: (CGPoint?) -> Void

    func makeNSView(context: Context) -> TrackingNSView {
        let view = TrackingNSView()
        view.onHover = onHover
        return view
    }

    func updateNSView(_ nsView: TrackingNSView, context: Context) {
        nsView.onHover = onHover
    }

    final class TrackingNSView: NSView {
        var onHover: ((CGPoint?) -> Void)?
        private var trackingArea: NSTrackingArea?

        override var isFlipped: Bool { true }

        override func acceptsFirstMouse(for event: NSEvent?) -> Bool { true }

        override func updateTrackingAreas() {
            super.updateTrackingAreas()
            if let trackingArea { removeTrackingArea(trackingArea) }
            let area = NSTrackingArea(
                rect: .zero,
                options: [
                    .mouseEnteredAndExited,
                    .mouseMoved,
                    .activeAlways,
                    .inVisibleRect,
                    .enabledDuringMouseDrag,
                ],
                owner: self,
                userInfo: nil
            )
            addTrackingArea(area)
            trackingArea = area
            syncCurrentPointerLocation()
        }

        override func viewWillMove(toWindow newWindow: NSWindow?) {
            super.viewWillMove(toWindow: newWindow)
            if newWindow == nil {
                Task { @MainActor [weak self] in
                    self?.onHover?(nil)
                }
            }
        }

        override func viewDidMoveToWindow() {
            super.viewDidMoveToWindow()
            syncCurrentPointerLocation()
        }

        override func mouseEntered(with event: NSEvent) {
            report(event: event)
        }

        override func mouseMoved(with event: NSEvent) {
            report(event: event)
        }

        override func mouseDown(with event: NSEvent) {
            report(event: event)
        }

        override func mouseDragged(with event: NSEvent) {
            report(event: event)
        }

        override func mouseExited(with event: NSEvent) {
            onHover?(nil)
        }

        private func report(event: NSEvent) {
            let point = convert(event.locationInWindow, from: nil)
            if bounds.contains(point) {
                onHover?(point)
            } else {
                onHover?(nil)
            }
        }

        private func syncCurrentPointerLocation() {
            Task { @MainActor [weak self] in
                guard let self, let window = self.window else { return }
                let windowPoint = window.convertPoint(fromScreen: NSEvent.mouseLocation)
                let point = self.convert(windowPoint, from: nil)
                if self.bounds.contains(point) {
                    self.onHover?(point)
                }
            }
        }
    }
}
