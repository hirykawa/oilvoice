import SwiftUI

@main
struct OilVoiceApp: App {
    init() {
        // モデルは取り直せるので、iCloud バックアップに入れない
        var dir = ModelManager.shared.directory
        var v = URLResourceValues()
        v.isExcludedFromBackup = true
        try? dir.setResourceValues(v)
        _ = DictationSession.shared
    }

    var body: some Scene {
        WindowGroup {
            HomeView()
                .tint(Theme.amber)
                .onOpenURL { url in
                    guard url.scheme == Link.scheme, url.host() == "start" else { return }
                    let session = DictationSession.shared
                    session.openedFromKeyboard = true
                    Task { await session.start() }
                }
        }
    }
}
