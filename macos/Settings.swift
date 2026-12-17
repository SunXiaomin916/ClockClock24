import AppKit
import ServiceManagement

struct Appearance: Codable, Equatable {
    var theme, mode, choreography, format, fps, size: String
    var drift: Bool

    var webProperties: [String: Any] {
        let values: [String: Any] = ["theme": theme, "mode": mode, "choreography": choreography,
                                     "format": format, "fps": fps, "size": size, "drift": drift]
        return values.mapValues { ["value": $0] }
    }
}

struct Catalog: Decodable {
    struct Theme: Decodable, Identifiable {
        let id, name, bg, panel, panelHi, hole, hand, hand2: String
    }

    let themes: [Theme]
    let patterns: [String: String]
    let options: [String: [String]]
    let defaults: Appearance

    static func load() throws -> Catalog {
        guard let file = Bundle.main.url(forResource: "Catalog", withExtension: "json") else {
            throw CocoaError(.fileNoSuchFile)
        }
        let catalog = try JSONDecoder().decode(Catalog.self, from: Data(contentsOf: file))
        guard catalog.themes.contains(where: { $0.id == catalog.defaults.theme }) else {
            throw CocoaError(.fileReadCorruptFile)
        }
        return catalog
    }

    func validate(_ appearance: inout Appearance) {
        let fields: [String: WritableKeyPath<Appearance, String>] = [
            "theme": \.theme, "mode": \.mode, "choreography": \.choreography,
            "format": \.format, "fps": \.fps, "size": \.size
        ]
        for (key, field) in fields where options[key]?.contains(appearance[keyPath: field]) != true {
            appearance[keyPath: field] = defaults[keyPath: field]
        }
    }
}

struct Preferences: Codable, Equatable {
    var appearance: Appearance
    var wallpaper = true
    var allDisplays = false
}

protocol LoginService {
    var status: SMAppService.Status { get }
    func register() throws
    func unregister() throws
}

extension SMAppService: LoginService {}

@MainActor
final class ClockSettings: ObservableObject {
    private let storage: UserDefaults
    private let login: LoginService
    private static let settingsKey = "ClockPreferences"
    let catalog: Catalog
    var onChange: (() -> Void)?

    @Published var preferences: Preferences {
        didSet {
            guard preferences != oldValue else { return }
            storage.set(try? JSONEncoder().encode(preferences), forKey: Self.settingsKey)
            onChange?()
        }
    }
    // Pause and window presentation are session controls, never login defaults.
    @Published var paused = false { didSet { onChange?() } }
    @Published var inspector = true
    @Published var fullScreen = false
    @Published var error: String?
    @Published private(set) var loginStatus: SMAppService.Status

    init(catalog: Catalog, storage: UserDefaults = .standard, login: LoginService = SMAppService.mainApp) {
        self.catalog = catalog
        self.storage = storage
        self.login = login
        loginStatus = login.status
        var saved = storage.data(forKey: Self.settingsKey).flatMap {
            try? JSONDecoder().decode(Preferences.self, from: $0)
        } ?? Preferences(appearance: catalog.defaults)
        catalog.validate(&saved.appearance)
        preferences = saved
    }

    func refreshLoginStatus() {
        loginStatus = login.status
    }

    func setLogin(_ enabled: Bool) {
        do {
            if enabled && login.status != .enabled {
                try login.register()
            } else if !enabled && (login.status == .enabled || login.status == .requiresApproval) {
                try login.unregister()
            }
        } catch {
            self.error = "无法更改登录项。请将应用移到「应用程序」文件夹，再检查系统设置中的登录项。\n" + error.localizedDescription
        }
        refreshLoginStatus()
    }
}
