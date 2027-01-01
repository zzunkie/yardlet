import SwiftUI

struct DesignFloatingCard<Header: View, Content: View>: View {
    var width: CGFloat = DesignMetrics.info
    var headerHeight: CGFloat?
    @ViewBuilder let header: () -> Header
    @ViewBuilder let content: () -> Content

    @State private var contentHeight: CGFloat = 0

    var body: some View {
        VStack(spacing: 0) {
            if let headerHeight {
                header().frame(height: headerHeight)
            }
            ScrollView(.vertical) {
                VStack(alignment: .leading, spacing: 0) { content() }
                    .padding(.vertical, DesignFloatingCardMetrics.paddingY)
                    .padding(.horizontal, DesignFloatingCardMetrics.paddingX)
                    .frame(maxWidth: .infinity, alignment: .leading)
                    .onGeometryChange(for: CGFloat.self) { $0.size.height } action: { contentHeight = $0 }
            }
            .scrollIndicators(.never)
            .scrollBounceBehavior(.basedOnSize)
            .frame(maxHeight: contentHeight)
            .clipShape(RoundedRectangle(cornerRadius: DesignMetrics.floatingRadius, style: .continuous))
            .designFloatingPlate()
            .padding(.leading, DesignFloatingCardMetrics.before)
            .padding(.trailing, DesignMetrics.infoInset)
            .padding(.top, DesignFloatingCardMetrics.above)
            .padding(.bottom, DesignMetrics.infoInset)
            Spacer(minLength: 0)
        }
        .frame(width: width)
    }
}

extension DesignFloatingCard where Header == EmptyView {
    init(width: CGFloat = DesignMetrics.info, @ViewBuilder content: @escaping () -> Content) {
        self.init(width: width, headerHeight: nil, header: { EmptyView() }, content: content)
    }
}

struct DesignBarFade: View {
    var body: some View {
        LinearGradient(stops: [.init(color: ParityTheme.canvas.opacity(0), location: 0),
                               .init(color: ParityTheme.canvas, location: 0.3)],
                       startPoint: .top, endPoint: .bottom)
            .padding(.top, -28)
            .ignoresSafeArea(edges: .bottom)
            .allowsHitTesting(false)
            .accessibilityHidden(true)
    }
}
