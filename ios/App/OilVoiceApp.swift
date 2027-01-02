import SwiftUI

@main
struct OilVoiceApp: App {
    init() {
        // モデルは取り直せるので、iCloud バックアップに入れない
        var dir = ModelManager.shared.directory
        var v = URLResourceValues()
        v.isExcludedFromBackup = true
        try? dir.setResourceValues(v)
        CoreMLModel.prepareSharedDirectory()
        #if DEBUG && targetEnvironment(simulator)
        if ProcessInfo.processInfo.environment["OILVOICE_TEST_KEYBOARD"] == "1",
           let path = AppInfo.feedPath, let url = Link.container?.appendingPathComponent("keyboard-test.wav"),
           let wave = try? Data(contentsOf: URL(fileURLWithPath: path)) {
            try? wave.write(to: url, options: .atomic)
            Link.defaults?.set(Date().addingTimeInterval(120), forKey: "testKeyboardUntil")
        } else {
            Link.defaults?.removeObject(forKey: "testKeyboardUntil")
        }
        #endif
    }

    var body: some Scene {
        WindowGroup {
            HomeView()
                .tint(Theme.action)
        }
    }
}
