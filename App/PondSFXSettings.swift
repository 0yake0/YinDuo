import SwiftUI

/// 设置 → 鱼池 →「水声」一节里的声音选择：五个槽位各一排横滑胶囊，列出全部候选；点选立刻试听一次（划水 1.5 秒），
/// 选择存 UserDefaults（PondSFXSlot.storageKey），PondSFX 监听到就即时生效，不用重启。放在 PondPicker 的「水声」Section 里。
struct PondSFXSoundRows: View {
    @AppStorage(PondSFXCatalog.ambienceVolumeKey) private var ambVolume = PondSFXCatalog.defaultAmbienceVolume
    @AppStorage(PondSFXSlot.ambience.storageKey) private var ambience = PondSFXSlot.ambience.defaultID

    var body: some View {
        ForEach(PondSFXSlot.allCases) { slot in
            PondSFXChipRow(slot: slot)
            if slot == .ambience, ambience != "off" {
                HStack(spacing: 10) {
                    Text("底声音量").font(.subheadline).foregroundStyle(.secondary)
                    Image(systemName: "speaker.fill").foregroundStyle(.secondary)
                    Slider(value: $ambVolume, in: 0...1)
                    Image(systemName: "speaker.wave.3.fill").foregroundStyle(.secondary)
                }
            }
        }
    }
}

/// 一个槽位：标题 + 横滑胶囊。当前选中的实心。
struct PondSFXChipRow: View {
    let slot: PondSFXSlot
    @AppStorage private var stored: String

    init(slot: PondSFXSlot) {
        self.slot = slot
        _stored = AppStorage(wrappedValue: slot.defaultID, slot.storageKey)
    }

    var body: some View {
        let current = slot.resolve(stored)
        VStack(alignment: .leading, spacing: 6) {
            Text(slot.title).font(.subheadline.weight(.medium))
            ScrollViewReader { proxy in
            ScrollView(.horizontal, showsIndicators: false) {
                HStack(spacing: 8) {
                    ForEach(slot.options) { o in
                        Button {
                            stored = o.id
                            PondSFX.shared.audition(slot, id: o.id)
                        } label: {
                            Text(o.name)
                                .font(.subheadline.weight(current == o.id ? .semibold : .regular))
                                .foregroundStyle(current == o.id ? Color.white : Color.primary)
                                .padding(.horizontal, 14).padding(.vertical, 7)
                                .background(Capsule().fill(current == o.id ? Color.accentColor : Color.secondary.opacity(0.18)))
                                .fixedSize()
                        }
                        .buttonStyle(.plain)
                        .id(o.id)
                        .accessibilityAddTraits(current == o.id ? .isSelected : [])
                    }
                }
            }
            .scrollClipDisabled()
            .onAppear { proxy.scrollTo(current, anchor: .center) }   // 进来就能看到当前选的是哪个
            }
        }
        .padding(.vertical, 2)
    }
}
