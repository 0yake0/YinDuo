import CodaCore
import SwiftUI

// 音质 / 音效 / 均衡器面板（从 MusicDock.swift 拆出）

/// 音质 / 音效面板（照汽水的两页）：音质 = 账号能拿到的全部档位；音效 = 汽水 9 个音效 + 外放增强 + 10 段均衡器。
struct EffectsSheet: View {
    @ObservedObject var player: SongPlayer
    @AppStorage("qishuiGear") private var gear = ""
    @AppStorage("fxTab") private var tab = 1

    var body: some View {
        VStack(spacing: 0) {
            HStack(spacing: 34) {
                tabButton("音质", 0)
                tabButton("音效", 1)
            }
            .frame(maxWidth: .infinity)
            .overlay(alignment: .trailing) {
                Button { dismiss() } label: {
                    Image(systemName: "xmark").font(.system(size: 13, weight: .bold))
                        .frame(width: 30, height: 30).background(Circle().fill(.white.opacity(0.12)))
                }
                .buttonStyle(.plain).padding(.trailing, 16)
                .accessibilityLabel("关闭")
            }
            .padding(.top, 22).padding(.bottom, 12)
            ScrollView {
                VStack(alignment: .leading, spacing: 14) {
                    speakerCard
                    if tab == 0 { qualityList } else { effectGrid; equalizer }
                }
                .padding(.horizontal, 16).padding(.bottom, 30)
            }
        }
        .scrollBounceBehavior(.basedOnSize)
        .presentationDetents([.medium, .large])
        .presentationDragIndicator(.visible)
        .presentationContentInteraction(.resizes)
        .presentationBackground(.ultraThinMaterial)
    }

    @Environment(\.dismiss) private var dismiss

