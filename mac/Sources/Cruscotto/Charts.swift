import SwiftUI
import Charts

/// Compact line used inside KPI cards.
struct Sparkline: View {
    let values: [Double?]
    var color: Color = Theme.primary

    private struct Point: Identifiable {
        let id: Int
        let x: Int
        let y: Double
    }

    private var points: [Point] {
        let clean = values.enumerated().compactMap { index, value -> Point? in
            guard let value, value.isFinite else { return nil }
            return Point(id: index, x: index, y: value)
        }
        guard clean.count > 80 else { return clean }
        let step = Double(clean.count - 1) / 79
        return (0..<80).map { clean[Int((Double($0) * step).rounded())] }
    }

    var body: some View {
        GeometryReader { geometry in
            if points.count < 2 {
                Rectangle()
                    .fill(Theme.borderSoft.opacity(0.5))
                    .frame(height: 1)
                    .frame(maxHeight: .infinity, alignment: .center)
            } else {
                let low = points.map(\.y).min() ?? 0
                let high = points.map(\.y).max() ?? 1
                Chart {
                    ForEach(points) { point in
                        AreaMark(
                            x: .value("Index", point.x),
                            yStart: .value("Base", low),
                            yEnd: .value("Value", point.y)
                        )
                        .foregroundStyle(
                            LinearGradient(
                                colors: [color.opacity(0.26), color.opacity(0.02)],
                                startPoint: .top,
                                endPoint: .bottom
                            )
                        )
                        .interpolationMethod(.monotone)

                        LineMark(x: .value("Index", point.x), y: .value("Value", point.y))
                            .foregroundStyle(color)
                            .lineStyle(StrokeStyle(lineWidth: 1.2))
                            .interpolationMethod(.monotone)
                    }
                }
                .chartXAxis(.hidden)
                .chartYAxis(.hidden)
                .chartLegend(.hidden)
                .chartYScale(domain: low...max(high, low + 0.0001))
                .transaction { $0.animation = nil }
                .frame(width: geometry.size.width, height: geometry.size.height)
            }
        }
    }
}

struct ChartLine: Identifiable {
    let id = UUID()
    /// Label shown in the legend.
    let name: String
    /// Field name in the history series, e.g. "cpu_busy".
    let key: String
    let color: Color
    var area: Bool = false
    var width: CGFloat = 1.4
}

/// One or more series on a shared time axis. Swift Charts has no second Y axis,
/// so panels with different units (load, fan, power) get a companion sparkline
/// instead of a misleading overlay.
struct TimeSeriesChart: View {
    let series: HistorySeries
    var xDomain: ClosedRange<Date>? = nil
    let lines: [ChartLine]
    var height: CGFloat = 200
    var areaBase: Double = 0
    var yDomain: ClosedRange<Double>? = nil
    var yLabel: (Double) -> String = { Fmt.number($0, digits: 0) }

    private struct Point: Identifiable {
        let id: Int
        let date: Date
        let value: Double
    }

    private struct Prepared: Identifiable {
        let id: UUID
        let line: ChartLine
        let points: [Point]
    }

    private var prepared: [Prepared] {
        let data = series.sampled(maxPoints: 240)
        return lines.map { line in
            let values = data.series(line.key)
            var points: [Point] = []
            points.reserveCapacity(data.ts.count)
            for index in data.ts.indices where index < values.count {
                guard let value = values[index], value.isFinite else { continue }
                points.append(
                    Point(
                        id: index,
                        date: Date(timeIntervalSince1970: data.ts[index] / 1000),
                        value: value
                    )
                )
            }
            return Prepared(id: line.id, line: line, points: points)
        }
    }

    var body: some View {
        let data = prepared
        let hasData = data.contains { !$0.points.isEmpty }
        let chart = Chart {
            ForEach(data) { item in
                ForEach(item.points) { point in
                    if item.line.area {
                        AreaMark(
                            x: .value("Time", point.date),
                            yStart: .value("Base", areaBase),
                            yEnd: .value("Value", point.value)
                        )
                        .foregroundStyle(by: .value("Series", item.line.name))
                        .opacity(0.22)
                        .interpolationMethod(.monotone)
                    }
                    LineMark(x: .value("Time", point.date), y: .value("Value", point.value))
                        .foregroundStyle(by: .value("Series", item.line.name))
                        .lineStyle(StrokeStyle(lineWidth: item.line.width, lineCap: .round))
                        .interpolationMethod(.monotone)
                }
            }
        }
        .chartLegend(.hidden)
        .chartForegroundStyleScale(domain: lines.map(\.name), range: lines.map(\.color))
        .chartXAxis {
            AxisMarks(values: .automatic(desiredCount: 3)) { value in
                AxisGridLine().foregroundStyle(Theme.border.opacity(0.4))
                AxisValueLabel(anchor: value.index == value.count - 1 ? .topTrailing
                               : (value.index == 0 ? .topLeading : .top)) {
                    if let date = value.as(Date.self) {
                        Text(Fmt.hhmm(date))
                            .font(Theme.sans(9.5))
                            .foregroundStyle(Theme.muted2)
                    }
                }
            }
        }
        .chartYAxis {
            AxisMarks(position: .leading, values: .automatic(desiredCount: 4)) { value in
                AxisGridLine().foregroundStyle(Theme.border.opacity(0.4))
                AxisValueLabel {
                    if let number = value.as(Double.self) {
                        Text(yLabel(number))
                            .font(Theme.sans(9.5))
                            .foregroundStyle(Theme.muted2)
                    }
                }
            }
        }
        .transaction { $0.animation = nil }
        .padding(.top, 6)

        scaled(chart)
            .opacity(hasData ? 1 : 0.55)
            .padding(.horizontal, 4)
            .overlay {
                if !hasData {
                    Text("No samples in this window")
                        .font(Theme.sans(11))
                        .foregroundStyle(Theme.muted2)
                }
            }
            .frame(height: height)
    }

