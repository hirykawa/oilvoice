import Foundation

/// 自動ゲイン。Bluetooth ヘッドセットなどは音がとても小さく（-60 dB 前後）、そのままだと VAD が反応しない。
/// 直近の最大振幅を追い、話し声のピークが 0.3 前後になるように増幅する。
struct AutoGain {
    static let initialEnvelope: Float = 0.01
    private static let key = "micEnvelope"

    /// 直近の最大振幅（ゆっくり下がる）
    private var envelope: Float
    private(set) var gain: Float = 1

    private var targetGain: Float { min(80, max(1, 0.3 / envelope)) }

    /// 前回までに覚えた声の大きさから始める
    init() {
        let v = UserDefaults.standard.float(forKey: Self.key)
        self.init(envelope: v > 0 ? min(v, 0.1) : Self.initialEnvelope)
    }

    init(envelope: Float) {
        self.envelope = envelope
        begin()
    }

    /// 録音の始めに、覚えた声の大きさに合う増幅率にする
    mutating func begin() { gain = targetGain }

    func save() { UserDefaults.standard.set(envelope, forKey: Self.key) }

    mutating func apply(_ p: UnsafeMutableBufferPointer<Float>) {
        var m: Float = 0
        for v in p { m = max(m, abs(v)) }
        // 上がるときは即座に、下がるときはゆっくり（1 バッファ 64 ms で 6% ずつ）
        envelope = max(m, envelope * 0.94, 0.0005)
        let target = targetGain
        // 下げるときは速く（音割れ防止）、上げるときはなめらかに
        gain += (target - gain) * (target < gain ? 0.5 : 0.2)
        let g = gain
        for i in p.indices { p[i] = Self.softLimit(p[i] * g) }
    }

    /// 0.6 までは素通しし、その先は tanh でなめらかに ±1 に収める。
    /// 増幅しすぎた声を ±1 で切り捨てると波形の頭が潰れて子音が濁り、認識が崩れるため。
    static func softLimit(_ x: Float) -> Float {
        let t: Float = 0.6
        let a = abs(x)
        guard a > t else { return x }
        let y = t + (1 - t) * tanh((a - t) / (1 - t))
        return x < 0 ? -y : y
    }
}
