import SwiftUI
import CoreAudio

@main
struct AudioPriorityBarApp: App {
    @StateObject private var audioManager = AudioManager()

    var body: some Scene {
        MenuBarExtra {
            MenuBarView()
                .environmentObject(audioManager)
                .environmentObject(audioManager.volumeController)
        } label: {
            MenuBarLabel(
                audioManager: audioManager,
                volumeController: audioManager.volumeController
            )
        }
        .menuBarExtraStyle(.window)
    }
}

struct MenuBarLabel: View {
    @ObservedObject var audioManager: AudioManager
    @ObservedObject var volumeController: VolumeController

    var body: some View {
        HStack(spacing: 2) {
            if volumeController.isActiveInputMuted {
                Image(systemName: "mic.slash.fill")
            }
            if audioManager.isCustomMode {
                Image(systemName: "hand.raised.fill")
            } else if audioManager.currentMode == .headphone {
                Image(systemName: "headphones")
            }
            if volumeController.isActiveOutputMuted {
                Image(systemName: "speaker.slash.fill")
            } else {
                Image(systemName: "speaker.wave.3.fill", variableValue: Double(volumeController.volume))
            }
        }
    }
}

/// Isolated observable state for high-frequency volume and mute updates so
/// dragging the volume slider never re-renders the device list or footer.
@MainActor
final class VolumeController: ObservableObject {
    @Published var volume: Float = 0
    @Published var isVolumeControlAvailable: Bool = true
    @Published var mutedDeviceIds: Set<AudioObjectID> = []
    @Published var isActiveOutputMuted: Bool = false
    @Published var isActiveInputMuted: Bool = false

    private let deviceService: AudioDeviceService
    private var lastNonZeroVolume: Float = 0.5

    init(deviceService: AudioDeviceService) {
        self.deviceService = deviceService
    }

    func refreshVolume(for outputId: AudioObjectID?) {
        let settable = deviceService.isOutputVolumeSettable(deviceId: outputId)
        if isVolumeControlAvailable != settable {
            isVolumeControlAvailable = settable
        }
        let newVolume = settable ? deviceService.getOutputVolume(deviceId: outputId) : 0
        if newVolume > 0.01 {
            lastNonZeroVolume = newVolume
        }
        if abs(volume - newVolume) > 0.001 {
            volume = newVolume
        }
    }

    func setVolume(_ newVolume: Float, outputId: AudioObjectID?) {
        let clamped = max(0, min(1, newVolume))
        volume = clamped
        if clamped > 0.01 {
            lastNonZeroVolume = clamped
            if isActiveOutputMuted, let outputId {
                deviceService.setDeviceMuted(outputId, type: .output, muted: false)
                isActiveOutputMuted = false
                mutedDeviceIds.remove(outputId)
            }
        }
        deviceService.setOutputVolume(clamped, deviceId: outputId)
    }

    func toggleOutputMute(outputId: AudioObjectID?) {
        guard let outputId else { return }
        let targetMuted = !isActiveOutputMuted
        deviceService.setDeviceMuted(outputId, type: .output, muted: targetMuted)

        if !targetMuted && volume < 0.01 && isVolumeControlAvailable {
            let restored = max(0.15, lastNonZeroVolume)
            volume = restored
            deviceService.setOutputVolume(restored, deviceId: outputId)
        }

        isActiveOutputMuted = targetMuted
        if targetMuted {
            mutedDeviceIds.insert(outputId)
        } else {
            mutedDeviceIds.remove(outputId)
        }
    }

