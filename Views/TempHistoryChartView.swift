import SwiftUI
import Charts
import AppKit
import UniformTypeIdentifiers

struct TempHistoryChartView: View {
    let sensor: TriggerRule.SensorType
    let history: [TempRecord]
    var onExportCSV: (() -> String)? = nil
    let onClose: () -> Void

    @State private var hoveredPoint: ChartPoint? = nil
    @State private var stats: ChartStats = .empty
    @State private var showRPMOverlay: Bool = true

    /// Maximum rendered chart points (~240 points across ~700pt chart width).
    /// Full-resolution points remain in `stats.allPoints` for exact statistics and O(log N) hover inspection.
    private static let maxDisplayPoints = 240

    struct ChartPoint: Identifiable, Equatable {
        let id: TimeInterval
        let time: Date
        let value: Double
        let fanRPM: Int?
        var scaledRPM: Double?
    }

    struct ChartStats {
        let allPoints: [ChartPoint]
        let displayPoints: [ChartPoint]
        let min: Double
        let max: Double
        let avg: Double
        let maxRPM: Int
        let hasRPMData: Bool

        static let empty = ChartStats(
            allPoints: [],
            displayPoints: [],
            min: 0,
            max: 0,
            avg: 0,
            maxRPM: 0,
            hasRPMData: false
        )
    }

    private static let timeFormatter: DateFormatter = {
        let f = DateFormatter()
        f.timeStyle = .short
        f.dateStyle = .none
        return f
    }()

    var sensorColor: Color {
        switch sensor {
        case .cpu: return .orange
        case .gpu: return .indigo
        case .battery: return .green
        case .thermalPressure: return .red
        }
    }

    var sensorIconName: String {
        switch sensor {
        case .cpu: return "cpu"
        case .gpu: return "gauge.with.needle"
        case .battery: return "battery.100.bolt"
        case .thermalPressure: return "thermometer.high"
        }
    }

    var sensorName: String {
        switch sensor {
        case .cpu: return "CPU"
        case .gpu: return "GPU"
        case .battery: return "Battery"
        case .thermalPressure: return "Thermal"
        }
    }

    private func valueForSensor(_ record: TempRecord) -> Double? {
        switch sensor {
        case .cpu: return record.cpu
        case .gpu: return record.gpu
        case .battery: return record.battery
        case .thermalPressure: return nil
        }
    }

    private func recomputeStats() {
        var points: [ChartPoint] = []
        points.reserveCapacity(history.count)

        var minVal = Double.greatestFiniteMagnitude
        var maxVal = -Double.greatestFiniteMagnitude
        var sumVal: Double = 0
        var maxRPM = 0
        var hasRPM = false

        for record in history {
            guard let val = valueForSensor(record) else { continue }
            points.append(ChartPoint(
                id: record.id,
                time: record.timestamp,
                value: val,
                fanRPM: record.fanRPM,
                scaledRPM: nil
            ))
            if val < minVal { minVal = val }
            if val > maxVal { maxVal = val }
            sumVal += val
            if let rpm = record.fanRPM {
                hasRPM = true
                if rpm > maxRPM { maxRPM = rpm }
            }
        }

        guard !points.isEmpty else {
            stats = .empty
            hoveredPoint = nil
            return
        }

        if hasRPM {
            let tempSpan = max(maxVal - minVal, 10.0)
            let rpmCeiling = max(Double(maxRPM), 6000.0)
            for i in points.indices {
                if let rpm = points[i].fanRPM {
                    let ratio = min(max(Double(rpm) / rpmCeiling, 0.0), 1.0)
                    points[i].scaledRPM = minVal + ratio * tempSpan
                }
            }
        }

        let display = Self.downsamplePeakPreserving(points, targetCount: Self.maxDisplayPoints)

        stats = ChartStats(
            allPoints: points,
            displayPoints: display,
            min: minVal,
            max: maxVal,
            avg: sumVal / Double(points.count),
            maxRPM: maxRPM,
            hasRPMData: hasRPM
        )
    }

