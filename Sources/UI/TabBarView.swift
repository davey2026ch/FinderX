import AppKit
import SwiftUI
import UniformTypeIdentifiers

// MARK: - 标签栏

struct TabBarView: View {
    @ObservedObject var state: TabState
    @State private var draggingID: UUID?
    @State private var dropIndex: Int?
    /// 拖文件时悬停在哪个标签页上（决定"移进这个标签的目录"）
    @State private var fileDropTabID: UUID?

    var body: some View {
        HStack(spacing: 0) {
            // 给红绿灯让位（自适应，见 TrafficLightSpacer）
            // 红绿灯占位：系统把按钮固定在标题栏顶部，所以占位只需横向宽度
            TrafficLightSpacer()
                .frame(width: TrafficLightSpacer.defaultWidth, height: TitleBarMetrics.height)
                .fixedSize()

            ScrollView(.horizontal, showsIndicators: false) {
                HStack(spacing: 0) {
                    ForEach(Array(state.tabs.enumerated()), id: \.element.id) { idx, tab in
                        TabItemView(state: state, tab: tab, isSelected: state.selectedTabID == tab.id)
                            .overlay(alignment: .leading) {
                                if dropIndex == idx && draggingID != nil {
                                    Rectangle().fill(Color(Theme.accent)).frame(width: 2)
                                }
                            }
                            // 拖来的文件挂在这个标签上：悬停高亮，松手就移进该标签的目录
                            .overlay(
                                RoundedRectangle(cornerRadius: 5)
                                    .stroke(Color(Theme.accent).opacity(fileDropTabID == tab.id ? 0.95 : 0),
                                            lineWidth: 2)
                                    .padding(1)
                                    .allowsHitTesting(false)
                            )
                            .onDrop(of: [.item], isTargeted: Binding(
                                get: { fileDropTabID == tab.id },
                                set: { on in
                                    if on { fileDropTabID = tab.id }
                                    else if fileDropTabID == tab.id { fileDropTabID = nil }
                                }
                            )) { providers in
                                let ok = TabBarDropHelper.moveInto(tab: tab,
                                                                  providers: providers,
                                                                  state: state)
                                fileDropTabID = nil
                                return ok
                            }
                    }
                    if dropIndex == state.tabs.count && draggingID != nil {
                        Rectangle().fill(Color(Theme.accent)).frame(width: 2, height: 22)
                    }

                    // 新建标签页：紧跟最后一个标签右侧
                    IconButton(systemName: "plus", size: 12, weight: .semibold, help: "新建标签页 (⌘T)") {
                        state.addTab(at: AppState.shared.defaultDirectory())
                    }
                    .frame(height: TitleBarMetrics.height, alignment: .center)
                    .padding(.horizontal, 6)
                }
                // 标签在这一行内垂直居中
                .frame(height: TitleBarMetrics.height, alignment: .center)
            }
            .frame(height: TitleBarMetrics.height)
            .scrollDisabled(state.tabs.count < 4)

            Spacer(minLength: 0)
        }
        // 高度跟随窗口标题栏：fullSizeContentView 下内容区已包含标题栏，
        // 用同一高度铺满可以避免标签栏下方出现一条白边。
        .frame(height: TitleBarMetrics.height)
        .background(Color(Theme.chromeBg))
        .overlay(alignment: .bottom) { Rectangle().fill(Color(Theme.separator)).frame(height: 1) }
        // 标签栏空白处：拖文件夹来开新标签页（与"拖到某个标签上=移进去"不冲突，
        // 因为上面的标签各自拦掉了落在自己身上的拖放）
        .onDrop(of: [.item], delegate: TabBarDropDelegate(state: state))
    }
}

// MARK: - 标签栏拖放执行逻辑
