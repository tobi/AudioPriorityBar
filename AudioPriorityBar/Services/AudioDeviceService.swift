import Foundation
import CoreAudio
import AudioToolbox
import AppKit

final class AudioDeviceService {
    var onDeviceListChanged: (() -> Void)?
    var onDefaultDeviceChanged: (() -> Void)?
    var onMuteOrVolumeChanged: (() -> Void)?
    var onSampleRateChanged: (() -> Void)?

    private var deviceListListenerBlock: AudioObjectPropertyListenerBlock?
    private var defaultDeviceListenerBlock: AudioObjectPropertyListenerBlock?
    private var muteVolumeListenerBlock: AudioObjectPropertyListenerBlock?
    private var sampleRateListenerBlock: AudioObjectPropertyListenerBlock?
    private var monitoredDeviceIds: Set<AudioObjectID> = []

    /// FourCC `'hdpn'` reported by CoreAudio for built-in 3.5mm wired headphones.
    private static let wiredHeadphoneDataSource: UInt32 = 0x6864706E

    // MARK: - Device Enumeration

    func getDevices() -> [AudioDevice] {
        let deviceIds = getAllDeviceObjectIDs()
        var devices: [AudioDevice] = []
        devices.reserveCapacity(deviceIds.count * 2)

        for deviceId in deviceIds {
            if let inputDevice = createDevice(id: deviceId, type: .input) {
                devices.append(inputDevice)
            }
            if let outputDevice = createDevice(id: deviceId, type: .output) {
                devices.append(outputDevice)
            }
        }

        return devices
    }

    private func getAllDeviceObjectIDs() -> [AudioObjectID] {
        var propertyAddress = AudioObjectPropertyAddress(
            mSelector: kAudioHardwarePropertyDevices,
            mScope: kAudioObjectPropertyScopeGlobal,
            mElement: kAudioObjectPropertyElementMain
        )

        var dataSize: UInt32 = 0
        var status = AudioObjectGetPropertyDataSize(
            AudioObjectID(kAudioObjectSystemObject),
            &propertyAddress,
            0,
            nil,
            &dataSize
        )

        guard status == noErr, dataSize > 0 else { return [] }

        let deviceCount = Int(dataSize) / MemoryLayout<AudioObjectID>.size
        var deviceIds = [AudioObjectID](repeating: 0, count: deviceCount)

        status = AudioObjectGetPropertyData(
            AudioObjectID(kAudioObjectSystemObject),
            &propertyAddress,
            0,
            nil,
            &dataSize,
            &deviceIds
        )

        return status == noErr ? deviceIds : []
    }

    // MARK: - Default Devices

    func getCurrentDefaultDevice(type: AudioDeviceType) -> AudioObjectID? {
        let selector: AudioObjectPropertySelector = type == .input
            ? kAudioHardwarePropertyDefaultInputDevice
            : kAudioHardwarePropertyDefaultOutputDevice

        var propertyAddress = AudioObjectPropertyAddress(
            mSelector: selector,
            mScope: kAudioObjectPropertyScopeGlobal,
            mElement: kAudioObjectPropertyElementMain
        )

        var deviceId: AudioObjectID = kAudioObjectUnknown
        var dataSize = UInt32(MemoryLayout<AudioObjectID>.size)

        let status = AudioObjectGetPropertyData(
            AudioObjectID(kAudioObjectSystemObject),
            &propertyAddress,
            0,
            nil,
            &dataSize,
            &deviceId
        )

        return status == noErr && deviceId != kAudioObjectUnknown ? deviceId : nil
    }

    func setDefaultDevice(_ deviceId: AudioObjectID, type: AudioDeviceType) {
        let selector: AudioObjectPropertySelector = type == .input
            ? kAudioHardwarePropertyDefaultInputDevice
            : kAudioHardwarePropertyDefaultOutputDevice

        var propertyAddress = AudioObjectPropertyAddress(
            mSelector: selector,
            mScope: kAudioObjectPropertyScopeGlobal,
            mElement: kAudioObjectPropertyElementMain
        )

        var mutableDeviceId = deviceId
        let dataSize = UInt32(MemoryLayout<AudioObjectID>.size)

        AudioObjectSetPropertyData(
            AudioObjectID(kAudioObjectSystemObject),
            &propertyAddress,
            0,
            nil,
            dataSize,
            &mutableDeviceId
        )
    }

