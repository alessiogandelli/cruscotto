import SwiftUI

struct Card<Content: View>: View {
    var padding: CGFloat = 14
    var radius: CGFloat = Theme.cardRadius
    @ViewBuilder var content: () -> Content

    var body: some View {
        content()
            .padding(padding)
            .frame(maxWidth: .infinity, alignment: .leading)
            .background(
                RoundedRectangle(cornerRadius: radius, style: .continuous)
                    .fill(Theme.surface)
            )
            .overlay(
                RoundedRectangle(cornerRadius: radius, style: .continuous)
                    .strokeBorder(Theme.borderSoft, lineWidth: 1)
            )
    }
}

struct Panel<Content: View>: View {
    let title: String
    let subtitle: String?
    let fillHeight: Bool
    let content: Content

    init(_ title: String, subtitle: String? = nil, fillHeight: Bool = false, @ViewBuilder content: () -> Content) {
        self.title = title
        self.subtitle = subtitle
        self.fillHeight = fillHeight
        self.content = content()
    }

    var body: some View {
        VStack(alignment: .leading, spacing: 8) {
            VStack(alignment: .leading, spacing: 2) {
                Text(title)
                    .font(Theme.sans(13, weight: .semibold))
                    .foregroundStyle(Theme.text)
                if let subtitle, !subtitle.isEmpty {
                    Text(subtitle)
                        .font(Theme.sans(11))
                        .foregroundStyle(Theme.muted)
                        .lineLimit(1)
                        .truncationMode(.tail)
                }
            }
            content
        }
        .padding(14)
        .frame(maxWidth: .infinity, alignment: .leading)
        .background(
            RoundedRectangle(cornerRadius: Theme.cardRadius, style: .continuous).fill(Theme.surface)
        )
        .overlay(
            RoundedRectangle(cornerRadius: Theme.cardRadius, style: .continuous).strokeBorder(Theme.borderSoft, lineWidth: 1)
        )
        .frame(maxHeight: fillHeight ? .infinity : nil, alignment: .topLeading)
    }
}

struct Dot: View {
    let tone: Tone
    var live: Bool = false

    var body: some View {
        Circle()
            .fill(tone.color)
            .frame(width: 6, height: 6)
            .background(
                Circle().fill(tone.soft).frame(width: 12, height: 12)
            )
    }
}

struct Chip: View {
    let text: String
    var tone: Tone = .muted
    var mono: Bool = false

    var body: some View {
        Text(text)
            .font(mono ? Theme.mono(10.5, weight: .medium) : Theme.sans(11, weight: .medium))
            .foregroundStyle(tone == .muted ? Theme.muted : tone.color)
            .padding(.horizontal, 7)
            .padding(.vertical, 2.5)
            .background(
                RoundedRectangle(cornerRadius: Theme.controlRadius, style: .continuous)
                    .fill(tone == .muted ? Theme.subtleFill : tone.soft)
            )
            .overlay(
                RoundedRectangle(cornerRadius: Theme.controlRadius, style: .continuous)
                    .strokeBorder(tone == .muted ? Theme.borderSoft : tone.color.opacity(0.22), lineWidth: 1)
            )
            .fixedSize()
    }
}

struct MiniBar: View {
    let fraction: Double
    var color: Color = Theme.primary
    var width: CGFloat = 70

    var body: some View {
        GeometryReader { geometry in
            ZStack(alignment: .leading) {
                Capsule().fill(Theme.track)
                Capsule()
                    .fill(color)
                    .frame(width: max(2, geometry.size.width * min(1, max(0, fraction))))
            }
        }
        .frame(width: width, height: 5)
    }
}

struct GaugeBar: View {
    let fraction: Double
    var tone: Tone = .neutral
    var color: Color? = nil

    var body: some View {
        GeometryReader { geometry in
            ZStack(alignment: .leading) {
                Capsule().fill(Theme.track)
                Capsule()
                    .fill(color ?? (tone == .neutral ? Theme.primary : tone.color))
                    .frame(width: max(2, geometry.size.width * min(1, max(0, fraction))))
            }
        }
        .frame(height: 6)
    }
}

