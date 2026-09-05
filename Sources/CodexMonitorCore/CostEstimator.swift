import Foundation

public struct TokenRates: Equatable, Sendable {
    public var input: Double
    public var cachedInput: Double
    public var cacheWrite: Double
    public var output: Double

    public init(input: Double, cachedInput: Double, cacheWrite: Double, output: Double) {
        self.input = input
        self.cachedInput = cachedInput
        self.cacheWrite = cacheWrite
        self.output = output
    }

    fileprivate func scaled(by multiplier: Double) -> TokenRates {
        TokenRates(
            input: input * multiplier,
            cachedInput: cachedInput * multiplier,
            cacheWrite: cacheWrite * multiplier,
            output: output * multiplier
        )
    }
}

public struct ModelPricing: Equatable, Sendable {
    public var model: String
    public var shortContext: TokenRates
    public var longContext: TokenRates

    public init(model: String, shortContext: TokenRates, longContext: TokenRates) {
        self.model = model
        self.shortContext = shortContext
        self.longContext = longContext
    }
}

public struct CostEstimate: Codable, Equatable, Sendable {
    public var uncachedInputUSD: Double
    public var cachedInputUSD: Double
    public var cacheWriteUSD: Double
    public var outputUSD: Double
    public var unpricedTokens: Int64
    public var unpricedModels: Set<String>
    public var isApproximate: Bool

    public init(
        uncachedInputUSD: Double = 0,
        cachedInputUSD: Double = 0,
        cacheWriteUSD: Double = 0,
        outputUSD: Double = 0,
        unpricedTokens: Int64 = 0,
        unpricedModels: Set<String> = [],
        isApproximate: Bool = false
    ) {
        self.uncachedInputUSD = uncachedInputUSD
        self.cachedInputUSD = cachedInputUSD
        self.cacheWriteUSD = cacheWriteUSD
        self.outputUSD = outputUSD
        self.unpricedTokens = unpricedTokens
        self.unpricedModels = unpricedModels
        self.isApproximate = isApproximate
    }

    public static let zero = CostEstimate()

    public var knownUSD: Double { uncachedInputUSD + cachedInputUSD + cacheWriteUSD + outputUSD }
    public var isPartial: Bool { unpricedTokens > 0 }
    public var hasKnownCost: Bool { knownUSD > 0 }

    public static func + (lhs: CostEstimate, rhs: CostEstimate) -> CostEstimate {
        CostEstimate(
            uncachedInputUSD: lhs.uncachedInputUSD + rhs.uncachedInputUSD,
            cachedInputUSD: lhs.cachedInputUSD + rhs.cachedInputUSD,
            cacheWriteUSD: lhs.cacheWriteUSD + rhs.cacheWriteUSD,
            outputUSD: lhs.outputUSD + rhs.outputUSD,
            unpricedTokens: lhs.unpricedTokens + rhs.unpricedTokens,
            unpricedModels: lhs.unpricedModels.union(rhs.unpricedModels),
            isApproximate: lhs.isApproximate || rhs.isApproximate
        )
    }

    public static func += (lhs: inout CostEstimate, rhs: CostEstimate) { lhs = lhs + rhs }
}

public enum PricingCatalog {
    public static let versionDate = "2026-09-05"
    public static let sourceURL = URL(string: "https://developers.openai.com/api/docs/pricing")!

