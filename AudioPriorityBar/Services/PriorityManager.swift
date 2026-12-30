import Foundation

struct StoredDevice: Codable, Equatable {
    let uid: String
    let name: String
    let isInput: Bool
    var lastSeen: Date

    var lastSeenRelative: String {
        let interval = Date().timeIntervalSince(lastSeen)

        if interval < 60 {
            return "now"
        } else if interval < 3600 {
            return "\(Int(interval / 60))m ago"
        } else if interval < 86400 {
            return "\(Int(interval / 3600))h ago"
        } else if interval < 604800 {
            return "\(Int(interval / 86400))d ago"
        } else if interval < 2592000 {
            return "\(Int(interval / 604800))w ago"
        } else {
            return "\(Int(interval / 2592000))mo ago"
        }
    }
}

final class PriorityManager {
    private let defaults: UserDefaults

    private let inputPrioritiesKey = "inputPriorities"
    private let speakerPrioritiesKey = "speakerPriorities"
    private let headphonePrioritiesKey = "headphonePriorities"
    private let deviceCategoriesKey = "deviceCategories"
    private let currentModeKey = "currentMode"
    private let customModeKey = "customMode"
    private let bluetoothHiFiGuardKey = "bluetoothHiFiGuard"
    private let knownDevicesKey = "knownDevices"
    private let neverUseKey = "neverUseDevices"
    private let hiddenMicsKey = "hiddenMics"
    private let hiddenSpeakersKey = "hiddenSpeakers"
    private let hiddenHeadphonesKey = "hiddenHeadphones"

    // MARK: - In-Memory Cache (avoids repeated UserDefaults & JSON decoding in SwiftUI body)

    private var knownDevicesByUID: [String: StoredDevice] = [:]
    private var inputPriorities: [String] = []
    private var speakerPriorities: [String] = []
    private var headphonePriorities: [String] = []
    private var deviceCategories: [String: OutputCategory] = [:]
    private var neverUseUIDs: Set<String> = []
    private var hiddenMicUIDs: Set<String> = []
    private var hiddenSpeakerUIDs: Set<String> = []
    private var hiddenHeadphoneUIDs: Set<String> = []
    private var cachedCurrentMode: OutputCategory = .speaker
    private var cachedIsCustomMode: Bool = false
    private var cachedBluetoothHiFiGuard: Bool = true

    init(defaults: UserDefaults = .standard) {
        self.defaults = defaults
        loadFromDefaults()
    }

    private func loadFromDefaults() {
        if let data = defaults.data(forKey: knownDevicesKey),
           let decoded = try? JSONDecoder().decode([StoredDevice].self, from: data) {
            knownDevicesByUID = Dictionary(decoded.map { ($0.uid, $0) }, uniquingKeysWith: { _, latest in latest })
        }

        inputPriorities = defaults.array(forKey: inputPrioritiesKey) as? [String] ?? []
        speakerPriorities = defaults.array(forKey: speakerPrioritiesKey) as? [String] ?? []
        headphonePriorities = defaults.array(forKey: headphonePrioritiesKey) as? [String] ?? []

        if let rawCategories = defaults.dictionary(forKey: deviceCategoriesKey) as? [String: String] {
            var parsed: [String: OutputCategory] = [:]
            for (uid, raw) in rawCategories {
                if let category = OutputCategory(rawValue: raw) {
                    parsed[uid] = category
                }
            }
            deviceCategories = parsed
        }

        neverUseUIDs = Set(defaults.array(forKey: neverUseKey) as? [String] ?? [])
        hiddenMicUIDs = Set(defaults.array(forKey: hiddenMicsKey) as? [String] ?? [])
        hiddenSpeakerUIDs = Set(defaults.array(forKey: hiddenSpeakersKey) as? [String] ?? [])
        hiddenHeadphoneUIDs = Set(defaults.array(forKey: hiddenHeadphonesKey) as? [String] ?? [])

        if let rawMode = defaults.string(forKey: currentModeKey),
           let mode = OutputCategory(rawValue: rawMode) {
            cachedCurrentMode = mode
        }
        cachedIsCustomMode = defaults.bool(forKey: customModeKey)
        if defaults.object(forKey: bluetoothHiFiGuardKey) != nil {
            cachedBluetoothHiFiGuard = defaults.bool(forKey: bluetoothHiFiGuardKey)
        } else {
            cachedBluetoothHiFiGuard = true
        }
    }