    /// Peak-preserving Min/Max bucket downsampling: retains exact first/last points plus the minimum
    /// and maximum temperature sample in each time bucket so spikes are never visually smoothed away.
    private static func downsamplePeakPreserving(_ points: [ChartPoint], targetCount: Int) -> [ChartPoint] {
        let n = points.count
        guard n > targetCount, targetCount >= 8 else { return points }

        let bucketCount = max(2, (targetCount - 2) / 2)
        var result: [ChartPoint] = []
        result.reserveCapacity(bucketCount * 2 + 2)
        result.append(points[0])

        let innerCount = n - 2
        for b in 0..<bucketCount {
            let start = 1 + (b * innerCount) / bucketCount
            let end = min(n - 1, 1 + ((b + 1) * innerCount) / bucketCount)
            guard start < end else { continue }

            var minIdx = start
            var maxIdx = start
            for i in (start + 1)..<end {
                let v = points[i].value
                if v < points[minIdx].value { minIdx = i }
                if v > points[maxIdx].value { maxIdx = i }
            }

            if minIdx == maxIdx {
                result.append(points[minIdx])
            } else if minIdx < maxIdx {
                result.append(points[minIdx])
                result.append(points[maxIdx])
            } else {
                result.append(points[maxIdx])
                result.append(points[minIdx])
            }
        }

        result.append(points[n - 1])
        return result
    }

    /// O(log N) binary search over full-resolution chronologically sorted chart points.
    private func nearestPoint(to date: Date, in points: [ChartPoint]) -> ChartPoint? {
        guard !points.isEmpty else { return nil }
        let target = date.timeIntervalSinceReferenceDate
        var low = 0
        var high = points.count - 1

        while low < high {
            let mid = (low + high) / 2
            if points[mid].id < target {
                low = mid + 1
            } else {
                high = mid
            }
        }

        if low == 0 { return points[0] }
        let prev = points[low - 1]
        let curr = points[low]
        return abs(prev.id - target) <= abs(curr.id - target) ? prev : curr
    }

    private func updateHover(at x: CGFloat, proxy: ChartProxy) {
        guard let date: Date = proxy.value(atX: x),
              let closest = nearestPoint(to: date, in: stats.allPoints) else {
            return
        }
        if hoveredPoint?.id != closest.id {
            hoveredPoint = closest
        }
    }

    private func exportCSV() {
        guard let generator = onExportCSV else { return }
        let panel = NSSavePanel()
        panel.allowedContentTypes = [.commaSeparatedText]
        panel.nameFieldStringValue = "macFanControl-history.csv"
        if panel.runModal() == .OK, let url = panel.url {
            let csvContent = generator()
            try? csvContent.write(to: url, atomically: true, encoding: .utf8)
        }
    }

