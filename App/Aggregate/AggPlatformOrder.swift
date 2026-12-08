import CodaCore
import SwiftUI

// 平台排序 / 开关（聚合②）。
// 骨架已是真功能：拖动排序写 AggregateMode.order，开关写 AggregateMode.disabledProviders（经 YDAggCore）。
// 顺序决定：同音质时的播放先后、各页 Tab / 分区顺序。

struct AggPlatformOrder: View {
    @ObservedObject private var core = YDAggCore.shared
    @Environment(\.dismiss) private var dismiss

    var body: some View {
        NavigationStack {
            List {
                Section {
                    ForEach(core.order, id: \.self) { p in
                        let logged = core.isLoggedIn(p)
                        HStack(spacing: 12) {
                            Text("\(core.rank(p) + 1)").font(.system(size: 13, weight: .bold).monospacedDigit())
                                .foregroundStyle(.secondary).frame(width: 16)
                            Circle().fill(PlatformBrand.color(p)).frame(width: 10, height: 10)
                                .opacity(logged && core.isEnabled(p) ? 1 : 0.35)
                            VStack(alignment: .leading, spacing: 2) {
                                Text(core.name(p)).font(.system(size: 15, weight: .semibold))
                                Text(logged ? (core.nickname(p) ?? "") + (core.isEnabled(p) ? "" : " · 已关闭") : "未登录")
                                    .font(.system(size: 12)).foregroundStyle(.secondary).lineLimit(1)
                            }
                            Spacer()
                            Toggle("", isOn: Binding(get: { logged && core.isEnabled(p) }, set: { core.setEnabled(p, $0) }))
                                .labelsHidden().tint(PlatformBrand.color(p)).disabled(!logged)
                        }
                    }
                    .onMove { core.move(fromOffsets: $0, toOffset: $1) }
                } header: {
                    Text("当前顺序：" + core.platforms.map { Platform(rawValue: $0)?.name ?? $0 }.joined(separator: " › "))
                } footer: {
                    Text("拖动调整先后：同音质时先用排前面的平台放，今天 / 搜索 / 我的 各页分区也按这个顺序。关掉的平台不参与聚合，账号仍保留。")
                }
            }
            .environment(\.editMode, .constant(.active))
            .navigationTitle("平台顺序")
            .navigationBarTitleDisplayMode(.inline)
            .toolbar { ToolbarItem(placement: .confirmationAction) { Button("完成") { dismiss() } } }
        }
    }
}
