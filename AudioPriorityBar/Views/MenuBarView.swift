import SwiftUI
import CoreAudio
import AppKit

struct MenuBarView: View {
    @EnvironmentObject var audioManager: AudioManager

    var body: some View {
        VStack(spacing: 0) {
            // Header with mode toggle, volume, and Bluetooth Hi-Fi guard
            VStack(spacing: 12) {
                ModeToggleView()
                VolumeSliderView()
                if audioManager.isActiveOutputBluetooth || audioManager.headphoneDevices.contains(where: { $0.isConnected && $0.isBluetooth }) {
                    BluetoothHiFiBannerView()
                        .transition(.opacity.combined(with: .move(edge: .top)))
                }
            }
            .padding(.horizontal, 16)
            .padding(.vertical, 14)
            .headerSurfaceBackground()
            .animation(.smooth(duration: 0.2), value: audioManager.isActiveOutputBluetooth)

            #if compiler(>=6.2)
            if #unavailable(macOS 26.0) {
                Divider()
                    .padding(.horizontal, 12)
            }
            #else
            Divider()
                .padding(.horizontal, 12)
            #endif

            ScrollView {
                VStack(spacing: 18) {
                    // Speakers (show in speaker mode or custom mode)
                    if audioManager.currentMode == .speaker || audioManager.isCustomMode {
                        DeviceSectionView(
                            title: "Speakers",
                            icon: "speaker.wave.2.fill",
                            devices: audioManager.speakerDevices,
                            currentDeviceId: audioManager.currentOutputId,
                            onMove: audioManager.moveSpeakerDevice,
                            onSelect: { device in
                                if !audioManager.isCustomMode {
                                    audioManager.setMode(.speaker)
                                }
                                audioManager.setOutputDevice(device)
                            },
                            onHide: { audioManager.hideDevice($0, category: .speaker) },
                            onUnhide: { audioManager.unhideDevice($0, category: .speaker) },
                            category: .speaker,
                            showCategoryPicker: true,
                            isActiveCategory: audioManager.currentMode == .speaker || audioManager.isCustomMode
                        )
                    }

                    // Headphones (show in headphone mode or custom mode)
                    if audioManager.currentMode == .headphone || audioManager.isCustomMode {
                        DeviceSectionView(
                            title: "Headphones",
                            icon: "headphones",
                            devices: audioManager.headphoneDevices,
                            currentDeviceId: audioManager.currentOutputId,
                            onMove: audioManager.moveHeadphoneDevice,
                            onSelect: { device in
                                if !audioManager.isCustomMode {
                                    audioManager.setMode(.headphone)
                                }
                                audioManager.setOutputDevice(device)
                            },
                            onHide: { audioManager.hideDevice($0, category: .headphone) },
                            onUnhide: { audioManager.unhideDevice($0, category: .headphone) },
                            category: .headphone,
                            showCategoryPicker: true,
                            isActiveCategory: audioManager.currentMode == .headphone || audioManager.isCustomMode
                        )
                    }

                    // Microphones (always shown, at the bottom)
                    DeviceSectionView(
                        title: "Microphones",
                        icon: "mic.fill",
                        devices: audioManager.inputDevices,
                        currentDeviceId: audioManager.currentInputId,
                        onMove: audioManager.moveInputDevice,
                        onSelect: audioManager.setInputDevice,
                        onHide: { audioManager.hideDevice($0, category: nil) },
                        onUnhide: { audioManager.unhideDevice($0, category: nil) },
                        category: nil,
                        showCategoryPicker: false
                    )
                }
                .padding(.horizontal, 16)
                .padding(.vertical, 12)
            }
            .frame(maxHeight: 420)
            .softScrollEdges()

            #if compiler(>=6.2)
            if #unavailable(macOS 26.0) {
                Divider()
                    .padding(.horizontal, 12)
            }
            #else
            Divider()
                .padding(.horizontal, 12)
            #endif

            // Footer
            FooterControlsView()
                .padding(.horizontal, 16)
                .padding(.vertical, 12)
                .animation(.smooth(duration: 0.2), value: audioManager.isEditMode)
        }
        .frame(width: 340)
        .task {
            // Poll active audio apps only while the popover is visible (cancels automatically on close).
            while !Task.isCancelled {
                audioManager.refreshActiveAudioUsage()
                try? await Task.sleep(for: .seconds(2))
            }
        }
    }
}

