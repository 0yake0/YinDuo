import SwiftUI

/// 设置 → 播放 →「切歌过渡」一行：关 / 短 / 2s / 4s / 8s，默认 2s。键 CrossfadeChoice.storageKey，SongPlayer 每次切歌现读，即时生效。
struct CrossfadeSettingRow: View {
    @AppStorage(CrossfadeChoice.storageKey) private var raw = CrossfadeChoice.defaultChoice.rawValue

    static let footer = "切歌过渡：一首快放完时提前起下一首，上一首渐弱、下一首渐入；手动切歌一律用 0.4 秒短渐变防爆音。关 = 硬切。不影响均衡器、音效和睡眠淡出。"

    var body: some View {
        VStack(alignment: .leading, spacing: 8) {
            Text("切歌过渡")
            Picker("切歌过渡", selection: $raw) {
                ForEach(CrossfadeChoice.allCases) { Text($0.name).tag($0.rawValue) }
            }
            .pickerStyle(.segmented)
            .labelsHidden()
            .accessibilityIdentifier("crossfadePicker")
        }
        .padding(.vertical, 2)
        .id("crossfadeRow")
    }
}