    func refreshMuteStatus(
        inputs: [AudioDevice],
        speakers: [AudioDevice],
        headphones: [AudioDevice],
        currentInputId: AudioObjectID?,
        currentOutputId: AudioObjectID?
    ) {
        var muted: Set<AudioObjectID> = []
        for device in inputs where device.isConnected {
            if deviceService.isDeviceMuted(device.audioObjectID, type: .input) {
                muted.insert(device.audioObjectID)
            }
        }
        for device in speakers where device.isConnected {
            if deviceService.isDeviceMuted(device.audioObjectID, type: .output) {
                muted.insert(device.audioObjectID)
            }
        }
        for device in headphones where device.isConnected {
            if deviceService.isDeviceMuted(device.audioObjectID, type: .output) {
                muted.insert(device.audioObjectID)
            }
        }

        if mutedDeviceIds != muted {
            mutedDeviceIds = muted
        }
        let outputMuted = currentOutputId.map { muted.contains($0) } ?? false
        if isActiveOutputMuted != outputMuted {
            isActiveOutputMuted = outputMuted
        }
        let inputMuted = currentInputId.map { muted.contains($0) } ?? false
        if isActiveInputMuted != inputMuted {
            isActiveInputMuted = inputMuted
        }
    }

    func isDeviceMuted(_ device: AudioDevice) -> Bool {
        mutedDeviceIds.contains(device.audioObjectID)
    }
}

@MainActor
final class AudioManager: ObservableObject {
    @Published var inputDevices: [AudioDevice] = []
    @Published var speakerDevices: [AudioDevice] = []
    @Published var headphoneDevices: [AudioDevice] = []
    @Published var hiddenInputDevices: [AudioDevice] = []
    @Published var hiddenSpeakerDevices: [AudioDevice] = []
    @Published var hiddenHeadphoneDevices: [AudioDevice] = []
    @Published var currentInputId: AudioObjectID?
    @Published var currentOutputId: AudioObjectID?
    @Published var currentMode: OutputCategory = .speaker
    @Published var isEditMode: Bool = false
    @Published var isCustomMode: Bool = false
    @Published var isBluetoothHiFiGuardEnabled: Bool = true
    @Published var yieldedToSystemControl: Bool = false
    @Published var activeOutputMetrics: OutputAudioMetrics?
    @Published var activeAudioUsage: ActiveAudioUsageSnapshot = .empty
    @Published var mutedDeviceIds: Set<AudioObjectID> = []

    let priorityManager = PriorityManager()
    let volumeController: VolumeController

    private let deviceService = AudioDeviceService()
    private var connectedDeviceUIDs: Set<String> = []
    private var previousConnectedUIDs: Set<String> = []
    private var deviceChangeDebounceTask: Task<Void, Never>?
    private var lastGuardCorrectionDate: Date?
    private static let guardConflictWindowSeconds: TimeInterval = 5.0

    var activeOutputDevices: [AudioDevice] {
        switch currentMode {
        case .speaker: return speakerDevices
        case .headphone: return headphoneDevices
        }
    }

    var activeOutputDevice: AudioDevice? {
        guard let outputId = currentOutputId else { return nil }
        return (speakerDevices + headphoneDevices + hiddenSpeakerDevices + hiddenHeadphoneDevices)
            .first { $0.isConnected && $0.audioObjectID == outputId }
    }

    var activeInputDevice: AudioDevice? {
        guard let inputId = currentInputId else { return nil }
        return (inputDevices + hiddenInputDevices)
            .first { $0.isConnected && $0.audioObjectID == inputId }
    }

    var isActiveOutputBluetooth: Bool {
        activeOutputDevice?.isBluetooth ?? false
    }

    var isActiveInputBluetooth: Bool {
        activeInputDevice?.isBluetooth ?? false
    }

    var bestNonBluetoothMic: AudioDevice? {
        let eligible = inputDevices.filter { $0.isConnected && !priorityManager.isNeverUse($0) && !$0.isBluetooth }
        if let physical = eligible.first(where: { !$0.transport.isVirtual }) {
            return physical
        }
        return eligible.first
    }

    init() {
        self.volumeController = VolumeController(deviceService: deviceService)
        currentMode = priorityManager.currentMode
        isCustomMode = priorityManager.isCustomMode
        isBluetoothHiFiGuardEnabled = priorityManager.bluetoothHiFiGuard

        refreshDevices()
        previousConnectedUIDs = connectedDeviceUIDs
        refreshVolumeAndMute()
        refreshOutputMetrics()
        refreshActiveAudioUsage()
        setupListeners()

        if !isCustomMode {
            applyHighestPriorityOutput()
            applyHighestPriorityInput()
        }
    }