struct FooterControlsView: View {
    @EnvironmentObject var audioManager: AudioManager

    var body: some View {
        #if compiler(>=6.2)
        if #available(macOS 26.0, *) {
            GlassEffectContainer(spacing: 8) {
                footerContent
            }
        } else {
            footerContent
        }
        #else
        footerContent
        #endif
    }

    private var footerContent: some View {
        HStack(spacing: 8) {
            // Hidden devices toggle (only in normal mode)
            if !audioManager.isEditMode {
                HiddenDevicesToggleView()
                    .transition(.opacity.combined(with: .scale(scale: 0.9)))
            }

            Spacer(minLength: 4)

            // Launch at login toggle
            LaunchAtLoginToggle()

            // Edit mode toggle
            Button {
                withAnimation(.smooth(duration: 0.2)) {
                    audioManager.toggleEditMode()
                }
            } label: {
                HStack(spacing: 4) {
                    Image(systemName: audioManager.isEditMode ? "checkmark" : "pencil")
                        .font(.system(size: 11, weight: .semibold))
                    Text(audioManager.isEditMode ? "Done" : "Edit")
                        .font(.system(size: 12, weight: .medium))
                }
                .foregroundStyle(editButtonForeground)
                .footerPillChrome(
                    isEmphasized: audioManager.isEditMode,
                    tint: .accentColor.opacity(0.85)
                )
            }
            .buttonStyle(.plain)
            .animation(.smooth(duration: 0.2), value: audioManager.isEditMode)

            // Quit button
            Button {
                NSApplication.shared.terminate(nil)
            } label: {
                Image(systemName: "xmark")
                    .font(.system(size: 11, weight: .semibold))
                    .foregroundStyle(.secondary)
                    .footerCircleChrome()
            }
            .buttonStyle(.plain)
            .help("Quit")
        }
    }

    private var editButtonForeground: Color {
        #if compiler(>=6.2)
        if #available(macOS 26.0, *) {
            return audioManager.isEditMode ? .white : .primary
        }
        #endif
        return audioManager.isEditMode ? .accentColor : .secondary
    }
}

struct ModeToggleView: View {
    @EnvironmentObject var audioManager: AudioManager
    @Namespace private var modeNamespace

