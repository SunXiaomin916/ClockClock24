import ServiceManagement
import SwiftUI

extension Color {
    init(clockHex: String) {
        let rgb = UInt32(clockHex.dropFirst(), radix: 16) ?? 0
        self.init(.sRGB, red: Double(rgb >> 16) / 255, green: Double(rgb >> 8 & 255) / 255,
                  blue: Double(rgb & 255) / 255)
    }
}

/// Show the actual panel and both hand colours, including the two-tone editions.
private struct Swatch: View {
    let theme: Catalog.Theme
    let selected: Bool
    var body: some View {
        ZStack {
            Circle().fill(LinearGradient(colors: [Color(clockHex: theme.panelHi), Color(clockHex: theme.panel)],
                                         startPoint: .topLeading, endPoint: .bottomTrailing))
            Circle().fill(Color(clockHex: theme.hole)).padding(3)
                .overlay(Circle().stroke(.black.opacity(0.14)).padding(3))
            ForEach(0..<2, id: \.self) { hand in
                Rectangle().fill(Color(clockHex: hand == 0 ? theme.hand : theme.hand2))
                    .frame(width: 2, height: 11).offset(y: -4.7)
                    .rotationEffect(.degrees(hand == 0 ? -53 : 52))
            }
            Circle().stroke(.black.opacity(0.13), lineWidth: 0.75)
            if selected { Circle().stroke(Color.accentColor, lineWidth: 2).padding(-3) }
        }.frame(width: 29, height: 29).padding(4).contentShape(Circle())
    }
}

struct Inspector: View {
    @ObservedObject var settings: ClockSettings
    let theme: Catalog.Theme
    private var catalog: Catalog { settings.catalog }

    private func row<Content: View>(_ name: String, @ViewBuilder control: () -> Content) -> some View {
        HStack(spacing: 8) {
            Text(name).accessibilityHidden(true)
            Spacer(minLength: 0)
            control().labelsHidden()
        }
    }

    private func toggle(_ name: String, _ value: Binding<Bool>) -> some View {
        row(name) { Toggle(name, isOn: value) }
    }

    private func options(_ name: String, _ key: String, _ value: Binding<String>, suffix: String = "") -> some View {
        row(name) {
            Picker(name, selection: value) {
                ForEach(catalog.options[key] ?? [], id: \.self) { id in
                    Text(key == "choreography" ? (catalog.patterns[id] ?? "自动轮播") : id + suffix).tag(id)
                }
            }
            .frame(width: 156, alignment: .trailing)
        }
    }

    var body: some View {
        let appearance = $settings.preferences.appearance
        VStack(alignment: .leading, spacing: 0) {
            HStack {
                Text("时钟设置").font(.system(size: 16, weight: .semibold))
                Spacer()
                Button { settings.inspector = false } label: {
                    Image(systemName: "sidebar.trailing").font(.system(size: 15))
                }.buttonStyle(.plain).help("收起设置 (C)").accessibilityLabel("收起设置")
            }.padding(.horizontal, 22).padding(.top, 23).padding(.bottom, 16)
            ScrollView {
                VStack(alignment: .leading, spacing: 13) {
                    HStack {
                        Text("外观材质").fontWeight(.semibold)
                        Spacer()
                        Text(theme.name).font(.system(size: 12)).foregroundStyle(.secondary)
                    }
                    LazyVGrid(columns: Array(repeating: GridItem(.flexible(), spacing: 3), count: 7), spacing: 6) {
                        ForEach(catalog.themes) { item in
                            Button { settings.preferences.appearance.theme = item.id } label: {
                                Swatch(theme: item, selected: theme.id == item.id)
                            }
                            .buttonStyle(.plain).help(item.name).accessibilityLabel(item.name)
                            .accessibilityAddTraits(theme.id == item.id ? .isSelected : [])
                        }
                    }
                    options("装置尺寸", "size", appearance.size, suffix: "%").pickerStyle(.segmented)
                    options("时间格式", "format", appearance.format, suffix: " 小时").pickerStyle(.segmented)
                    Divider().padding(.vertical, 3)
                    Text("指针运动").fontWeight(.semibold)
                    row("运动模式") {
                        Picker("运动模式", selection: appearance.mode) {
                            Text("静谧").tag("quiet")
                            Text("柔和").tag("medium")
                            Text("活跃").tag("active")
                        }.pickerStyle(.segmented)
                    }
                    options("编舞曲目", "choreography", appearance.choreography)
                        .disabled(settings.preferences.appearance.mode == "quiet")
                    VStack(alignment: .leading, spacing: 5) {
                        row("动画帧率") {
                            Picker("动画帧率", selection: appearance.fps) {
                                Text("跟随显示器").tag("auto")
                                Text("省电").tag("eco")
                                Divider()
                                ForEach((catalog.options["fps"] ?? []).filter {
                                    (Int($0) ?? Int.max) <= settings.display.maximum || ($0 == appearance.wrappedValue.fps && Int($0) != nil)
                                }, id: \.self) {
                                    Text($0 + " FPS").tag($0)
                                }
                            }
                        }
                        Text(settings.energy.description(appearance.wrappedValue.fps, display: settings.display))
                            .font(.system(size: 11)).foregroundStyle(.secondary)
                    }
                    .help("跟随显示器时，接电和电池供电都支持 ProMotion。静止时自动停绘。省电模式在换分钟时只转动需要变化的指针。")
                    toggle("缓慢漂移", appearance.drift)
                    Divider().padding(.vertical, 3)
                    Text("桌面").fontWeight(.semibold)
                    toggle("显示动态壁纸", $settings.preferences.wallpaper)
                    row("显示范围") {
                        Picker("显示范围", selection: $settings.preferences.allDisplays) {
                            Text("主显示器").tag(false)
                            Text("所有显示器").tag(true)
                        }
                    }.disabled(!settings.preferences.wallpaper)
                    toggle("暂停壁纸", $settings.paused).disabled(!settings.preferences.wallpaper)
                    if settings.loginStatus == .requiresApproval {
                        row("登录时启动") {
                            Button("前往系统设置允许…") { SMAppService.openSystemSettingsLoginItems() }
                                .buttonStyle(.link).accessibilityLabel("前往系统设置允许登录时启动")
                            Button("取消登记") { settings.setLogin(false) }
                        }
                    } else {
                        toggle("登录时启动", Binding(get: { settings.loginStatus == .enabled },
                                                    set: { settings.setLogin($0) }))
                    }
                }.toggleStyle(.switch).padding(.horizontal, 22).padding(.bottom, 18)
            }
            Divider()
            HStack {
                Image(systemName: "clock")
                Text("关闭窗口后，可从菜单栏重新打开")
                Spacer()
                Button { NSApp.terminate(nil) } label: { Image(systemName: "power") }
                    .buttonStyle(.plain).help("退出 ClockClock 24 (⌘Q)").accessibilityLabel("退出应用")
            }.font(.system(size: 12)).foregroundStyle(.secondary)
                .padding(.horizontal, 22).padding(.vertical, 15)
        }
        .frame(width: 326)
        .background(Color(nsColor: .windowBackgroundColor))
    }
}
