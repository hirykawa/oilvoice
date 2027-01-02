import CoreML
import Foundation

/// 公式の Core ML 版 Haas-ja-v1.5（int8、Apache-2.0）。固定リビジョンと SHA-256 で確認する。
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

    private static var staging: URL? {
        Link.keyboardModel?.deletingLastPathComponent().appendingPathComponent(folder + ".installing")
    }

    // 現行モデルは取得・検証・コンパイルが完了するまで残す。
    static func install(report: @escaping @Sendable (String, Double?) -> Void) async throws {
        prepareSharedDirectory()
        guard let target = Link.keyboardModel, let dir = staging else { throw AppError("共有領域を開けません。") }
        let fm = FileManager.default
        if fm.fileExists(atPath: dir.path) { try fm.removeItem(at: dir) }
        try fm.createDirectory(at: dir, withIntermediateDirectories: true)
        defer { try? fm.removeItem(at: dir) }
        let total = Double(files.reduce(Int64(0)) { $0 + $1.size })
        var done: Int64 = 0
        for f in files.sorted(by: { $0.size < $1.size }) {
            try Task.checkCancellation()
            let offset = done
            let observer = DownloadProgress { bytes in
                report("ダウンロード中", min(1, Double(offset + bytes) / total))
            }
            let remote = "https://huggingface.co/\(repo)/resolve/\(revision)/\(folder)/\(f.path)"
            let (tmp, response) = try await URLSession.shared.download(from: URL(string: remote)!, delegate: observer)
            defer { try? fm.removeItem(at: tmp) }
            try Task.checkCancellation()
            guard (response as? HTTPURLResponse)?.statusCode == 200 else {
                throw AppError("モデルを取得できませんでした。通信環境を確認し、もう一度お試しください。")
            }
            guard try sha256Hex(of: tmp) == f.sha else { throw AppError("モデルの検証に失敗しました。再取得してください。") }
            let dest = dir.appendingPathComponent(f.path)
            try fm.createDirectory(at: dest.deletingLastPathComponent(), withIntermediateDirectories: true)
            try fm.moveItem(at: tmp, to: dest)
            done += f.size
            report("ダウンロード中", Double(done) / total)
        }
        try Task.checkCancellation()
        report("このiPhone用に変換中", nil)
        let made = try await MLModel.compileModel(at: dir.appendingPathComponent(package))
        defer { try? fm.removeItem(at: made) }
        try Task.checkCancellation()
        try fm.moveItem(at: made, to: dir.appendingPathComponent(compiled))
        try fm.removeItem(at: dir.appendingPathComponent(package))
        try Task.checkCancellation()
        if fm.fileExists(atPath: target.path) {
            _ = try fm.replaceItemAt(target, withItemAt: dir)
        } else {
            try fm.moveItem(at: dir, to: target)
        }
        Link.defaults?.set(UUID().uuidString, forKey: Link.modelVersionKey)
    }

    static func remove() throws {
        guard let target = Link.keyboardModel, let staging else { throw AppError("共有領域を開けません。") }
        let fm = FileManager.default
        for directory in [staging, legacyDirectory, target] where fm.fileExists(atPath: directory.path) {
            try fm.removeItem(at: directory)
        }
        Link.defaults?.set(UUID().uuidString, forKey: Link.modelVersionKey)
    }

    static func storage() async -> (speech: Int64, speaker: Int64) {
        func bytes(_ url: URL?) -> Int64 {
            guard let url, let list = FileManager.default.enumerator(at: url, includingPropertiesForKeys: [.fileSizeKey]) else { return 0 }
            var sum: Int64 = 0
            for case let file as URL in list {
                sum += Int64((try? file.resourceValues(forKeys: [.fileSizeKey]).fileSize) ?? 0)
            }
            return sum
        }
        return (bytes(Link.keyboardModel) + bytes(staging) + bytes(legacyDirectory), bytes(SpeakerModel.compiled))
    }
}

private final class DownloadProgress: NSObject, URLSessionDownloadDelegate {
    let report: @Sendable (Int64) -> Void
    init(_ report: @escaping @Sendable (Int64) -> Void) { self.report = report }

    func urlSession(_ session: URLSession, downloadTask: URLSessionDownloadTask, didWriteData: Int64,
                    totalBytesWritten: Int64, totalBytesExpectedToWrite: Int64) {
        if totalBytesWritten / 1_000_000 != (totalBytesWritten - didWriteData) / 1_000_000 {
            report(totalBytesWritten)
        }
    }
    func urlSession(_ session: URLSession, downloadTask: URLSessionDownloadTask, didFinishDownloadingTo location: URL) {}
}

/// 音声認識用のエンコーダやデコーダは読み込まず、登録専用のネットワークだけを使う。
enum SpeakerModel {
    private static let files = [
        ("Manifest.json", "395a8d90764c2cdd295ed10062abe1e2e4c34d3991db6a55884a19a176651a80"),
        ("Data/com.apple.CoreML/model.mlmodel", "a7dcf44e354f716258b2173b34988292e579df5144d865e7123b7ba75e202b00"),
        ("Data/com.apple.CoreML/weights/weight.bin", "13a78a7d6f35498948a22c42b857093723566f12e0dbc90566a7abb5ec9c2fe8"),
    ]
    static var compiled: URL {
        ModelManager.shared.directory.appendingPathComponent("speaker-\(CoreMLModel.revision).mlmodelc")
    }
    static var ready: Bool { FileManager.default.fileExists(atPath: compiled.path) }

    static func prepare() async throws {
        if ready { return }
        let fm = FileManager.default
        let dir = fm.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        let package = dir.appendingPathComponent("speaker.mlpackage")
        defer { try? fm.removeItem(at: dir) }
        for (path, hash) in files {
            try Task.checkCancellation()
            let remote = "https://huggingface.co/\(CoreMLModel.repo)/resolve/\(CoreMLModel.revision)/\(CoreMLModel.folder)/speaker.mlpackage/\(path)"
            let (tmp, response) = try await URLSession.shared.download(from: URL(string: remote)!)
            defer { try? fm.removeItem(at: tmp) }
            guard (response as? HTTPURLResponse)?.statusCode == 200, try sha256Hex(of: tmp) == hash else {
                throw AppError("声の登録用モデルを取得できませんでした。通信環境を確認して再試行してください。")
            }
            let dest = package.appendingPathComponent(path)
            try fm.createDirectory(at: dest.deletingLastPathComponent(), withIntermediateDirectories: true)
            try fm.moveItem(at: tmp, to: dest)
        }
        let model = try await MLModel.compileModel(at: package)
        defer { try? fm.removeItem(at: model) }
        try Task.checkCancellation()
        if !ready { try fm.moveItem(at: model, to: compiled) }
    }

    static func enroll(_ samples: [Float]) async throws -> [Float] {
        let config = MLModelConfiguration()
        config.computeUnits = .cpuAndGPU
        let model = try await MLModel.load(contentsOf: compiled, configuration: config)
        try Task.checkCancellation()
        let input = try MLMultiArray(shape: [1, NSNumber(value: samples.count)], dataType: .float32)
        input.withUnsafeMutableBufferPointer(ofType: Float.self) { dst, _ in
            _ = dst.update(fromContentsOf: samples)
        }
        let features = try MLDictionaryFeatureProvider(dictionary: ["audio": input])
        let result = try await model.prediction(from: features)
        guard let output = result.featureValue(for: "voiceprint")?.multiArrayValue,
              output.count == 192, output.dataType == .float32 else { throw AppError("声紋を作成できませんでした。") }
        return (0..<output.count).map { output[$0].floatValue }
    }
}
