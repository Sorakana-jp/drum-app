import Foundation

/// Saves/loads named calibration profiles as JSON under Application
/// Support, so a profile can be reused across launches ("保存して再利用")
/// or skipped entirely for a one-off session ("毎回キャリブレーション").
final class CalibrationStore {
    static let shared = CalibrationStore()

    private let directoryURL: URL

    private init() {
        let base = FileManager.default.urls(for: .applicationSupportDirectory, in: .userDomainMask).first!
        directoryURL = base.appendingPathComponent("AirDrum/Profiles", isDirectory: true)
        try? FileManager.default.createDirectory(at: directoryURL, withIntermediateDirectories: true)
    }

    func listProfileNames() -> [String] {
        let files = try? FileManager.default.contentsOfDirectory(at: directoryURL, includingPropertiesForKeys: nil)
        return (files ?? [])
            .filter { $0.pathExtension == "json" }
            .map { $0.deletingPathExtension().lastPathComponent }
            .sorted()
    }

    func load(name: String) -> CalibrationProfile? {
        let url = directoryURL.appendingPathComponent("\(name).json")
        guard let data = try? Data(contentsOf: url) else { return nil }
        return try? JSONDecoder().decode(CalibrationProfile.self, from: data)
    }

    @discardableResult
    func save(_ profile: CalibrationProfile) -> Bool {
        let url = directoryURL.appendingPathComponent("\(profile.id).json")
        guard let data = try? JSONEncoder().encode(profile) else { return false }
        return (try? data.write(to: url, options: .atomic)) != nil
    }

    func delete(name: String) {
        let url = directoryURL.appendingPathComponent("\(name).json")
        try? FileManager.default.removeItem(at: url)
    }
}