    var body: some View {
        #if compiler(>=6.2)
        if #available(macOS 26.0, *) {
            GlassEffectContainer(spacing: 6) {
                HStack(spacing: 6) {
                    ForEach(OutputCategory.allCases, id: \.self) { mode in
                        let isSelected = audioManager.currentMode == mode && !audioManager.isCustomMode
                        Button {
                            withAnimation(.smooth(duration: 0.22)) {
                                if audioManager.isCustomMode {
                                    audioManager.setCustomMode(false)
                                }
                                audioManager.setMode(mode)
                            }
                        } label: {
                            HStack(spacing: 5) {
                                Image(systemName: mode.icon)
                                    .font(.system(size: 11, weight: .semibold))
                                Text(mode.label)
                                    .font(.system(size: 12, weight: .medium))
                                    .lineLimit(1)
                                    .fixedSize(horizontal: true, vertical: false)
                            }
                            .foregroundStyle(isSelected ? .white : .primary)
                            .padding(.horizontal, 12)
                            .padding(.vertical, 8)
                            .frame(maxWidth: .infinity)
                            .contentShape(Capsule())
                            .glassEffect(
                                isSelected
                                    ? .regular.tint(.accentColor.opacity(0.85)).interactive()
                                    : .regular.interactive(),
                                in: .capsule
                            )
                            .glassEffectID(isSelected ? "selected-mode" : "mode-\(mode.rawValue)", in: modeNamespace)
                        }
                        .buttonStyle(.plain)
                    }

                    // Custom mode toggle
                    Button {
                        withAnimation(.smooth(duration: 0.22)) {
                            audioManager.setCustomMode(!audioManager.isCustomMode)
                        }
                    } label: {
                        Image(systemName: "hand.raised.fill")
                            .font(.system(size: 12, weight: .semibold))
                            .foregroundStyle(audioManager.isCustomMode ? .white : .primary)
                            .padding(.horizontal, 12)
                            .padding(.vertical, 8)
                            .contentShape(Capsule())
                            .glassEffect(
                                audioManager.isCustomMode
                                    ? .regular.tint(.orange.opacity(0.85)).interactive()
                                    : .regular.interactive(),
                                in: .capsule
                            )
                            .glassEffectID(audioManager.isCustomMode ? "selected-mode" : "mode-custom", in: modeNamespace)
                    }
                    .buttonStyle(.plain)
                    .help("Manual mode - disable auto-switching")
                }
            }
            .animation(.smooth(duration: 0.22), value: audioManager.currentMode)
            .animation(.smooth(duration: 0.22), value: audioManager.isCustomMode)
        } else {
            legacyModeToggle
        }
        #else
        legacyModeToggle
        #endif
    }

    private var legacyModeToggle: some View {
        HStack(spacing: 4) {
            ForEach(OutputCategory.allCases, id: \.self) { mode in
                let isSelected = audioManager.currentMode == mode && !audioManager.isCustomMode
                Button {
                    withAnimation(.easeInOut(duration: 0.2)) {
                        if audioManager.isCustomMode {
                            audioManager.setCustomMode(false)
                        }
                        audioManager.setMode(mode)
                    }
                } label: {
                    HStack(spacing: 5) {
                        Image(systemName: mode.icon)
                            .font(.system(size: 11))
                        Text(mode.label)
                            .font(.system(size: 12, weight: .medium))
                            .lineLimit(1)
                            .fixedSize(horizontal: true, vertical: false)
                    }
                    .padding(.horizontal, 12)
                    .padding(.vertical, 8)
                    .frame(maxWidth: .infinity)
                    .contentShape(Rectangle())
                    .background(
                        RoundedRectangle(cornerRadius: 10)
                            .fill(isSelected ? Color.accentColor : Color.clear)
                    )
                    .foregroundColor(isSelected ? .white : .secondary)
                }
                .buttonStyle(.plain)
            }

            // Custom mode toggle
            Button {
                withAnimation(.easeInOut(duration: 0.2)) {
                    audioManager.setCustomMode(!audioManager.isCustomMode)
                }
            } label: {
                Image(systemName: "hand.raised.fill")
                    .font(.system(size: 12))
                    .padding(.horizontal, 12)
                    .padding(.vertical, 8)
                    .contentShape(Rectangle())
                    .background(
                        RoundedRectangle(cornerRadius: 10)
                            .fill(audioManager.isCustomMode ? Color.orange : Color.clear)
                    )
                    .foregroundColor(audioManager.isCustomMode ? .white : .secondary)
            }
            .buttonStyle(.plain)
            .help("Manual mode - disable auto-switching")
        }
        .padding(4)
        .background(
            RoundedRectangle(cornerRadius: 12)
                .fill(Color.primary.opacity(0.05))
        )
        .animation(.easeInOut(duration: 0.2), value: audioManager.currentMode)
        .animation(.easeInOut(duration: 0.2), value: audioManager.isCustomMode)
    }
}

struct VolumeSliderView: View {
    @EnvironmentObject var audioManager: AudioManager
    @EnvironmentObject var volumeController: VolumeController

    var volumeIcon: String {
        if volumeController.isActiveOutputMuted {
            return "speaker.slash.fill"
        }
        if audioManager.currentMode == .headphone {
            return "headphones"
        } else {
            if volumeController.volume <= 0 {
                return "speaker.fill"
            } else if volumeController.volume < 0.33 {
                return "speaker.wave.1.fill"
            } else if volumeController.volume < 0.66 {
                return "speaker.wave.2.fill"
            } else {
                return "speaker.wave.3.fill"
            }
        }
    }

    var body: some View {
        HStack(spacing: 10) {
            Button {
                volumeController.toggleOutputMute(outputId: audioManager.currentOutputId)
            } label: {
                Image(systemName: volumeIcon)
                    .font(.system(size: 13))
                    .foregroundStyle(volumeController.isActiveOutputMuted ? Color.red : Color.accentColor)
                    .frame(width: 22, height: 22)
                    .contentShape(Rectangle())
            }
            .buttonStyle(.plain)
            .help(volumeController.isActiveOutputMuted ? "Unmute output" : "Mute output")
            .animation(.easeInOut(duration: 0.15), value: volumeIcon)

            Slider(
                value: Binding(
                    get: { Double(volumeController.volume) },
                    set: { volumeController.setVolume(Float($0), outputId: audioManager.currentOutputId) }
                ),
                in: 0...1
            )
            .controlSize(.small)
            .disabled(!volumeController.isVolumeControlAvailable)

            Text(volumeController.isVolumeControlAvailable ? "\(Int(volumeController.volume * 100))%" : "—")
                .font(.system(size: 11, design: .monospaced))
                .foregroundStyle(.secondary)
                .frame(width: 36, alignment: .trailing)
        }
        .opacity(volumeController.isVolumeControlAvailable ? 1.0 : 0.6)
        .onScrollWheel { delta in
            guard volumeController.isVolumeControlAvailable else { return }
            let newVolume = volumeController.volume + Float(delta * 0.02)
            volumeController.setVolume(newVolume, outputId: audioManager.currentOutputId)
        }
    }
}

