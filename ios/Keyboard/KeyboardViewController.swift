import SwiftUI
import UIKit

/// OilVoice キーボード。キーボード内で認識し、文字を入力欄に入れる
final class KeyboardViewController: UIInputViewController {
    private let model = KeyboardModel()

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
        if hasFullAccess {
            Link.defaults?.set(true, forKey: Link.fullAccessKey)
            KeyboardDictation.prewarm()
        } else {
            KeyboardDictation.releaseModel()
        }
    }

    override func viewWillDisappear(_ animated: Bool) {
        super.viewWillDisappear(animated)
        model.leave()
    }

    override func didReceiveMemoryWarning() {
        super.didReceiveMemoryWarning()
        KeyboardDictation.releaseModel()
    }

    override func textDidChange(_ textInput: UITextInput?) {
        super.textDidChange(textInput)
        model.checkDocument()
    }
}

struct DictationState {
    enum Phase { case idle, listening, finishing }
    var phase: Phase = .idle
    var fixed = ""
    var partial = ""
    var level: Float = 0
    var seconds = 0
}

@MainActor
final class KeyboardModel: ObservableObject {
    @Published private(set) var state = DictationState()
    @Published var hasFullAccess = false
    @Published var needsGlobe = true
    @Published var notice: String?
    weak var controller: KeyboardViewController?

    private var local: KeyboardDictation?
    private var document: UUID?
    @Published private(set) var starting = false
    private var proxy: UITextDocumentProxy? { controller?.textDocumentProxy }

    func leave() {
        local?.cancel()
        KeyboardDictation.releaseModel()
        notice = nil
    }

    func checkDocument() {
        if local != nil, proxy?.documentIdentifier != document { local?.cancel() }
    }

    private func startLocal() {
        guard let view = controller?.view, let proxy else { return }
        let session = KeyboardDictation()
        document = proxy.documentIdentifier
        local = session
        starting = true
        notice = "マイクと音声認識を準備しています…"
        session.updated = { [weak self] update in
            guard let self else { return }
            if starting { starting = false; notice = nil }
            state = update
        }
        session.completed = { [weak self] text, error in
            guard let self else { return }
            local = nil
            starting = false
            notice = error
            state = DictationState()
            if let text, let target = self.proxy, target.documentIdentifier == document,
               controller?.viewIfLoaded?.window != nil {
                target.insertText(text)
            }
            document = nil
        }
        session.start(in: view)
    }

    // MARK: - 操作

    func talk() {
        guard hasFullAccess, !starting else { return }
        if let local {
            guard state.phase == .listening else { return }
            local.finish()
            return
        }
        startLocal()
    }

    func cancel() { local?.cancel() }

    func type(_ s: String) { UIDevice.current.playInputClick(); proxy?.insertText(s) }
    func delete() { UIDevice.current.playInputClick(); proxy?.deleteBackward() }
}