    @ViewBuilder
    private func scaled<Content: View>(_ content: Content) -> some View {
        if let xDomain, let yDomain {
            content.chartXScale(domain: xDomain).chartYScale(domain: yDomain)
        } else if let xDomain {
            content.chartXScale(domain: xDomain)
        } else if let yDomain {
            content.chartYScale(domain: yDomain)
        } else {
            content
        }
    }
}

private extension HistorySeries {
    /// Convenience that keeps ChartLine decoupled from the dictionary keys when
    /// the caller uses the same key as the line name is not required.
    func series(lineKey line: ChartLine) -> [Double?] { values[line.key] ?? [] }
}

struct EmptyChartPlaceholder: View {
    var body: some View {
        ZStack {
            RoundedRectangle(cornerRadius: 6)
                .fill(Theme.deep.opacity(0.5))
            Text("No samples in this window")
                .font(Theme.sans(10.5))
                .foregroundStyle(Theme.muted2)
        }
    }
}

struct ChartLegend: View {
    let items: [(name: String, color: Color)]

    var body: some View {
        HStack(spacing: 12) {
            ForEach(Array(items.enumerated()), id: \.offset) { _, item in
                HStack(spacing: 5) {
                    Circle().fill(item.color).frame(width: 6, height: 6)
                    Text(item.name)
                        .font(Theme.sans(10))
                        .foregroundStyle(Theme.muted)
                }
            }
        }
    }
}

/// Stacked bands, used for the RAM-by-workload chart. Built from explicit
/// lower/upper bounds because AreaMark does not stack on its own.
struct StackedAreaChart: View {
    struct StackGroup: Identifiable {
        let id = UUID()
        let name: String
        let key: String
        let color: Color
    }

    let series: HistorySeries
    var xDomain: ClosedRange<Date>? = nil
    let groups: [StackGroup]
    var height: CGFloat = 220

    private struct Band: Identifiable {
        let id: String
        let name: String
        let date: Date
        let low: Double
        let high: Double
        let color: Color
    }

    private var bands: [Band] {
        let data = series.sampled(maxPoints: 200)
        var out: [Band] = []
        for index in data.ts.indices {
            var cumulative = 0.0
            for (groupIndex, group) in groups.enumerated() {
                let values = data.series(group.key)
                guard index < values.count, let value = values[index], value.isFinite else { continue }
                let low = cumulative
                cumulative += value
                out.append(
                    Band(
                        id: "\(groupIndex)-\(index)",
                        name: group.name,
                        date: Date(timeIntervalSince1970: data.ts[index] / 1000),
                        low: low,
                        high: cumulative,
                        color: group.color
                    )
                )
            }
        }
        return out
    }

    var body: some View {
        let bands = bands
        let chart = Chart(bands) { band in
            AreaMark(
                x: .value("Time", band.date),
                yStart: .value("Low", band.low),
                yEnd: .value("High", band.high)
            )
            .foregroundStyle(by: .value("Group", band.name))
            .opacity(0.4)
            .interpolationMethod(.monotone)
        }
        .chartLegend(.hidden)
        .chartForegroundStyleScale(domain: groups.map(\.name), range: groups.map(\.color))
        .chartXAxis {
            AxisMarks(values: .automatic(desiredCount: 3)) { value in
                AxisGridLine().foregroundStyle(Theme.border.opacity(0.4))
                AxisValueLabel(anchor: value.index == value.count - 1 ? .topTrailing
                               : (value.index == 0 ? .topLeading : .top)) {
                    if let date = value.as(Date.self) {
                        Text(Fmt.hhmm(date))
                            .font(Theme.sans(9.5))
                            .foregroundStyle(Theme.muted2)
                    }
                }
            }
        }
        .chartYAxis {
            AxisMarks(position: .leading, values: .automatic(desiredCount: 4)) { value in
                AxisGridLine().foregroundStyle(Theme.border.opacity(0.4))
                AxisValueLabel {
                    if let number = value.as(Double.self) {
                        Text(Fmt.axisBytes(number))
                            .font(Theme.sans(9.5))
                            .foregroundStyle(Theme.muted2)
                    }
                }
            }
        }
        .transaction { $0.animation = nil }
        .padding(.top, 6)

        scaled(chart)
            .opacity(bands.isEmpty ? 0.55 : 1)
            .overlay {
                if bands.isEmpty {
                    Text("No samples in this window")
                        .font(Theme.sans(11))
                        .foregroundStyle(Theme.muted2)
                }
            }
            .frame(height: height)
    }

    @ViewBuilder
    private func scaled<Content: View>(_ content: Content) -> some View {
        if let xDomain {
            content.chartXScale(domain: xDomain)
        } else {
            content
        }
    }
}
