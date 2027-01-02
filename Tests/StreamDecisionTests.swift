import Foundation

@main
enum StreamDecisionTests {
    static func main() throws {
        let now = Date(timeIntervalSince1970: 1_700_000_000)
        let config = StreamDecision.configuration(folder: "ja", version: "v1", right: 4)
        for fast in [true, false] {
            let record = StreamDecision(configuration: config, streaming: fast, now: now)
            let saved = try JSONEncoder().encode(record)
            let restored = try JSONDecoder().decode(StreamDecision.self, from: saved)
            let ttl: TimeInterval = fast ? 604800 : 600
            precondition(restored.result(for: config, now: now) == fast)
            precondition(restored.result(for: config, now: now.addingTimeInterval(ttl - 1)) == fast)
            precondition(restored.result(for: config, now: now.addingTimeInterval(ttl)) == nil)
            precondition(restored.result(for: config, now: now.addingTimeInterval(-1)) == nil)
            for changed in [
                StreamDecision.configuration(folder: "ja", version: "v2", right: 4),
                StreamDecision.configuration(folder: "ja", version: "v1", right: 8),
                StreamDecision.configuration(folder: "other", version: "v1", right: 4)
            ] {
                precondition(restored.result(for: changed, now: now) == nil)
            }
            print("PASS", fast ? "stream" : "draft", "round trip, expiry, clock rollback, model and context changes")
        }
    }
}
