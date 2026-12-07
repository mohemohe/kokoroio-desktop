import Foundation
import WindowsNative

/// WinSparkle owns the native update UI, downloads, and EdDSA verification.
@MainActor
final class WindowsUpdateService {
    static let shared = WindowsUpdateService()
    private(set) var isAvailable = false
    private(set) var status = "配布版でアップデートを確認できます。"
    private var started = false

    var automaticChecksEnabled: Bool {
        get { isAvailable && KokoroAutomaticUpdateChecks() != 0 }
        set { if isAvailable { KokoroSetAutomaticUpdateChecks(newValue ? 1 : 0) } }
    }

    func start() {
        guard !started else { return }
        started = true
        // Local UI smoke tests must not contact the public feed or alter update preferences.
        guard !CommandLine.arguments.contains("--smoke-test") else { return }
        do {
            var path = [UInt16](repeating: 0, count: 32768)
            var count: UInt32 = 0
            guard KokoroGetExecutablePath(&path, UInt32(path.count), &count) == 0 else {
                status = "アップデート用の実行ファイルを確認できません。"; return
            }
            let executable = URL(fileURLWithPath: String(decoding: path.prefix(Int(count)), as: UTF16.self))
            let directory = executable.deletingLastPathComponent()
            struct Version: Decodable { let version: String; let platform: String }
            let metadata = try JSONDecoder().decode(Version.self, from: Data(contentsOf: directory.appendingPathComponent("version.json")))
            guard metadata.platform == "windows-x64", metadata.version.range(of: #"\A[0-9]+\.[0-9]+\.[0-9]+(-[0-9A-Za-z.-]+)?\z"#, options: .regularExpression) != nil else {
                status = "アップデート用のバージョン情報が不正です。"; return
            }
            let key = try String(contentsOf: directory.appendingPathComponent("update-signing-public-key.txt"), encoding: .utf8)
                .trimmingCharacters(in: .whitespacesAndNewlines)
            guard let bytes = Data(base64Encoded: key), bytes.count == 32 else {
                status = "アップデート用の公開鍵を設定してください。"; return
            }
            let version = Array(metadata.version.utf16) + [0]
            let result = version.withUnsafeBufferPointer { characters in
                "https://mohemohe.github.io/kokoroio-desktop/appcast-windows.xml".withCString { feed in
                    key.withCString { KokoroInitializeUpdater(feed, $0, characters.baseAddress) }
                }
            }
            guard result == 0 else {
                status = "アップデート機能を開始できませんでした（Windows エラー \(result)）。"; return
            }
            isAvailable = true
            status = "現在のバージョン: \(metadata.version)"
        } catch {
            // A development build without release metadata has no update identity.
            status = "配布版でアップデートを確認できます。"
        }
    }

    func checkForUpdates() { if isAvailable { KokoroCheckForUpdates() } }
    func stop() { KokoroShutdownUpdater(); isAvailable = false }
}
