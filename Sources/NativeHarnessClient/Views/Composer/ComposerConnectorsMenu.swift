import SwiftUI

@MainActor
struct ComposerConnectorEnvironment: @MainActor Equatable {
    var records: [ConnectorRecord] = []
    var taskState: (ConnectorRecord) -> ConnectorTaskState = { _ in .on }
    var standInServerNames: Set<String> = []
    var setOn: ((UUID, Bool) -> Void)?
    var reconnect: ((UUID) -> Void)?
    var openSettings: (() -> Void)?
    var addConnector: (() -> Void)? = nil
    var target: Target? = nil

    struct Target: Equatable {
        let center: ObjectIdentifier?
        let taskID: UUID
        let scope: ConnectorTaskScope
    }

    static func == (lhs: Self, rhs: Self) -> Bool {
        lhs.records == rhs.records && lhs.target == rhs.target && lhs.standInServerNames == rhs.standInServerNames
            && (lhs.setOn == nil) == (rhs.setOn == nil) && (lhs.reconnect == nil) == (rhs.reconnect == nil)
            && (lhs.openSettings == nil) == (rhs.openSettings == nil)
            && (lhs.addConnector == nil) == (rhs.addConnector == nil)
    }
}

private struct ComposerConnectorEnvironmentKey: EnvironmentKey {
    static let defaultValue: ComposerConnectorEnvironment? = nil
}

extension EnvironmentValues {
    var composerConnectors: ComposerConnectorEnvironment? {
        get { self[ComposerConnectorEnvironmentKey.self] }
        set { self[ComposerConnectorEnvironmentKey.self] = newValue }
    }
}

struct ConnectorIcon: View {
    let name: String
    var presetID: String?
    var sources: ConnectorIconSources? = nil
    var size: CGFloat = 20

    @Environment(\.connectorIconStore) private var store
    @Environment(\.colorScheme) private var colorScheme
    @State private var loaded: (urls: [URL], image: NSImage)?

    private var urls: [URL] {
        (sources ?? .preset(presetID)).urls(dark: colorScheme == .dark)
    }

    var body: some View {
        let urls = urls
        let image = loaded.flatMap { $0.urls == urls ? $0.image : nil } ?? store.cachedImage(for: urls)
        Group {
            if let image {
                Image(nsImage: image)
                    .resizable()
                    .interpolation(.high)
                    .aspectRatio(contentMode: .fit)
                    .frame(width: pictureSize, height: pictureSize)
                    .clipShape(RoundedRectangle(cornerRadius: pictureSize * 0.22))
            } else if let symbol = presetID.flatMap(ConnectorPreset.preset(id:))?.symbol {
                Image(systemName: symbol)
                    .font(.system(size: size * 0.5, weight: .medium))
                    .foregroundStyle(.secondaryText)
            } else {
                Text(String(name.prefix(1)).uppercased())
                    .font(.system(size: size * 0.5, weight: .semibold))
                    .foregroundStyle(.secondaryText)
            }
        }
        .frame(width: size, height: size)
        .background {
            if isTiled || image == nil {
                RoundedRectangle(cornerRadius: size * 0.25)
                    .fill(ParityTheme.subtleFill)
                    .overlay(RoundedRectangle(cornerRadius: size * 0.25).strokeBorder(ParityTheme.separator, lineWidth: 0.5))
            }
        }
        .task(id: urls) {
            guard !urls.isEmpty, store.cachedImage(for: urls) == nil, let image = await store.image(for: urls) else { return }
            loaded = (urls, image)
        }
        .accessibilityHidden(true)
    }

    private var isTiled: Bool { size >= 20 }

    private var pictureSize: CGFloat { isTiled ? (size * 2 / 3).rounded() : size * 0.9 }
}

struct ComposerConnectorRow: View {
    @Environment(\.yardletInterfaceScale) private var interfaceScale
    let row: ComposerConnectorList.Row
    let onSwitch: ((UUID, Bool) -> Void)?
    let onReconnect: ((UUID) -> Void)?

    var body: some View {
        HStack(spacing: 8) {
            ConnectorIcon(name: row.name, presetID: row.presetID, sources: row.icons)
            VStack(alignment: .leading, spacing: 1) {
                Text(row.name)
                    .lineLimit(1)
                    .truncationMode(.middle)
                Text(row.statusText)
                    .font(.yardlet(.caption, scale: interfaceScale))
                    .foregroundStyle(statusStyle)
                    .lineLimit(1)
            }
            Spacer(minLength: 8)
            if row.canReconnect, let id = row.connectorID, let onReconnect {
                Button(row.reconnectTitle) { onReconnect(id) }
                    .controlSize(.small)
                    .parityPointer()
            }
            if row.isSwitchable, !(row.canReconnect && onReconnect != nil), let id = row.connectorID, let onSwitch {
                Toggle(L10n.format("Use %@ in this task", row.name), isOn: Binding(
                    get: { row.isOn },
                    set: { onSwitch(id, $0) }
                ))
                .labelsHidden()
                .toggleStyle(.paritySwitch)
                .controlSize(.mini)
            }
        }
        .padding(.horizontal, 6)
        .padding(.vertical, 4)
        .accessibilityElement(children: .contain)
        .accessibilityLabel(row.name)
        .accessibilityValue(row.statusText)
        .help(row.failure ?? "")
    }

    private var statusStyle: AnyShapeStyle {
        switch row.state {
        case .failed: AnyShapeStyle(.badTint)
        case .needsAuthentication: AnyShapeStyle(.warningTint)
        default: AnyShapeStyle.secondaryText
        }
    }
}
