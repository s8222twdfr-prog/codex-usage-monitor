import Foundation

public enum QuotaPlanStatus: String, Sendable {
    case onTrack
    case caution
    case critical
}

public struct QuotaPlanDay: Identifiable, Equatable, Sendable {
    public var index: Int
    public var start: Date
    public var end: Date
    public var actualPercent: Double?
    public var cumulativeActualPercent: Double?
    public var plannedPercent: Double
    public var cumulativePlannedPercent: Double
    public var isCurrent: Bool

    public var id: Int { index }

    public init(
        index: Int,
        start: Date,
        end: Date,
        actualPercent: Double?,
        cumulativeActualPercent: Double?,
        plannedPercent: Double,
        cumulativePlannedPercent: Double,
        isCurrent: Bool
    ) {
        self.index = index
        self.start = start
        self.end = end
        self.actualPercent = actualPercent
        self.cumulativeActualPercent = cumulativeActualPercent
        self.plannedPercent = plannedPercent
        self.cumulativePlannedPercent = cumulativePlannedPercent
        self.isCurrent = isCurrent
    }
}

public struct QuotaUsagePlan: Equatable, Sendable {
    public var quota: QuotaWindow
    public var cycleStart: Date
    public var cycleEnd: Date
    public var elapsedFraction: Double
    public var actualUsedPercent: Double
    public var plannedUsedPercent: Double
    public var paceDifference: Double
    public var nominalDailyPercent: Double
    public var dynamicDailyPercent: Double
    public var currentDayUsedPercent: Double
    public var projectedFinalPercent: Double?
    public var status: QuotaPlanStatus
    public var days: [QuotaPlanDay]
    public var sampleCount: Int
    public var latestSampleAt: Date

    public var remainingPercent: Double { max(0, 100 - actualUsedPercent) }
    public var isAheadOfPlan: Bool { paceDifference <= 0 }

    public init(
        quota: QuotaWindow,
        cycleStart: Date,
        cycleEnd: Date,
        elapsedFraction: Double,
        actualUsedPercent: Double,
        plannedUsedPercent: Double,
        paceDifference: Double,
        nominalDailyPercent: Double,
        dynamicDailyPercent: Double,
        currentDayUsedPercent: Double,
        projectedFinalPercent: Double?,
        status: QuotaPlanStatus,
        days: [QuotaPlanDay],
        sampleCount: Int,
        latestSampleAt: Date
    ) {
        self.quota = quota
        self.cycleStart = cycleStart
        self.cycleEnd = cycleEnd
        self.elapsedFraction = elapsedFraction
        self.actualUsedPercent = actualUsedPercent
        self.plannedUsedPercent = plannedUsedPercent
        self.paceDifference = paceDifference
        self.nominalDailyPercent = nominalDailyPercent
        self.dynamicDailyPercent = dynamicDailyPercent
        self.currentDayUsedPercent = currentDayUsedPercent
        self.projectedFinalPercent = projectedFinalPercent
        self.status = status
        self.days = days
        self.sampleCount = sampleCount
        self.latestSampleAt = latestSampleAt
    }
}

