import Foundation

/// ~/Library/Logs/OilVoice.log（開発版は OilVoice-Dev.log）に書く簡単なログ
enum DebugLog {
    private static let queue = DispatchQueue(label: "oilvoice.log")
    private static let url: URL = {
        let dir = FileManager.default.urls(for: .libraryDirectory, in: .userDomainMask)[0].appendingPathComponent("Logs")
        try? FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
        return dir.appendingPathComponent(AppInfo.isDev ? "OilVoice-Dev.log" : "OilVoice.log")
    }()
    private static let fmt: DateFormatter = { let f = DateFormatter(); f.dateFormat = "HH:mm:ss.SSS"; return f }()

    static func log(_ s: @autoclosure () -> String) {
        let line = "\(fmt.string(from: Date())) \(s())\n"
        queue.async {
            if let h = try? FileHandle(forWritingTo: url) {
                h.seekToEndOfFile(); h.write(Data(line.utf8)); try? h.close()
            } else {
                try? line.write(to: url, atomically: false, encoding: .utf8)
            }
        }
    }

    /// 話した文字をログに書くときに通す。製品版のログは平文で残るので、中身は開発版でだけ書き、製品版では文字数だけにする
    static func userText(_ s: String) -> String {
        AppInfo.isDev ? s : "(\(s.count) chars)"
    }
}
