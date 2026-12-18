import Foundation
import Testing
@testable import AgentTrace

struct PowerAssertionPolicyTests {
    @Test func testRequiresOptInAndWorkingSessions() {
        var input = base(onAC: true)
        input.preventIdleSleepWhileWorking = false
        #expect(PowerAssertionPolicy.shouldHold(input) == false)

        input.preventIdleSleepWhileWorking = true
        input.hasWorkingSessions = false
        #expect(PowerAssertionPolicy.shouldHold(input) == false)

        input.hasWorkingSessions = true
        #expect(PowerAssertionPolicy.shouldHold(input) == true)
    }

    @Test func testWaitingForInputDoesNotHold() {
        // hasWorkingSessions is false when only waiting sessions exist.
        var input = base(onAC: true)
        input.hasWorkingSessions = false
        #expect(PowerAssertionPolicy.shouldHold(input) == false)
    }

    @Test func testBatteryPolicyAndFloor() {
        var input = base(onAC: false)
        input.preventSleepOnBattery = false
        input.batteryPercent = 90
        #expect(PowerAssertionPolicy.shouldHold(input) == false)

        input.preventSleepOnBattery = true
        input.batteryPercent = 20
        input.minBatteryPercent = 25
        #expect(PowerAssertionPolicy.shouldHold(input) == false)

        input.batteryPercent = 40
        #expect(PowerAssertionPolicy.shouldHold(input) == true)
    }

    @Test func testLowPowerModeBlocksBatteryHold() {
        var input = base(onAC: false)
        input.preventSleepOnBattery = true
        input.batteryPercent = 80
        input.isLowPowerModeEnabled = true
        #expect(PowerAssertionPolicy.shouldHold(input) == false)
    }

    @Test func testTwoHourStaleCapReleases() {
        var input = base(onAC: true)
        input.newestSessionUpdateAge = 2 * 60 * 60
        #expect(PowerAssertionPolicy.shouldHold(input) == false)

        input.newestSessionUpdateAge = 30 * 60
        #expect(PowerAssertionPolicy.shouldHold(input) == true)
    }

    private func base(onAC: Bool) -> PowerAssertionPolicyInput {
        PowerAssertionPolicyInput(
            preventIdleSleepWhileWorking: true,
            hasWorkingSessions: true,
            onACPower: onAC,
            preventSleepOnBattery: false,
            batteryPercent: nil,
            minBatteryPercent: 25,
            isLowPowerModeEnabled: false,
            newestSessionUpdateAge: 60
        )
    }
}
