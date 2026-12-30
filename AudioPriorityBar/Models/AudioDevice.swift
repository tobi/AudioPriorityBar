import Foundation
import CoreAudio

enum AudioDeviceType: String, Codable {
    case input
    case output
}

enum AudioTransportKind: Equatable, Hashable {
    case builtIn
    case usb
    case thunderbolt
    case bluetooth
    case bluetoothLE
    case hdmiOrDisplayPort
    case airPlay
    case virtual
    case continuity
    case other

    var isBluetooth: Bool {
        self == .bluetooth || self == .bluetoothLE
    }

    var isVirtual: Bool {
        self == .virtual
    }

    /// Default quality tier when ranking unprioritized microphones.
    /// Lower value = higher quality mic preference.
    var micQualityRank: Int {
        switch self {
        case .usb, .thunderbolt: return 0
        case .builtIn: return 1
        case .continuity, .other, .hdmiOrDisplayPort, .airPlay: return 2
        case .virtual: return 3
        case .bluetooth, .bluetoothLE: return 4
        }
    }

    init(coreAudioTransportType: UInt32) {
        switch coreAudioTransportType {
        case kAudioDeviceTransportTypeBuiltIn:
            self = .builtIn
        case kAudioDeviceTransportTypeUSB:
            self = .usb
        case kAudioDeviceTransportTypeThunderbolt, kAudioDeviceTransportTypePCI, kAudioDeviceTransportTypeFireWire:
            self = .thunderbolt
        case kAudioDeviceTransportTypeBluetooth:
            self = .bluetooth
        case kAudioDeviceTransportTypeBluetoothLE:
            self = .bluetoothLE
        case kAudioDeviceTransportTypeHDMI, kAudioDeviceTransportTypeDisplayPort:
            self = .hdmiOrDisplayPort
        case kAudioDeviceTransportTypeAirPlay:
            self = .airPlay
        case kAudioDeviceTransportTypeVirtual, kAudioDeviceTransportTypeAggregate:
            self = .virtual
        case kAudioDeviceTransportTypeContinuityCaptureWired, kAudioDeviceTransportTypeContinuityCaptureWireless:
            self = .continuity
        default:
            self = .other
        }
    }
}

struct ActiveAudioApp: Identifiable, Equatable, Hashable {
    let id: String
    let name: String
    let bundleID: String?
    let isUsingInput: Bool
    let isUsingOutput: Bool
    let isSystemVoiceSession: Bool

    static let systemVoiceBundlePrefixes: [String] = [
        "com.apple.FaceTime",
        "com.apple.avconferenced",
        "com.apple.TelephonyUtilities",
        "com.apple.callservicesd",
        "com.apple.Siri",
        "com.apple.assistantd"
    ]

    static func isSystemVoice(bundleID: String?, name: String) -> Bool {
        if let bundleID {
            let lower = bundleID.lowercased()
            if systemVoiceBundlePrefixes.contains(where: { lower.hasPrefix($0.lowercased()) }) {
                return true
            }
        }
        let lowerName = name.lowercased()
        return lowerName == "facetime" || lowerName == "siri" || lowerName == "avconferenced"
    }
}

struct ActiveAudioUsageSnapshot: Equatable {
    let inputAppsByDevice: [AudioObjectID: [ActiveAudioApp]]
    let outputAppsByDevice: [AudioObjectID: [ActiveAudioApp]]
    let hasSystemVoiceSession: Bool

    static let empty = ActiveAudioUsageSnapshot(
        inputAppsByDevice: [:],
        outputAppsByDevice: [:],
        hasSystemVoiceSession: false
    )
}

struct OutputAudioMetrics: Equatable {
    let sampleRateHz: Double
    let latencyMs: Double
    let isBluetooth: Bool
    let isHFPDegraded: Bool

    var sampleRateLabel: String {
        guard sampleRateHz > 0 else { return "—" }
        let khz = sampleRateHz / 1000.0
        if khz.truncatingRemainder(dividingBy: 1) == 0 {
            return "\(Int(khz))kHz"
        }
        return String(format: "%.1fkHz", khz)
    }

    var latencyLabel: String {
        guard latencyMs > 0 else { return "—" }
        return "\(Int(round(latencyMs)))ms"
    }
}

enum OutputCategory: String, Codable, CaseIterable {
    case speaker
    case headphone

    var icon: String {
        switch self {
        case .speaker: return "speaker.wave.2.fill"
        case .headphone: return "headphones"
        }
    }

    var label: String {
        switch self {
        case .speaker: return "Speakers"
        case .headphone: return "Headphones"
        }
    }
}

struct AudioDevice: Identifiable, Equatable, Hashable {
    let audioObjectID: AudioObjectID
    let uid: String
    let name: String
    let type: AudioDeviceType
    var isConnected: Bool = true
    var isWiredHeadphone: Bool = false
    var transport: AudioTransportKind = .other

    /// Stable identity across reconnects and disconnected placeholders.
    var id: String {
        "\(type.rawValue):\(uid)"
    }

    var isValid: Bool {
        audioObjectID != kAudioObjectUnknown
    }

    var isBluetooth: Bool {
        transport.isBluetooth
    }

    /// Create a disconnected placeholder from stored device.
    static func disconnected(uid: String, name: String, type: AudioDeviceType) -> AudioDevice {
        AudioDevice(audioObjectID: kAudioObjectUnknown, uid: uid, name: name, type: type, isConnected: false)
    }
}
