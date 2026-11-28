import Foundation
import SheepCore

/// Persists `PetSettings` as JSON in `%APPDATA%\DesktopSheep\settings.json` and tells
/// observers when they change.
final class SettingsStore {
    private let file: URL?
    private var observers: [(PetSettings) -> Void] = []
    /// When false, changes apply for this session only (used by `--count`).
    var persists = true

    var settings: PetSettings {
        didSet {
            settings = settings.clamped()
            guard settings != oldValue else { return }
            save()
            observers.forEach { $0(settings) }
        }
    }

    init() {
        if let appData = ProcessInfo.processInfo.environment["APPDATA"] {
            file = URL(fileURLWithPath: appData).appendingPathComponent("DesktopSheep").appendingPathComponent("settings.json")
        } else {
            file = nil
        }
        if let file, let data = try? Data(contentsOf: file),
           let saved = try? JSONDecoder().decode(PetSettings.self, from: data) {
            settings = saved
        } else {
            settings = PetSettings()
        }
    }

    func observe(_ observer: @escaping (PetSettings) -> Void) { observers.append(observer) }

    func update(_ change: (inout PetSettings) -> Void) {
        var s = settings
        change(&s)
        settings = s
    }

    private func save() {
        guard persists, let file else { return }
        let encoder = JSONEncoder()
        encoder.outputFormatting = [.prettyPrinted, .sortedKeys]
        guard let data = try? encoder.encode(settings) else { return }
        try? FileManager.default.createDirectory(at: file.deletingLastPathComponent(), withIntermediateDirectories: true)
        try? data.write(to: file, options: .atomic)
    }
}
