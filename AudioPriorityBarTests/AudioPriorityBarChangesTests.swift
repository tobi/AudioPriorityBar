import XCTest
import CoreAudio
@testable import AudioPriorityBar

final class AudioPriorityBarChangesTests: XCTestCase {
    private var suiteName: String!
    private var defaults: UserDefaults!

    override func setUp() {
        super.setUp()
        suiteName = "app.audioprioritybar.tests.\(UUID().uuidString)"
        defaults = UserDefaults(suiteName: suiteName)
    }

    override func tearDown() {
        if let suiteName {
            defaults?.removePersistentDomain(forName: suiteName)
        }
        defaults = nil
        suiteName = nil
        super.tearDown()
    }

    // MARK: - AudioDevice Stable Identity

    func testDisconnectedDevicesHaveUniqueStableIDs() {
        let first = AudioDevice.disconnected(uid: "uid-airpods", name: "AirPods Pro", type: .output)
        let second = AudioDevice.disconnected(uid: "uid-bose", name: "Bose QC Ultra", type: .output)

        XCTAssertEqual(first.audioObjectID, kAudioObjectUnknown)
        XCTAssertEqual(second.audioObjectID, kAudioObjectUnknown)
        XCTAssertNotEqual(first.id, second.id)
    }

    func testSameUIDInputAndOutputHaveDistinctStableIDs() {
        let input = AudioDevice(audioObjectID: 42, uid: "shared-uid", name: "Studio Display", type: .input)
        let output = AudioDevice(audioObjectID: 42, uid: "shared-uid", name: "Studio Display", type: .output)

        XCTAssertNotEqual(input.id, output.id)
    }

    // MARK: - Transport & OutputAudioMetrics

    func testTransportKindClassificationAndMicQualityRanking() {
        let usb = AudioTransportKind(coreAudioTransportType: kAudioDeviceTransportTypeUSB)
        let thunderbolt = AudioTransportKind(coreAudioTransportType: kAudioDeviceTransportTypeThunderbolt)
        let builtIn = AudioTransportKind(coreAudioTransportType: kAudioDeviceTransportTypeBuiltIn)
        let virtual = AudioTransportKind(coreAudioTransportType: kAudioDeviceTransportTypeVirtual)
        let bt = AudioTransportKind(coreAudioTransportType: kAudioDeviceTransportTypeBluetooth)
        let btLE = AudioTransportKind(coreAudioTransportType: kAudioDeviceTransportTypeBluetoothLE)

        XCTAssertTrue(bt.isBluetooth)
        XCTAssertTrue(btLE.isBluetooth)
        XCTAssertFalse(usb.isBluetooth)
        XCTAssertTrue(virtual.isVirtual)

        XCTAssertEqual(usb.micQualityRank, thunderbolt.micQualityRank)
        XCTAssertLessThan(usb.micQualityRank, builtIn.micQualityRank)
        XCTAssertLessThan(builtIn.micQualityRank, virtual.micQualityRank)
        XCTAssertLessThan(virtual.micQualityRank, bt.micQualityRank)
    }

    func testOutputAudioMetricsFormattingAndHFPDetection() {
        let hifi = OutputAudioMetrics(sampleRateHz: 48000, latencyMs: 28.4, isBluetooth: true, isHFPDegraded: false)
        XCTAssertEqual(hifi.sampleRateLabel, "48kHz")
        XCTAssertEqual(hifi.latencyLabel, "28ms")
        XCTAssertFalse(hifi.isHFPDegraded)

        let hfp = OutputAudioMetrics(sampleRateHz: 16000, latencyMs: 42.6, isBluetooth: true, isHFPDegraded: true)
        XCTAssertEqual(hfp.sampleRateLabel, "16kHz")
        XCTAssertEqual(hfp.latencyLabel, "43ms")
        XCTAssertTrue(hfp.isHFPDegraded)

        let cdRate = OutputAudioMetrics(sampleRateHz: 44100, latencyMs: 0, isBluetooth: false, isHFPDegraded: false)
        XCTAssertEqual(cdRate.sampleRateLabel, "44.1kHz")
        XCTAssertEqual(cdRate.latencyLabel, "—")
    }

    // MARK: - PriorityManager Cache, Wired Headphones & Bluetooth Hi-Fi Guard

    func testBluetoothHiFiGuardDefaultsTrueAndPersists() {
        let manager = PriorityManager(defaults: defaults)
        XCTAssertTrue(manager.bluetoothHiFiGuard)

        manager.bluetoothHiFiGuard = false
        let reloaded = PriorityManager(defaults: defaults)
        XCTAssertFalse(reloaded.bluetoothHiFiGuard)
    }

    func testWiredHeadphoneDetectedAsHeadphoneCategoryUnlessOverridden() {
        let manager = PriorityManager(defaults: defaults)
        let wiredJack = AudioDevice(
            audioObjectID: 10,
            uid: "builtin-out",
            name: "External Output",
            type: .output,
            isWiredHeadphone: true,
            transport: .builtIn
        )

        XCTAssertEqual(manager.getCategory(for: wiredJack), .headphone)

        manager.setCategory(.speaker, for: wiredJack)
        XCTAssertEqual(manager.getCategory(for: wiredJack), .speaker)

        let reloaded = PriorityManager(defaults: defaults)
        XCTAssertEqual(reloaded.getCategory(for: wiredJack), .speaker)
    }