    deinit {
        deviceChangeDebounceTask?.cancel()
    }

    // MARK: - Device Refresh & Priority Application

    func refreshDevices() {
        let allConnectedDevices = deviceService.getDevices()
        connectedDeviceUIDs = Set(allConnectedDevices.map { $0.uid })
        priorityManager.rememberDevices(allConnectedDevices)

        let connectedInputs = allConnectedDevices.filter { $0.type == .input }
        let connectedOutputs = allConnectedDevices.filter { $0.type == .output }

        if isEditMode {
            let knownDevices = priorityManager.getKnownDevices()
            var allInputs = connectedInputs
            var allOutputs = connectedOutputs
            for stored in knownDevices where !connectedDeviceUIDs.contains(stored.uid) {
                if stored.isInput {
                    allInputs.append(.disconnected(uid: stored.uid, name: stored.name, type: .input))
                } else {
                    allOutputs.append(.disconnected(uid: stored.uid, name: stored.name, type: .output))
                }
            }
            inputDevices = priorityManager.sortByPriority(allInputs, type: .input)
            hiddenInputDevices = []

            let speakers = allOutputs.filter { priorityManager.getCategory(for: $0) == .speaker }
            let headphones = allOutputs.filter { priorityManager.getCategory(for: $0) == .headphone }
            speakerDevices = priorityManager.sortByPriority(speakers, category: .speaker)
            headphoneDevices = priorityManager.sortByPriority(headphones, category: .headphone)
            hiddenSpeakerDevices = []
            hiddenHeadphoneDevices = []
        } else {
            let visibleInputs = connectedInputs.filter { !priorityManager.isHidden($0) && !priorityManager.isNeverUse($0) }
            let regularHiddenInputs = connectedInputs.filter { priorityManager.isHidden($0) && !priorityManager.isNeverUse($0) }
            let neverUseInputs = connectedInputs.filter { priorityManager.isNeverUse($0) }
            inputDevices = priorityManager.sortByPriority(visibleInputs, type: .input)
            hiddenInputDevices = regularHiddenInputs + neverUseInputs

            let speakers = connectedOutputs.filter { priorityManager.getCategory(for: $0) == .speaker }
            let headphones = connectedOutputs.filter { priorityManager.getCategory(for: $0) == .headphone }

            let visibleSpeakers = speakers.filter { !priorityManager.isHidden($0, inCategory: .speaker) && !priorityManager.isNeverUse($0) }
            let visibleHeadphones = headphones.filter { !priorityManager.isHidden($0, inCategory: .headphone) && !priorityManager.isNeverUse($0) }
            let regularHiddenSpeakers = speakers.filter { priorityManager.isHidden($0, inCategory: .speaker) && !priorityManager.isNeverUse($0) }
            let neverUseSpeakers = speakers.filter { priorityManager.isNeverUse($0) }
            let regularHiddenHeadphones = headphones.filter { priorityManager.isHidden($0, inCategory: .headphone) && !priorityManager.isNeverUse($0) }
            let neverUseHeadphones = headphones.filter { priorityManager.isNeverUse($0) }

            speakerDevices = priorityManager.sortByPriority(visibleSpeakers, category: .speaker)
            headphoneDevices = priorityManager.sortByPriority(visibleHeadphones, category: .headphone)
            hiddenSpeakerDevices = regularHiddenSpeakers + neverUseSpeakers
            hiddenHeadphoneDevices = regularHiddenHeadphones + neverUseHeadphones
        }

        currentInputId = deviceService.getCurrentDefaultDevice(type: .input)
        currentOutputId = deviceService.getCurrentDefaultDevice(type: .output)
        refreshOutputMetrics()
    }

    func refreshOutputMetrics() {
        guard let outputId = currentOutputId else {
            activeOutputMetrics = nil
            return
        }
        let transport = activeOutputDevice?.transport ?? deviceService.getTransportKind(deviceId: outputId)
        let metrics = deviceService.getOutputMetrics(deviceId: outputId, transport: transport)
        if activeOutputMetrics != metrics {
            activeOutputMetrics = metrics
        }
    }

