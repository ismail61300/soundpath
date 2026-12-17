import Security
import XCTest
@testable import SoundPath

final class AutoEQParserTests: XCTestCase {
    func testParsesPreampAndFilters() throws {
        let text = """
        Preamp: -6.4 dB
        Filter 1: ON LSC Fc 105 Hz Gain 6.5 dB Q 0.70
        Filter 2: ON PK Fc 2600 Hz Gain -3.1 dB Q 2.10
        Filter 3: OFF PK Fc 500 Hz Gain 2.0 dB Q 1.00
        """
        let preset = try XCTUnwrap(AutoEQParser.parse(text, name: "Test"))
        XCTAssertEqual(preset.name, "Test")
        XCTAssertEqual(preset.preamp, -6.4, accuracy: 0.001)
        XCTAssertEqual(preset.bands.count, EQSettings.bandCount)
        XCTAssertEqual(preset.bands[0].kind, .lowShelf)
        XCTAssertEqual(preset.bands[0].frequency, 105, accuracy: 0.001)
        XCTAssertEqual(preset.bands[1].kind, .peak)
        XCTAssertEqual(preset.bands[1].gain, -3.1, accuracy: 0.001)
    }

    func testClampsOutOfRangeAndNonFiniteValues() throws {
        let text = """
        Preamp: nan dB
        Filter 1: ON PK Fc 1e9 Hz Gain 99 dB Q 0
        Filter 2: ON PK Fc -50 Hz Gain 1 dB Q 1
        Filter 3: ON PK Fc 1000 Hz Gain inf dB Q 5000
        """
        let preset = try XCTUnwrap(AutoEQParser.parse(text, name: "Bad"))
        XCTAssertEqual(preset.preamp, 0)
        for band in preset.bands {
            XCTAssertTrue(band.frequency.isFinite && band.gain.isFinite && band.q.isFinite)
            XCTAssertTrue((20...20_000).contains(band.frequency))
            XCTAssertTrue((-24...24).contains(band.gain))
            XCTAssertTrue((0.1...20).contains(band.q))
        }
    }

    func testRejectsTextWithoutFilters() {
        XCTAssertNil(AutoEQParser.parse("nothing useful here", name: "x"))
    }
}

final class AppSettingsTests: XCTestCase {
    func testRoundTripKeepsPlugin() throws {
        var s = AppSettings()
        s.volume = 0.4
        s.plugin = AUPluginSettings(type: 1, subType: 2, manufacturer: 3, name: "Test Plug-in", enabled: false,
                                    state: Data([1, 2, 3]))
        let data = try JSONEncoder().encode(s)
        let back = try JSONDecoder().decode(AppSettings.self, from: data)
        XCTAssertEqual(back, s)
        XCTAssertTrue(back.hasEffects)
        XCTAssertFalse(back.pluginActive) // disabled
    }

    func testDecodesSettingsSavedBeforePluginsExisted() throws {
        let json = #"{"volume":0.7,"muted":true}"#.data(using: .utf8)!
        let s = try JSONDecoder().decode(AppSettings.self, from: json)
        XCTAssertEqual(s.volume, 0.7, accuracy: 0.0001)
        XCTAssertTrue(s.muted)
        XCTAssertNil(s.plugin)
        XCTAssertFalse(s.anyEffectActive)
    }

    func testPersistentTapRules() {
        var s = AppSettings()
        XCTAssertFalse(s.needsPersistentTap)
        s.volume = 0.5
        XCTAssertTrue(s.needsPersistentTap)
    }
}

final class LatencyAndMeterTests: XCTestCase {
    func testDeviceFramesRange() {
        XCTAssertEqual(LatencySetting.deviceFrames(0), 128)
        XCTAssertEqual(LatencySetting.deviceFrames(1), 2048)
        XCTAssertEqual(LatencySetting.ring(0.5).max, LatencySetting.ring(0.5).target * 4)
    }

    @MainActor
    func testMeterScale() {
        XCTAssertEqual(MixerModel.normalized(0), 0)
        XCTAssertEqual(MixerModel.normalized(1), 1, accuracy: 0.001)      // 0 dBFS
        XCTAssertEqual(MixerModel.normalized(0.001), 0)                   // below the floor
        XCTAssertGreaterThan(MixerModel.normalized(0.5), MixerModel.normalized(0.1))
    }
}

