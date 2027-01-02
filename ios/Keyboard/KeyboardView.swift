import SwiftUI
import UIKit

struct KeyboardView: View {
    @ObservedObject var model: KeyboardModel
    private var s: DictationState { model.state }
    private var listening: Bool { s.phase == .listening }

    @State private var typing = false
    @State private var layout = Layout.kana
    @State private var alternate = false
    @State private var guide = false
    private var manual: Bool { typing || !model.hasFullAccess }

    private enum Layout: String, CaseIterable {
        case kana = "かな", english = "ABC", number = "123"

        func rows(_ alternate: Bool) -> [String] {
            switch self {
            case .kana:
                return alternate
                    ? ["がぎぐげござじずぜぞ", "だぢづでどばびぶべぼ", "ぱぴぷぺぽぁぃぅぇぉ", "ゃゅょっゎゔー！？"]
                    : ["あいうえおかきくけこ", "さしすせそたちつてと", "なにぬねのはひふへほ", "まみむめもやゆよー", "らりるれろわをんっ"]
            case .english:
                let rows = ["qwertyuiop", "asdfghjkl", "zxcvbnm"]
                return alternate ? rows.map { $0.uppercased() } : rows
            case .number:
                return ["1234567890", "-/:;()¥&@「", ".,?!'」#%+=", "_~*[]{}<>|"]
            }
        }
    }

    var body: some View {
        VStack(spacing: 5) {
            if manual {
                manualKeys
            } else {
                transcript
                if listening {
                    let left = max(0, KeyboardDictation.limitSeconds - s.seconds)
                    Text(String(format: "録音中　残り %d:%02d", left / 60, left % 60))
                        .font(.footnote.monospacedDigit()).foregroundStyle(left <= 30 ? Color.red : Color.secondary)
                        .accessibilityIdentifier("recordingTime")
                }
                talkRow
            }
            keyRow
        }
        .dynamicTypeSize(...DynamicTypeSize.xLarge)
        .onDisappear { typing = false; guide = false; alternate = false }
        .padding(.horizontal, 6).padding(.top, 8).padding(.bottom, 6)
    }

    // 手入力は共有領域やマイクに触れず、押した文字だけを入力先に渡す。
    @ViewBuilder private var manualKeys: some View {
        HStack(spacing: 4) {
            ForEach(Layout.allCases, id: \.self) { choice in
                Button {
                    layout = choice
                    alternate = false
                    guide = false
                } label: {
                    Text(choice.rawValue).frame(maxWidth: .infinity, maxHeight: .infinity)
                        .background(layout == choice && !guide ? Theme.amber : KeyStyle.fill,
                                    in: .rect(cornerRadius: 7))
                        .foregroundStyle(layout == choice && !guide ? Theme.ink : Color.primary)
                }
                .buttonStyle(.plain)
            }
            if layout != .number {
                Button { alternate.toggle(); guide = false } label: {
                    Text(layout == .kana ? (alternate ? "清音" : "濁・小") : (alternate ? "abc" : "⇧"))
                        .frame(maxWidth: .infinity, maxHeight: .infinity)
                }.buttonStyle(KeyStyle())
            }
            Button {
                if model.hasFullAccess { typing = false; guide = false }
                else { guide.toggle() }
            } label: {
                Label("音声入力", systemImage: "mic.fill").labelStyle(.iconOnly)
                    .frame(maxWidth: .infinity, maxHeight: .infinity)
            }.buttonStyle(KeyStyle()).accessibilityIdentifier("voiceMode")
        }
        .font(.subheadline.weight(.medium)).frame(height: 32)
        if guide && !model.hasFullAccess {
            ScrollView {
                Text("手入力には許可は不要です。音声入力を使う場合は、OilVoice 本体の案内に沿ってモデルを取得し、マイクとキーボードのフルアクセスを許可してください。")
                    .font(.callout).padding(8)
                Button("手入力に戻る") { guide = false }
            }
        } else {
            ForEach(layout.rows(alternate), id: \.self) { row in
                HStack(spacing: 3) {
                    ForEach(Array(row), id: \.self) { c in
                        Button { model.type(String(c)) } label: {
                            Text(String(c)).font(.body).minimumScaleFactor(0.7)
                                .frame(maxWidth: .infinity, maxHeight: .infinity)
                        }.buttonStyle(KeyStyle())
                    }
                }
            }
        }
    }

    // MARK: - 話した文字

    private var transcript: some View {
        ScrollViewReader { sc in
            ScrollView {
                message
                    .font(.callout)
                    .frame(maxWidth: .infinity, alignment: .leading)
                    .padding(.horizontal, 10).padding(.vertical, 4)
                Color.clear.frame(height: 1).id("end")
            }
            .onChange(of: s.fixed + s.partial) { sc.scrollTo("end", anchor: .bottom) }
        }
        .frame(maxHeight: .infinity)
        .accessibilityIdentifier("transcript")
    }