    private func tabButton(_ title: String, _ i: Int) -> some View {
        Button { withAnimation(.easeOut(duration: 0.2)) { tab = i } } label: {
            VStack(spacing: 5) {
                Text(title).font(.system(size: 17, weight: tab == i ? .semibold : .regular))
                    .foregroundStyle(tab == i ? .primary : .secondary)
                Capsule().fill(tab == i ? Color.cyan : .clear).frame(width: 16, height: 3)
            }
            .padding(.horizontal, 14).padding(.vertical, 6)
            .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
    }

    private var speakerCard: some View {
        Toggle(isOn: $player.speakerBoost) {
            VStack(alignment: .leading, spacing: 3) {
                Text(player.onSpeaker ? "当前为扬声器播放" : "当前为耳机播放").font(.system(size: 15, weight: .semibold))
                Text(player.onSpeaker ? "外放听感增强：切掉手机喇叭放不出的超低频" : "外放增强只在扬声器播放时生效")
                    .font(.system(size: 12)).foregroundStyle(.secondary)
            }
        }
        .tint(.cyan)
        .disabled(!QishuiTunerNode.isAvailable)
        .opacity(QishuiTunerNode.isAvailable ? 1 : 0.45)
        .padding(14)
        .background(RoundedRectangle(cornerRadius: 14, style: .continuous).fill(.white.opacity(0.08)))
    }

    // MARK: 音质

    private var qualityList: some View {
        VStack(alignment: .leading, spacing: 0) {
            qualityRow(title: "自动选择", subtitle: "极高音质，起播最快", premium: false, key: "")
            ForEach(player.gears) { g in
                qualityRow(title: g.title, subtitle: g.subtitle.isEmpty ? "\(g.bitrate / 1000)k \(g.codec.uppercased())" : g.subtitle + "  ·  \(g.bitrate / 1000)k \(g.codec.uppercased())",
                           premium: g.isPremium, key: g.key)
            }
            if player.gears.isEmpty && !player.reloading {
                Text(player.hasQueue ? "正在读取这首歌的档位…" : "播放汽水歌曲时可选")
                    .font(.system(size: 13)).foregroundStyle(.secondary).padding(.vertical, 12)
            }
            Text("全景声、录音室音质不能叠加音效（汽水同规则）。高清臻音 / 超清母带只有部分歌曲有，这首没下发就不显示。")
                .font(.system(size: 11)).foregroundStyle(.secondary).padding(.top, 10)
        }
    }

    private func qualityRow(title: String, subtitle: String, premium: Bool, key: String) -> some View {
        Button { player.selectGear(key) } label: {
            HStack {
                VStack(alignment: .leading, spacing: 3) {
                    HStack(spacing: 6) {
                        Text(title).font(.system(size: 16, weight: premium ? .semibold : .regular))
                            .foregroundStyle(premium ? Color.yellow : .primary)
                        if premium { badge }
                    }
                    Text(subtitle).font(.system(size: 12)).foregroundStyle(.secondary)
                }
                Spacer()
                if gear == key { Image(systemName: "checkmark.circle.fill").foregroundStyle(.cyan) }
            }
            .padding(.vertical, 11)
            .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
    }

    private var badge: some View {
        Text("SVIP").font(.system(size: 9, weight: .heavy))
            .padding(.horizontal, 5).padding(.vertical, 2)
            .background(RoundedRectangle(cornerRadius: 4).fill(.white.opacity(0.15)))
            .foregroundStyle(.white.opacity(0.85))
    }

    // MARK: 音效

    @ViewBuilder private var effectGrid: some View {
        if !QishuiTunerNode.isAvailable {
            Text("此版本未包含汽水音效内核")
                .font(.system(size: 13)).foregroundStyle(.secondary).opacity(0.6)
        } else if let presets = player.effectCatalog?.visible, !presets.isEmpty {
            if !player.effectsAllowed {
                Text("当前档位（全景声 / 录音室音质）不叠加音效，选一个音效会自动退回极高音质。")
                    .font(.system(size: 12)).foregroundStyle(.orange)
            }
            LazyVGrid(columns: [GridItem(.flexible(), spacing: 10), GridItem(.flexible(), spacing: 10)], spacing: 10) {
                ForEach(presets) { p in
                    let on = player.effectKey == p.key
                    Button { player.selectEffect(p.key) } label: {
                        VStack(alignment: .leading, spacing: 4) {
                            HStack(spacing: 6) {
                                Text(p.title).font(.system(size: 15, weight: .semibold)).lineLimit(1)
                                badge
                            }
                            Text(p.key == "intelligent" && player.smartEffect != nil ? "已拿到这首歌的专属调校" : p.subtitle)
                                .font(.system(size: 11)).foregroundStyle(.secondary).lineLimit(1)
                        }
                        .frame(maxWidth: .infinity, alignment: .leading)
                        .padding(12)
                        .background(RoundedRectangle(cornerRadius: 12, style: .continuous).fill(on ? Color.cyan.opacity(0.28) : .white.opacity(0.07)))
                        .overlay(RoundedRectangle(cornerRadius: 12, style: .continuous).stroke(on ? Color.cyan.opacity(0.8) : .clear, lineWidth: 1))
                    }
                    .buttonStyle(.plain)
                }
            }
        } else {
            Text(player.hasQueue ? "正在读取汽水音效…" : "播放汽水歌曲时可用")
                .font(.system(size: 13)).foregroundStyle(.secondary)
        }
    }

    private var equalizer: some View {
        VStack(alignment: .leading, spacing: 12) {
            HStack {
                Text("均衡器").font(.system(size: 16, weight: .semibold))
                Spacer()
                Text(player.eqPreset).font(.system(size: 13)).foregroundStyle(.secondary)
            }
            .padding(.top, 6)
            ScrollView(.horizontal, showsIndicators: false) {
                HStack(spacing: 8) {
                    ForEach(EQPreset.allCases) { p in
                        Button { withAnimation(.easeOut(duration: 0.2)) { player.applyPreset(p) } } label: {
                            Text(p.rawValue).font(.system(size: 13, weight: .medium))
                                .padding(.horizontal, 12).padding(.vertical, 7)
                                .background(Capsule().fill(player.eqPreset == p.rawValue ? .cyan.opacity(0.35) : .white.opacity(0.08)))
                        }
                        .buttonStyle(.plain)
                    }
                }
            }
            HStack(alignment: .bottom, spacing: 0) {
                ForEach(0..<EQPreset.frequencies.count, id: \.self) { i in
                    VStack(spacing: 6) {
                        Text(String(format: "%+.0f", player.eqGains[i])).font(.system(size: 10).monospacedDigit()).foregroundStyle(.secondary)
                        BandSlider(value: Binding(get: { player.eqGains[i] }, set: { v in
                            player.eqGains[i] = v
                            player.eqPreset = "自定义"
                        }))
                        .frame(height: 170)
                        Text(EQPreset.labels[i]).font(.system(size: 10)).foregroundStyle(.secondary)
                    }
                    .frame(maxWidth: .infinity)
                }
            }
            .padding(.vertical, 10)
            .background(RoundedRectangle(cornerRadius: 18, style: .continuous).fill(.white.opacity(0.06)))
        }
    }
}

/// 竖向均衡器推子（-12…+12 dB）。
struct BandSlider: View {
    @Binding var value: Float
    var body: some View {
        GeometryReader { g in
            let h = g.size.height
            let y = CGFloat(1 - (value + 12) / 24) * h
            ZStack(alignment: .top) {
                Capsule().fill(.white.opacity(0.15)).frame(width: 3)
                Rectangle().fill(.white.opacity(0.25)).frame(width: 10, height: 1).offset(y: h / 2)
                Capsule().fill(.cyan.opacity(0.8)).frame(width: 3, height: abs(y - h / 2)).offset(y: min(y, h / 2))
                Circle().fill(.white).frame(width: 16, height: 16).shadow(radius: 2).offset(y: y - 8)
            }
            .frame(maxWidth: .infinity)
            .contentShape(Rectangle())
            .gesture(DragGesture(minimumDistance: 0).onChanged { v in
                let f = Float(1 - min(1, max(0, v.location.y / h)))
                value = (f * 24 - 12).rounded()
            })
        }
    }
}
