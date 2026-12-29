import Testing
@testable import VolumeLogic

@Suite struct VolumeLogicTests {
    @Test func keysAreUntouchedBelowFullVolume() {
        let ladder = VolumeLadder(systemVolume: 0.5, gain: 1, maximum: 2)
        #expect(ladder.press(.up, fine: false) == .passThrough)
        #expect(ladder.press(.down, fine: false) == .passThrough)
        #expect(ladder.press(.mute, fine: false) == .passThrough)
    }

    @Test func upAtFullVolumeBoostsAndStopsAtTheMaximum() {
        #expect(VolumeLadder(systemVolume: 1, gain: 1, maximum: 2).press(.up, fine: false) == .setMaster(1.0625))
        #expect(VolumeLadder(systemVolume: 1, gain: 1.99, maximum: 2).press(.up, fine: false) == .setMaster(2))
        #expect(VolumeLadder(systemVolume: 1, gain: 1, maximum: 1).press(.up, fine: false) == .passThrough)
    }

    @Test func downRemovesBoostBeforeSystemVolume() {
        #expect(VolumeLadder(systemVolume: 1, gain: 1.03, maximum: 2).press(.down, fine: false) == .setMaster(1))
        #expect(VolumeLadder(systemVolume: 1, gain: 1, maximum: 2).press(.down, fine: false) == .passThrough)
    }

    @Test func mutedSystemHandlesItsOwnKeys() {
        let ladder = VolumeLadder(systemVolume: 1, systemMuted: true, gain: 1.5, maximum: 2)
        #expect(ladder.press(.up, fine: false) == .passThrough)
        #expect(ladder.press(.down, fine: false) == .passThrough)
    }

    @Test func devicesWithoutVolumeUseTheFullRange() {
        #expect(VolumeLadder(systemVolume: nil, gain: 0.5, maximum: 2).press(.down, fine: true) == .setMaster(0.484375))
        #expect(VolumeLadder(systemVolume: nil, gain: 0, maximum: 2).press(.down, fine: false) == .setMaster(0))
        #expect(VolumeLadder(systemVolume: nil, gain: 1, maximum: 2).press(.mute, fine: false) == .toggleMute)
    }

    @Test func helpersGroupUnderTheOuterApp() {
        let helper = "/Applications/Browser.app/Contents/Frameworks/Browser Helper.app/Contents/MacOS/Browser Helper"
        #expect(AppPath.outermostBundle(helper) == "/Applications/Browser.app")
        #expect(AppPath.outermostBundle("/usr/bin/afplay") == nil)
    }

    @Test func boostLimitRejectsNonsense() {
        #expect(BoostLimit.clamp(9) == 4)
        #expect(BoostLimit.clamp(0.2) == 1)
        #expect(BoostLimit.clamp(.nan) == 2)
    }
}