final class PluginDescriptionTests: XCTestCase {
    func testSamePluginIgnoresNameAndState() {
        let a = AUPluginSettings(type: 1, subType: 2, manufacturer: 3, name: "A")
        var b = a
        b.name = "B"; b.enabled = false; b.state = Data([9])
        XCTAssertTrue(a.isSamePlugin(as: b))
        b.subType = 99
        XCTAssertFalse(a.isSamePlugin(as: b))
    }
}

final class UpdateCheckerTests: XCTestCase {
    func testVersionComparison() {
        XCTAssertTrue(UpdateChecker.isNewer("0.2.0", than: "0.1.0"))
        XCTAssertTrue(UpdateChecker.isNewer("v1.10", than: "1.9.5"))
        XCTAssertTrue(UpdateChecker.isNewer("0.1.0.1", than: "0.1.0"))
        XCTAssertFalse(UpdateChecker.isNewer("0.1.0", than: "0.1.0"))
        XCTAssertFalse(UpdateChecker.isNewer("0.0.9", than: "0.1.0"))
    }

    func testUpdateMustSatisfyRequirement() {
        let calculator = URL(fileURLWithPath: "/System/Applications/Calculator.app")
        func requirement(_ text: String) -> SecRequirement? {
            var result: SecRequirement?
            SecRequirementCreateWithString(text as CFString, [], &result)
            return result
        }
        XCTAssertTrue(UpdateChecker.satisfies(calculator, requirement("anchor apple")))
        XCTAssertFalse(UpdateChecker.satisfies(calculator, requirement("identifier \"com.soundpath.SoundPath\"")))
        XCTAssertFalse(UpdateChecker.satisfies(calculator, nil))
    }

    func testAutomaticCheckSchedule() {
        func check(_ optedIn: Bool, _ atLaunch: Bool, hoursAgo: Double) -> Bool {
            UpdateChecker.shouldCheck(optedIn: optedIn, atLaunch: atLaunch, lastSuccess: 1_000_000,
                                      now: 1_000_000 + hoursAgo * 3600)
        }
        XCTAssertTrue(check(true, true, hoursAgo: 1))
        XCTAssertFalse(check(true, false, hoursAgo: 23))
        XCTAssertTrue(check(true, false, hoursAgo: 24))
        XCTAssertFalse(check(false, true, hoursAgo: 48))
    }

    func testRejectsMalformedVersions() {
        XCTAssertFalse(UpdateChecker.isNewer("latest", than: "0.1.0"))
        XCTAssertFalse(UpdateChecker.isNewer("9.9.9-beta", than: "0.1.0"))
        XCTAssertFalse(UpdateChecker.isNewer("", than: "0.1.0"))
        XCTAssertFalse(UpdateChecker.isNewer("1..2", than: "0.1.0"))
    }
}

final class GroupKeyTests: XCTestCase {
    func testGroupKeys() {
        XCTAssertEqual(AudioProcessMonitor.groupKey(bundleID: "com.foo", owner: 5, simulator: false), "com.foo")
        XCTAssertEqual(AudioProcessMonitor.groupKey(bundleID: "", owner: 5, simulator: false), "pid:5")
        XCTAssertEqual(AudioProcessMonitor.groupKey(bundleID: nil, owner: 7, simulator: false), "pid:7")
        XCTAssertEqual(AudioProcessMonitor.groupKey(bundleID: "com.apple.CoreSimulator.CoreSimulatorService", owner: 9, simulator: true),
                       AudioProcessMonitor.simulatorKey)
    }
}

final class PanelListingTests: XCTestCase {
    func testSilentAppLeavesPanelAfterTimeout() {
        let now = Date()
        XCTAssertTrue(MixerModel.staysListed(lastHeard: now.addingTimeInterval(-MixerModel.hideAfter + 1), now: now))
        XCTAssertFalse(MixerModel.staysListed(lastHeard: now.addingTimeInterval(-MixerModel.hideAfter - 1), now: now))
        XCTAssertFalse(MixerModel.staysListed(lastHeard: nil, now: now))
    }
}

final class SleepTests: XCTestCase {
    @MainActor func testEngineSuspendsWhenTheMacSleeps() {
        let engine = AudioEngineController()
        var released = false
        engine.onSleep = { released = true }
        NSWorkspace.shared.notificationCenter.post(name: NSWorkspace.willSleepNotification, object: nil)
        XCTAssertTrue(engine.isSuspended)
        XCTAssertTrue(released)
    }
}
