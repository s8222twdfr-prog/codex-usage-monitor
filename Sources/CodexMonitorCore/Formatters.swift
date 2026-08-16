import Foundation

public enum UsageFormatters {
    public static func compactTokens(_ value: Int64) -> String {
        let number = Double(value)
        if abs(number) >= 1_000_000_000 { return formatted(number / 1_000_000_000, suffix: "B") }
        if abs(number) >= 1_000_000 { return formatted(number / 1_000_000, suffix: "M") }
        if abs(number) >= 1_000 { return formatted(number / 1_000, suffix: "K") }
        return value.formatted()
    }

    public static func exactTokens(_ value: Int64) -> String { value.formatted() }

    public static func percent(_ value: Double) -> String {
        value.formatted(.number.precision(.fractionLength(1))) + "%"
    }

    public static func signedPercent(_ value: Double) -> String {
        value.formatted(.number.sign(strategy: .always()).precision(.fractionLength(1))) + "%"
    }

    public static func usd(_ value: Double) -> String {
        let maximumDigits = abs(value) >= 1 ? 2 : 4
        return value.formatted(.currency(code: "USD").precision(.fractionLength(2...maximumDigits)))
    }

    public static func cost(_ estimate: CostEstimate) -> String {
        guard estimate.hasKnownCost else { return estimate.isPartial ? "未计价" : "$0.00" }
        let prefix = estimate.isPartial ? "≥ " : (estimate.isApproximate ? "≈ " : "")
        return prefix + usd(estimate.knownUSD)
    }

    public static func countdown(to date: Date?, now: Date = Date()) -> String {
        guard let date else { return "重置时间不可用" }
        let seconds = max(0, Int(date.timeIntervalSince(now)))
        if seconds == 0 { return "即将重置" }
        let days = seconds / 86_400
        let hours = (seconds % 86_400) / 3_600
        let minutes = (seconds % 3_600) / 60
        if days > 0 { return "\(days) 天 \(hours) 小时后重置" }
        if hours > 0 { return "\(hours) 小时 \(minutes) 分钟后重置" }
        return "\(max(1, minutes)) 分钟后重置"
    }

    private static func formatted(_ value: Double, suffix: String) -> String {
        let digits = value >= 100 ? 0 : (value >= 10 ? 1 : 2)
        return value.formatted(.number.precision(.fractionLength(0...digits))) + suffix
    }
}
