import SwiftUI
import UIKit

/// OilVoice キーボード。操作を本体アプリに伝え、返ってきた文字を入力欄に入れる
final class KeyboardViewController: UIInputViewController {
    private let model = KeyboardModel()
    private var observer: LinkObserver?
    private var poll: Timer?

    /// 音声入力のキーは自分で持っているので、iOS の音声入力のキーは出さない
    override var hasDictationKey: Bool { get { true } set {} }

    override func viewDidLoad() {
        super.viewDidLoad()
        model.controller = self
        let host = UIHostingController(rootView: KeyboardView(model: model))
        host.view.backgroundColor = .clear
        host.view.translatesAutoresizingMaskIntoConstraints = false
        addChild(host)
        view.addSubview(host.view)
        let height = view.heightAnchor.constraint(equalToConstant: 260)
        height.priority = .defaultHigh
        NSLayoutConstraint.activate([
            host.view.leadingAnchor.constraint(equalTo: view.leadingAnchor),
            host.view.trailingAnchor.constraint(equalTo: view.trailingAnchor),
            host.view.topAnchor.constraint(equalTo: view.topAnchor),
            host.view.bottomAnchor.constraint(equalTo: view.bottomAnchor),
            height,
        ])
        host.didMove(toParent: self)
    }

    override func viewWillAppear(_ animated: Bool) {
        super.viewWillAppear(animated)
        model.hasFullAccess = hasFullAccess
        model.needsGlobe = needsInputModeSwitchKey
        Link.defaults?.set(hasFullAccess, forKey: Link.fullAccessKey)
        observer = LinkObserver([.state]) { [weak self] _ in self?.model.refresh() }
        // 本体が終了したときは知らせが来ないので、ときどき見に行く
        poll = Timer.scheduledTimer(withTimeInterval: 1.5, repeats: true) { [weak self] _ in self?.model.refresh() }
        model.refresh()
    }

    override func viewWillDisappear(_ animated: Bool) {
        super.viewWillDisappear(animated)
        observer = nil
        poll?.invalidate(); poll = nil
        model.leave()
    }

    /// 本体アプリを開く。拡張からは UIApplication.shared を使えないので、レスポンダをたどって頼む
    func openApp() {
        var r: UIResponder? = self
        while let x = r {
            if let app = x as? UIApplication { app.open(Link.startURL); return }
            r = x.next
        }
        model.notice = "OilVoice アプリを開いて、話し始めてください"
    }
}

final class KeyboardModel: ObservableObject {
    @Published private(set) var state = LinkState()
    @Published var hasFullAccess = false
    @Published var needsGlobe = true
    @Published var notice: String?
    weak var controller: KeyboardViewController?

    /// このキーボードで「入力」を押し、文字が届くのを待っているか。
    /// 待っているときだけ自動で入れる（別の入力欄に移ったあとに、前の文字が勝手に入らないように）
    private var waiting = false
    private var handled: UUID?

    private var proxy: UITextDocumentProxy? { controller?.textDocumentProxy }

    func refresh() {
        let s = LinkState.read()
        if s != state { state = s }
        if let r = s.result, r.id != handled, waiting { insert(r) }
        if s.phase == .off || s.phase == .ready { waiting = false }
    }

    func leave() { waiting = false }

    // MARK: - 操作

    func talk() {
        notice = nil
        refresh()
        switch state.phase {
        case .off: controller?.openApp()
        case .ready: Link.post(.start)
        case .listening: waiting = true; Link.post(.stop)
        case .finishing: waiting = true
        }
    }

    func cancel() { waiting = false; Link.post(.cancel) }

    /// 自動で入れなかった文字（話し終えたあとにキーボードを閉じたなど）
    var pending: LinkState.Result? { state.result.flatMap { $0.id == handled ? nil : $0 } }

    func insert(_ r: LinkState.Result) {
        handled = r.id
        waiting = false
        proxy?.insertText(r.text)
        state.result = nil
        Link.post(.consumed)
    }

    func type(_ s: String) { UIDevice.current.playInputClick(); proxy?.insertText(s) }
    func delete() { UIDevice.current.playInputClick(); proxy?.deleteBackward() }
}