    var body: some View {
        let allPoints = stats.allPoints

        VStack(spacing: 14) {
            // Header: Title + RPM Overlay Toggle + CSV Export + Close button
            HStack(spacing: 10) {
                HStack(spacing: 8) {
                    Image(systemName: sensorIconName)
                        .foregroundColor(sensorColor)
                        .font(.system(size: 14, weight: .bold))
                    Text("\(sensorName) temperature history")
                        .font(.system(size: 12, weight: .semibold))
                        .foregroundColor(.white)
                }

                Spacer()

                if stats.hasRPMData {
                    Button(action: { showRPMOverlay.toggle() }) {
                        HStack(spacing: 4) {
                            Image(systemName: "fan.fill")
                                .font(.system(size: 9))
                            Text("RPM Overlay")
                                .font(.system(size: 10, weight: .medium))
                        }
                        .foregroundColor(showRPMOverlay ? .cyan : .gray)
                        .padding(.horizontal, 8)
                        .padding(.vertical, 4)
                        .background(showRPMOverlay ? Color.cyan.opacity(0.16) : Color.white.opacity(0.05))
                        .cornerRadius(6)
                    }
                    .buttonStyle(PlainButtonStyle())
                }

                if onExportCSV != nil && !allPoints.isEmpty {
                    Button(action: exportCSV) {
                        HStack(spacing: 4) {
                            Image(systemName: "square.and.arrow.up")
                                .font(.system(size: 9))
                            Text("CSV")
                                .font(.system(size: 10, weight: .medium))
                        }
                        .foregroundColor(.white.opacity(0.8))
                        .padding(.horizontal, 8)
                        .padding(.vertical, 4)
                        .background(Color.white.opacity(0.06))
                        .cornerRadius(6)
                    }
                    .buttonStyle(PlainButtonStyle())
                    .help("Export temperature & RPM history as CSV")
                }

                Button(action: onClose) {
                    Image(systemName: "xmark")
                        .font(.system(size: 10, weight: .bold))
                        .foregroundColor(.gray)
                        .padding(6)
                        .background(Color.white.opacity(0.06))
                        .clipShape(Circle())
                }
                .buttonStyle(PlainButtonStyle())
            }

            if allPoints.isEmpty {
                VStack(spacing: 12) {
                    Image(systemName: "chart.xyaxis.line")
                        .font(.system(size: 24))
                        .foregroundColor(.gray.opacity(0.5))
                    Text("No temperature data recorded.")
                        .font(.system(size: 12))
                        .foregroundColor(.gray)
                }
                .frame(height: 160)
                .frame(maxWidth: .infinity)
                .background(Color.black.opacity(0.15))
                .cornerRadius(8)
            } else {
                // Statistics Row
                HStack(spacing: 20) {
                    StatItem(title: "current", value: String(format: "%.1f°C", allPoints.last?.value ?? 0), color: sensorColor)
                    StatItem(title: "average", value: String(format: "%.1f°C", stats.avg), color: .white.opacity(0.8))
                    StatItem(title: "min / max", value: String(format: "%.1f°C / %.1f°C", stats.min, stats.max), color: .white.opacity(0.8))
                    if stats.hasRPMData {
                        StatItem(title: "peak rpm", value: "\(stats.maxRPM)", color: .cyan)
                    }

                    Spacer()

                    if let hovered = hoveredPoint {
                        HStack(spacing: 6) {
                            Circle().fill(sensorColor).frame(width: 6, height: 6)
                            Text("\(Self.timeFormatter.string(from: hovered.time)):")
                                .font(.system(size: 10, weight: .medium))
                                .foregroundColor(.gray)
                            Text(String(format: "%.1f°C", hovered.value))
                                .font(.system(size: 11, weight: .bold))
                                .foregroundColor(.white)
                            if let rpm = hovered.fanRPM {
                                Text("· \(rpm) RPM")
                                    .font(.system(size: 10, weight: .semibold, design: .monospaced))
                                    .foregroundColor(.cyan)
                            }
                        }
                        .padding(.horizontal, 8)
                        .padding(.vertical, 4)
                        .background(Color.white.opacity(0.06))
                        .cornerRadius(6)
                    }
                }

                // Isolated Equatable Swift Chart: NEVER rebuilds marks on 120Hz mouse hover!
                HistoryMarksChartView(
                    points: stats.displayPoints,
                    sensorColor: sensorColor,
                    showRPMOverlay: showRPMOverlay
                )
                .equatable()
                .chartOverlay { proxy in
                    GeometryReader { geo in
                        let plotFrame = geo[proxy.plotAreaFrame]
                        ZStack(alignment: .topLeading) {
                            if let hovered = hoveredPoint,
                               let xPos = proxy.position(forX: hovered.time),
                               let yPos = proxy.position(forY: hovered.value) {
                                let absX = plotFrame.origin.x + xPos
                                let absY = plotFrame.origin.y + yPos
                                Path { path in
                                    path.move(to: CGPoint(x: absX, y: plotFrame.minY))
                                    path.addLine(to: CGPoint(x: absX, y: plotFrame.maxY))
                                }
                                .stroke(Color.white.opacity(0.25), style: StrokeStyle(lineWidth: 1, dash: [4]))
                                .allowsHitTesting(false)

                                Circle()
                                    .fill(Color.white)
                                    .frame(width: 8, height: 8)
                                    .position(x: absX, y: absY)
                                    .allowsHitTesting(false)
                            }

                            Rectangle()
                                .fill(Color.clear)
                                .contentShape(Rectangle())
                                .gesture(
                                    DragGesture(minimumDistance: 0)
                                        .onChanged { value in
                                            updateHover(at: value.location.x - plotFrame.origin.x, proxy: proxy)
                                        }
                                        .onEnded { _ in
                                            hoveredPoint = nil
                                        }
                                )
                                .onContinuousHover { phase in
                                    switch phase {
                                    case .active(let location):
                                        updateHover(at: location.x - plotFrame.origin.x, proxy: proxy)
                                    case .ended:
                                        hoveredPoint = nil
                                    }
                                }
                        }
                    }
                }
                .frame(height: 165)
            }
        }
        .padding(16)
        .background(Color.white.opacity(0.02))
        .cornerRadius(12)
        .overlay(
            RoundedRectangle(cornerRadius: 12)
                .stroke(Color.white.opacity(0.05), lineWidth: 1)
        )
        .onAppear {
            recomputeStats()
        }
        .onChange(of: history) { _ in
            recomputeStats()
        }
        .onChange(of: sensor) { _ in
            hoveredPoint = nil
            recomputeStats()
        }
    }
}

