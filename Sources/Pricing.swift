import Foundation

/// API prices in US dollars per million tokens, from https://platform.claude.com/docs/en/about-claude/pricing (2026-12-29).
/// Raise `version` with every change: stored costs are then calculated again.
enum Pricing {
    static let version: Int32 = 1

    struct Price { let input: Double, output: Double, read: Double }      // read: a cache hit

    private static let prices: [String: Price] = [
        "fable-5-2": .init(input: 8, output: 40, read: 0.20), "mythos-5-2": .init(input: 8, output: 40, read: 0.20),
        "fable-5-1": .init(input: 10, output: 50, read: 0.25), "mythos-5-1": .init(input: 10, output: 50, read: 0.25),
        "fable-5": .init(input: 10, output: 50, read: 1), "mythos-5": .init(input: 10, output: 50, read: 1),
        "opus-5-6": .init(input: 4, output: 20, read: 0.20), "opus-5-5": .init(input: 4, output: 20, read: 0.20),
        "opus-5": .init(input: 5, output: 25, read: 0.50), "opus-4-8": .init(input: 5, output: 25, read: 0.50),
        "opus-4-7": .init(input: 5, output: 25, read: 0.50), "opus-4-6": .init(input: 5, output: 25, read: 0.50),
        "opus-4-5": .init(input: 5, output: 25, read: 0.50), "opus-4-1": .init(input: 15, output: 75, read: 1.50),
        "sonnet-5-6": .init(input: 2, output: 10, read: 0.10), "sonnet-5-5": .init(input: 2, output: 10, read: 0.10),
        "sonnet-5": .init(input: 2, output: 10, read: 0.20), "sonnet-4-6": .init(input: 3, output: 15, read: 0.30),
        "sonnet-4-5": .init(input: 3, output: 15, read: 0.30), "haiku-4-5": .init(input: 1, output: 5, read: 0.10),
        "haiku-5-5": .init(input: 0.10, output: 0.50, read: 0.01),
    ]
    private static let haikuLong = Price(input: 0.50, output: 2.50, read: 0.05)      // Haiku 5.5, prompts over 100,000 tokens
    private static let fast: Set<String> = ["fable-5-2", "mythos-5-2", "opus-5-6", "opus-5-5", "opus-5"]      // twice the price
    private static let noRegions: Set<String> = ["opus-4-5", "opus-4-1", "sonnet-4-5", "haiku-4-5"]

    /// "claude-haiku-4-5-20251001" -> "haiku-4-5"
    static func short(_ model: String) -> String {
        var m = model.hasPrefix("claude-") ? String(model.dropFirst(7)) : model
        if let r = m.range(of: #"-\d{8}$"#, options: .regularExpression) { m.removeSubrange(r) }
        return m
    }

    /// "claude-opus-5-6" -> "Opus 5.6"
    static func name(_ short: String) -> String {
        let p = short.split(separator: "-")
        guard let first = p.first, p.count > 1, p.dropFirst().allSatisfy({ Int($0) != nil }) else { return short }
        return first.capitalized + " " + p.dropFirst().joined(separator: ".")
    }

    /// nil for a model without a known price. A guess from a similar name would look like a fact.
    static func cost(_ model: String, _ u: UsageRecord.Tokens) -> Double? {
        let m = short(model)
        guard var p = prices[m] else { return nil }
        if m == "haiku-5-5", u.input + u.read + u.write > 100_000 { p = haikuLong }
        let hour = min(u.write, u.writeHour)
        var c = Double(u.input) * p.input + Double(u.output) * p.output + Double(u.read) * p.read
            + Double(u.write - hour) * p.input * 1.25 + Double(hour) * p.input * 2
        if u.fast, fast.contains(m) { c *= 2 }
        if u.us, !noRegions.contains(m) { c *= 1.1 }
        return c / 1e6 + Double(u.searches) * 0.01
    }
}
