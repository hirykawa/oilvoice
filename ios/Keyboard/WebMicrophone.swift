import AVFoundation
import WebKit

/// 「話す」を押しているセッションだけ WebKit でマイクを使う。ページには音量バーだけを表示し、
/// ネットワーク読み込み、外部への遷移、カメラ、入力欄の文字や辞書へのアクセスは許可しない。
@MainActor
final class WebMicrophone: NSObject, WKScriptMessageHandler, WKUIDelegate, WKNavigationDelegate {
    var audio: ((AVAudioPCMBuffer, Float) -> Void)?
    var failed: ((String) -> Void)?
    private var page: WKWebView?
    private var heartbeat: Timer?
    private var lastAudio = Date()
    private static let origin = URL(string: "https://oilvoice.invalid/")!

    func start(in parent: UIView) {
        let config = WKWebViewConfiguration()
        config.websiteDataStore = .nonPersistent()
        config.mediaTypesRequiringUserActionForPlayback = []
        config.allowsInlineMediaPlayback = true
        config.userContentController.add(self, name: "microphone")
        let view = WKWebView(frame: .zero, configuration: config)
        page = view
        view.uiDelegate = self
        view.navigationDelegate = self
        view.isUserInteractionEnabled = false
        view.isOpaque = false
        view.backgroundColor = .clear
        view.scrollView.backgroundColor = .clear
        view.translatesAutoresizingMaskIntoConstraints = false
        parent.addSubview(view)
        NSLayoutConstraint.activate([
            view.leadingAnchor.constraint(equalTo: parent.leadingAnchor),
            view.trailingAnchor.constraint(equalTo: parent.trailingAnchor),
            view.topAnchor.constraint(equalTo: parent.topAnchor),
            view.heightAnchor.constraint(equalToConstant: 4)
        ])
        // HTTPS のベース URL は getUserMedia の secure context 用。実際に取得する文書はない。
        var source = "stream = await navigator.mediaDevices.getUserMedia({audio:true});"
        #if DEBUG && targetEnvironment(simulator)
        if let until = Link.defaults?.object(forKey: "testKeyboardUntil") as? Date, until > Date(),
           let url = Link.container?.appendingPathComponent("keyboard-test.wav"),
           let wave = try? Data(contentsOf: url) {
            source = """
            const bytes = Uint8Array.from(atob("\(wave.base64EncodedString())"), c => c.charCodeAt(0));
            const test = context.createBufferSource(), out = context.createMediaStreamDestination();
            test.buffer = await context.decodeAudioData(bytes.buffer);
            // 音声経路が接続される前にテスト音声の先頭が流れないようにする。
            test.connect(out); test.start(context.currentTime + 0.25); stream = out.stream;
            """
        }
        #endif
        view.loadHTMLString(Self.html.replacingOccurrences(of: "/* source */", with: source), baseURL: Self.origin)
        lastAudio = Date().addingTimeInterval(10)
        heartbeat = .scheduledTimer(withTimeInterval: 1, repeats: true) { [weak self] _ in
            MainActor.assumeIsolated {
                guard let self else { return }
                if Date().timeIntervalSince(self.lastAudio) > 4 {
                    self.failed?("マイクから音が届きません。もう一度お試しください")
                } else {
                    self.page?.evaluateJavaScript("window.pulse?.()")
                }
            }
        }
    }

    func stop() {
        guard let view = page else { return }
        page = nil
        heartbeat?.invalidate()
        heartbeat = nil
        view.configuration.userContentController.removeScriptMessageHandler(forName: "microphone")
        view.evaluateJavaScript("window.stopMic?.()")
        view.setMicrophoneCaptureState(.none)
        view.removeFromSuperview()
        audio = nil
        failed = nil
    }

    func webView(_ webView: WKWebView, decidePolicyFor action: WKNavigationAction,
                 decisionHandler: @escaping (WKNavigationActionPolicy) -> Void) {
        let url = action.request.url
        let local = url == Self.origin || url?.absoluteString == "about:blank"
        decisionHandler(webView === page && action.navigationType == .other && local ? .allow : .cancel)
    }

