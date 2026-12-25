import AppKit
import Foundation

/// 話し始め（マイクが開いたとき）に鳴らす音。macOS に入っている音と、アプリで合成する控えめな音から選ぶ
enum StartSound: String, Codable, CaseIterable, Identifiable {
    case off, tink, softPon, lowBun, pop, purr, bottle, glass, submarine
    var id: String { rawValue }

    var label: String {
        switch self {
        case .off: return "鳴らさない"
        case .tink: return "ピコッ（これまでの音）"
        case .softPon: return "ポン（やわらかく控えめ）"
        case .lowBun: return "ブン（低く短い）"
        case .pop: return "ポコッ"
        case .purr: return "プルッ（小さめ）"
        case .bottle: return "コポッ"
        case .glass: return "チーン"
        case .submarine: return "ポワーン（ソナー）"
        }
    }

    /// macOS の音の名前（合成する音は nil）
    private var systemName: String? {
        switch self {
        case .tink: return "Tink"
        case .pop: return "Pop"
        case .purr: return "Purr"
        case .bottle: return "Bottle"
        case .glass: return "Glass"
        case .submarine: return "Submarine"
        case .off, .softPon, .lowBun: return nil
        }
    }

    /// `volume` は 0〜1
    func play(volume: Double) {
        guard let sound = makeSound() else { return }
        sound.stop()
        sound.volume = Float(max(0, min(1, volume)))
        sound.play()
    }

    private func makeSound() -> NSSound? {
        if let name = systemName { return NSSound(named: name) }
        switch self {
        case .softPon: return Self.softPonSound
        case .lowBun: return Self.lowBunSound
        default: return nil
        }
    }

    // MARK: - 合成する音

    /// 高めの正弦波を短く、すぐ減衰させる。Tink より丸く小さい
    private static let softPonSound: NSSound? = synth(duration: 0.28, amplitude: 0.30, attack: 0.006, decay: 0.07,
                                                     partials: [(660, 1.0), (1320, 0.12)])
    /// 低い音に倍音を少し足し（ノートの内蔵スピーカーでも聞こえるように）、短く切る
    private static let lowBunSound: NSSound? = synth(duration: 0.30, amplitude: 0.45, attack: 0.015, decay: 0.09,
                                                    partials: [(190, 1.0), (380, 0.45), (570, 0.15)])

    /// 減衰する正弦波の和を、16 bit・44.1 kHz の WAVE にして NSSound にする
    private static func synth(duration: Double, amplitude: Double, attack: Double, decay: Double,
                              partials: [(freq: Double, gain: Double)]) -> NSSound? {
        let rate = 44_100
        let n = Int(duration * Double(rate))
        let total = partials.reduce(0) { $0 + $1.gain }
        var pcm = Data(capacity: n * 2)
        for i in 0..<n {
            let t = Double(i) / Double(rate)
            let env = min(1, t / attack) * exp(-max(0, t - attack) / decay)
            var v = 0.0
            for p in partials { v += p.gain * sin(2 * .pi * p.freq * t) }
            let s = Int16(max(-1, min(1, amplitude * env * v / total)) * 32767)
            withUnsafeBytes(of: s.littleEndian) { pcm.append(contentsOf: $0) }
        }
        var d = Data()
        func u32(_ v: UInt32) { withUnsafeBytes(of: v.littleEndian) { d.append(contentsOf: $0) } }
        func u16(_ v: UInt16) { withUnsafeBytes(of: v.littleEndian) { d.append(contentsOf: $0) } }
        d.append(contentsOf: Array("RIFF".utf8)); u32(UInt32(36 + pcm.count)); d.append(contentsOf: Array("WAVE".utf8))
        d.append(contentsOf: Array("fmt ".utf8)); u32(16); u16(1); u16(1); u32(UInt32(rate)); u32(UInt32(rate * 2)); u16(2); u16(16)
        d.append(contentsOf: Array("data".utf8)); u32(UInt32(pcm.count))
        d.append(pcm)
        return NSSound(data: d)
    }
}