    // MARK: - Volume & Mute

    func isOutputVolumeSettable(deviceId: AudioObjectID? = nil) -> Bool {
        guard let targetId = deviceId ?? getCurrentDefaultDevice(type: .output) else { return false }

        var propertyAddress = AudioObjectPropertyAddress(
            mSelector: kAudioHardwareServiceDeviceProperty_VirtualMainVolume,
            mScope: kAudioDevicePropertyScopeOutput,
            mElement: kAudioObjectPropertyElementMain
        )

        guard AudioObjectHasProperty(targetId, &propertyAddress) else { return false }

        var isSettable: DarwinBoolean = false
        let status = AudioObjectIsPropertySettable(targetId, &propertyAddress, &isSettable)
        return status == noErr && isSettable.boolValue
    }

    func getOutputVolume(deviceId: AudioObjectID? = nil) -> Float {
        guard let targetId = deviceId ?? getCurrentDefaultDevice(type: .output) else { return 0 }

        var propertyAddress = AudioObjectPropertyAddress(
            mSelector: kAudioHardwareServiceDeviceProperty_VirtualMainVolume,
            mScope: kAudioDevicePropertyScopeOutput,
            mElement: kAudioObjectPropertyElementMain
        )

        var volume: Float32 = 0
        var dataSize = UInt32(MemoryLayout<Float32>.size)

        let status = AudioObjectGetPropertyData(
            targetId,
            &propertyAddress,
            0,
            nil,
            &dataSize,
            &volume
        )

        return status == noErr ? volume : 0
    }

    func setOutputVolume(_ volume: Float, deviceId: AudioObjectID? = nil) {
        guard let targetId = deviceId ?? getCurrentDefaultDevice(type: .output) else { return }

        var propertyAddress = AudioObjectPropertyAddress(
            mSelector: kAudioHardwareServiceDeviceProperty_VirtualMainVolume,
            mScope: kAudioDevicePropertyScopeOutput,
            mElement: kAudioObjectPropertyElementMain
        )

        var mutableVolume = max(0, min(1, volume))
        let dataSize = UInt32(MemoryLayout<Float32>.size)

        AudioObjectSetPropertyData(
            targetId,
            &propertyAddress,
            0,
            nil,
            dataSize,
            &mutableVolume
        )
    }

    func setDeviceMuted(_ deviceId: AudioObjectID, type: AudioDeviceType, muted: Bool) {
        let scope: AudioObjectPropertyScope = type == .input
            ? kAudioDevicePropertyScopeInput
            : kAudioDevicePropertyScopeOutput

        var propertyAddress = AudioObjectPropertyAddress(
            mSelector: kAudioDevicePropertyMute,
            mScope: scope,
            mElement: kAudioObjectPropertyElementMain
        )

        var value: UInt32 = muted ? 1 : 0
        let dataSize = UInt32(MemoryLayout<UInt32>.size)

        if AudioObjectHasProperty(deviceId, &propertyAddress) {
            AudioObjectSetPropertyData(deviceId, &propertyAddress, 0, nil, dataSize, &value)
            return
        }

        propertyAddress.mElement = 1
        if AudioObjectHasProperty(deviceId, &propertyAddress) {
            AudioObjectSetPropertyData(deviceId, &propertyAddress, 0, nil, dataSize, &value)
        }
    }

    func isDeviceMuted(_ deviceId: AudioObjectID, type: AudioDeviceType) -> Bool {
        let scope: AudioObjectPropertyScope = type == .input
            ? kAudioDevicePropertyScopeInput
            : kAudioDevicePropertyScopeOutput

        var propertyAddress = AudioObjectPropertyAddress(
            mSelector: kAudioDevicePropertyMute,
            mScope: scope,
            mElement: kAudioObjectPropertyElementMain
        )

        var muted: UInt32 = 0
        var dataSize = UInt32(MemoryLayout<UInt32>.size)

        if AudioObjectHasProperty(deviceId, &propertyAddress) {
            let status = AudioObjectGetPropertyData(deviceId, &propertyAddress, 0, nil, &dataSize, &muted)
            if status == noErr && muted != 0 {
                return true
            }
        }

        propertyAddress.mElement = 1
        if AudioObjectHasProperty(deviceId, &propertyAddress) {
            let status = AudioObjectGetPropertyData(deviceId, &propertyAddress, 0, nil, &dataSize, &muted)
            if status == noErr && muted != 0 {
                return true
            }
        }

        if type == .output, isOutputVolumeSettable(deviceId: deviceId) {
            if getDeviceVolume(deviceId) < 0.01 {
                return true
            }
        }

        return false
    }

