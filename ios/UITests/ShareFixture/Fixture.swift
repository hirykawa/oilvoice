import SwiftUI

/// テスト専用の共有元。OilVoice のプロセス外から iOS の共有シートで M4A を渡す。
@main
struct Fixture: App {
    var body: some Scene { WindowGroup { Host() } }
}

struct Host: UIViewControllerRepresentable {
    func makeUIViewController(context: Context) -> Screen { Screen() }
    func updateUIViewController(_ c: Screen, context: Context) {}
}

final class Screen: UIViewController {
    private var launched = false

    override func viewDidAppear(_ animated: Bool) {
        super.viewDidAppear(animated)
        guard !launched else { return }
        launched = true
        let url = Bundle.main.url(forResource: "Memo", withExtension: "m4a")!
        let dest = FileManager.default.temporaryDirectory.appendingPathComponent("\(UUID()).m4a")
        try! FileManager.default.copyItem(at: url, to: dest)
        let sheet = UIActivityViewController(activityItems: [dest], applicationActivities: nil)
        sheet.completionWithItemsHandler = { _, _, _, _ in try? FileManager.default.removeItem(at: dest) }
        present(sheet, animated: true)
    }
}