// Scroll wheel modifier
struct ScrollWheelModifier: ViewModifier {
    let onScroll: (CGFloat) -> Void

    func body(content: Content) -> some View {
        content.background(
            ScrollWheelReceiver(onScroll: onScroll)
        )
    }
}

struct ScrollWheelReceiver: NSViewRepresentable {
    let onScroll: (CGFloat) -> Void

    func makeNSView(context: Context) -> ScrollWheelNSView {
        let view = ScrollWheelNSView()
        view.onScroll = onScroll
        return view
    }

    func updateNSView(_ nsView: ScrollWheelNSView, context: Context) {
        nsView.onScroll = onScroll
    }
}

class ScrollWheelNSView: NSView {
    var onScroll: ((CGFloat) -> Void)?

    override func scrollWheel(with event: NSEvent) {
        onScroll?(event.deltaY)
    }
}

extension View {
    func onScrollWheel(_ action: @escaping (CGFloat) -> Void) -> some View {
        modifier(ScrollWheelModifier(onScroll: action))
    }
}

struct DeviceSectionView: View {
    let title: String
    let icon: String
    let devices: [AudioDevice]
    let currentDeviceId: AudioObjectID?
    let onMove: (IndexSet, Int) -> Void
    let onSelect: (AudioDevice) -> Void
    var onHide: ((AudioDevice) -> Void)?
    var onUnhide: ((AudioDevice) -> Void)?
    var category: OutputCategory?
    var showCategoryPicker: Bool = false
    var isActiveCategory: Bool = true

    var body: some View {
        VStack(alignment: .leading, spacing: 10) {
            HStack(spacing: 6) {
                Image(systemName: icon)
                    .font(.system(size: 11))
                    .foregroundColor(isActiveCategory ? .accentColor : .secondary)
                Text(title)
                    .font(.system(size: 11, weight: .semibold))
                    .foregroundColor(.secondary)
                    .textCase(.uppercase)
                    .tracking(0.5)
            }

            if devices.isEmpty {
                Text("No devices")
                    .font(.system(size: 13))
                    .foregroundColor(.secondary.opacity(0.7))
                    .italic()
                    .padding(.vertical, 10)
                    .frame(maxWidth: .infinity, alignment: .leading)
            } else {
                DeviceListView(
                    devices: devices,
                    currentDeviceId: currentDeviceId,
                    onMove: onMove,
                    onSelect: onSelect,
                    showCategoryPicker: showCategoryPicker,
                    onHide: onHide,
                    onUnhide: onUnhide,
                    category: category
                )
            }
        }
    }
}

struct HiddenDevicesToggleView: View {
    @EnvironmentObject var audioManager: AudioManager
    @State private var isExpanded = false

    var allHiddenDevices: [AudioDevice] {
        audioManager.hiddenInputDevices +
        audioManager.hiddenSpeakerDevices +
        audioManager.hiddenHeadphoneDevices
    }

    var body: some View {
        if allHiddenDevices.isEmpty {
            Text("")
                .frame(height: 1)
        } else {
            Button {
                withAnimation(.easeInOut(duration: 0.15)) {
                    isExpanded.toggle()
                }
            } label: {
                HStack(spacing: 5) {
                    Image(systemName: "chevron.right")
                        .font(.system(size: 9, weight: .semibold))
                        .rotationEffect(.degrees(isExpanded ? 90 : 0))
                    Image(systemName: "eye.slash")
                        .font(.system(size: 11))
                    Text("\(allHiddenDevices.count) ignored")
                        .font(.system(size: 12, weight: .medium))
                }
                .foregroundStyle(.secondary)
                .footerPillChrome(isEmphasized: false)
            }
            .buttonStyle(.plain)
            .popover(isPresented: $isExpanded, arrowEdge: .bottom) {
                VStack(alignment: .leading, spacing: 4) {
                    ForEach(allHiddenDevices) { device in
                        HiddenDeviceRow(device: device)
                    }
                }
                .padding(12)
                .frame(minWidth: 220)
            }
        }
    }
}