    func getDeviceVolume(_ deviceId: AudioObjectID) -> Float {
        var propertyAddress = AudioObjectPropertyAddress(
            mSelector: kAudioHardwareServiceDeviceProperty_VirtualMainVolume,
            mScope: kAudioDevicePropertyScopeOutput,
            mElement: kAudioObjectPropertyElementMain
        )

        var volume: Float32 = 0
        var dataSize = UInt32(MemoryLayout<Float32>.size)

        let status = AudioObjectGetPropertyData(
            deviceId,
            &propertyAddress,
            0,
            nil,
            &dataSize,
            &volume
        )

        return status == noErr ? volume : 1.0
    }

    // MARK: - Listeners

    func startListening() {
        var devicesAddress = AudioObjectPropertyAddress(
            mSelector: kAudioHardwarePropertyDevices,
            mScope: kAudioObjectPropertyScopeGlobal,
            mElement: kAudioObjectPropertyElementMain
        )

        deviceListListenerBlock = { [weak self] _, _ in
            guard let self else { return }
            self.syncMuteVolumeListeners()
            self.onDeviceListChanged?()
        }

        defaultDeviceListenerBlock = { [weak self] _, _ in
            self?.onDefaultDeviceChanged?()
        }

        muteVolumeListenerBlock = { [weak self] _, _ in
            self?.onMuteOrVolumeChanged?()
        }

        sampleRateListenerBlock = { [weak self] _, _ in
            self?.onSampleRateChanged?()
        }

        AudioObjectAddPropertyListenerBlock(
            AudioObjectID(kAudioObjectSystemObject),
            &devicesAddress,
            DispatchQueue.main,
            deviceListListenerBlock!
        )

        var inputDefaultAddress = AudioObjectPropertyAddress(
            mSelector: kAudioHardwarePropertyDefaultInputDevice,
            mScope: kAudioObjectPropertyScopeGlobal,
            mElement: kAudioObjectPropertyElementMain
        )
        AudioObjectAddPropertyListenerBlock(
            AudioObjectID(kAudioObjectSystemObject),
            &inputDefaultAddress,
            DispatchQueue.main,
            defaultDeviceListenerBlock!
        )

        var outputDefaultAddress = AudioObjectPropertyAddress(
            mSelector: kAudioHardwarePropertyDefaultOutputDevice,
            mScope: kAudioObjectPropertyScopeGlobal,
            mElement: kAudioObjectPropertyElementMain
        )
        AudioObjectAddPropertyListenerBlock(
            AudioObjectID(kAudioObjectSystemObject),
            &outputDefaultAddress,
            DispatchQueue.main,
            defaultDeviceListenerBlock!
        )

        syncMuteVolumeListeners()
    }

    /// Incrementally adds/removes mute and volume listeners only for devices that changed.
    private func syncMuteVolumeListeners() {
        guard let block = muteVolumeListenerBlock else { return }

        let currentIds = Set(getAllDeviceObjectIDs())
        let removedIds = monitoredDeviceIds.subtracting(currentIds)
        let addedIds = currentIds.subtracting(monitoredDeviceIds)

        for deviceId in removedIds {
            removeDeviceListeners(for: deviceId, block: block)
        }
        for deviceId in addedIds {
            addDeviceListeners(for: deviceId, block: block)
        }

        monitoredDeviceIds = currentIds
    }

