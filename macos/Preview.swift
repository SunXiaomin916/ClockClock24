import SwiftUI

private struct ClockSurface: NSViewRepresentable {
    let clock: ClockView
    func makeNSView(context: Context) -> ClockView { clock }
    func updateNSView(_ nsView: ClockView, context: Context) {}
}

@MainActor
private final class ControlVisibility: ObservableObject {
    @Published var active = false
    private var timer: Timer?

    func show() {
        if !active { active = true }
        if let timer, timer.isValid {
            timer.fireDate = Date().addingTimeInterval(2.7)
        } else {
            timer = Timer.scheduledTimer(withTimeInterval: 2.7, repeats: false) { [weak self] _ in
                Task { @MainActor in self?.active = false }
            }
        }
    }
}

struct Preview: View {
    @ObservedObject var settings: ClockSettings
    let clock: ClockView
    let demo: () -> Void
    let fullScreen: () -> Void
    @StateObject private var controls = ControlVisibility()

    var body: some View {
        let theme = settings.catalog.themes.first { $0.id == settings.preferences.appearance.theme }
            ?? settings.catalog.themes[0]
        let visible = settings.inspector || controls.active
        let ink = (UInt32(theme.bg.dropFirst(), radix: 16) ?? 0) > 0x888888 ? Color.black : Color.white
        HStack(spacing: 0) {
            ZStack {
                Color(clockHex: theme.bg)
                ClockSurface(clock: clock).allowsHitTesting(false)
                VStack(spacing: 0) {
                    if !settings.fullScreen {
                        HStack {
                            Text("ClockClock 24").font(.system(size: 13, weight: .medium))
                            Spacer()
                        }.padding(.leading, 92).padding(.top, 13)
                    }
                    Spacer()
                    HStack(spacing: 18) {
                        Button(action: demo) {
                            Label("播放编舞", systemImage: "play.fill").labelStyle(.titleAndIcon)
                        }.disabled(settings.energy.minimal)
                        .help(settings.energy.minimal ? "系统正在减少动态效果" : "播放一次编舞 (D)")
                        Spacer()
                        if !settings.inspector {
                            Button { settings.inspector = true } label: {
                                Image(systemName: "sidebar.trailing")
                            }.help("打开设置 (C)").accessibilityLabel("打开设置")
                        }
                        Button(action: fullScreen) {
                            Image(systemName: settings.fullScreen ? "arrow.down.right.and.arrow.up.left" :
                                    "arrow.up.left.and.arrow.down.right")
                        }.help(settings.fullScreen ? "退出全屏 (Esc)" : "全屏 (F)").accessibilityLabel("切换全屏")
                    }.font(.system(size: 14, weight: .medium)).padding(.horizontal, 24).padding(.bottom, 21)
                }
                .foregroundStyle(ink.opacity(0.8)).buttonStyle(.plain)
                .opacity(visible ? 1 : 0).allowsHitTesting(visible)
                .animation(.easeOut(duration: 0.2), value: visible)
            }
            .contentShape(Rectangle())
            .onContinuousHover { phase in
                guard !settings.inspector else { return }
                if case .active = phase { controls.show() } else { controls.active = false }
            }
            if settings.inspector {
                Divider()
                Inspector(settings: settings, theme: theme)
            }
        }
        .ignoresSafeArea()
        .onChange(of: settings.inspector) { shown in if !shown { controls.show() } }
        .alert("ClockClock 24", isPresented: Binding(get: { settings.error != nil }, set: {
            if !$0 { settings.error = nil }
        })) {
            Button("好") { settings.error = nil }
        } message: {
            Text(settings.error ?? "")
        }
    }
}
