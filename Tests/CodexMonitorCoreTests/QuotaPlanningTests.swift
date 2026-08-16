import Foundation
import Testing
@testable import CodexMonitorCore

@Test func quotaPlanUsesCumulativePaceAndDynamicDailyBudget() throws {
    let formatter = ISO8601DateFormatter()
    let cycleStart = try #require(formatter.date(from: "2026-08-10T12:00:00Z"))
    let cycleEnd = try #require(formatter.date(from: "2026-08-17T12:00:00Z"))
    let now = try #require(formatter.date(from: "2026-08-13T12:00:00Z"))
    let quota = QuotaWindow(
        kind: .weekly,
        usedPercent: 35,
        windowMinutes: 10_080,
        resetsAt: cycleEnd,
        capturedAt: now
    )
    let history = [
        sample(10, at: cycleStart.addingTimeInterval(86_400), reset: cycleEnd),
        sample(25, at: cycleStart.addingTimeInterval(2 * 86_400), reset: cycleEnd),
        sample(35, at: now, reset: cycleEnd)
    ]

    let plan = try #require(QuotaPlanner.makePlan(quota: quota, history: history, now: now))
    #expect(abs(plan.plannedUsedPercent - 42.857) < 0.01)
    #expect(abs(plan.paceDifference + 7.857) < 0.01)
    #expect(abs(plan.dynamicDailyPercent - 16.25) < 0.01)
    #expect(abs(plan.nominalDailyPercent - 14.2857) < 0.01)
    #expect(plan.status == .onTrack)
    #expect(plan.days.count == 7)
}

@Test func quotaPlanAttributesDailyDeltasAndEscalatesPace() throws {
    let formatter = ISO8601DateFormatter()
    let cycleStart = try #require(formatter.date(from: "2026-08-10T00:00:00Z"))
    let cycleEnd = try #require(formatter.date(from: "2026-08-17T00:00:00Z"))
    let now = cycleStart.addingTimeInterval(2.5 * 86_400)
    let quota = QuotaWindow(
        kind: .weekly,
        usedPercent: 50,
        windowMinutes: 10_080,
        resetsAt: cycleEnd,
        capturedAt: now
    )
    let history = [
        sample(10, at: cycleStart.addingTimeInterval(86_400), reset: cycleEnd),
        sample(25, at: cycleStart.addingTimeInterval(2 * 86_400), reset: cycleEnd),
        sample(50, at: now, reset: cycleEnd)
    ]

    let plan = try #require(QuotaPlanner.makePlan(quota: quota, history: history, now: now))
    #expect(plan.days[0].actualPercent == 10)
    #expect(plan.days[1].actualPercent == 15)
    #expect(plan.days[2].actualPercent == 25)
    #expect(plan.currentDayUsedPercent == 25)
    #expect(plan.status == .critical)
    #expect((plan.projectedFinalPercent ?? 0) > 100)
}

@Test func quotaPlanTreatsProjectionOnlyOverrunAsCaution() throws {
    let formatter = ISO8601DateFormatter()
    let cycleStart = try #require(formatter.date(from: "2026-08-10T00:00:00Z"))
    let cycleEnd = try #require(formatter.date(from: "2026-08-17T00:00:00Z"))
    let now = cycleStart.addingTimeInterval(86_400)
    let quota = QuotaWindow(
        kind: .weekly,
        usedPercent: 16,
        windowMinutes: 10_080,
        resetsAt: cycleEnd,
        capturedAt: now
    )

    let plan = try #require(QuotaPlanner.makePlan(quota: quota, history: [], now: now))
    #expect(plan.paceDifference < 3)
    #expect((plan.projectedFinalPercent ?? 0) > 100)
    #expect(plan.status == .caution)
}

@Test func quotaPlanRequiresAnActiveResetWindow() throws {
    let formatter = ISO8601DateFormatter()
    let now = try #require(formatter.date(from: "2026-08-16T12:00:00Z"))
    let expired = QuotaWindow(
        kind: .weekly,
        usedPercent: 80,
        windowMinutes: 10_080,
        resetsAt: now.addingTimeInterval(-1),
        capturedAt: now
    )
    #expect(QuotaPlanner.makePlan(quota: expired, history: [], now: now) == nil)
}

private func sample(_ used: Double, at date: Date, reset: Date) -> QuotaUsageSample {
    QuotaUsageSample(kind: .weekly, usedPercent: used, resetsAt: reset, capturedAt: date)
}