    private func addDeviceListeners(for deviceId: AudioObjectID, block: @escaping AudioObjectPropertyListenerBlock) {
        var outputMute = AudioObjectPropertyAddress(
            mSelector: kAudioDevicePropertyMute,
            mScope: kAudioDevicePropertyScopeOutput,
            mElement: kAudioObjectPropertyElementMain
        )
        if AudioObjectHasProperty(deviceId, &outputMute) {
            AudioObjectAddPropertyListenerBlock(deviceId, &outputMute, DispatchQueue.main, block)
        }

        var inputMute = AudioObjectPropertyAddress(
            mSelector: kAudioDevicePropertyMute,
            mScope: kAudioDevicePropertyScopeInput,
            mElement: kAudioObjectPropertyElementMain
        )
        if AudioObjectHasProperty(deviceId, &inputMute) {
            AudioObjectAddPropertyListenerBlock(deviceId, &inputMute, DispatchQueue.main, block)
        }

        var outputVolume = AudioObjectPropertyAddress(
            mSelector: kAudioHardwareServiceDeviceProperty_VirtualMainVolume,
            mScope: kAudioDevicePropertyScopeOutput,
            mElement: kAudioObjectPropertyElementMain
        )
        if AudioObjectHasProperty(deviceId, &outputVolume) {
            AudioObjectAddPropertyListenerBlock(deviceId, &outputVolume, DispatchQueue.main, block)
        }

        if let rateBlock = sampleRateListenerBlock {
            var sampleRate = AudioObjectPropertyAddress(
                mSelector: kAudioDevicePropertyNominalSampleRate,
                mScope: kAudioObjectPropertyScopeGlobal,
                mElement: kAudioObjectPropertyElementMain
            )
            if AudioObjectHasProperty(deviceId, &sampleRate) {
                AudioObjectAddPropertyListenerBlock(deviceId, &sampleRate, DispatchQueue.main, rateBlock)
            }
        }
    }

    private func removeDeviceListeners(for deviceId: AudioObjectID, block: @escaping AudioObjectPropertyListenerBlock) {
        var outputMute = AudioObjectPropertyAddress(
            mSelector: kAudioDevicePropertyMute,
            mScope: kAudioDevicePropertyScopeOutput,
            mElement: kAudioObjectPropertyElementMain
        )
        AudioObjectRemovePropertyListenerBlock(deviceId, &outputMute, DispatchQueue.main, block)

        var inputMute = AudioObjectPropertyAddress(
            mSelector: kAudioDevicePropertyMute,
            mScope: kAudioDevicePropertyScopeInput,
            mElement: kAudioObjectPropertyElementMain
        )
        AudioObjectRemovePropertyListenerBlock(deviceId, &inputMute, DispatchQueue.main, block)

        var outputVolume = AudioObjectPropertyAddress(
            mSelector: kAudioHardwareServiceDeviceProperty_VirtualMainVolume,
            mScope: kAudioDevicePropertyScopeOutput,
            mElement: kAudioObjectPropertyElementMain
        )
        AudioObjectRemovePropertyListenerBlock(deviceId, &outputVolume, DispatchQueue.main, block)

        if let rateBlock = sampleRateListenerBlock {
            var sampleRate = AudioObjectPropertyAddress(
                mSelector: kAudioDevicePropertyNominalSampleRate,
                mScope: kAudioObjectPropertyScopeGlobal,
                mElement: kAudioObjectPropertyElementMain
            )
            AudioObjectRemovePropertyListenerBlock(deviceId, &sampleRate, DispatchQueue.main, rateBlock)
        }
    }