    func testUnrankedInputSortingPrefersHigherQualityMicTransports() {
        let manager = PriorityManager(defaults: defaults)
        let btMic = AudioDevice(audioObjectID: 1, uid: "bt-mic", name: "AirPods Pro", type: .input, transport: .bluetooth)
        let virtualMic = AudioDevice(audioObjectID: 2, uid: "virt-mic", name: "ZoomAudioDevice", type: .input, transport: .virtual)
        let builtInMic = AudioDevice(audioObjectID: 3, uid: "mac-mic", name: "MacBook Pro Microphone", type: .input, transport: .builtIn)
        let usbMic = AudioDevice(audioObjectID: 4, uid: "usb-mic", name: "Shure MV7+", type: .input, transport: .usb)

        let sorted = manager.sortByPriority([btMic, virtualMic, builtInMic, usbMic], type: .input)
        XCTAssertEqual(sorted.map(\.uid), ["usb-mic", "mac-mic", "virt-mic", "bt-mic"])
    }

    func testExplicitInputPriorityOverridesDefaultTransportRanking() {
        let manager = PriorityManager(defaults: defaults)
        let builtInMic = AudioDevice(audioObjectID: 3, uid: "mac-mic", name: "MacBook Pro Microphone", type: .input, transport: .builtIn)
        let usbMic = AudioDevice(audioObjectID: 4, uid: "usb-mic", name: "Shure MV7+", type: .input, transport: .usb)

        manager.savePriorities([builtInMic, usbMic], type: .input)

        let reloaded = PriorityManager(defaults: defaults)
        let sorted = reloaded.sortByPriority([usbMic, builtInMic], type: .input)
        XCTAssertEqual(sorted.map(\.uid), ["mac-mic", "usb-mic"])
    }

    func testRememberDevicesBatchesAndPersistsAcrossReload() {
        let manager = PriorityManager(defaults: defaults)
        let speaker = AudioDevice(audioObjectID: 1, uid: "spk-1", name: "Studio Display", type: .output, transport: .usb)
        let mic = AudioDevice(audioObjectID: 2, uid: "mic-1", name: "Shure MV7+", type: .input, transport: .usb)

        manager.rememberDevices([speaker, mic])

        let reloaded = PriorityManager(defaults: defaults)
        XCTAssertEqual(reloaded.getStoredDevice(uid: "spk-1")?.name, "Studio Display")
        XCTAssertEqual(reloaded.getStoredDevice(uid: "mic-1")?.isInput, true)
    }

    // MARK: - Best Mic Selection for Bluetooth Guard

    @MainActor
    func testBestNonBluetoothMicSkipsBluetoothAndPrefersPhysicalOverVirtual() {
        let btMic = AudioDevice(audioObjectID: 1, uid: "bt-mic", name: "AirPods Pro", type: .input, transport: .bluetooth)
        let virtualMic = AudioDevice(audioObjectID: 2, uid: "virt-mic", name: "BlackHole 2ch", type: .input, transport: .virtual)
        let builtInMic = AudioDevice(audioObjectID: 3, uid: "mac-mic", name: "MacBook Pro Microphone", type: .input, transport: .builtIn)

        let manager = AudioManager()
        manager.inputDevices = [btMic, virtualMic, builtInMic]

        XCTAssertEqual(manager.bestNonBluetoothMic?.uid, "mac-mic")

        manager.inputDevices = [btMic, virtualMic]
        XCTAssertEqual(manager.bestNonBluetoothMic?.uid, "virt-mic")

        manager.inputDevices = [btMic]
        XCTAssertNil(manager.bestNonBluetoothMic)
    }

    // MARK: - Active Audio Apps & Anti-Fight macOS Yield Logic

    func testCleanHelperSuffixNormalizesChromeAndElectronHelpers() {
        XCTAssertEqual(AudioDeviceService.cleanHelperSuffix("Google Chrome Helper (Audio)"), "Google Chrome")
        XCTAssertEqual(AudioDeviceService.cleanHelperSuffix("Discord Helper (Renderer)"), "Discord")
        XCTAssertEqual(AudioDeviceService.cleanHelperSuffix("Zoom"), "Zoom")
    }

    func testSystemVoiceSessionDetectionIdentifiesAppleCallAndSiriProcesses() {
        XCTAssertTrue(ActiveAudioApp.isSystemVoice(bundleID: "com.apple.FaceTime", name: "FaceTime"))
        XCTAssertTrue(ActiveAudioApp.isSystemVoice(bundleID: "com.apple.avconferenced", name: "avconferenced"))
        XCTAssertTrue(ActiveAudioApp.isSystemVoice(bundleID: "com.apple.Siri", name: "Siri"))
        XCTAssertFalse(ActiveAudioApp.isSystemVoice(bundleID: "us.zoom.xos", name: "Zoom"))
        XCTAssertFalse(ActiveAudioApp.isSystemVoice(bundleID: "com.google.Chrome", name: "Google Chrome"))
    }

    @MainActor
    func testBluetoothGuardYieldsToMacOSVoiceCallsAndRapidOverrides() {
        let manager = AudioManager()
        let now = Date()

        // Normal case: no system call, no recent correction -> guard may act
        XCTAssertFalse(manager.shouldYieldBluetoothGuard(hasSystemVoiceSession: false, lastCorrectionDate: nil, now: now))

        // Active FaceTime / Siri call -> yield to macOS
        XCTAssertTrue(manager.shouldYieldBluetoothGuard(hasSystemVoiceSession: true, lastCorrectionDate: nil, now: now))

        // Rapid override within 5s window -> yield instead of ping-ponging with macOS
        let twoSecondsAgo = now.addingTimeInterval(-2.0)
        XCTAssertTrue(manager.shouldYieldBluetoothGuard(hasSystemVoiceSession: false, lastCorrectionDate: twoSecondsAgo, now: now))

        // After conflict window passes -> allowed again
        let tenSecondsAgo = now.addingTimeInterval(-10.0)
        XCTAssertFalse(manager.shouldYieldBluetoothGuard(hasSystemVoiceSession: false, lastCorrectionDate: tenSecondsAgo, now: now))
    }
}