    // MARK: - Known Devices (Persistent Memory)

    func getKnownDevices() -> [StoredDevice] {
        Array(knownDevicesByUID.values)
    }

    /// Batches remembering multiple connected devices into a single JSON encode/write
    /// and skips unnecessary writes when metadata is unchanged and fresh (< 60s).
    func rememberDevices(_ devices: [AudioDevice]) {
        let now = Date()
        var didChange = false

        for device in devices {
            let isInput = device.type == .input
            if let existing = knownDevicesByUID[device.uid] {
                let nameChanged = existing.name != device.name
                let typeChanged = existing.isInput != isInput
                let isStale = now.timeIntervalSince(existing.lastSeen) >= 60
                if nameChanged || typeChanged || isStale {
                    knownDevicesByUID[device.uid] = StoredDevice(
                        uid: device.uid,
                        name: device.name,
                        isInput: isInput,
                        lastSeen: now
                    )
                    didChange = true
                }
            } else {
                knownDevicesByUID[device.uid] = StoredDevice(
                    uid: device.uid,
                    name: device.name,
                    isInput: isInput,
                    lastSeen: now
                )
                didChange = true
            }
        }

        if didChange {
            persistKnownDevices()
        }
    }

    func getStoredDevice(uid: String) -> StoredDevice? {
        knownDevicesByUID[uid]
    }

    func forgetDevice(_ uid: String) {
        guard knownDevicesByUID.removeValue(forKey: uid) != nil else { return }
        persistKnownDevices()
    }

    private func persistKnownDevices() {
        if let data = try? JSONEncoder().encode(Array(knownDevicesByUID.values)) {
            defaults.set(data, forKey: knownDevicesKey)
        }
    }

    // MARK: - Mode Management

    var currentMode: OutputCategory {
        get { cachedCurrentMode }
        set {
            guard cachedCurrentMode != newValue else { return }
            cachedCurrentMode = newValue
            defaults.set(newValue.rawValue, forKey: currentModeKey)
        }
    }

    var isCustomMode: Bool {
        get { cachedIsCustomMode }
        set {
            guard cachedIsCustomMode != newValue else { return }
            cachedIsCustomMode = newValue
            defaults.set(newValue, forKey: customModeKey)
        }
    }

    var bluetoothHiFiGuard: Bool {
        get { cachedBluetoothHiFiGuard }
        set {
            guard cachedBluetoothHiFiGuard != newValue else { return }
            cachedBluetoothHiFiGuard = newValue
            defaults.set(newValue, forKey: bluetoothHiFiGuardKey)
        }
    }

    // MARK: - Device Categories

    func getCategory(for device: AudioDevice) -> OutputCategory {
        if let explicit = deviceCategories[device.uid] {
            return explicit
        }
        if device.isWiredHeadphone || HeadphoneDetection.isHeadphone(deviceName: device.name) {
            return .headphone
        }
        return .speaker
    }

    func setCategory(_ category: OutputCategory, for device: AudioDevice) {
        deviceCategories[device.uid] = category
        let rawMap = deviceCategories.mapValues { $0.rawValue }
        defaults.set(rawMap, forKey: deviceCategoriesKey)
    }

    // MARK: - Never Use Devices (never auto-selected)

    func isNeverUse(_ device: AudioDevice) -> Bool {
        neverUseUIDs.contains(device.uid)
    }

    func setNeverUse(_ device: AudioDevice, neverUse: Bool) {
        let changed: Bool
        if neverUse {
            changed = neverUseUIDs.insert(device.uid).inserted
        } else {
            changed = neverUseUIDs.remove(device.uid) != nil
        }
        if changed {
            defaults.set(Array(neverUseUIDs), forKey: neverUseKey)
        }
    }

    // MARK: - Hidden Devices (per category)