    func stopListening() {
        if let muteBlock = muteVolumeListenerBlock {
            for deviceId in monitoredDeviceIds {
                removeDeviceListeners(for: deviceId, block: muteBlock)
            }
            monitoredDeviceIds.removeAll()
            muteVolumeListenerBlock = nil
        }
        sampleRateListenerBlock = nil

        if let listBlock = deviceListListenerBlock {
            var devicesAddress = AudioObjectPropertyAddress(
                mSelector: kAudioHardwarePropertyDevices,
                mScope: kAudioObjectPropertyScopeGlobal,
                mElement: kAudioObjectPropertyElementMain
            )
            AudioObjectRemovePropertyListenerBlock(
                AudioObjectID(kAudioObjectSystemObject),
                &devicesAddress,
                DispatchQueue.main,
                listBlock
            )
            deviceListListenerBlock = nil
        }

        if let defaultBlock = defaultDeviceListenerBlock {
            var inputDefaultAddress = AudioObjectPropertyAddress(
                mSelector: kAudioHardwarePropertyDefaultInputDevice,
                mScope: kAudioObjectPropertyScopeGlobal,
                mElement: kAudioObjectPropertyElementMain
            )
            AudioObjectRemovePropertyListenerBlock(
                AudioObjectID(kAudioObjectSystemObject),
                &inputDefaultAddress,
                DispatchQueue.main,
                defaultBlock
            )

            var outputDefaultAddress = AudioObjectPropertyAddress(
                mSelector: kAudioHardwarePropertyDefaultOutputDevice,
                mScope: kAudioObjectPropertyScopeGlobal,
                mElement: kAudioObjectPropertyElementMain
            )
            AudioObjectRemovePropertyListenerBlock(
                AudioObjectID(kAudioObjectSystemObject),
                &outputDefaultAddress,
                DispatchQueue.main,
                defaultBlock
            )
            defaultDeviceListenerBlock = nil
        }
    }

    // MARK: - Device Metadata Helpers

    private func createDevice(id: AudioObjectID, type: AudioDeviceType) -> AudioDevice? {
        let scope: AudioObjectPropertyScope = type == .input
            ? kAudioDevicePropertyScopeInput
            : kAudioDevicePropertyScopeOutput

        guard hasStreams(deviceId: id, scope: scope) else { return nil }
        guard let name = getDeviceName(id: id) else { return nil }
        guard let uid = getDeviceUID(id: id) else { return nil }

        let wiredHeadphone = type == .output && isWiredHeadphone(deviceId: id)
        let transport = getTransportKind(deviceId: id)
        return AudioDevice(
            audioObjectID: id,
            uid: uid,
            name: name,
            type: type,
            isWiredHeadphone: wiredHeadphone,
            transport: transport
        )
    }

    // MARK: - Transport, Sample Rate & Latency Metrics

    func getTransportKind(deviceId: AudioObjectID) -> AudioTransportKind {
        var propertyAddress = AudioObjectPropertyAddress(
            mSelector: kAudioDevicePropertyTransportType,
            mScope: kAudioObjectPropertyScopeGlobal,
            mElement: kAudioObjectPropertyElementMain
        )

        guard AudioObjectHasProperty(deviceId, &propertyAddress) else { return .other }

        var transportType: UInt32 = 0
        var dataSize = UInt32(MemoryLayout<UInt32>.size)
        let status = AudioObjectGetPropertyData(
            deviceId,
            &propertyAddress,
            0,
            nil,
            &dataSize,
            &transportType
        )

        return status == noErr ? AudioTransportKind(coreAudioTransportType: transportType) : .other
    }

    func getOutputMetrics(deviceId: AudioObjectID, transport: AudioTransportKind) -> OutputAudioMetrics {
        let sampleRate = getNominalSampleRate(deviceId: deviceId)
        let latencyFrames = getUInt32Property(
            deviceId: deviceId,
            selector: kAudioDevicePropertyLatency,
            scope: kAudioDevicePropertyScopeOutput
        )
        let safetyOffsetFrames = getUInt32Property(
            deviceId: deviceId,
            selector: kAudioDevicePropertySafetyOffset,
            scope: kAudioDevicePropertyScopeOutput
        )
        let bufferFrames = getUInt32Property(
            deviceId: deviceId,
            selector: kAudioDevicePropertyBufferFrameSize,
            scope: kAudioDevicePropertyScopeOutput
        )

        let totalFrames = Double(latencyFrames + safetyOffsetFrames + bufferFrames)
        let latencyMs = sampleRate > 0 ? (totalFrames / sampleRate) * 1000.0 : 0
        let isBT = transport.isBluetooth
        // Classic Bluetooth HFP/SCO drops output sample rate to 8kHz, 16kHz, or 24kHz.
        let isHFP = isBT && sampleRate > 0 && sampleRate <= 24000

        return OutputAudioMetrics(
            sampleRateHz: sampleRate,
            latencyMs: latencyMs,
            isBluetooth: isBT,
            isHFPDegraded: isHFP
        )
    }

