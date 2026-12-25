import AppKit
import SwiftUI

/// 入力欄の近くに出る、フォーカスを奪わないパネル
final class OverlayPanel: NSPanel {
    private let controller: DictationController
    private var hosting: NSHostingView<OverlayView>!
    /// 入力欄の下に出したか（下に出したときは上の辺、上に出したときは下の辺を動かさずに伸ばす）
    private var anchorBelow = true
    static let width: CGFloat = 440
    private static let minHeight: CGFloat = 120
    private static let maxHeight: CGFloat = 360
    /// 中身がちょうど収まる高さ（最後に届いた値）
    private var contentHeight: CGFloat = 0
    private var fittedHeight: CGFloat { min(max(Self.minHeight, contentHeight), Self.maxHeight) }

    init(controller: DictationController) {
        self.controller = controller
        super.init(contentRect: NSRect(x: 0, y: 0, width: Self.width, height: 140),
                   styleMask: [.nonactivatingPanel, .borderless, .fullSizeContentView], backing: .buffered, defer: true)
        isFloatingPanel = true
        level = .statusBar
        backgroundColor = .clear
        isOpaque = false
        hasShadow = true
        hidesOnDeactivate = false
        becomesKeyOnlyIfNeeded = true
        collectionBehavior = [.canJoinAllSpaces, .fullScreenAuxiliary, .transient, .ignoresCycle]
        isMovableByWindowBackground = true
        appearance = NSAppearance(named: .darkAqua)
        hosting = NSHostingView(rootView: OverlayView(controller: controller, onResize: { [weak self] h in self?.resize(h) }))
        hosting.frame = NSRect(x: 0, y: 0, width: Self.width, height: 140)
        contentView = hosting
    }

    override var canBecomeKey: Bool { false }
    override var canBecomeMain: Bool { false }

    func present() {
        // fittingSize は前回の文章の高さを返すことがあるので使わない。今の中身で並べ直し、届いた高さを使う
        hosting.needsLayout = true
        hosting.layoutSubtreeIfNeeded()
        let size = NSSize(width: Self.width, height: fittedHeight)
        let screen = NSScreen.screens.first(where: { NSMouseInRect(NSEvent.mouseLocation, $0.frame, false) }) ?? NSScreen.main!
        var origin: NSPoint
        // アプリによってはでたらめな座標を返すので、どこかの画面に入っているときだけ使う
        if let caret = TextInserter.caretRect(), let sc = NSScreen.screens.first(where: { $0.frame.insetBy(dx: -2, dy: -2).contains(caret.origin) }) {
            let vf = sc.visibleFrame
            let x = min(max(caret.minX - 24, vf.minX + 8), vf.maxX - size.width - 8)
            if caret.minY - size.height - 10 > vf.minY {
                anchorBelow = true
                origin = NSPoint(x: x, y: caret.minY - 10 - size.height)
            } else {
                anchorBelow = false
                origin = NSPoint(x: x, y: caret.maxY + 10)
            }
        } else {
            let vf = screen.visibleFrame
            anchorBelow = false
            origin = NSPoint(x: vf.midX - size.width / 2, y: vf.minY + 120)
        }
        setFrame(NSRect(origin: origin, size: size), display: true)
        alphaValue = 0
        orderFrontRegardless()
        fitHeight()   // 表示するまでの間に高さが届いていたら、ここで合わせる
        DebugLog.log("overlay: frame \(frame) visible \(isVisible) caret \(String(describing: TextInserter.caretRect())) screens \(NSScreen.screens.map { $0.frame })")
        NSAnimationContext.runAnimationGroup { $0.duration = 0.12; animator().alphaValue = 1 }
    }

    func dismiss() {
        NSAnimationContext.runAnimationGroup({ $0.duration = 0.1; animator().alphaValue = 0 }, completionHandler: { [weak self] in
            self?.orderOut(nil)
        })
    }

    /// 文字が増えたら高さを伸ばす（カーソル側の辺は動かさない）。
    /// 出したときの位置ではなく今の位置から伸ばすので、話している途中にマウスで動かしても引き戻さない
    private func resize(_ height: CGFloat) {
        contentHeight = height   // 表示前に届いた高さも、開くときに使うので覚えておく
        fitHeight()
    }

    private func fitHeight() {
        guard isVisible else { return }
        let h = fittedHeight
        guard abs(frame.height - h) > 1 else { return }
        DebugLog.log("overlay: resize \(h)")
        var f = frame
        if anchorBelow { f.origin.y = frame.maxY - h }
        f.size.height = h
        setFrame(f, display: true, animate: false)
    }
}

struct OverlayView: View {
    @ObservedObject var controller: DictationController
    var onResize: (CGFloat) -> Void

