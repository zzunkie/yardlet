import SwiftUI

struct DesignSegments<Value: Hashable>: View {
    let label: String
    let options: [Value]
    @Binding var selection: Value
    let title: (Value) -> String

    var body: some View {
        ViewThatFits(in: .horizontal) {
            DesignSegmentRow(label: label, options: options, selection: $selection, title: title)
            DesignChoice(label: label, options: options, selection: $selection, title: title)
        }
    }
}

private struct DesignSegmentRow<Value: Hashable>: View {
    let label: String
    let options: [Value]
    @Binding var selection: Value
    let title: (Value) -> String

    @Environment(\.isEnabled) private var isEnabled
    @Environment(\.layoutDirection) private var layoutDirection
    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    @Environment(\.yardletInterfaceScale) private var interfaceScale

    var body: some View {
        HStack(spacing: 0) {
            ForEach(options, id: \.self) { option in
                Button { choose(option) } label: { segment(option) }
                    .buttonStyle(.plain)
                    .focusable(false)
                    .parityPointer()
            }
        }
        .padding(DesignSegmentMetrics.padding)
        .background(ParityTheme.selectedFill, in: .capsule)
        .opacity(isEnabled ? 1 : 0.4)
        .contentShape(.capsule)
        .focusable(isEnabled, interactions: .activate)
        .designFocusRing(in: Capsule())
        .onKeyPress(phases: [.down, .repeat]) { press in
            let isLeft = MacShortcut.leftItem.matches(press)
            guard isLeft || MacShortcut.rightItem.matches(press) else { return .ignored }
            move(isLeft == (layoutDirection == .leftToRight) ? -1 : 1)
            return .handled
        }
        .accessibilityRepresentation {
            Picker(label, selection: $selection) {
                ForEach(options, id: \.self) { Text(title($0)).tag($0) }
            }
            .pickerStyle(.radioGroup)
        }
    }

    private func segment(_ option: Value) -> some View {
        let isSelected = option == selection
        return ZStack {
            Text(title(option)).fontWeight(.semibold).hidden()
            Text(title(option)).fontWeight(isSelected ? .semibold : .regular)
        }
        .font(.parity(.control, scale: interfaceScale))
        .lineLimit(1)
        .fixedSize()
        .foregroundStyle(isSelected ? ParityTheme.text : ParityTheme.text2)
        .padding(.horizontal, DesignSegmentMetrics.side)
        .frame(height: DesignSegmentMetrics.height * interfaceScale)
        .background { if isSelected { Color.clear.designPlate(DesignSegmentMetrics.radius * interfaceScale, isLifted: true) } }
        .contentShape(.capsule)
    }

    private func choose(_ option: Value) {
        guard option != selection else { return }
        withAnimation(ParityMotion.settle(reduceMotion: reduceMotion)) { selection = option }
    }

    private func move(_ step: Int) {
        guard let index = options.firstIndex(of: selection), options.indices.contains(index + step) else { return }
        choose(options[index + step])
    }
}

struct DesignChoice<Value: Hashable>: View {
    let label: String
    let options: [Value]
    @Binding var selection: Value
    let title: (Value) -> String

    @State private var isHovering = false
    @Environment(\.isEnabled) private var isEnabled
    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    @Environment(\.yardletInterfaceScale) private var interfaceScale

    private var isOver: Bool { isHovering && isEnabled }

    var body: some View {
        Menu {
            Picker(label, selection: $selection) {
                ForEach(options, id: \.self) { Text(title($0)).tag($0) }
            }
            .pickerStyle(.inline)
            .labelsHidden()
        } label: {
            HStack(spacing: 7) {
                Text(title(selection)).lineLimit(1).fixedSize()
                Image(systemName: "chevron.up.chevron.down")
                    .font(.system(size: 9 * interfaceScale, weight: .semibold))
                    .foregroundStyle(ParityTheme.text2)
                    .accessibilityHidden(true)
            }
            .font(.parity(.control, weight: .medium, scale: interfaceScale))
            .foregroundStyle(ParityTheme.text)
            .padding(.leading, 13)
            .padding(.trailing, 11)
            .frame(height: DesignMetrics.small * interfaceScale)
            .background(isOver ? ParityTheme.fillHover : ParityTheme.selectedFill, in: .capsule)
            .contentShape(.capsule)
        }
        .menuStyle(.button)
        .buttonStyle(.plain)
        .menuIndicator(.hidden)
        .fixedSize()
        .designFocusRing(in: Capsule())
        .opacity(isEnabled ? 1 : 0.4)
        .parityPointer()
        .onHover { isHovering = $0 }
        .animation(ParityMotion.quick(reduceMotion: reduceMotion), value: isOver)
        .accessibilityLabel(label)
        .accessibilityValue(title(selection))
    }
}

struct DesignSwitchStyle: ToggleStyle {
    func makeBody(configuration: Configuration) -> some View {
        Toggle(configuration).toggleStyle(.switch).tint(ParityTheme.accent)
    }
}

struct DesignCheckboxStyle: ToggleStyle {
    func makeBody(configuration: Configuration) -> some View {
        Toggle(configuration).toggleStyle(.checkbox).tint(ParityTheme.accent)
    }
}

extension ToggleStyle where Self == DesignSwitchStyle {
    static var designSwitch: DesignSwitchStyle { DesignSwitchStyle() }
}

extension ToggleStyle where Self == DesignCheckboxStyle {
    static var designCheckbox: DesignCheckboxStyle { DesignCheckboxStyle() }
}

struct DesignRadioMark: View {
    let isOn: Bool

    var body: some View {
        Circle().fill(isOn ? ParityTheme.primaryActionFill : .clear)
            .overlay { if !isOn { Circle().strokeBorder(ParityTheme.strongSeparator, lineWidth: DesignMarkMetrics.border) } }
            .overlay { if isOn { Circle().fill(ParityTheme.primaryActionForeground)
                .frame(width: DesignMarkMetrics.radioDot, height: DesignMarkMetrics.radioDot) } }
            .frame(width: DesignMarkMetrics.size, height: DesignMarkMetrics.size)
            .accessibilityHidden(true)
    }
}