struct StatCell: View {
    let label: String
    let value: String
    var sub: Text? = nil

    var body: some View {
        VStack(alignment: .leading, spacing: 2) {
            Text(label)
                .font(Theme.sans(11, weight: .medium))
                .foregroundStyle(Theme.muted2)
                .lineLimit(1)
            Text(value)
                .font(Theme.mono(20, weight: .semibold))
                .foregroundStyle(Theme.text)
                .lineLimit(1)
                .minimumScaleFactor(0.8)
            if let sub {
                sub.font(Theme.sans(11))
                    .foregroundStyle(Theme.muted)
                    .lineLimit(1)
                    .truncationMode(.tail)
            }
        }
        .padding(12)
        .frame(maxWidth: .infinity, alignment: .leading)
        .background(
            RoundedRectangle(cornerRadius: Theme.cardRadius, style: .continuous).fill(Theme.surface)
        )
        .overlay(
            RoundedRectangle(cornerRadius: Theme.cardRadius, style: .continuous).strokeBorder(Theme.borderSoft, lineWidth: 1)
        )
    }
}

struct KpiCard: View {
    let label: String
    let value: String
    var unit: String = ""
    let sub: Text
    var tone: Tone = .neutral
    var spark: [Double?] = []
    var trend: Trend? = nil

    var body: some View {
        VStack(alignment: .leading, spacing: 0) {
            Text(label)
                .font(Theme.sans(11, weight: .medium))
                .foregroundStyle(Theme.muted2)
            HStack(alignment: .firstTextBaseline, spacing: 3) {
                Text(value)
                    .font(Theme.mono(27, weight: .semibold))
                    .foregroundStyle(Theme.text)
                if !unit.isEmpty {
                    Text(unit)
                        .font(Theme.sans(12, weight: .medium))
                        .foregroundStyle(Theme.muted)
                }
            }
            .padding(.top, 4)
            sub
                .font(Theme.sans(11))
                .foregroundStyle(Theme.muted)
                .lineLimit(2)
                .frame(minHeight: 28, alignment: .topLeading)
            HStack(alignment: .bottom, spacing: 8) {
                Sparkline(values: spark, color: tone == .neutral ? Theme.primary : tone.color)
                    .frame(height: 30)
                if let trend {
                    Text("\(trend.arrow) \(Fmt.number(abs(trend.change), digits: 1))%")
                        .font(Theme.mono(10))
                        .foregroundStyle(trend.color)
                        .padding(.bottom, 2)
                        .fixedSize()
                }
            }
            .padding(.top, 4)
        }
        .padding(14)
        .frame(maxWidth: .infinity, minHeight: 150, alignment: .topLeading)
        .background(
            RoundedRectangle(cornerRadius: Theme.cardRadius, style: .continuous).fill(Theme.surface)
        )
        .overlay(
            RoundedRectangle(cornerRadius: Theme.cardRadius, style: .continuous)
                .strokeBorder(tone == .warn || tone == .crit ? tone.color.opacity(0.3) : Theme.borderSoft, lineWidth: 1)
        )
    }
}

struct MiniRow<Leading: View, Trailing: View>: View {
    let leading: Leading
    let name: String
    let trailing: Trailing
    var bar: (fraction: Double, color: Color)? = nil

    init(
        name: String,
        bar: (fraction: Double, color: Color)? = nil,
        @ViewBuilder leading: () -> Leading,
        @ViewBuilder trailing: () -> Trailing
    ) {
        self.name = name
        self.bar = bar
        self.leading = leading()
        self.trailing = trailing()
    }

    var body: some View {
        HStack(spacing: 8) {
            leading
            Text(name)
                .font(Theme.sans(12))
                .foregroundStyle(Theme.text2)
                .lineLimit(1)
                .truncationMode(.tail)
                .frame(maxWidth: .infinity, alignment: .leading)
            if let bar {
                MiniBar(fraction: bar.fraction, color: bar.color)
            }
            trailing
                .font(Theme.mono(11))
                .foregroundStyle(Theme.muted)
                .frame(minWidth: 52, alignment: .trailing)
        }
        .padding(.vertical, 5)
        .overlay(alignment: .bottom) {
            Rectangle().fill(Theme.borderSoft).frame(height: 1)
        }
    }
}