    private var hint: AttributedString {
        switch controller.phase {
        case .finishing(let m): return AttributedString(m)
        case .error: return AttributedString("")
        default:
            if let app = controller.elsewhereTarget {
                var a = AttributedString("→ ")
                var b = AttributedString(app)
                b.foregroundColor = Color.white
                a += b
                a += AttributedString(controller.willSend ? " に入力して送信します" : " に入力します（ショートカットで確定）")
                return a
            }
            if controller.willSend { return AttributedString("話し終えると送信します") }
            var a = AttributedString("最後に")
            var b = AttributedString("「送信して」")
            b.foregroundColor = Color.white
            a += b
            a += AttributedString("と言って送信")
            return AppSettings.shared.autoSendEnabled ? a : AttributedString("Return で入力・Esc で取り消し")
        }
    }

    private var bodyText: Text {
        if case .error(let m) = controller.phase {
            return Text(m).foregroundColor(Color(red: 1.0, green: 0.72, blue: 0.35))
        }
        // オイルの黄色。声が大きいほど明るく
        let dot = Text(Image(systemName: "circle.fill"))
            .foregroundColor(Color(hue: 0.13, saturation: 0.95, brightness: 0.85 + Double(controller.level) * 0.15))
            .font(.system(size: 15))
        if controller.committedText.isEmpty && controller.partialText.isEmpty {
            if case .listening = controller.phase {
                return Text("話してください  ").foregroundColor(.white.opacity(0.5)) + dot
            }
            return Text("")
        }
        var t = Text(controller.committedText).foregroundColor(.white)
        if !controller.partialText.isEmpty {
            t = t + Text(controller.partialText).foregroundColor(.white.opacity(0.68))
        }
        if case .listening = controller.phase { t = t + Text("  ") + dot }
        return t
    }

    var body: some View {
        VStack(alignment: .leading, spacing: 0) {
            ScrollViewReader { proxy in
                ScrollView(.vertical, showsIndicators: false) {
                    bodyText
                        .font(.system(size: 17, weight: .medium))
                        .lineSpacing(5)
                        .frame(maxWidth: .infinity, alignment: .leading)
                        .fixedSize(horizontal: false, vertical: true)
                        .padding(.horizontal, 26)
                        .padding(.top, 24)
                        .padding(.bottom, 8)
                        .background(GeometryReader { g in
                            Color.clear.preference(key: HeightKey.self, value: g.size.height)
                        })
                        .id("text")
                }
                .onChange(of: controller.partialText) { proxy.scrollTo("text", anchor: .bottom) }
                .onChange(of: controller.committedText) { proxy.scrollTo("text", anchor: .bottom) }
            }
            HStack(spacing: 0) {
                Button(action: { controller.cancel() }) {
                    Image(systemName: "xmark")
                        .font(.system(size: 10, weight: .bold))
                        .foregroundColor(.white.opacity(0.7))
                        .frame(width: 20, height: 20)
                        .background(Circle().fill(Color.white.opacity(0.15)))
                }
                .buttonStyle(.plain)
                .help("取り消し（Esc）")
                Spacer()
                Text(hint)
                    .font(.system(size: 12.5))
                    .foregroundColor(.white.opacity(0.68))
                    .lineLimit(1)
                Spacer()
                Button(action: { controller.confirm() }) {
                    ZStack {
                        Circle().fill(Color(red: 0.86, green: 0.2, blue: 0.2)).frame(width: 22, height: 22)
                        RoundedRectangle(cornerRadius: 2).stroke(Color.white, lineWidth: 1.6).frame(width: 9, height: 9)
                    }
                }
                .buttonStyle(.plain)
                .help("確定して入力（Return）")
                .opacity(controller.phase == .listening ? 1 : 0.4)
            }
            .padding(.horizontal, 18)
            .padding(.bottom, 14)
            .padding(.top, 6)
        }
        .frame(width: OverlayPanel.width)
        .background(
            // 暗いすりガラス：後ろの色と形は透けて見え、後ろの文字は読めないくらいにぼかす。白い文字がどんな背景でもくっきり読める
            ZStack {
                FrostedGlass()
                Color(red: 0.11, green: 0.11, blue: 0.12).opacity(0.55)
            }
        )
        .overlay(RoundedRectangle(cornerRadius: 22, style: .continuous).stroke(Color.white.opacity(0.12), lineWidth: 1))
        .clipShape(RoundedRectangle(cornerRadius: 22, style: .continuous))
        .onPreferenceChange(HeightKey.self) { h in onResize(h + 56) }
    }
}

/// 後ろをぼかす下地（暗い見た目で固定）
private struct FrostedGlass: NSViewRepresentable {
    func makeNSView(context: Context) -> NSVisualEffectView {
        let v = NSVisualEffectView()
        v.material = .hudWindow
        v.blendingMode = .behindWindow
        v.state = .active
        v.appearance = NSAppearance(named: .darkAqua)
        return v
    }
    func updateNSView(_ nsView: NSVisualEffectView, context: Context) {}
}

private struct HeightKey: PreferenceKey {
    static var defaultValue: CGFloat = 0
    static func reduce(value: inout CGFloat, nextValue: () -> CGFloat) { value = max(value, nextValue()) }
}