    private func getNominalSampleRate(deviceId: AudioObjectID) -> Double {
        var propertyAddress = AudioObjectPropertyAddress(
            mSelector: kAudioDevicePropertyNominalSampleRate,
            mScope: kAudioObjectPropertyScopeGlobal,
            mElement: kAudioObjectPropertyElementMain
        )

        guard AudioObjectHasProperty(deviceId, &propertyAddress) else { return 0 }

        var sampleRate: Float64 = 0
        var dataSize = UInt32(MemoryLayout<Float64>.size)
        let status = AudioObjectGetPropertyData(
            deviceId,
            &propertyAddress,
            0,
            nil,
            &dataSize,
            &sampleRate
        )

        return status == noErr ? sampleRate : 0
    }

    private func getUInt32Property(
        deviceId: AudioObjectID,
        selector: AudioObjectPropertySelector,
        scope: AudioObjectPropertyScope
    ) -> UInt32 {
        var propertyAddress = AudioObjectPropertyAddress(
            mSelector: selector,
            mScope: scope,
            mElement: kAudioObjectPropertyElementMain
        )

        guard AudioObjectHasProperty(deviceId, &propertyAddress) else { return 0 }

        var value: UInt32 = 0
        var dataSize = UInt32(MemoryLayout<UInt32>.size)
        let status = AudioObjectGetPropertyData(
            deviceId,
            &propertyAddress,
            0,
            nil,
            &dataSize,
            &value
        )

        return status == noErr ? value : 0
    }

    private func hasStreams(deviceId: AudioObjectID, scope: AudioObjectPropertyScope) -> Bool {
        var propertyAddress = AudioObjectPropertyAddress(
            mSelector: kAudioDevicePropertyStreams,
            mScope: scope,
            mElement: kAudioObjectPropertyElementMain
        )

        var dataSize: UInt32 = 0
        let status = AudioObjectGetPropertyDataSize(
            deviceId,
            &propertyAddress,
            0,
            nil,
            &dataSize
        )

        return status == noErr && dataSize > 0
    }

    private func isWiredHeadphone(deviceId: AudioObjectID) -> Bool {
        var propertyAddress = AudioObjectPropertyAddress(
            mSelector: kAudioDevicePropertyDataSource,
            mScope: kAudioDevicePropertyScopeOutput,
            mElement: kAudioObjectPropertyElementMain
        )

        guard AudioObjectHasProperty(deviceId, &propertyAddress) else { return false }

        var dataSource: UInt32 = 0
        var dataSize = UInt32(MemoryLayout<UInt32>.size)
        let status = AudioObjectGetPropertyData(
            deviceId,
            &propertyAddress,
            0,
            nil,
            &dataSize,
            &dataSource
        )

        return status == noErr && dataSource == Self.wiredHeadphoneDataSource
    }

    private func getDeviceName(id: AudioObjectID) -> String? {
        var propertyAddress = AudioObjectPropertyAddress(
            mSelector: kAudioDevicePropertyDeviceNameCFString,
            mScope: kAudioObjectPropertyScopeGlobal,
            mElement: kAudioObjectPropertyElementMain
        )

        var name: Unmanaged<CFString>?
        var dataSize = UInt32(MemoryLayout<Unmanaged<CFString>?>.size)

        let status = AudioObjectGetPropertyData(
            id,
            &propertyAddress,
            0,
            nil,
            &dataSize,
            &name
        )

        guard status == noErr, let cfName = name?.takeRetainedValue() else { return nil }
        return cfName as String
    }

    private func getDeviceUID(id: AudioObjectID) -> String? {
        var propertyAddress = AudioObjectPropertyAddress(
            mSelector: kAudioDevicePropertyDeviceUID,
            mScope: kAudioObjectPropertyScopeGlobal,
            mElement: kAudioObjectPropertyElementMain
        )

        var uid: Unmanaged<CFString>?
        var dataSize = UInt32(MemoryLayout<Unmanaged<CFString>?>.size)

        let status = AudioObjectGetPropertyData(
            id,
            &propertyAddress,
            0,
            nil,
            &dataSize,
            &uid
        )

        guard status == noErr, let cfUID = uid?.takeRetainedValue() else { return nil }
        return cfUID as String
    }

