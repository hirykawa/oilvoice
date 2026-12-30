import SwiftUI

/// iPhone 版が使っているオープンソースとモデル。本文は LICENSES/ のファイルをそのまま出す。
/// 使うものを変えたら、ここも直す（Mac 版の一覧は THIRD_PARTY_NOTICES.md）
struct License: Identifiable {
    let name: String
    let use: String
    let license: String
    let copyright: String
    let url: String
    /// LICENSES/ の中のファイル名
    let file: String
    var id: String { name }

    static let models = [
        License(name: "Haas-ja-v1.5（Core ML 版）", use: "日本語の音声認識（Neural Engine）", license: "Apache License 2.0",
                copyright: "Third Intelligence, Inc.", url: "https://huggingface.co/third-intelligence/Haas-ja-v1.5-CoreML",
                file: "Haas-ja-v1.5-Apache-2.0.txt"),
        License(name: "Haas-ja-v1.5（GGUF 版）", use: "日本語の音声認識（CPU、選んだときだけ）", license: "Apache License 2.0",
                copyright: "Third Intelligence, Inc.（GGUF への変換: sakasegawa）", url: "https://huggingface.co/sakasegawa/Haas-ja-v1.5-GGUF",
                file: "Haas-ja-v1.5-Apache-2.0.txt"),
        License(name: "Silero VAD v6.2（GGUF 版）", use: "話している区間の検出", license: "MIT License",
                copyright: "Copyright (c) 2020-present Silero Team（GGUF への変換: sakasegawa）", url: "https://github.com/snakers4/silero-vad",
                file: "silero-vad-MIT.txt"),
    ]

    static let code = [
        License(name: "HaasCoreML（Haas-ASR）", use: "Core ML 版の認識を動かす", license: "Apache License 2.0",
                copyright: "Third Intelligence, Inc.", url: "https://github.com/third-intelligence/Haas-ASR",
                file: "Haas-ja-v1.5-Apache-2.0.txt"),
        License(name: "speech.cpp", use: "話している区間の検出と、CPU での認識を動かす", license: "MIT License",
                copyright: "Copyright (c) 2026 Sakasegawa", url: "https://github.com/nyosegawa/speech.cpp", file: "speech.cpp-MIT.txt"),
        License(name: "ggml", use: "speech.cpp の計算ライブラリ", license: "MIT License",
                copyright: "Copyright (c) 2023-2026 The ggml authors", url: "https://github.com/nyosegawa/ggml", file: "ggml-MIT.txt"),
        License(name: "tinyBLAS・Arm Optimized Routines・YaRN", use: "ggml に含まれる計算のコード", license: "MIT License",
                copyright: "Copyright 2024 Mozilla Foundation\nCopyright (c) Arm Limited\nCopyright (c) 2023 Jeffrey Quesnelle and Bowen Peng",
                url: "https://github.com/nyosegawa/ggml", file: "ggml-third-party-MIT.txt"),
    ]

    var text: String {
        Bundle.main.url(forResource: file, withExtension: nil, subdirectory: "LICENSES")
            .flatMap { try? String(contentsOf: $0, encoding: .utf8) } ?? "\(file) が見つかりません"
    }
}

struct LicensesView: View {
    var body: some View {
        List {
            section("ダウンロードするモデル", License.models,
                    "Hugging Face から取得します。重みは変えていません（Core ML 版は、この iPhone で使える形に変換して置きます）。")
            section("アプリに組み込んでいるもの", License.code, nil)
        }
        .navigationTitle("ライセンス")
    }

    private func section(_ title: String, _ items: [License], _ note: String?) -> some View {
        Section {
            ForEach(items) { item in
                NavigationLink { LicenseDetail(item: item) } label: {
                    VStack(alignment: .leading, spacing: 2) {
                        Text(item.name)
                        Text("\(item.license)・\(item.use)").font(.footnote).foregroundStyle(.secondary)
                    }
                }
            }
        } header: { Text(title) } footer: { if let note { Text(note) } }
    }
}

private struct LicenseDetail: View {
    let item: License

    var body: some View {
        ScrollView {
            VStack(alignment: .leading, spacing: 12) {
                Text(item.copyright)
                if let url = URL(string: item.url) { SwiftUI.Link(item.url, destination: url).font(.footnote) }
                Divider()
                Text(item.text).font(.caption.monospaced()).textSelection(.enabled)
            }
            .frame(maxWidth: .infinity, alignment: .leading)
            .padding()
        }
        .navigationTitle(item.name).navigationBarTitleDisplayMode(.inline)
    }
}