    func isHidden(_ device: AudioDevice) -> Bool {
        if device.type == .input {
            return hiddenMicUIDs.contains(device.uid)
        }
        return isHidden(device, inCategory: getCategory(for: device))
    }

    func isHidden(_ device: AudioDevice, inCategory category: OutputCategory) -> Bool {
        switch category {
        case .speaker: return hiddenSpeakerUIDs.contains(device.uid)
        case .headphone: return hiddenHeadphoneUIDs.contains(device.uid)
        }
    }

    func hideDevice(_ device: AudioDevice) {
        if device.type == .input {
            if hiddenMicUIDs.insert(device.uid).inserted {
                defaults.set(Array(hiddenMicUIDs), forKey: hiddenMicsKey)
            }
        } else {
            hideDevice(device, inCategory: getCategory(for: device))
        }
    }

    func hideDevice(_ device: AudioDevice, inCategory category: OutputCategory) {
        switch category {
        case .speaker:
            if hiddenSpeakerUIDs.insert(device.uid).inserted {
                defaults.set(Array(hiddenSpeakerUIDs), forKey: hiddenSpeakersKey)
            }
        case .headphone:
            if hiddenHeadphoneUIDs.insert(device.uid).inserted {
                defaults.set(Array(hiddenHeadphoneUIDs), forKey: hiddenHeadphonesKey)
            }
        }
    }

    func unhideDevice(_ device: AudioDevice) {
        if device.type == .input {
            if hiddenMicUIDs.remove(device.uid) != nil {
                defaults.set(Array(hiddenMicUIDs), forKey: hiddenMicsKey)
            }
        } else {
            unhideDevice(device, fromCategory: getCategory(for: device))
        }
    }

    func unhideDevice(_ device: AudioDevice, fromCategory category: OutputCategory) {
        switch category {
        case .speaker:
            if hiddenSpeakerUIDs.remove(device.uid) != nil {
                defaults.set(Array(hiddenSpeakerUIDs), forKey: hiddenSpeakersKey)
            }
        case .headphone:
            if hiddenHeadphoneUIDs.remove(device.uid) != nil {
                defaults.set(Array(hiddenHeadphoneUIDs), forKey: hiddenHeadphonesKey)
            }
        }
    }

    // MARK: - Priority Management

    func sortByPriority(_ devices: [AudioDevice], type: AudioDeviceType) -> [AudioDevice] {
        sortDevices(devices, using: inputPriorities, preferMicQualityOnTie: type == .input)
    }

    func sortByPriority(_ devices: [AudioDevice], category: OutputCategory) -> [AudioDevice] {
        let priorities = category == .speaker ? speakerPriorities : headphonePriorities
        return sortDevices(devices, using: priorities, preferMicQualityOnTie: false)
    }

    func savePriorities(_ devices: [AudioDevice], type: AudioDeviceType) {
        let uids = devices.map { $0.uid }
        inputPriorities = uids
        defaults.set(uids, forKey: inputPrioritiesKey)
    }

    func savePriorities(_ devices: [AudioDevice], category: OutputCategory) {
        let uids = devices.map { $0.uid }
        switch category {
        case .speaker:
            speakerPriorities = uids
            defaults.set(uids, forKey: speakerPrioritiesKey)
        case .headphone:
            headphonePriorities = uids
            defaults.set(uids, forKey: headphonePrioritiesKey)
        }
    }

    // MARK: - Private Helpers

    private func sortDevices(
        _ devices: [AudioDevice],
        using priorities: [String],
        preferMicQualityOnTie: Bool
    ) -> [AudioDevice] {
        let rankByUID = Dictionary(uniqueKeysWithValues: priorities.enumerated().map { ($1, $0) })
        return devices.sorted { a, b in
            let rankA = rankByUID[a.uid] ?? Int.max
            let rankB = rankByUID[b.uid] ?? Int.max
            if rankA != rankB {
                return rankA < rankB
            }
            if preferMicQualityOnTie && a.transport.micQualityRank != b.transport.micQualityRank {
                return a.transport.micQualityRank < b.transport.micQualityRank
            }
            return a.name.localizedCaseInsensitiveCompare(b.name) == .orderedAscending
        }
    }
}
