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
                    .padding(.vertical, 13)
                    .padding(.horizontal, 6)
                    .frame(maxWidth: .infinity, alignment: .leading)
                    .onGeometryChange(for: CGFloat.self) { $0.size.height } action: { contentHeight = $0 }
            }
            .scrollIndicators(.never)
            .scrollBounceBehavior(.basedOnSize)
            .frame(maxHeight: contentHeight)
            .clipShape(RoundedRectangle(cornerRadius: DesignMetrics.floatingRadius, style: .continuous))
            .designFloatingPlate()
            .padding(.leading, ParitySpace.s4)
            .padding(.trailing, DesignMetrics.infoInset)
            .padding(.top, 2)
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
