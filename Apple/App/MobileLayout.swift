import SwiftUI

struct MobileLayout {
    let width: CGFloat
    let height: CGFloat
    let isPad: Bool
    let type: DynamicTypeSize

    var sidebar: Bool { isPad && width >= 720 }
    var columns: Bool { isPad && width > height && width >= 960 && !type.isAccessibilitySize }
    var widePairing: Bool { isPad && width >= 1_160 && !type.isAccessibilitySize }
    var stackMetrics: Bool { width <= 350 || type.isAccessibilitySize }
    var gutter: CGFloat { width <= 375 ? 14 : sidebar ? 22 : 16 }
    var contentWidth: CGFloat { columns ? .infinity : 660 }
    var sidebarWidth: CGFloat { 232 }
}

struct MeterScroll<Content: View>: View {
    let layout: MobileLayout
    var spacing: CGFloat = 12
    var top: CGFloat = 8
    var bottom: CGFloat = 24
    var gutter: CGFloat? = nil
    @ViewBuilder var content: Content

    var body: some View {
        ScrollView {
            VStack(alignment: .leading, spacing: spacing) {
                content
            }
            .padding(.horizontal, gutter ?? layout.gutter)
            .padding(.top, top)
            .padding(.bottom, bottom)
            .frame(maxWidth: layout.contentWidth)
            .frame(maxWidth: .infinity)
        }
        .modifier(MeterScrollMotion())
        .foregroundStyle(MeterColors.text)
        .background(MeterColors.canvas)
    }
}