// MARK: - Isolated Equatable Chart Marks Subview (Immune to Hover State Mutations)
private struct HistoryMarksChartView: View, Equatable {
    let points: [TempHistoryChartView.ChartPoint]
    let sensorColor: Color
    let showRPMOverlay: Bool

    var body: some View {
        Chart {
            ForEach(points) { point in
                LineMark(
                    x: .value("Time", point.time),
                    y: .value("Temperature", point.value),
                    series: .value("Series", "Temp")
                )
                .foregroundStyle(sensorColor)
                .interpolationMethod(.monotone)

                AreaMark(
                    x: .value("Time", point.time),
                    y: .value("Temperature", point.value)
                )
                .interpolationMethod(.monotone)
                .foregroundStyle(
                    LinearGradient(
                        colors: [sensorColor.opacity(0.2), sensorColor.opacity(0.0)],
                        startPoint: .top,
                        endPoint: .bottom
                    )
                )

                if showRPMOverlay, let scaledRPM = point.scaledRPM {
                    LineMark(
                        x: .value("Time", point.time),
                        y: .value("Fan RPM", scaledRPM),
                        series: .value("Series", "RPM")
                    )
                    .foregroundStyle(Color.cyan.opacity(0.75))
                    .lineStyle(StrokeStyle(lineWidth: 1.5, dash: [4, 2]))
                    .interpolationMethod(.monotone)
                }
            }
        }
        .chartXAxis {
            AxisMarks { _ in
                AxisGridLine(stroke: StrokeStyle(lineWidth: 0.5))
                    .foregroundStyle(Color.white.opacity(0.05))
                AxisValueLabel()
                    .foregroundStyle(Color.gray)
                    .font(.system(size: 9))
            }
        }
        .chartYAxis {
            AxisMarks { value in
                AxisGridLine(stroke: StrokeStyle(lineWidth: 0.5))
                    .foregroundStyle(Color.white.opacity(0.05))
                if let tempVal = value.as(Double.self) {
                    AxisValueLabel {
                        Text(String(format: "%.0f°C", tempVal))
                            .foregroundColor(.gray)
                            .font(.system(size: 9))
                    }
                }
            }
        }
    }
}

// MARK: - Mini Stats Component
struct StatItem: View, Equatable {
    let title: String
    let value: String
    let color: Color

    var body: some View {
        VStack(alignment: .leading, spacing: 2) {
            Text(title)
                .font(.system(size: 8, weight: .medium))
                .foregroundColor(.gray)
            Text(value)
                .font(.system(size: 11, weight: .medium))
                .foregroundColor(color)
        }
    }
}
