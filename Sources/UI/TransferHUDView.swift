import AppKit
import SwiftUI

// MARK: - 传输进度 / 完成提示（浮在内容区右上角）

/// 挂在内容区右上角：进行中的任务卡（进度条 + 速度）在上，完成提示横幅在下
struct TransferHUDView: View {
    /// 只显示属于这个窗口的传输任务与提示（nil = 全都显示）
    var ownerID: ObjectIdentifier? = nil
    @ObservedObject private var center = TransferCenter.shared

    private var myJobs: [TransferJob] {
        center.jobs.filter { ownerID == nil || $0.ownerID == nil || $0.ownerID == ownerID }
    }

    private var myNotices: [TransferNotice] {
        center.notices.filter { ownerID == nil || $0.ownerID == nil || $0.ownerID == ownerID }
    }

    var body: some View {
        if myJobs.isEmpty && myNotices.isEmpty {
            EmptyView()
        } else {
            VStack(alignment: .trailing, spacing: 8) {
                ForEach(myJobs) { job in
                    // ⚠️ 必须由一个观察 job 的视图来画：job.state 变了但 center.jobs
                    // 数组没变，只观察 center 的话进度条会停在 0% 不动（真机验证踩到过）。
                    TransferJobCardView(job: job)
                        .id(job.id)
                        .transition(.move(edge: .top).combined(with: .opacity))
                }
                ForEach(myNotices) { notice in
                    TransferNoticeBanner(notice: notice) {
                        center.dismissNotice(notice.id)
                    }
                    .transition(.move(edge: .top).combined(with: .opacity))
                }
            }
            .frame(width: 320, alignment: .trailing)
            .animation(.easeOut(duration: 0.16), value: myJobs.map(\.id))
            .animation(.easeOut(duration: 0.16), value: myNotices.map(\.id))
            .allowsHitTesting(true)
            .accessibilityElement(children: .contain)
            .accessibilityIdentifier("transfer.hud")
        }
    }
}

/// 观察单个任务对象：进度更新时只重绘这一张卡（进度条 + 速度实时变化）
struct TransferJobCardView: View {
    @ObservedObject var job: TransferJob

    var body: some View {
        TransferJobCard(state: job.state, onCancel: { job.cancel() })
    }
}

/// 进行中的任务卡：标题 + 百分比 + 进度条 + 当前文件 + 速度 + 已传/总量
struct TransferJobCard: View {
    let state: TransferJobState
    /// 点「取消」时调用（传 nil 不显示按钮，自检渲染用）
    var onCancel: (() -> Void)? = nil

    var body: some View {
        VStack(alignment: .leading, spacing: 6) {
            HStack(spacing: 7) {
                Image(systemName: state.operation.symbolName)
                    .font(.system(size: 11, weight: .semibold))
                    .foregroundColor(Color(Theme.accent))
                    .frame(width: 20, height: 20)
                    .background(Circle().fill(Color(Theme.accentSoft)))
                Text(state.title)
                    .font(.system(size: 12, weight: .semibold))
                    .foregroundColor(Color(Theme.textPrimary))
                    .lineLimit(1)
                    .truncationMode(.middle)
                Spacer(minLength: 4)
                Text(state.percentText)
                    .font(.system(size: 11, weight: .semibold).monospacedDigit())
                    .foregroundColor(Color(Theme.accent))
            }

            TransferProgressBar(fraction: state.fraction,
                                indeterminate: state.isPreparing)
                .animation(.linear(duration: 0.12), value: state.fraction)

            HStack(spacing: 6) {
                Text(subtitle)
                    .font(.system(size: 10.5))
                    .foregroundColor(Color(Theme.textSecondary))
                    .lineLimit(1)
                    .truncationMode(.middle)
                Spacer(minLength: 4)
                Text(speedText)
                    .font(.system(size: 10.5, weight: .medium).monospacedDigit())
                    .foregroundColor(Color(Theme.accent))
                if let onCancel = onCancel {
                    Button(action: onCancel) {
                        Text(state.isCancelling ? "取消中…" : "取消")
                            .font(.system(size: 10.5, weight: .medium))
                            .foregroundColor(Color(Theme.textSecondary))
                            .padding(.horizontal, 9)
                            .padding(.vertical, 2.5)
                            .background(Capsule().fill(Color(Theme.card)))
                            .overlay(Capsule().stroke(Color(Theme.stroke), lineWidth: 1))
                    }
                    .buttonStyle(.plain)
                    .disabled(state.isCancelling)
                    .accessibilityIdentifier("transfer.cancel")
                    .accessibilityLabel("取消传输")
                }
            }

            if state.totalBytes > 0 {
                HStack(spacing: 4) {
                    Text("\(TransferFormat.bytes(state.completedBytes)) / \(TransferFormat.bytes(state.totalBytes))")
                    if state.totalItems > 1 {
                        Text("· \(state.completedItems)/\(state.totalItems) 项")
                    }
                    Spacer(minLength: 0)
                }
                .font(.system(size: 10).monospacedDigit())
                .foregroundColor(Color(Theme.textTertiary))
                .lineLimit(1)
            } else if state.totalItems > 1 {
                Text("\(state.completedItems)/\(state.totalItems) 项")
                    .font(.system(size: 10).monospacedDigit())
                    .foregroundColor(Color(Theme.textTertiary))
            }
        }
        .padding(.horizontal, 12)
        .padding(.vertical, 10)
        .frame(width: 320, alignment: .leading)
        .background(
            RoundedRectangle(cornerRadius: 10, style: .continuous)
                .fill(Color(Theme.winBg))
        )
        .overlay(
            RoundedRectangle(cornerRadius: 10, style: .continuous)
                .stroke(Color(Theme.stroke), lineWidth: 1)
        )
        .shadow(color: Color.black.opacity(0.16), radius: 10, x: 0, y: 4)
        // contain：让「取消」按钮作为一个独立可点的辅助功能元素暴露出来
        // （combine 会把整张卡合成一个元素，按钮在辅助功能里找不到）
        .accessibilityElement(children: .contain)
        .accessibilityIdentifier("transfer.job")
        .accessibilityLabel("\(state.title) \(state.percentText)")
        .accessibilityValue("\(subtitle) \(speedText)")
    }