    func refreshActiveAudioUsage() {
        let usage = deviceService.getActiveAudioUsage(
            defaultInputId: currentInputId,
            defaultOutputId: currentOutputId
        )
        if activeAudioUsage != usage {
            activeAudioUsage = usage
        }
    }

    func activeApps(for device: AudioDevice) -> [ActiveAudioApp] {
        guard device.isConnected else { return [] }
        switch device.type {
        case .input:
            return activeAudioUsage.inputAppsByDevice[device.audioObjectID] ?? []
        case .output:
            return activeAudioUsage.outputAppsByDevice[device.audioObjectID] ?? []
        }
    }

    func setBluetoothHiFiGuard(_ enabled: Bool) {
        isBluetoothHiFiGuardEnabled = enabled
        priorityManager.bluetoothHiFiGuard = enabled
        yieldedToSystemControl = false
        lastGuardCorrectionDate = nil
        if enabled && isActiveOutputBluetooth {
            applyHighestPriorityInput()
        }
    }

    /// Forces AirPods / Bluetooth output out of HFP by routing input to the best non-Bluetooth mic.
    func enforceBestMicForBluetooth() {
        if !isBluetoothHiFiGuardEnabled {
            isBluetoothHiFiGuardEnabled = true
            priorityManager.bluetoothHiFiGuard = true
        }
        yieldedToSystemControl = false
        lastGuardCorrectionDate = nil
        if let bestMic = bestNonBluetoothMic {
            applyInputDevice(bestMic)
        }
    }

    /// Returns true when the guard should yield to macOS / user instead of fighting in a switch loop.
    func shouldYieldBluetoothGuard(
        hasSystemVoiceSession: Bool,
        lastCorrectionDate: Date?,
        now: Date = Date()
    ) -> Bool {
        if hasSystemVoiceSession || yieldedToSystemControl {
            return true
        }
        if let lastCorrectionDate, now.timeIntervalSince(lastCorrectionDate) < Self.guardConflictWindowSeconds {
            return true
        }
        return false
    }

    func refreshVolumeAndMute() {
        volumeController.refreshVolume(for: currentOutputId)
        volumeController.refreshMuteStatus(
            inputs: inputDevices,
            speakers: speakerDevices,
            headphones: headphoneDevices,
            currentInputId: currentInputId,
            currentOutputId: currentOutputId
        )
        if mutedDeviceIds != volumeController.mutedDeviceIds {
            mutedDeviceIds = volumeController.mutedDeviceIds
        }
    }

    func isDeviceMuted(_ device: AudioDevice) -> Bool {
        mutedDeviceIds.contains(device.audioObjectID)
    }

    func toggleEditMode() {
        isEditMode.toggle()
        refreshDevices()
    }

    func setMode(_ mode: OutputCategory) {
        currentMode = mode
        priorityManager.currentMode = mode
        yieldedToSystemControl = false
        lastGuardCorrectionDate = nil
        if !isCustomMode {
            applyHighestPriorityOutput()
            applyHighestPriorityInput()
        }
    }

    func setCustomMode(_ enabled: Bool) {
        isCustomMode = enabled
        priorityManager.isCustomMode = enabled
        yieldedToSystemControl = false
        lastGuardCorrectionDate = nil
        if !enabled {
            applyHighestPriorityOutput()
            applyHighestPriorityInput()
        }
    }

    func setCategory(_ category: OutputCategory, for device: AudioDevice) {
        priorityManager.setCategory(category, for: device)
        refreshDevices()
        if !isCustomMode {
            applyHighestPriorityOutput()
        }
    }

    func hideDevice(_ device: AudioDevice, category: OutputCategory? = nil) {
        if device.type == .input {
            priorityManager.hideDevice(device)
        } else if let cat = category {
            priorityManager.hideDevice(device, inCategory: cat)
        } else {
            priorityManager.hideDevice(device)
        }
        refreshDevices()
        if !isCustomMode {
            if device.type == .input {
                applyHighestPriorityInput()
            } else {
                applyHighestPriorityOutput()
            }
        }
    }