struct HiddenDeviceRow: View {
    @EnvironmentObject var audioManager: AudioManager
    let device: AudioDevice
    @State private var isHovering = false

    var deviceIcon: String {
        if device.type == .input {
            return "mic.fill"
        } else {
            let category = audioManager.priorityManager.getCategory(for: device)
            return category == .headphone ? "headphones" : "speaker.wave.2.fill"
        }
    }

    var body: some View {
        HStack(spacing: 10) {
            Image(systemName: deviceIcon)
                .font(.system(size: 11))
                .foregroundColor(.secondary)
                .frame(width: 18)

            Text(device.name)
                .font(.system(size: 13))
                .foregroundColor(.secondary)
                .lineLimit(1)
                .truncationMode(.tail)

            Spacer()

            if isHovering {
                Button {
                    audioManager.unhideDevice(device)
                } label: {
                    Image(systemName: "eye")
                        .font(.system(size: 13))
                        .foregroundColor(.secondary)
                }
                .buttonStyle(.plain)
                .help("Stop ignoring")
                .transition(.opacity.combined(with: .scale(scale: 0.8)))
            }
        }
        .padding(.horizontal, 10)
        .padding(.vertical, 8)
        .background(
            RoundedRectangle(cornerRadius: 10)
                .fill(isHovering ? Color.primary.opacity(0.06) : Color.clear)
        )
        .animation(.easeInOut(duration: 0.15), value: isHovering)
        .onHover { hovering in
            withAnimation(.easeInOut(duration: 0.15)) {
                isHovering = hovering
            }
        }
    }
}

struct LaunchAtLoginToggle: View {
    @ObservedObject private var launchManager = LaunchAtLoginManager.shared
    
    var body: some View {
        Button {
            withAnimation(.easeInOut(duration: 0.15)) {
                launchManager.isEnabled.toggle()
            }
        } label: {
            HStack(spacing: 4) {
                Image(systemName: launchManager.isEnabled ? "power.circle.fill" : "power.circle")
                    .font(.system(size: 11, weight: .semibold))
                Text("Login")
                    .font(.system(size: 11, weight: .medium))
            }
            .foregroundStyle(launchManager.isEnabled ? Color.accentColor : .secondary)
            .footerPillChrome(
                isEmphasized: launchManager.isEnabled,
                tint: .accentColor.opacity(0.22)
            )
        }
        .buttonStyle(.plain)
        .help(launchManager.isEnabled ? "Disable launch at login" : "Enable launch at login")
    }
}

// MARK: - Bluetooth Hi-Fi & Best Mic Guard Banner

struct BluetoothHiFiBannerView: View {
    @EnvironmentObject var audioManager: AudioManager

    private var isWarning: Bool {
        audioManager.activeOutputMetrics?.isHFPDegraded == true ||
        (audioManager.isActiveOutputBluetooth && audioManager.isActiveInputBluetooth)
    }

    private var titleText: String {
        if let metrics = audioManager.activeOutputMetrics, metrics.isBluetooth {
            if metrics.isHFPDegraded {
                return "HFP Call Mode · \(metrics.sampleRateLabel)"
            }
            return "BT Hi-Fi · \(metrics.sampleRateLabel) · \(metrics.latencyLabel)"
        }
        return "Bluetooth Hi-Fi Guard"
    }

    private var subtitleText: String {
        if audioManager.activeAudioUsage.hasSystemVoiceSession {
            return "macOS call active — respecting system routing"
        }
        if audioManager.yieldedToSystemControl {
            return "Yielded to macOS (click Fix to switch back)"
        }
        if audioManager.isActiveOutputBluetooth && audioManager.isActiveInputBluetooth {
            return "Bluetooth mic active (adds latency)"
        }
        if audioManager.isBluetoothHiFiGuardEnabled {
            if let mic = audioManager.bestNonBluetoothMic {
                return "Best mic: \(mic.name)"
            }
            return "No non-Bluetooth mic available"
        }
        return "Bluetooth mic allowed"
    }

