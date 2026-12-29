import SwiftUI

struct BrowserStartPage: View {
    struct Site: Identifiable, Equatable {
        let address: String
        let title: String
        var icon: Data?
        var id: String { address }
    }

    let pages: [WorkSurfaceTab]
    let sites: [Site]
    let onOpen: (String) -> Void
    let onRemovePage: (String) -> Void
    let onRemoveSite: (String) -> Void

    static let pageCount = 6
    static let siteCount = 8

    var body: some View {
        if pages.isEmpty && sites.isEmpty {
            Self.empty
        } else {
            GeometryReader { proxy in
                ScrollView {
                    VStack(alignment: .leading, spacing: 22) {
                        if !pages.isEmpty {
                            LauncherPageSection(pages: pages, onOpen: onOpen, onRemove: onRemovePage)
                        }
                        if !sites.isEmpty { siteSection }
                    }
                    .frame(maxWidth: 520)
                    .padding(.horizontal, 16)
                    .padding(.vertical, 28)
                    .frame(maxWidth: .infinity, minHeight: proxy.size.height)
                }
            }
            .background(ParityTheme.canvas)
        }
    }

    private var siteSection: some View {
        VStack(alignment: .leading, spacing: 6) {
            Text(L10n.string("Frequently visited"))
                .font(.system(size: 12))
                .foregroundStyle(.secondaryText)
                .padding(.leading, 10)
            LazyVGrid(columns: Array(repeating: GridItem(.flexible(minimum: 72), spacing: 4), count: 4), spacing: 4) {
                ForEach(sites) { site in
                    BrowserStartPageSiteTile(site: site) { onOpen(site.address) }
                        .contextMenu {
                            Button(L10n.string("Remove from history")) { onRemoveSite(site.address) }
                        }
                }
            }
        }
    }

    static var empty: some View {
        VStack(spacing: 10) {
            Image(systemName: "globe")
                .font(.system(size: 22, weight: .medium))
                .foregroundStyle(.secondaryText)
            Text(L10n.string("Enter an address to open a page"))
                .font(.callout.weight(.semibold))
        }
        .padding(30)
        .frame(maxWidth: .infinity, maxHeight: .infinity)
        .background(ParityTheme.canvas)
    }
}

private struct BrowserStartPageSiteTile: View {
    let site: BrowserStartPage.Site
    let action: () -> Void
    @State private var isHovering = false

    var body: some View {
        Button(action: action) {
            VStack(spacing: 8) {
                ZStack {
                    Circle().fill(ParityTheme.subtleFill)
                    if let icon = site.icon, let image = BrowserFaviconImage.image(icon) {
                        Image(nsImage: image).resizable().interpolation(.high).frame(width: 20, height: 20)
                            .clipShape(RoundedRectangle(cornerRadius: 4))
                    } else {
                        Text(Self.initial(of: site.address))
                            .font(.system(size: 16, weight: .medium))
                            .foregroundStyle(.secondaryText)
                    }
                }
                .frame(width: 40, height: 40)
                Text(site.title)
                    .font(.system(size: 12))
                    .lineLimit(1)
                    .truncationMode(.tail)
            }
            .foregroundStyle(.primary)
            .padding(.horizontal, 6)
            .padding(.vertical, 10)
            .frame(maxWidth: .infinity)
            .background(isHovering ? ParityTheme.hoverFill : .clear, in: RoundedRectangle(cornerRadius: 10))
            .contentShape(Rectangle())
        }
        .buttonStyle(.borderless)
        .parityPointer()
        .onHover { isHovering = $0 }
        .help(site.address)
        .accessibilityLabel(site.title)
        .accessibilityValue(site.address)
    }

    static func initial(of address: String) -> String {
        let site = BrowserAddressHistory.site(of: address) ?? address
        return site.first.map { String($0).uppercased() } ?? "?"
    }
}
