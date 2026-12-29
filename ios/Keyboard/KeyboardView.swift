import SwiftUI
import UIKit

struct KeyboardView: View {
    @ObservedObject var model: KeyboardModel
    private var s: LinkState { model.state }
    private var listening: Bool { s.phase == .listening }

    var body: some View {
        VStack(spacing: 8) {
            transcript
            talkRow
            keyRow
        }
        .padding(.horizontal, 6).padding(.top, 8).padding(.bottom, 6)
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
        if !model.hasFullAccess { return hint("設定 › 一般 › キーボード › OilVoice で「フルアクセスを許可」をオンにしてください。アプリと文字を受け渡すのに使います。") }
        if let n = model.notice { return hint(n) }
        switch s.phase {
        case .listening where s.fixed.isEmpty && s.partial.isEmpty: return hint("話してください")
        case .listening: return Text("\(Text(s.fixed))\(Text(s.partial).foregroundStyle(.secondary))")
        case .finishing: return hint("文字にしています…")
        case .off, .ready:
            if let r = model.pending { return Text(r.text) }
            if let e = s.error { return Text(e).foregroundStyle(.red) }
            return hint(s.phase == .ready ? "待機中" : "「話す」を押すと OilVoice が開き、録音が始まります")
        }
    }

    // MARK: - 話す・入力

    private var talkRow: some View {
        HStack(spacing: 8) {
            if listening || s.phase == .finishing {
                Button { model.cancel() } label: { Image(systemName: "xmark").font(.title3.weight(.semibold)).frame(width: 60, height: 64) }
                    .buttonStyle(KeyStyle()).accessibilityLabel("取り消し")
            }
            Button(action: main) {
                HStack(spacing: 12) {
                    if s.phase == .finishing { ProgressView().tint(Theme.ink) }
                    else { Waveform(level: listening ? s.level : 0.6).frame(width: 38, height: 34) }
                    Text(mainLabel).font(.title3.weight(.semibold))
                }
                .foregroundStyle(Theme.ink)
                .frame(maxWidth: .infinity).frame(height: 64)
                .background(Theme.amber.gradient, in: .rect(cornerRadius: 16))
            }
            .buttonStyle(.plain)
            .disabled(!model.hasFullAccess || s.phase == .finishing)
            .opacity(model.hasFullAccess ? 1 : 0.4)
            .accessibilityIdentifier("main")
        }
    }

    private var mainLabel: String {
        if listening { return "入力" }
        if s.phase == .finishing { return "文字にしています" }
        return model.pending == nil ? "話す" : "この文を入力"
    }

    private func main() {
        if !listening, let r = model.pending { model.insert(r) } else { model.talk() }
    }

    // MARK: - 文字キー

    private var keyRow: some View {
        HStack(spacing: 6) {
            if model.needsGlobe {
                GlobeKey(controller: model.controller).frame(width: 44, height: 44)
                    .background(KeyStyle.fill, in: .rect(cornerRadius: 9))
            }
            key("、"); key("。")
            Button { model.type(" ") } label: { Text("空白").frame(maxWidth: .infinity).frame(height: 44) }.buttonStyle(KeyStyle())
            Button { model.delete() } label: { Image(systemName: "delete.left").frame(width: 48, height: 44) }
                .buttonStyle(KeyStyle()).buttonRepeatBehavior(.enabled).accessibilityLabel("削除")
            Button { model.type("\n") } label: { Image(systemName: "return").frame(width: 56, height: 44) }
                .buttonStyle(KeyStyle()).accessibilityLabel("改行")
        }
    }

    private func key(_ c: String) -> some View {
        Button { model.type(c) } label: { Text(c).frame(width: 40, height: 44) }.buttonStyle(KeyStyle())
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