    var body: some View {
        let content = HStack(spacing: 10) {
            Image(systemName: isWarning ? "exclamationmark.triangle.fill" : "waveform")
                .font(.system(size: 13, weight: .semibold))
                .foregroundStyle(isWarning ? Color.orange : Color.accentColor)
                .frame(width: 20)

            VStack(alignment: .leading, spacing: 2) {
                Text(titleText)
                    .font(.system(size: 11, weight: .semibold))
                    .foregroundStyle(isWarning ? Color.orange : .primary)
                    .lineLimit(1)
                Text(subtitleText)
                    .font(.system(size: 10))
                    .foregroundStyle(.secondary)
                    .lineLimit(1)
                    .truncationMode(.tail)
            }

            Spacer(minLength: 4)

            if isWarning && audioManager.bestNonBluetoothMic != nil {
                Button {
                    withAnimation(.smooth(duration: 0.2)) {
                        audioManager.enforceBestMicForBluetooth()
                    }
                } label: {
                    Text("Fix")
                        .font(.system(size: 11, weight: .semibold))
                        .foregroundStyle(.white)
                        .footerPillChrome(isEmphasized: true, tint: .orange.opacity(0.9))
                }
                .buttonStyle(.plain)
                .help("Switch to best non-Bluetooth mic to restore Hi-Fi A2DP audio")
            } else {
                Button {
                    withAnimation(.smooth(duration: 0.2)) {
                        audioManager.setBluetoothHiFiGuard(!audioManager.isBluetoothHiFiGuardEnabled)
                    }
                } label: {
                    HStack(spacing: 4) {
                        Image(systemName: audioManager.isBluetoothHiFiGuardEnabled ? "shield.fill" : "shield")
                            .font(.system(size: 10, weight: .semibold))
                        Text("Guard")
                            .font(.system(size: 11, weight: .medium))
                    }
                    .foregroundStyle(guardButtonForeground)
                    .footerPillChrome(
                        isEmphasized: audioManager.isBluetoothHiFiGuardEnabled,
                        tint: .accentColor.opacity(0.28)
                    )
                }
                .buttonStyle(.plain)
                .help("Keep AirPods/Bluetooth in Hi-Fi A2DP by routing input to your best non-Bluetooth mic")
            }
        }
        .padding(.horizontal, 12)
        .padding(.vertical, 8)

        if #available(macOS 26.0, *) {
            content
                .background(
                    RoundedRectangle(cornerRadius: 12)
                        .fill(isWarning ? Color.orange.opacity(0.14) : Color.primary.opacity(0.05))
                )
        } else {
            content
                .background(
                    RoundedRectangle(cornerRadius: 10)
                        .fill(isWarning ? Color.orange.opacity(0.12) : Color.primary.opacity(0.05))
                )
        }
    }

    private var guardButtonForeground: Color {
        audioManager.isBluetoothHiFiGuardEnabled ? .accentColor : .secondary
    }
}

// MARK: - Liquid Glass Helpers

extension View {
    @ViewBuilder
    func headerSurfaceBackground() -> some View {
        #if compiler(>=6.2)
        if #available(macOS 26.0, *) {
            self
        } else {
            self.background(Color.primary.opacity(0.02))
        }
        #else
        self.background(Color.primary.opacity(0.02))
        #endif
    }

    @ViewBuilder
    func softScrollEdges() -> some View {
        #if compiler(>=6.2)
        if #available(macOS 26.0, *) {
            self.scrollEdgeEffectStyle(.soft, for: .vertical)
        } else {
            self
        }
        #else
        self
        #endif
    }

    @ViewBuilder
    func footerPillChrome(isEmphasized: Bool, tint: Color = .accentColor.opacity(0.25)) -> some View {
        #if compiler(>=6.2)
        if #available(macOS 26.0, *) {
            self
                .padding(.horizontal, 10)
                .padding(.vertical, 5)
                .contentShape(Capsule())
                .glassEffect(
                    isEmphasized
                        ? .regular.tint(tint).interactive()
                        : .regular.interactive(),
                    in: .capsule
                )
        } else {
            self
        }
        #else
        self
        #endif
    }

    @ViewBuilder
    func footerCircleChrome() -> some View {
        #if compiler(>=6.2)
        if #available(macOS 26.0, *) {
            self
                .frame(width: 26, height: 26)
                .contentShape(Circle())
                .glassEffect(.regular.interactive(), in: .circle)
        } else {
            self
        }
        #else
        self
        #endif
    }
}
