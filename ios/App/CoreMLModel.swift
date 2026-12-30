import CoreML
import Foundation

/// 公式の Core ML 版 Haas-ja-v1.5（int8、Apache-2.0）。固定リビジョンと SHA-256 で確認する。
/// 話者を追う機能は使わないので、そのためのネットワーク（speaker.mlpackage）は取得しない。
enum CoreMLModel {
    static let repo = "third-intelligence/Haas-ja-v1.5-CoreML"
    static let revision = "d94a9ea278fe0b23d2e4fcc3c4d5e11d547ee061"
    static let folder = Link.modelFolder
    static let files: [(path: String, size: Int64, sha: String)] = [
        ("config.json", 916, "22737bb36eca13f11ef4b123a3c15fe663ce24e397ae503cb0600ccbc7044013"),
        ("decoder.bin", 25_019_004, "204b6001f3b2e7b7bd0e1092f74b2ce65eac72ba6fb7016ea93a9c59aa74a02a"),
        ("encoder.mlpackage/Data/com.apple.CoreML/model.mlmodel", 4_522_092, "05536687edd6169dc6dc263e6e1ec9db129a6dc62a6e07a5e4c35a4f29c00c52"),
        ("encoder.mlpackage/Data/com.apple.CoreML/weights/weight.bin", 635_690_510, "b45ac06e13e2e069ece599b3d7843116289e23652cb005340ef5b84886963420"),
        ("encoder.mlpackage/Manifest.json", 617, "1c975d88700f7a8e5c8da44ff991174a18965684f75346c3c2a593cc8b8aa7b6"),
        ("mel_filterbank.f32", 131_584, "eb5cf9eb93b8038062ebc849b14ec85098abe1c915bc22262be8ad336bcf563a"),
        ("mel_window.f32", 1_600, "6a66c2c694505b41b8987c4885a618e1a32612b43a4935a208a3c9c956b22d02"),
        ("tokenizer.json", 405_686, "84b89b105a1fad5df41331da14326f3edb80ecb9970a9bda5f1892b5c278a832"),
        ("vocab.json", 23_661, "156c91933e9297a962ace483cf6a82af744e973c68ed6087b9b283ea0ed5c0d0"),
    ]

    private static let package = "encoder.mlpackage"
    private static let compiled = "encoder.mlmodelc"
}

extension CoreMLModel {
    private static var legacyDirectory: URL {
        ModelManager.shared.directory.appendingPathComponent(folder, isDirectory: true)
    }
    // 取得済みの判定にはキーボードから読める共有領域だけを使う。
    static func prepareSharedDirectory() {
        guard let shared = Link.keyboardModel else { return }
        var dir = shared.deletingLastPathComponent()
        let fm = FileManager.default
        try? fm.createDirectory(at: dir, withIntermediateDirectories: true)
        var values = URLResourceValues()
        values.isExcludedFromBackup = true
        try? dir.setResourceValues(values)
        if !fm.fileExists(atPath: shared.path), fm.fileExists(atPath: legacyDirectory.path) {
            try? fm.moveItem(at: legacyDirectory, to: shared)
        }
    }

    private static func exists(in directory: URL, _ f: (path: String, size: Int64, sha: String)) -> Bool {
        let attrs = try? FileManager.default.attributesOfItem(atPath: directory.appendingPathComponent(f.path).path)
        return (attrs?[.size] as? NSNumber)?.int64Value == f.size
    }

    private static func isCompiled(in directory: URL) -> Bool {
        FileManager.default.fileExists(atPath: directory.appendingPathComponent(compiled).path)
    }

    static var isInstalled: Bool {
        guard let directory = Link.keyboardModel else { return false }
        return isCompiled(in: directory) && files.allSatisfy { $0.path.hasPrefix(package) || exists(in: directory, $0) }
    }

    /// 足りないファイルだけを取得し、この iPhone で使える形にする
    static func ensure() async throws {
        prepareSharedDirectory()
        guard let directory = Link.keyboardModel else { throw AppError("キーボードとの共有領域を開けません") }
        let compiledAlready = isCompiled(in: directory)
        let models = ModelManager.shared
        // 小さいファイルから取り、最後に大きな重みを取る
        for f in files.sorted(by: { $0.size < $1.size }) where !exists(in: directory, f) && !(compiledAlready && f.path.hasPrefix(package)) {
            try await models.fetch(repo: repo, revision: revision, file: "\(folder)/\(f.path)", sha: f.sha,
                                   to: directory.appendingPathComponent(f.path), label: "音声認識モデル")
        }
        guard !compiledAlready else { return }
        // 変換した形を、消えないモデルの置き場に置く。元のファイル（約 0.64 GB）はもう使わないので消す
        let fm = FileManager.default
        let made = try await MLModel.compileModel(at: directory.appendingPathComponent(package))
        try fm.moveItem(at: made, to: directory.appendingPathComponent(compiled))
        try? fm.removeItem(at: directory.appendingPathComponent(package))
    }
}

extension ModelManager {
    var isReady: Bool { CoreMLModel.isInstalled }

    func ensure() async throws {
        try await CoreMLModel.ensure()
        await MainActor.run { self.state = .ready }
    }
}
