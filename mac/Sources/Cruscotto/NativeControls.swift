import SwiftUI
import AppKit

/// Native macOS segmented control (NSSegmentedControl), used for the time
/// range and for every other mutually-exclusive choice in the app. It brings
/// the system focus ring, keyboard navigation and VoiceOver for free.
struct SegmentedControl: NSViewRepresentable {
    let labels: [String]
    var titles: [String] = []
    @Binding var selection: Int
    var accessibilityLabel: String = ""

    func makeCoordinator() -> Coordinator { Coordinator(selection: $selection) }

    func makeNSView(context: Context) -> NSSegmentedControl {
        let control = NSSegmentedControl(
            labels: labels,
            trackingMode: .selectOne,
            target: context.coordinator,
            action: #selector(Coordinator.changed(_:))
        )
        control.segmentStyle = .rounded
        control.controlSize = .small
        control.segmentDistribution = .fillEqually
        control.selectedSegment = selection
        control.setContentHuggingPriority(.required, for: .horizontal)
        control.setContentCompressionResistancePriority(.required, for: .horizontal)
        if !accessibilityLabel.isEmpty {
            control.setAccessibilityLabel(accessibilityLabel)
        }
        updateTooltips(control)
        context.coordinator.control = control
        return control
    }

    func updateNSView(_ control: NSSegmentedControl, context: Context) {
        context.coordinator.selection = $selection
        context.coordinator.control = control
        if control.segmentCount != labels.count {
            control.segmentCount = labels.count
            for (index, label) in labels.enumerated() {
                control.setLabel(label, forSegment: index)
            }
        }
        if control.selectedSegment != selection {
            control.selectedSegment = selection
        }
        if !accessibilityLabel.isEmpty {
            control.setAccessibilityLabel(accessibilityLabel)
        }
        updateTooltips(control)
    }

    func sizeThatFits(_ proposal: ProposedViewSize, nsView: NSSegmentedControl, context: Context) -> CGSize? {
        nsView.intrinsicContentSize
    }

    private func updateTooltips(_ control: NSSegmentedControl) {
        for index in 0..<min(titles.count, control.segmentCount) {
            control.setToolTip(titles[index], forSegment: index)
        }
    }

    final class Coordinator: NSObject {
        var selection: Binding<Int>
        weak var control: NSSegmentedControl?

        init(selection: Binding<Int>) {
            self.selection = selection
        }

        @objc func changed(_ sender: NSSegmentedControl) {
            guard sender.selectedSegment >= 0 else { return }
            if selection.wrappedValue != sender.selectedSegment {
                selection.wrappedValue = sender.selectedSegment
            }
        }
    }
}

/// Native NSSearchField with the system magnifier, cancel button and focus ring.
struct SearchField: NSViewRepresentable {
    @Binding var text: String
    var placeholder: String = "Search"

    func makeCoordinator() -> Coordinator { Coordinator(text: $text) }

    func makeNSView(context: Context) -> NSSearchField {
        let field = NSSearchField()
        field.placeholderString = placeholder
        field.controlSize = .small
        field.font = .systemFont(ofSize: 12)
        field.delegate = context.coordinator
        field.sendsSearchStringImmediately = true
        field.sendsWholeSearchString = false
        field.focusRingType = .default
        field.stringValue = text
        field.setContentHuggingPriority(.defaultLow, for: .horizontal)
        return field
    }

    func updateNSView(_ field: NSSearchField, context: Context) {
        context.coordinator.text = $text
        if field.stringValue != text {
            field.stringValue = text
        }
        if field.placeholderString != placeholder {
            field.placeholderString = placeholder
        }
    }

    final class Coordinator: NSObject, NSSearchFieldDelegate {
        var text: Binding<String>

        init(text: Binding<String>) {
            self.text = text
        }

        func controlTextDidChange(_ notification: Notification) {
            guard let field = notification.object as? NSSearchField else { return }
            if text.wrappedValue != field.stringValue {
                text.wrappedValue = field.stringValue
            }
        }
    }
}

/// The chart time range, as a real macOS segmented control.
struct RangeControl: View {
    let store: Store

    var body: some View {
        let current = store.range
        let binding = Binding<Int>(
            get: {
                TimeRange.all.firstIndex { $0.seconds == current } ?? 1
            },
            set: { index in
                guard TimeRange.all.indices.contains(index) else { return }
                store.setRange(TimeRange.all[index].seconds)
            }
        )
        return SegmentedControl(
            labels: TimeRange.all.map(\.label),
            titles: TimeRange.all.map { "\($0.title) · every chart" },
            selection: binding,
            accessibilityLabel: "Chart time range"
        )
        .fixedSize()
        .help("Time span used by every chart")
    }
}
