import Foundation

/// 認識の書き方（Haas-ja-v1.5 の transcript_mode）
enum TranscriptMode: String, Codable, CaseIterable, Identifiable {
    case intended, verbatim
    var id: String { rawValue }
    var label: String {
        switch self {
        case .verbatim: return "話したとおりに書く"
        case .intended: return "言いたかったことを書く（「えーと」や言い直しを除く）"
        }
    }
}

#if os(macOS)
/// 認識モデルの量子化（ファイル・大きさ・SHA-256）
enum ModelVariant: String, Codable, CaseIterable, Identifiable {
    case q4_k, q5_k, q6_k, q8_0
    var id: String { rawValue }
    var fileName: String {
        switch self {
        case .q4_k: return "Haas-629M-ja-v1.5-Q4_K.gguf"
        case .q5_k: return "Haas-629M-ja-v1.5-Q5_K.gguf"
        case .q6_k: return "Haas-629M-ja-v1.5-Q6_K.gguf"
        case .q8_0: return "Haas-629M-ja-v1.5-Q8_0.gguf"
        }
    }
    var size: Int64 {
        switch self {
        case .q4_k: return 379_360_544
        case .q5_k: return 455_480_608
        case .q6_k: return 536_358_176
        case .q8_0: return 683_840_800
        }
    }
    var sha256: String {
        switch self {
        case .q4_k: return "7b3070e07c37450d1d66a9bf90d7edb7d753e653aa2f40038f57bb9fed594daf"
        case .q5_k: return "dcf8e22a351ea156bb48109c22c36e8f1b8c35c5669c5a3841679286b47e457d"
        case .q6_k: return "46d3563d5903d2fde20454fd3d61c630a9a45c5e682636fd55738da96c2dfca2"
        case .q8_0: return "33e969d6609e7f511b2bdadbbe32630ce86ec68f179c9d8ee51639d07aea294b"
        }
    }
    var label: String {
        switch self {
        case .q4_k: return "Q4_K（0.38 GB・メモリ 0.50 GiB）推奨"
        case .q5_k: return "Q5_K（0.46 GB・メモリ 0.57 GiB）"
        case .q6_k: return "Q6_K（0.54 GB・メモリ 0.64 GiB）"
        case .q8_0: return "Q8_0（0.68 GB・メモリ 0.79 GiB）"
        }
    }
}
#endif