    // MARK: - Active Audio Apps (CoreAudio Process List, macOS 14.2+)

    func getActiveAudioUsage(
        defaultInputId: AudioObjectID?,
        defaultOutputId: AudioObjectID?
    ) -> ActiveAudioUsageSnapshot {
        guard #available(macOS 14.2, *) else {
            return .empty
        }

        var listAddress = AudioObjectPropertyAddress(
            mSelector: kAudioHardwarePropertyProcessObjectList,
            mScope: kAudioObjectPropertyScopeGlobal,
            mElement: kAudioObjectPropertyElementMain
        )

        guard AudioObjectHasProperty(AudioObjectID(kAudioObjectSystemObject), &listAddress) else {
            return .empty
        }

        var dataSize: UInt32 = 0
        var status = AudioObjectGetPropertyDataSize(
            AudioObjectID(kAudioObjectSystemObject),
            &listAddress,
            0,
            nil,
            &dataSize
        )
        guard status == noErr, dataSize > 0 else { return .empty }

        let count = Int(dataSize) / MemoryLayout<AudioObjectID>.size
        var processIDs = [AudioObjectID](repeating: 0, count: count)
        status = AudioObjectGetPropertyData(
            AudioObjectID(kAudioObjectSystemObject),
            &listAddress,
            0,
            nil,
            &dataSize,
            &processIDs
        )
        guard status == noErr else { return .empty }

        let selfBundleID = Bundle.main.bundleIdentifier
        var inputMap: [AudioObjectID: [String: ActiveAudioApp]] = [:]
        var outputMap: [AudioObjectID: [String: ActiveAudioApp]] = [:]
        var hasSystemVoice = false

        for processObjectID in processIDs {
            let isRunningInput = getUInt32Property(
                deviceId: processObjectID,
                selector: kAudioProcessPropertyIsRunningInput,
                scope: kAudioObjectPropertyScopeGlobal
            ) != 0
            let isRunningOutput = getUInt32Property(
                deviceId: processObjectID,
                selector: kAudioProcessPropertyIsRunningOutput,
                scope: kAudioObjectPropertyScopeGlobal
            ) != 0

            guard isRunningInput || isRunningOutput else { continue }

            let pid = getProcessPID(processObjectID)
            let bundleID = getProcessBundleID(processObjectID)

            // Ignore our own app and CoreAudio system daemon
            if let bundleID, bundleID == selfBundleID || bundleID == "com.apple.audio.coreaudiod" {
                continue
            }

            let resolvedName = resolveDisplayName(pid: pid, bundleID: bundleID)
            guard !resolvedName.isEmpty else { continue }

            let isSystemVoice = ActiveAudioApp.isSystemVoice(bundleID: bundleID, name: resolvedName)
            if isSystemVoice {
                hasSystemVoice = true
            }

            let appID = normalizedAppID(name: resolvedName, bundleID: bundleID)
            let app = ActiveAudioApp(
                id: appID,
                name: resolvedName,
                bundleID: bundleID,
                isUsingInput: isRunningInput,
                isUsingOutput: isRunningOutput,
                isSystemVoiceSession: isSystemVoice
            )

            if isRunningInput {
                var devices = getProcessDevices(processObjectID, scope: kAudioDevicePropertyScopeInput)
                if devices.isEmpty, let defaultInputId {
                    devices = [defaultInputId]
                }
                for devID in devices {
                    inputMap[devID, default: [:]][appID] = app
                }
            }

            if isRunningOutput {
                var devices = getProcessDevices(processObjectID, scope: kAudioDevicePropertyScopeOutput)
                if devices.isEmpty, let defaultOutputId {
                    devices = [defaultOutputId]
                }
                for devID in devices {
                    outputMap[devID, default: [:]][appID] = app
                }
            }
        }

        let sortedInputs = inputMap.mapValues { dict in
            dict.values.sorted { $0.name.localizedCaseInsensitiveCompare($1.name) == .orderedAscending }
        }
        let sortedOutputs = outputMap.mapValues { dict in
            dict.values.sorted { $0.name.localizedCaseInsensitiveCompare($1.name) == .orderedAscending }
        }