    func webView(_ webView: WKWebView, requestMediaCapturePermissionFor origin: WKSecurityOrigin,
                 initiatedByFrame frame: WKFrameInfo, type: WKMediaCaptureType,
                 decisionHandler: @escaping (WKPermissionDecision) -> Void) {
        let valid = webView === page && webView.window != nil && frame.isMainFrame && type == .microphone
            && origin.protocol == "https" && origin.host == Self.origin.host
        decisionHandler(valid ? .grant : .deny)
    }

    func webViewWebContentProcessDidTerminate(_ webView: WKWebView) {
        if webView === page { failed?("録音が終了しました。もう一度お試しください") }
    }

    func userContentController(_ controller: WKUserContentController, didReceive message: WKScriptMessage) {
        guard let page, message.webView === page, message.frameInfo.isMainFrame,
              let body = message.body as? [String: Any] else { return }
        if let error = body["error"] as? String {
            failed?(error == "NotAllowedError" ? "OilVoice のマイクの許可を確認してください" :
                        "マイクが使えません。通話や他の録音を終了してお試しください")
            return
        }
        guard let encoded = body["pcm"] as? String, encoded.count <= 16_384,
              let data = Data(base64Encoded: encoded), data.count == 2048 * MemoryLayout<Float>.size,
              let rate = body["rate"] as? Double, (8000...192000).contains(rate),
              let level = body["level"] as? Double,
              let format = AVAudioFormat(standardFormatWithSampleRate: rate, channels: 1),
              let pcm = AVAudioPCMBuffer(pcmFormat: format, frameCapacity: 2048),
              let channel = pcm.floatChannelData?[0] else { return }
        pcm.frameLength = 2048
        data.copyBytes(to: UnsafeMutableRawBufferPointer(start: channel, count: data.count))
        lastAudio = Date()
        audio?(pcm, Float(level))
    }

    private static let html = """
    <!doctype html><meta name="viewport" content="width=device-width,initial-scale=1">
    <meta http-equiv="Content-Security-Policy" content="default-src 'none'; script-src 'unsafe-inline'; style-src 'unsafe-inline'; connect-src 'none'">
    <style>body{margin:0;background:transparent}#meter{height:4px;background:#e69a1d;transform-origin:left;transform:scaleX(0)}</style>
    <div id="meter"></div>
    <script>
    const send = data => window.webkit.messageHandlers.microphone.postMessage(data);
    let stream, context, processor, input, stopped = false, seen = Date.now();
    window.pulse = () => seen = Date.now();
    const watchdog = setInterval(() => { if (Date.now() - seen > 3500) stopMic(); }, 750);
    window.stopMic = () => {
        stopped = true;
        clearInterval(watchdog);
        stream?.getTracks().forEach(t => t.stop());
        input?.disconnect(); processor?.disconnect();
        if (context && context.state !== "closed") context.close().catch(() => {});
    };
    function fail(reason) {
        if (stopped) return;
        stopMic(); send({error:reason});
    }
    addEventListener("pagehide", stopMic);
    document.addEventListener("visibilitychange", () => { if (document.hidden) fail("hidden"); });
    (async () => {
        if (navigator.audioSession) navigator.audioSession.type = "play-and-record";
        context = new AudioContext();
        /* source */
        if (stopped) { stopMic(); return; }
        stream.getAudioTracks()[0].onended = () => fail("ended");
        context.onstatechange = () => { if (context.state === "interrupted") fail("interrupted"); };
        input = context.createMediaStreamSource(stream);
        processor = context.createScriptProcessor(2048, 1, 1);
        processor.onaudioprocess = event => {
            if (stopped) return;
            const samples = event.inputBuffer.getChannelData(0);
            const bytes = new Uint8Array(samples.buffer, samples.byteOffset, samples.byteLength);
            let sum = 0;
            for (const v of samples) sum += v*v;
            const level = Math.min(1, 8*Math.sqrt(sum/samples.length));
            document.getElementById("meter").style.transform = "scaleX(" + level + ")";
            send({pcm:btoa(String.fromCharCode(...bytes)),rate:event.inputBuffer.sampleRate,level});
        };
        input.connect(processor); processor.connect(context.destination);
        await context.resume();
    })().catch(error => fail(error.name || "capture"));
    </script>
    """
}