    private var message: Text {
        let hint: (String) -> Text = { Text($0).foregroundStyle(.secondary) }
        if let n = model.notice { return hint(n) }
        switch s.phase {
        case .listening where s.fixed.isEmpty && s.partial.isEmpty: return hint("話してください")
        case .finishing where s.fixed.isEmpty && s.partial.isEmpty: return hint("文字にしています…")
        case .listening, .finishing: return Text("\(Text(s.fixed))\(Text(s.partial).foregroundStyle(.secondary))")
        case .idle: return hint("「話す」で音声入力を開始します。1回最長5分です。")
        }
    }

    // MARK: - 話す・入力

    private var talkRow: some View {
        HStack(spacing: 8) {
            if model.starting || listening || s.phase == .finishing {
                Button { model.cancel() } label: { Image(systemName: "xmark").font(.title3.weight(.semibold)).frame(width: 60, height: 64) }
                    .buttonStyle(KeyStyle()).accessibilityLabel("取り消し")
            }
            Button(action: model.talk) {
                HStack(spacing: 12) {
                    if model.starting || s.phase == .finishing { ProgressView().tint(Theme.ink) }
                    else { Waveform(level: listening ? s.level : 0.6).frame(width: 38, height: 34) }
                    Text(mainLabel).font(.title3.weight(.semibold))
                }
                .foregroundStyle(Theme.ink)
                .frame(maxWidth: .infinity).frame(height: 64)
                .background(Theme.amber.gradient, in: .rect(cornerRadius: 16))
            }
            .buttonStyle(.plain)
            .disabled(!model.hasFullAccess || model.starting || s.phase == .finishing)
            .opacity(model.hasFullAccess ? 1 : 0.4)
            .accessibilityIdentifier("main")
        }
    }

    private var mainLabel: String {
        if model.starting { return "準備中" }
        if listening { return "入力" }
        if s.phase == .finishing { return "文字にしています" }
        return "話す"
    }

    // MARK: - 文字キー

    private var keyRow: some View {
        HStack(spacing: 6) {
            if model.needsGlobe {
                GlobeKey(controller: model.controller).frame(width: 44, height: 44)
                    .background(KeyStyle.fill, in: .rect(cornerRadius: 9))
            }
            if !manual && !model.starting && s.phase == .idle {
                Button { typing = true } label: {
                    Text("かな").frame(width: 48, height: 44)
                }.buttonStyle(KeyStyle()).accessibilityIdentifier("manualMode")
            }
            key("、"); key("。")
            Button { model.type(" ") } label: { Text("空白").lineLimit(1).minimumScaleFactor(0.6).frame(maxWidth: .infinity).frame(height: 44) }.buttonStyle(KeyStyle())
            Button { model.delete() } label: { Image(systemName: "delete.left").frame(width: 48, height: 44) }
                .buttonStyle(KeyStyle()).buttonRepeatBehavior(.enabled).accessibilityLabel("削除")
            Button { model.type("\n") } label: { Image(systemName: "return").frame(width: 56, height: 44) }
                .buttonStyle(KeyStyle()).accessibilityLabel("改行")
        }
    }

    private func key(_ c: String) -> some View {
        Button { model.type(c) } label: { Text(c).frame(width: 33, height: 44) }.buttonStyle(KeyStyle())
    }
}

private struct KeyStyle: ButtonStyle {
    static let fill = Color(uiColor: UIColor { $0.userInterfaceStyle == .dark ? UIColor(white: 1, alpha: 0.18) : .white })
    func makeBody(configuration c: Configuration) -> some View {
        c.label.foregroundStyle(Color.primary)
            .background(Self.fill.opacity(c.isPressed ? 0.5 : 1), in: .rect(cornerRadius: 9))
            .contentShape(.rect)
    }
}

/// 🌐：押すと次のキーボード、長押しで一覧（UIKit の決まった動き）
private struct GlobeKey: UIViewRepresentable {
    weak var controller: UIInputViewController?
    func makeUIView(context: Context) -> UIButton {
        let b = UIButton(type: .system)
        b.setImage(UIImage(systemName: "globe"), for: .normal)
        b.tintColor = .label
        b.accessibilityLabel = "次のキーボード"
        if let controller {
            b.addTarget(controller, action: #selector(UIInputViewController.handleInputModeList(from:with:)), for: .allTouchEvents)
        }
        return b
    }
    func updateUIView(_ v: UIButton, context: Context) {}
}
