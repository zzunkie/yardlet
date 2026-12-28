import SwiftUI

private struct HarnessModelNamesKey: EnvironmentKey {
    static let defaultValue: HarnessModelNames? = nil
}

extension EnvironmentValues {
    var harnessModelNames: HarnessModelNames? {
        get { self[HarnessModelNamesKey.self] }
        set { self[HarnessModelNamesKey.self] = newValue }
    }
}

struct HarnessModelLabel: View {
    let model: String?

    @Environment(\.harnessModelNames) private var names
    @Environment(\.yardletInterfaceScale) private var interfaceScale

    var body: some View {
        if let names {
            Text(names.label(model: model))
                .font(.system(size: 11 * interfaceScale))
                .foregroundStyle(ConversationDesign.tertiary)
                .lineLimit(1)
                .fixedSize()
                .accessibilityLabel(names.label(model: model))
        }
    }
}
