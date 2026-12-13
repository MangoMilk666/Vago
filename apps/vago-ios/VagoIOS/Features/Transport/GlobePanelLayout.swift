import SwiftUI

enum GlobePanelPosition: CaseIterable {
    case collapsed
    case middle
    case expanded
}

/// 地球在后、面板在前的布局。拖动面板顶部可以停在收起、默认和展开三个位置。
struct GlobePanelLayout<Globe: View, Controls: View, Content: View>: View {
    // 顶部只有一条横线，留出足够大的拖动区域。收起时只露出这一部分。
    private let handleHeight: CGFloat = 36

    @Binding var position: GlobePanelPosition
    // 旁白中的面板名称，例如“机票面板”。
    let panelName: String
    // 参数是没有被面板遮住的大小，以及地球是否完全被遮住。
    @ViewBuilder let globe: (CGSize, Bool) -> Globe
    @ViewBuilder let controls: Controls
    @ViewBuilder let content: Content

    @State private var dragStartHeight: CGFloat?
    @State private var dragHeight: CGFloat?

    var body: some View {
        GeometryReader { geometry in
            let size = geometry.size
            AnimatedPanel(
                panelHeight: dragHeight ?? height(for: position, in: size), size: size,
                globe: globe, controls: controls,
                panel: VStack(spacing: 0) {
                    handle(in: size)
                    content
                }
            )
        }
        .clipped()
    }

    private func height(for position: GlobePanelPosition, in size: CGSize) -> CGFloat {
        switch position {
        case .collapsed: min(handleHeight, size.height)
        case .middle: max(size.height * 0.5, min(handleHeight, size.height))
        case .expanded: size.height
        }
    }

    private func handle(in size: CGSize) -> some View {
        Capsule()
        .fill(Color.primary.opacity(0.35))
        .frame(width: 36, height: 5)
        .frame(maxWidth: .infinity)
        .frame(height: handleHeight)
        .contentShape(Rectangle())
        .gesture(
            DragGesture(coordinateSpace: .global)
                .onChanged { value in
                    let start = dragStartHeight ?? height(for: position, in: size)
                    dragStartHeight = start
                    dragHeight = min(
                        max(start - value.translation.height, height(for: .collapsed, in: size)), size.height
                    )
                }
                .onEnded { value in
                    let end = (dragStartHeight ?? height(for: position, in: size)) - value.predictedEndTranslation.height
                    withAnimation(.snappy) {
                        position = GlobePanelPosition.allCases.min {
                            abs(height(for: $0, in: size) - end) < abs(height(for: $1, in: size) - end)
                        }!
                        dragHeight = nil
                    }
                    dragStartHeight = nil
                }
        )
        .onTapGesture { withAnimation(.snappy) { position = position == .middle ? .expanded : .middle } }
        .accessibilityElement()
        .accessibilityLabel(panelName)
        .accessibilityHint("上下轻扫调整\(panelName)的高度")
        .accessibilityAdjustableAction { direction in
            let all = GlobePanelPosition.allCases
            let index = all.firstIndex(of: position)! + (direction == .increment ? 1 : -1)
            if all.indices.contains(index) { position = all[index] }
        }
    }
}

/// 面板高度变化时逐帧重新布局，让地球的大小和位置跟随面板平滑变化。
private struct AnimatedPanel<Globe: View, Controls: View, Panel: View>: View, Animatable {
    var panelHeight: CGFloat
    let size: CGSize
    let globe: (CGSize, Bool) -> Globe
    let controls: Controls
    let panel: Panel
    @Environment(\.colorScheme) private var colorScheme

    nonisolated var animatableData: CGFloat {
        get { panelHeight }
        set { panelHeight = newValue }
    }

    var body: some View {
        let visibleHeight = max(size.height - panelHeight, 0)
        let isHidden = visibleHeight < 1
        let panelShape = UnevenRoundedRectangle(topLeadingRadius: 22, topTrailingRadius: 22)
        ZStack(alignment: .bottom) {
            // 画布始终与整个区域一样大，只移动位置，避免拖动时反复调整画布尺寸。
            globe(CGSize(width: size.width, height: max(visibleHeight, 120)), isHidden)
                .frame(width: size.width, height: size.height)
                .offset(y: -panelHeight / 2)
            controls
                .frame(maxWidth: .infinity, alignment: .trailing)
                .padding(.bottom, panelHeight)
                // 空间不足时隐藏，避免按钮被挤到画面外。
                .opacity(visibleHeight > 170 ? 1 : 0)
                .allowsHitTesting(visibleHeight > 170)
                .accessibilityHidden(visibleHeight <= 170)
            panel
                .frame(width: size.width, height: panelHeight, alignment: .top)
                .clipShape(panelShape)
                .background {
                    if colorScheme == .dark {
                        panelShape.fill(Color(white: 0.09))
                    } else {
                        // 白色面板与浅色页面接近，用阴影分出上边缘。
                        panelShape.fill(.white).shadow(color: .black.opacity(0.14), radius: 8)
                    }
                }
        }
        .frame(width: size.width, height: size.height, alignment: .bottom)
    }
}
