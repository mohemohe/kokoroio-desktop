import Combine
import Sparkle
import SwiftUI

@MainActor
final class UpdateService: ObservableObject {
    private let controller: SPUStandardUpdaterController
    @Published private(set) var canCheckForUpdates = false
    @Published private(set) var automaticallyChecksForUpdates = false
    @Published private(set) var automaticallyDownloadsUpdates = false

    init(startingUpdater: Bool = true) {
        controller = SPUStandardUpdaterController(
            startingUpdater: startingUpdater, updaterDelegate: nil, userDriverDelegate: nil
        )
        controller.updater.publisher(for: \.canCheckForUpdates)
            .assign(to: &$canCheckForUpdates)
        controller.updater.publisher(for: \.automaticallyChecksForUpdates)
            .assign(to: &$automaticallyChecksForUpdates)
        controller.updater.publisher(for: \.automaticallyDownloadsUpdates)
            .assign(to: &$automaticallyDownloadsUpdates)
    }

    func checkForUpdates() { controller.checkForUpdates(nil) }

    func setAutomaticChecks(_ enabled: Bool) {
        controller.updater.automaticallyChecksForUpdates = enabled
    }

    func setAutomaticDownloads(_ enabled: Bool) {
        controller.updater.automaticallyDownloadsUpdates = enabled
    }
}

struct UpdateSettingsView: View {
    @EnvironmentObject private var updates: UpdateService

    var body: some View {
        Section {
            Toggle("アップデートを自動で確認", isOn: Binding(
                get: { updates.automaticallyChecksForUpdates }, set: updates.setAutomaticChecks
            ))
            Toggle("アップデートを自動でダウンロード・インストール", isOn: Binding(
                get: { updates.automaticallyDownloadsUpdates }, set: updates.setAutomaticDownloads
            ))
            .disabled(!updates.automaticallyChecksForUpdates)
            Button("アップデートを確認…", action: updates.checkForUpdates)
                .disabled(!updates.canCheckForUpdates)
            Text("更新をバックグラウンドで取得し、アプリ終了時にインストールします。")
                .scaledFont(.caption1).foregroundStyle(.secondary)
        } header: {
            Text("アップデート").scaledFont(.caption1)
        }
    }
}