struct EmptyNote: View {
    let text: String
    var body: some View {
        HStack(spacing: 6) {
            Image(systemName: "info.circle")
                .font(.system(size: 12))
            Text(text).font(Theme.sans(12))
        }
        .foregroundStyle(Theme.muted2)
        .padding(.vertical, 10)
    }
}

struct ErrorNote: View {
    let title: String
    let message: String

    var body: some View {
        HStack(alignment: .top, spacing: 8) {
            Image(systemName: "exclamationmark.triangle.fill")
                .font(.system(size: 13))
                .foregroundStyle(Theme.critical)
            VStack(alignment: .leading, spacing: 2) {
                Text(title)
                    .font(Theme.sans(12, weight: .semibold))
                    .foregroundStyle(Theme.text)
                Text(message)
                    .font(Theme.sans(11))
                    .foregroundStyle(Theme.muted)
                    .fixedSize(horizontal: false, vertical: true)
            }
        }
        .padding(12)
        .frame(maxWidth: .infinity, alignment: .leading)
        .background(
            RoundedRectangle(cornerRadius: Theme.cardRadius, style: .continuous).fill(Theme.critical.opacity(0.09))
        )
        .overlay(
            RoundedRectangle(cornerRadius: Theme.cardRadius, style: .continuous)
                .strokeBorder(Theme.critical.opacity(0.3), lineWidth: 1)
        )
    }
}

struct HealthStrip: View {
    let health: Health

    var body: some View {
        HStack(alignment: .center, spacing: 12) {
            HStack(spacing: 8) {
                Dot(tone: health.tone, live: true)
                Text(health.label)
                    .font(Theme.sans(13, weight: .semibold))
                    .foregroundStyle(Theme.text)
            }
            .frame(width: 110, alignment: .leading)

            HStack(spacing: 6) {
                ForEach(health.reasons) { reason in
                    Text(reason.text)
                        .font(Theme.sans(11))
                        .foregroundStyle(Theme.muted)
                        .lineLimit(1)
                        .padding(.horizontal, 7)
                        .padding(.vertical, 2.5)
                        .background(
                            RoundedRectangle(cornerRadius: Theme.controlRadius, style: .continuous)
                                .fill(Theme.subtleFill)
                        )
                        .overlay(
                            RoundedRectangle(cornerRadius: Theme.controlRadius, style: .continuous)
                                .strokeBorder(Theme.borderSoft, lineWidth: 1)
                        )
                }
            }
            Spacer(minLength: 8)
            Text("Measured thresholds · RAM 85/92% · CPU 85/95 °C · disk free 10/5%")
                .font(Theme.sans(10.5))
                .foregroundStyle(Theme.muted2)
                .lineLimit(1)
        }
        .padding(.horizontal, 14)
        .padding(.vertical, 11)
        .frame(maxWidth: .infinity, alignment: .leading)
        .background(
            RoundedRectangle(cornerRadius: Theme.cardRadius, style: .continuous).fill(Theme.surface)
        )
        .overlay(
            RoundedRectangle(cornerRadius: Theme.cardRadius, style: .continuous).strokeBorder(Theme.borderSoft, lineWidth: 1)
        )
    }
}

struct KeyValueGrid: View {
    let rows: [(String, String)]

    private let columns = [GridItem(.fixed(108), alignment: .leading), GridItem(.flexible(), alignment: .leading)]

    var body: some View {
        LazyVGrid(columns: columns, alignment: .leading, spacing: 4) {
            ForEach(Array(rows.enumerated()), id: \.offset) { _, row in
                Text(row.0)
                    .font(Theme.sans(11))
                    .foregroundStyle(Theme.muted2)
                Text(row.1)
                    .font(Theme.mono(11))
                    .foregroundStyle(Theme.text2)
                    .textSelection(.enabled)
            }
        }
    }
}

/// Small uppercase heading used above groups of cards.
struct SectionLabel: View {
    let text: String
    var body: some View {
        Text(text)
            .font(Theme.sans(11, weight: .semibold))
            .foregroundStyle(Theme.muted2)
    }
}