public enum QuotaPlanner {
    public static func makePlan(
        quota: QuotaWindow?,
        history: [QuotaUsageSample],
        now: Date = Date()
    ) -> QuotaUsagePlan? {
        guard let quota, quota.isCurrent(at: now),
              quota.kind == .weekly,
              quota.windowMinutes > 0,
              let cycleEnd = quota.resetsAt,
              cycleEnd > now else { return nil }

        let duration = TimeInterval(quota.windowMinutes * 60)
        let cycleStart = cycleEnd.addingTimeInterval(-duration)
        guard now >= cycleStart else { return nil }

        let dayCount = max(1, Int(ceil(Double(quota.windowMinutes) / 1_440.0)))
        let nominalDaily = 100 / Double(dayCount)
        let elapsed = min(max(now.timeIntervalSince(cycleStart), 0), duration)
        let elapsedFraction = min(max(elapsed / duration, 0), 1)
        let actualUsed = quota.usedPercent
        let plannedUsed = elapsedFraction * 100
        let paceDifference = actualUsed - plannedUsed
        let remainingDays = max(cycleEnd.timeIntervalSince(now) / 86_400, 1 / 24)
        let dynamicDaily = max(0, 100 - actualUsed) / remainingDays

        var samples = history.filter { sample in
            guard sample.kind == .weekly,
                  quotaIdentitiesAreCompatible(sample.limitID, quota.limitID),
                  sample.capturedAt >= cycleStart,
                  sample.capturedAt <= now,
                  let reset = sample.resetsAt else { return false }
            return abs(reset.timeIntervalSince(cycleEnd)) < 5
        }
        samples.append(QuotaUsageSample(quota: quota))
        samples.sort { $0.capturedAt < $1.capturedAt }
        samples = deduplicated(samples)

        func usedPercent(at date: Date) -> Double {
            guard date > cycleStart else { return 0 }
            return samples.last(where: { $0.capturedAt <= date })?.usedPercent ?? 0
        }

        var days: [QuotaPlanDay] = []
        var currentDayUsed = 0.0
        for index in 0..<dayCount {
            let start = cycleStart.addingTimeInterval(TimeInterval(index) * 86_400)
            let end = min(cycleEnd, start.addingTimeInterval(86_400))
            let isCurrent = now >= start && now < end
            let hasStarted = now >= start
            let observationEnd = min(now, end)
            let startValue = usedPercent(at: start)
            let endValue = hasStarted ? usedPercent(at: observationEnd) : 0
            let actual = hasStarted ? max(0, endValue - startValue) : nil
            if isCurrent { currentDayUsed = actual ?? 0 }
            days.append(QuotaPlanDay(
                index: index + 1,
                start: start,
                end: end,
                actualPercent: actual,
                cumulativeActualPercent: hasStarted ? endValue : nil,
                plannedPercent: nominalDaily,
                cumulativePlannedPercent: min(100, nominalDaily * Double(index + 1)),
                isCurrent: isCurrent
            ))
        }

        let projectedFinal: Double? = elapsed >= 21_600 && actualUsed > 0
            ? actualUsed / max(elapsedFraction, 0.001)
            : nil
        let status: QuotaPlanStatus
        if actualUsed >= 100 || paceDifference >= 8 {
            status = .critical
        } else if paceDifference >= 3 || (projectedFinal ?? 0) >= 100 {
            status = .caution
        } else {
            status = .onTrack
        }

        return QuotaUsagePlan(
            quota: quota,
            cycleStart: cycleStart,
            cycleEnd: cycleEnd,
            elapsedFraction: elapsedFraction,
            actualUsedPercent: actualUsed,
            plannedUsedPercent: plannedUsed,
            paceDifference: paceDifference,
            nominalDailyPercent: nominalDaily,
            dynamicDailyPercent: dynamicDaily,
            currentDayUsedPercent: currentDayUsed,
            projectedFinalPercent: projectedFinal,
            status: status,
            days: days,
            sampleCount: samples.count,
            latestSampleAt: quota.capturedAt
        )
    }

    private static func deduplicated(_ samples: [QuotaUsageSample]) -> [QuotaUsageSample] {
        var result: [QuotaUsageSample] = []
        for sample in samples {
            if let last = result.last,
               last.kind == sample.kind,
               resetDatesMatch(last.resetsAt, sample.resetsAt),
               abs(last.usedPercent - sample.usedPercent) < 0.0001 {
                continue
            }
            result.append(sample)
        }
        return result
    }

    private static func resetDatesMatch(_ lhs: Date?, _ rhs: Date?) -> Bool {
        switch (lhs, rhs) {
        case let (.some(left), .some(right)): abs(left.timeIntervalSince(right)) < 5
        case (.none, .none): true
        default: false
        }
    }

    private static func quotaIdentitiesAreCompatible(_ lhs: String?, _ rhs: String?) -> Bool {
        guard let lhs, !lhs.isEmpty, let rhs, !rhs.isEmpty else { return true }
        return lhs.caseInsensitiveCompare(rhs) == .orderedSame
    }
}