    func hideDeviceEntirely(_ device: AudioDevice) {
        priorityManager.hideDevice(device, inCategory: .speaker)
        priorityManager.hideDevice(device, inCategory: .headphone)
        refreshDevices()
        if !isCustomMode {
            applyHighestPriorityOutput()
        }
    }

    func unhideDevice(_ device: AudioDevice, category: OutputCategory? = nil) {
        if device.type == .input {
            priorityManager.unhideDevice(device)
        } else if let cat = category {
            priorityManager.unhideDevice(device, fromCategory: cat)
        } else {
            priorityManager.unhideDevice(device)
        }
        refreshDevices()
    }

    func isDeviceIgnored(_ device: AudioDevice, inCategory category: OutputCategory? = nil) -> Bool {
        if device.type == .input {
            return priorityManager.isHidden(device)
        } else if let cat = category {
            return priorityManager.isHidden(device, inCategory: cat)
        } else {
            return priorityManager.isHidden(device)
        }
    }

    func isNeverUse(_ device: AudioDevice) -> Bool {
        priorityManager.isNeverUse(device)
    }

    func setNeverUse(_ device: AudioDevice, neverUse: Bool) {
        priorityManager.setNeverUse(device, neverUse: neverUse)
        refreshDevices()
        if !isCustomMode {
            if device.type == .input {
                applyHighestPriorityInput()
            } else {
                applyHighestPriorityOutput()
            }
        }
    }

    func moveInputDevice(from source: IndexSet, to destination: Int) {
        inputDevices.move(fromOffsets: source, toOffset: destination)
        priorityManager.savePriorities(inputDevices, type: .input)
        if let topInput = inputDevices.first, topInput.isConnected {
            applyInputDevice(topInput)
        }
    }

    func moveSpeakerDevice(from source: IndexSet, to destination: Int) {
        speakerDevices.move(fromOffsets: source, toOffset: destination)
        priorityManager.savePriorities(speakerDevices, category: .speaker)
        if currentMode == .speaker, let topSpeaker = speakerDevices.first, topSpeaker.isConnected {
            applyOutputDevice(topSpeaker)
        }
    }

    func moveHeadphoneDevice(from source: IndexSet, to destination: Int) {
        headphoneDevices.move(fromOffsets: source, toOffset: destination)
        priorityManager.savePriorities(headphoneDevices, category: .headphone)
        if currentMode == .headphone, let topHeadphone = headphoneDevices.first, topHeadphone.isConnected {
            applyOutputDevice(topHeadphone)
        }
    }

    func setInputDevice(_ device: AudioDevice) {
        applyInputDevice(device)
    }

    func setOutputDevice(_ device: AudioDevice) {
        applyOutputDevice(device)
    }

    private func applyInputDevice(_ device: AudioDevice) {
        guard device.audioObjectID != currentInputId else { return }
        deviceService.setDefaultDevice(device.audioObjectID, type: .input)
        currentInputId = device.audioObjectID
    }

    private func applyOutputDevice(_ device: AudioDevice) {
        guard device.audioObjectID != currentOutputId else { return }
        deviceService.setDefaultDevice(device.audioObjectID, type: .output)
        currentOutputId = device.audioObjectID
        refreshVolumeAndMute()
        refreshOutputMetrics()
        if !isCustomMode && isBluetoothHiFiGuardEnabled && device.isBluetooth {
            applyHighestPriorityInput()
        }
    }

    private func applyHighestPriorityInput() {
        if isBluetoothHiFiGuardEnabled && isActiveOutputBluetooth,
           let bestNonBTMic = bestNonBluetoothMic {
            applyInputDevice(bestNonBTMic)
            return
        }
        if let first = inputDevices.first(where: { $0.isConnected && !priorityManager.isNeverUse($0) }) {
            applyInputDevice(first)
        }
    }

    private func applyHighestPriorityOutput() {
        if let first = activeOutputDevices.first(where: { $0.isConnected && !priorityManager.isNeverUse($0) }) {
            applyOutputDevice(first)
        }
        refreshVolumeAndMute()
    }

    // MARK: - CoreAudio Event Handling