    private var subtitle: String {
        if state.isPreparing { return "正在准备…" }
        return state.currentName.isEmpty ? state.title : state.currentName
    }

    private var speedText: String {
        if state.isPreparing { return "准备中…" }
        if state.totalBytes == 0 { return "—" }
        if state.bytesPerSecond < 1 { return "0 B/s" }
        return TransferFormat.speed(state.bytesPerSecond)
    }
}

/// 细进度条（不依赖系统 ProgressView，离屏渲染也能稳定画出）
struct TransferProgressBar: View {
    let fraction: Double
    let indeterminate: Bool

    var body: some View {
        GeometryReader { geo in
            ZStack(alignment: .leading) {
                Capsule().fill(Color(Theme.strokeSoft))
                if indeterminate {
                    Capsule()
                        .fill(Color(Theme.accent).opacity(0.45))
                        .frame(width: max(8, geo.size.width * 0.28))
                } else {
                    Capsule()
                        .fill(Color(Theme.accent))
                        .frame(width: max(fraction > 0 ? 3 : 0,
                                         geo.size.width * CGFloat(min(max(fraction, 0), 1))))
                }
            }
        }
        .frame(height: 5)
        .accessibilityHidden(true)
    }
}

/// 完成提示横幅：绿勾 / 橙叹号 / 红叉 / 蓝信息，点击可立即关闭
struct TransferNoticeBanner: View {
    let notice: TransferNotice
    let onDismiss: () -> Void

    var body: some View {
        HStack(alignment: .center, spacing: 9) {
            Image(systemName: iconName)
                .font(.system(size: 14, weight: .semibold))
                .foregroundColor(tint)
            VStack(alignment: .leading, spacing: 2) {
                Text(notice.title)
                    .font(.system(size: 12, weight: .semibold))
                    .foregroundColor(Color(Theme.textPrimary))
                    .lineLimit(1)
                    .truncationMode(.middle)
                if !notice.detail.isEmpty {
                    Text(notice.detail)
                        .font(.system(size: 10.5))
                        .foregroundColor(Color(Theme.textSecondary))
                        .lineLimit(2)
                        .truncationMode(.middle)
                        .fixedSize(horizontal: false, vertical: true)
                }
            }
            Spacer(minLength: 0)
        }
        .padding(.horizontal, 12)
        .padding(.vertical, 9)
        .frame(width: 320, alignment: .leading)
        .background(
            RoundedRectangle(cornerRadius: 10, style: .continuous)
                .fill(Color(Theme.winBg))
        )
        .overlay(
            RoundedRectangle(cornerRadius: 10, style: .continuous)
                .stroke(tint.opacity(0.4), lineWidth: 1)
        )
        .shadow(color: Color.black.opacity(0.14), radius: 10, x: 0, y: 4)
        .contentShape(Rectangle())
        .onTapGesture { onDismiss() }
        .accessibilityElement(children: .combine)
        .accessibilityIdentifier("transfer.notice")
        .accessibilityLabel("\(notice.title) \(notice.detail)")
    }

    private var iconName: String {
        switch notice.style {
        case .success: return "checkmark.circle.fill"
        case .warning: return "exclamationmark.triangle.fill"
        case .failure: return "xmark.octagon.fill"
        case .info: return "info.circle.fill"
        case .cancelled: return "xmark.circle.fill"
        }
    }

    private var tint: Color {
        switch notice.style {
        case .success: return Color(nsColor: .systemGreen)
        case .warning: return Color(nsColor: .systemOrange)
        case .failure: return Color(Theme.danger)
        case .info: return Color(Theme.accent)
        case .cancelled: return Color(Theme.textSecondary)
        }
    }
}
