import SwiftUI

struct MobileLayout {
    let width: CGFloat
    let isPad: Bool
    let type: DynamicTypeSize

    var sidebar: Bool { isPad && width >= 720 }
    var columns: Bool { isPad && width >= 960 && !type.isAccessibilitySize }
    var widePairing: Bool { isPad && width >= 1_160 && !type.isAccessibilitySize }
    var stackMetrics: Bool { width <= 350 }
    var gutter: CGFloat { width <= 390 ? 14 : width >= 1_200 ? 28 : 20 }
    var contentWidth: CGFloat { columns ? 1_080 : 660 }
    var sidebarWidth: CGFloat { width >= 1_200 ? 224 : 204 }
}

struct MeterScroll<Content: View>: View {
    let layout: MobileLayout
    @ViewBuilder var content: Content

    var body: some View {
        ScrollView {
            VStack(alignment: .leading, spacing: 14) {
                content
            }
            .padding(.horizontal, layout.gutter)
            .padding(.top, 5)
            .padding(.bottom, 22)
            .frame(maxWidth: layout.contentWidth)
            .frame(maxWidth: .infinity)
        }
        .modifier(MeterScrollMotion())
        .foregroundStyle(MeterColors.text)
        .background(MeterColors.canvas)
    }
}
