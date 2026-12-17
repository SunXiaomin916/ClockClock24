import AppKit

@main
struct Launcher {
    @MainActor static func main() {
        let app = NSApplication.shared
        app.setActivationPolicy(.accessory)
        do {
            let settings = ClockSettings(catalog: try Catalog.load())
            let controller = try AppController(settings: settings)
            app.delegate = controller
            withExtendedLifetime(controller) { app.run() }
        } catch {
            let alert = NSAlert(error: error)
            alert.messageText = "无法加载 ClockClock 24，请重新解压完整的应用。"
            alert.runModal()
            exit(1)
        }
    }
}
