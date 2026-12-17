// Build tool only. Use the original Canvas renderer once to make Retina assets for Core Animation.
import AppKit
import CryptoKit
import WebKit

enum ExportError: Error { case invalidAsset(String) }

@MainActor func exportArtwork(to output: URL) async throws {
    let config = WKWebViewConfiguration()
    config.websiteDataStore = .nonPersistent()
    let view = WKWebView(frame: NSRect(x: 0, y: 0, width: 1080, height: 480), configuration: config)
    for script in ["glyphs", "choreography", "config", "metal", "renderer"] {
        let source = try String(contentsOfFile: "js/\(script).js", encoding: .utf8)
        _ = try await view.evaluateJavaScript(source)
    }
    guard let ids = try await view.evaluateJavaScript("Object.keys(ClockClockConfig.THEMES)") as? [String] else {
        throw ExportError.invalidAsset("themes")
    }
    var images = [SHA256.Digest: String]()
    var manifest = [String: [String: String]]()
    try FileManager.default.createDirectory(at: output, withIntermediateDirectories: true)

    func save(_ url: String, named name: String) throws -> String {
        guard let payload = url.split(separator: ",").last, let data = Data(base64Encoded: String(payload)),
              !data.isEmpty else { throw ExportError.invalidAsset(name) }
        let digest = SHA256.hash(data: data)
        if let existing = images[digest] { return existing }
        let file = name + (url.hasPrefix("data:image/jpeg;") ? ".jpg" : ".png")
        try data.write(to: output.appendingPathComponent(file))
        images[digest] = file
        return file
    }

    for id in ids {
        let value = try await view.callAsyncJavaScript("""
            const canvas = () => document.createElement("canvas");
            const faces = canvas(), r = new ClockClockRenderer.Renderer(null, faces, canvas());
            const theme = r.theme = ClockClockConfig.THEMES[id];
            r.ratio = 3;
            if (theme.texture) r.texture = r.createTexture(theme.texture);
            faces.width = 1080 * r.ratio; faces.height = 480 * r.ratio;
            r.drawFaces();
            const assets = {plate: faces.toDataURL("image/jpeg", 0.965)};
            for (let i = 0; i < 2; i++) {
              if (theme.metals?.[i]) assets.shadow ??= r.createMetalShadow().toDataURL();
              else assets[i] = r.createHandSprite(i === 0).toDataURL();
            }
            faces.width = faces.height = 1;
            return assets;
            """, arguments: ["id": id], in: nil, contentWorld: .page)
        guard let assets = value as? [String: String] else { throw ExportError.invalidAsset(id) }
        for (part, url) in assets.sorted(by: { $0.key < $1.key }) {
            manifest[id, default: [:]][part] = try save(url, named: id + "-" + part)
        }
    }
    for metal in ["silver", "gold"] {
        let value = try await view.callAsyncJavaScript("""
            const m = ClockClockMetal.createAtlas(metal, 3, document);
            return {image: m.canvas.toDataURL(), frames: String(ClockClockMetal.FRAMES),
                    columns: String(m.canvas.width / m.tileWidth)};
            """, arguments: ["metal": metal], in: nil, contentWorld: .page)
        guard var info = value as? [String: String], let url = info["image"] else {
            throw ExportError.invalidAsset(metal)
        }
        info["image"] = try save(url, named: metal)
        manifest["atlas-" + metal] = info
    }
    let encoder = JSONEncoder()
    encoder.outputFormatting = [.sortedKeys]
    try encoder.encode(manifest).write(to: output.appendingPathComponent("manifest.json"))
}

let app = NSApplication.shared
app.setActivationPolicy(.prohibited)
Task { @MainActor in
    do {
        try await exportArtwork(to: URL(fileURLWithPath: CommandLine.arguments[1]))
        exit(0)
    } catch {
        fputs("Failed to export clock artwork: \(error)\n", stderr)
        exit(1)
    }
}
app.run()