    private func setupListeners() {
        deviceService.onDeviceListChanged = { [weak self] in
            Task { @MainActor in
                self?.scheduleDeviceListRefresh()
            }
        }
        deviceService.onDefaultDeviceChanged = { [weak self] in
            Task { @MainActor in
                self?.handleDefaultDeviceChange()
            }
        }
        deviceService.onMuteOrVolumeChanged = { [weak self] in
            Task { @MainActor in
                self?.refreshVolumeAndMute()
            }
        }
        deviceService.onSampleRateChanged = { [weak self] in
            Task { @MainActor in
                self?.refreshOutputMetrics()
            }
        }
        deviceService.startListening()
    }

    /// Coalesces rapid CoreAudio hardware notification bursts (e.g. USB-C docks or Bluetooth connects).
    private func scheduleDeviceListRefresh() {
        deviceChangeDebounceTask?.cancel()
        deviceChangeDebounceTask = Task { [weak self] in
            try? await Task.sleep(for: .milliseconds(60))
            guard !Task.isCancelled else { return }
            self?.handleDeviceListChange()
        }
    }

    private func handleDefaultDeviceChange() {
        let newInput = deviceService.getCurrentDefaultDevice(type: .input)
        let newOutput = deviceService.getCurrentDefaultDevice(type: .output)
        if currentInputId != newInput {
            currentInputId = newInput
        }
        if currentOutputId != newOutput {
            currentOutputId = newOutput
        }
        refreshVolumeAndMute()
        refreshOutputMetrics()
        refreshActiveAudioUsage()

        // Defend against call apps hijacking input to a Bluetooth mic while AirPods/BT output is active,
        // without fighting macOS system calls (FaceTime/Siri) or explicit user overrides in Control Center.
        if !isCustomMode && isBluetoothHiFiGuardEnabled && isActiveOutputBluetooth {
            if let inputId = currentInputId,
               deviceService.getTransportKind(deviceId: inputId).isBluetooth,
               let bestMic = bestNonBluetoothMic,
               bestMic.audioObjectID != inputId {
                if shouldYieldBluetoothGuard(
                    hasSystemVoiceSession: activeAudioUsage.hasSystemVoiceSession,
                    lastCorrectionDate: lastGuardCorrectionDate
                ) {
                    yieldedToSystemControl = true
                } else {
                    lastGuardCorrectionDate = Date()
                    applyInputDevice(bestMic)
                }
            }
        }
    }

    private func handleDeviceListChange() {
        let oldConnectedUIDs = previousConnectedUIDs
        refreshDevices()

        let newlyConnectedUIDs = connectedDeviceUIDs.subtracting(oldConnectedUIDs)
        previousConnectedUIDs = connectedDeviceUIDs
        refreshActiveAudioUsage()

        // Reset yield state when hardware topology changes (e.g. headphones reconnected).
        if !newlyConnectedUIDs.isEmpty {
            yieldedToSystemControl = false
            lastGuardCorrectionDate = nil
        }

        if !isCustomMode && !activeAudioUsage.hasSystemVoiceSession {
            autoSwitchModeIfNeeded(newlyConnectedUIDs: newlyConnectedUIDs)
            applyHighestPriorityOutput()
            applyHighestPriorityInput()
        } else {
            refreshVolumeAndMute()
            refreshOutputMetrics()
        }
    }

    private func autoSwitchModeIfNeeded(newlyConnectedUIDs: Set<String>) {
        let connectedHeadphones = headphoneDevices.filter { $0.isConnected }
        let hasConnectedHeadphones = !connectedHeadphones.isEmpty
        let hasConnectedSpeakers = speakerDevices.contains { $0.isConnected }

        let newHeadphoneConnected = connectedHeadphones.contains { newlyConnectedUIDs.contains($0.uid) }

        if newHeadphoneConnected && currentMode != .headphone {
            currentMode = .headphone
            priorityManager.currentMode = .headphone
        } else if !hasConnectedHeadphones && hasConnectedSpeakers && currentMode == .headphone {
            currentMode = .speaker
            priorityManager.currentMode = .speaker
        }
    }
}