        return ActiveAudioUsageSnapshot(
            inputAppsByDevice: sortedInputs,
            outputAppsByDevice: sortedOutputs,
            hasSystemVoiceSession: hasSystemVoice
        )
    }

    private func getProcessPID(_ processObjectID: AudioObjectID) -> pid_t {
        var address = AudioObjectPropertyAddress(
            mSelector: kAudioProcessPropertyPID,
            mScope: kAudioObjectPropertyScopeGlobal,
            mElement: kAudioObjectPropertyElementMain
        )
        var pid: pid_t = 0
        var size = UInt32(MemoryLayout<pid_t>.size)
        let status = AudioObjectGetPropertyData(processObjectID, &address, 0, nil, &size, &pid)
        return status == noErr ? pid : 0
    }

    private func getProcessBundleID(_ processObjectID: AudioObjectID) -> String? {
        var address = AudioObjectPropertyAddress(
            mSelector: kAudioProcessPropertyBundleID,
            mScope: kAudioObjectPropertyScopeGlobal,
            mElement: kAudioObjectPropertyElementMain
        )
        guard AudioObjectHasProperty(processObjectID, &address) else { return nil }

        var bundleID: Unmanaged<CFString>?
        var size = UInt32(MemoryLayout<Unmanaged<CFString>?>.size)
        let status = AudioObjectGetPropertyData(processObjectID, &address, 0, nil, &size, &bundleID)
        guard status == noErr, let cfID = bundleID?.takeRetainedValue() else { return nil }
        let str = cfID as String
        return str.isEmpty ? nil : str
    }

    private func getProcessDevices(_ processObjectID: AudioObjectID, scope: AudioObjectPropertyScope) -> [AudioObjectID] {
        var address = AudioObjectPropertyAddress(
            mSelector: kAudioProcessPropertyDevices,
            mScope: scope,
            mElement: kAudioObjectPropertyElementMain
        )
        guard AudioObjectHasProperty(processObjectID, &address) else { return [] }

        var size: UInt32 = 0
        var status = AudioObjectGetPropertyDataSize(processObjectID, &address, 0, nil, &size)
        guard status == noErr, size > 0 else { return [] }

        let count = Int(size) / MemoryLayout<AudioObjectID>.size
        var devices = [AudioObjectID](repeating: 0, count: count)
        status = AudioObjectGetPropertyData(processObjectID, &address, 0, nil, &size, &devices)
        return status == noErr ? devices : []
    }

    private func resolveDisplayName(pid: pid_t, bundleID: String?) -> String {
        if pid > 0, let runningApp = NSRunningApplication(processIdentifier: pid) {
            // Walk up to outer .app bundle for Chrome / Electron / Zoom helper processes
            if let url = runningApp.bundleURL {
                let pathComponents = url.pathComponents
                if let outerAppComponent = pathComponents.first(where: { $0.hasSuffix(".app") }) {
                    let cleanName = String(outerAppComponent.dropLast(4))
                    if !cleanName.isEmpty {
                        return Self.cleanHelperSuffix(cleanName)
                    }
                }
            }
            if let localized = runningApp.localizedName, !localized.isEmpty {
                return Self.cleanHelperSuffix(localized)
            }
        }

        if let bundleID {
            let lower = bundleID.lowercased()
            if lower.contains("zoom") { return "Zoom" }
            if lower.contains("chrome") { return "Google Chrome" }
            if lower.contains("facetime") || lower.contains("avconferenced") { return "FaceTime" }
            if lower.contains("safari") || lower.contains("webkit") { return "Safari" }
            if lower.contains("siri") || lower.contains("assistantd") { return "Siri" }
            if let last = bundleID.split(separator: ".").last {
                return Self.cleanHelperSuffix(String(last))
            }
        }

        return ""
    }

    private func normalizedAppID(name: String, bundleID: String?) -> String {
        name.lowercased()
    }

    static func cleanHelperSuffix(_ rawName: String) -> String {
        var name = rawName.trimmingCharacters(in: .whitespacesAndNewlines)
        if let range = name.range(of: " Helper", options: .caseInsensitive) {
            name = String(name[..<range.lowerBound])
        }
        return name.trimmingCharacters(in: .whitespacesAndNewlines)
    }

    deinit {
        stopListening()
    }
}