    // Standard processing, USD per one million text tokens.
    private static let prices: [String: ModelPricing] = [
        "gpt-6-astra": ModelPricing(
            model: "gpt-6-astra",
            shortContext: TokenRates(input: 10, cachedInput: 1, cacheWrite: 12.5, output: 50),
            longContext: TokenRates(input: 20, cachedInput: 2, cacheWrite: 25, output: 75)
        ),
        "gpt-5.6-sol": ModelPricing(
            model: "gpt-5.6-sol",
            shortContext: TokenRates(input: 4, cachedInput: 0.4, cacheWrite: 5, output: 20),
            longContext: TokenRates(input: 8, cachedInput: 0.8, cacheWrite: 10, output: 30)
        ),
        "gpt-5.6-terra": ModelPricing(
            model: "gpt-5.6-terra",
            shortContext: TokenRates(input: 2, cachedInput: 0.2, cacheWrite: 2.5, output: 12),
            longContext: TokenRates(input: 4, cachedInput: 0.4, cacheWrite: 5, output: 18)
        ),
        "gpt-5.6-luna": ModelPricing(
            model: "gpt-5.6-luna",
            shortContext: TokenRates(input: 0.2, cachedInput: 0.02, cacheWrite: 0.25, output: 1.2),
            longContext: TokenRates(input: 0.4, cachedInput: 0.04, cacheWrite: 0.5, output: 1.8)
        ),
        "gpt-5.5": ModelPricing(
            model: "gpt-5.5",
            shortContext: TokenRates(input: 5, cachedInput: 0.5, cacheWrite: 6.25, output: 30),
            longContext: TokenRates(input: 10, cachedInput: 1, cacheWrite: 12.5, output: 45)
        ),
        "gpt-5.4": ModelPricing(
            model: "gpt-5.4",
            shortContext: TokenRates(input: 2.5, cachedInput: 0.25, cacheWrite: 3.125, output: 15),
            longContext: TokenRates(input: 5, cachedInput: 0.5, cacheWrite: 6.25, output: 22.5)
        )
    ]

    public static func pricing(for rawModel: String?) -> ModelPricing? {
        guard let rawModel else { return nil }
        let model = rawModel.lowercased()
        if model == "gpt-5.6" { return prices["gpt-5.6-sol"] }
        return prices[model]
    }

    public static func estimate(_ usage: TokenUsage, model: String?, serviceTier: String?, isLongContext: Bool?) -> CostEstimate {
        guard let pricing = pricing(for: model), usage.hasValidTotals,
              usage.cached >= 0, usage.cacheWrite >= 0, usage.cached + usage.cacheWrite <= usage.input else {
            return CostEstimate(
                unpricedTokens: max(abs(usage.total), abs(usage.input) + abs(usage.output)),
                unpricedModels: [model ?? "模型不可用"],
                isApproximate: true
            )
        }

        let baseRates = isLongContext == true ? pricing.longContext : pricing.shortContext
        let tier = (serviceTier ?? "default").lowercased()
        guard ["default", "standard", "priority", "fast", "batch", "flex"].contains(tier) else {
            return CostEstimate(unpricedTokens: usage.total, unpricedModels: ["未知服务档位：" + tier], isApproximate: true)
        }
        let rates: TokenRates
        switch tier {
        case "priority", "fast": rates = baseRates.scaled(by: 2)
        case "batch", "flex": rates = baseRates.scaled(by: 0.5)
        default: rates = baseRates
        }

        let million = 1_000_000.0
        return CostEstimate(
            uncachedInputUSD: Double(usage.uncachedInput) / million * rates.input,
            cachedInputUSD: Double(usage.cached) / million * rates.cachedInput,
            cacheWriteUSD: Double(usage.cacheWrite) / million * rates.cacheWrite,
            outputUSD: Double(usage.output) / million * rates.output,
            isApproximate: isLongContext == nil || serviceTier == nil || !(usage.missingFields ?? []).isEmpty
        )
    }

    public static func estimate(session: SessionRecord) -> CostEstimate {
        if let cached = session.pricingSummary { return cached }
        var result = CostEstimate.zero
        for point in session.usagePoints {
            result += estimate(
                point.delta,
                model: point.attribution == nil ? point.model : nil,
                serviceTier: point.serviceTier,
                isLongContext: point.isLongContext
            )
        }
        for correction in session.adjustments ?? [] {
            result.unpricedTokens += max(abs(correction.delta.total), abs(correction.delta.input) + abs(correction.delta.output))
            result.unpricedModels.insert("未归属分项修正")
        }
        result.isApproximate = result.isApproximate || !session.distributionIsComplete
        return result
    }
}
