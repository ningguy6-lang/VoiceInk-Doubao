import CoreAudio
import SwiftUI

@MainActor
struct AudioSetupView: View {
    @EnvironmentObject private var navigation: MainWindowNavigation
    @ObservedObject private var audioDeviceManager = AudioDeviceManager.shared
    @ObservedObject private var mediaController = MediaController.shared
    @ObservedObject private var playbackController = PlaybackController.shared
    @AppStorage(BluetoothMicrophonePrewarmMode.settingsKey)
    private var bluetoothPrewarmModeRaw = BluetoothMicrophonePrewarmMode.off.rawValue
    @State private var microphoneSourceBeforePriorityOrder: MicrophoneSourceSelection = .systemDefault
    @State private var refreshIconRotation = 0.0

    var body: some View {
        VStack(spacing: 0) {
            AppScreenHeader(
                title: "麦克风与音频",
                infoMessage: "管理默认录音麦克风、自动切换优先级、录音提示音以及录音期间的媒体控制策略。"
            ) {
                EmptyView()
            }

            ScrollViewReader { reader in
                Form {
                    Section {
                        inputSettingsRows.id(AudioAnchor.input)
                    } header: {
                        Text("音频输入")
                    }

                    if usesPriorityOrder {
                        Section {
                            priorityOrderRows
                        } header: {
                            Text("麦克风优先级")
                        }
                    }

                    Section {
                        Picker("蓝牙麦克风预热", selection: bluetoothPrewarmSelection) {
                            ForEach(BluetoothMicrophonePrewarmMode.allCases) { mode in
                                Text(mode.displayTitle).tag(mode)
                            }
                        }
                        .pickerStyle(.menu)
                        .id(AudioAnchor.bluetooth)
                    } header: {
                        Text("蓝牙麦克风优化")
                    } footer: {
                        Text(bluetoothPrewarmMode.summaryDescription)
                            .font(.caption)
                            .foregroundStyle(.secondary)
                    }

                    Section {
                        CustomSoundSettingsView().id(AudioAnchor.sounds)
                    } header: {
                        Text("录音提示音")
                    }

                    Section {
                        Toggle("录音时静音系统音频", isOn: $mediaController.isSystemMuteEnabled).id(AudioAnchor.media)

                        Toggle("录音时暂停正在播放的媒体", isOn: $playbackController.isPauseMediaEnabled)

                        LabeledContent("恢复播放延迟") {
                            resumeDelayMenu
                                .disabled(!canEditResumeDelay)
                        }
                        .foregroundStyle(canEditResumeDelay ? .primary : .secondary)
                    } header: {
                        Text("录音期间行为")
                    }
                }
                .formStyle(.grouped)
                .scrollContentBackground(.hidden)
                .onChange(of: navigation.searchDestination, initial: true) { _, target in
                    guard case .audio(let anchor) = target else { return }
                    navigation.searchDestination = nil
                    DispatchQueue.main.async { reader.scrollTo(anchor, anchor: .center) }
                }
            }
        }
        .onAppear {
            if !usesPriorityOrder {
                microphoneSourceBeforePriorityOrder = currentMicrophoneSource
            }
        }
    }

    @ViewBuilder
    private var inputSettingsRows: some View {
        Picker("麦克风模式", selection: inputRouteSelection) {
            Text("指定单一麦克风").tag(InputRoute.singleMicrophone)
            Text("按优先级自动切换").tag(InputRoute.priorityOrder)
        }
        .pickerStyle(.menu)

        if !usesPriorityOrder {
            Picker("录音麦克风", selection: microphoneSourceSelection) {
                Text(systemDefaultSourceTitle).tag(MicrophoneSourceSelection.systemDefault)

                ForEach(audioDeviceManager.availableDevices, id: \.uid) { device in
                    Text(device.name).tag(MicrophoneSourceSelection.device(device.uid))
                }
            }
            .pickerStyle(.menu)

            if let deviceID = audioDeviceManager.resolveCurrentRecordingDevice().deviceID {
                AudioInputChannelsView(deviceID: deviceID)
            }
        }

        Button {
            refreshMicrophones()
        } label: {
            Label {
                Text("刷新麦克风列表")
            } icon: {
                Image(systemName: "arrow.clockwise")
                    .rotationEffect(.degrees(refreshIconRotation))
            }
        }
        .buttonStyle(.borderless)
        .help("重新扫描系统音频输入设备")
    }

    @ViewBuilder
    private var priorityOrderRows: some View {
        if prioritizedDevicesInDisplayOrder.isEmpty {
            Text("Add microphones in the order VoiceInk should try them.")
                .foregroundStyle(.secondary)
        } else {
            ForEach(prioritizedDevicesInDisplayOrder) { device in
                priorityDeviceRow(for: device)
            }
        }

        if !availableDevicesNotInPriorityOrder.isEmpty {
            ForEach(availableDevicesNotInPriorityOrder, id: \.uid) { device in
                availablePriorityDeviceRow(for: device)
            }
        }
    }

    private var bluetoothPrewarmMode: BluetoothMicrophonePrewarmMode {
        BluetoothMicrophonePrewarmMode(rawValue: bluetoothPrewarmModeRaw) ?? .off
    }

    private var bluetoothPrewarmSelection: Binding<BluetoothMicrophonePrewarmMode> {
        Binding(
            get: { bluetoothPrewarmMode },
            set: { newMode in
                guard newMode.rawValue != bluetoothPrewarmModeRaw else { return }
                bluetoothPrewarmModeRaw = newMode.rawValue
                NotificationCenter.default.post(name: .bluetoothMicrophonePrewarmModeChanged, object: nil)
            }
        )
    }

    private var inputRouteSelection: Binding<InputRoute> {
        Binding(
            get: { usesPriorityOrder ? .priorityOrder : .singleMicrophone },
            set: { route in
                switch route {
                case .singleMicrophone:
                    selectSingleMicrophoneMode()
                case .priorityOrder:
                    selectPriorityOrderMode()
                }
            }
        )
    }

    private var microphoneSourceSelection: Binding<MicrophoneSourceSelection> {
        Binding(
            get: { currentMicrophoneSource },
            set: { selection in
                microphoneSourceBeforePriorityOrder = selection
                selectMicrophoneSource(selection)
            }
        )
    }

    private func availablePriorityDeviceRow(for device: (id: AudioDeviceID, uid: String, name: String)) -> some View {
        Button {
            audioDeviceManager.addPrioritizedDevice(uid: device.uid, name: device.name)
        } label: {
            HStack(spacing: 8) {
                Label(device.name, systemImage: "plus.circle")
                    .lineLimit(1)

                Spacer()

                Text("Add")
                    .foregroundStyle(.secondary)
            }
            .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
    }

    private func priorityDeviceRow(for prioritizedDevice: PrioritizedDevice) -> some View {
        let device = audioDeviceManager.availableDevices.first { $0.uid == prioritizedDevice.id }
        let isAvailable = device != nil
        let isActive = device.map { audioDeviceManager.getCurrentDevice() == $0.id } ?? false

        return VStack(alignment: .leading, spacing: 8) {
            HStack(spacing: 8) {
                Text("\(prioritizedDevice.priority + 1)")
                    .font(.body.monospacedDigit())
                    .foregroundStyle(.secondary)
                    .frame(width: 22, alignment: .leading)

                VStack(alignment: .leading, spacing: 2) {
                    Text(prioritizedDevice.name)
                        .foregroundStyle(isAvailable ? .primary : .secondary)
                        .lineLimit(1)

                    if !isAvailable {
                        Text("Unavailable")
                            .font(.caption)
                            .foregroundStyle(.secondary)
                    }
                }

                Spacer()

                if isActive {
                    Label("Active", systemImage: "checkmark.circle.fill")
                        .font(.caption)
                        .foregroundStyle(.secondary)
                        .labelStyle(.titleAndIcon)
                }

                HStack(spacing: 4) {
                    Button {
                        movePrioritizedDeviceUp(prioritizedDevice)
                    } label: {
                        Image(systemName: "chevron.up")
                    }
                    .disabled(prioritizedDevice.id == prioritizedDevicesInDisplayOrder.first?.id)
                    .help("Move up")

                    Button {
                        movePrioritizedDeviceDown(prioritizedDevice)
                    } label: {
                        Image(systemName: "chevron.down")
                    }
                    .disabled(prioritizedDevice.id == prioritizedDevicesInDisplayOrder.last?.id)
                    .help("Move down")

                    Button {
                        audioDeviceManager.removePrioritizedDevice(id: prioritizedDevice.id)
                    } label: {
                        Image(systemName: "minus.circle")
                    }
                    .help("Remove")
                }
                .buttonStyle(.borderless)
                .controlSize(.small)
            }

            if let device {
                AudioInputChannelsView(deviceID: device.id)
            }
        }
    }

    private var currentMicrophoneSource: MicrophoneSourceSelection {
        switch audioDeviceManager.inputMode {
        case .systemDefault:
            return .systemDefault
        case .custom:
            if let selectedDeviceUID {
                return .device(selectedDeviceUID)
            }
            return .systemDefault
        case .prioritized:
            return microphoneSourceBeforePriorityOrder
        }
    }

    private func selectMicrophoneSource(_ selection: MicrophoneSourceSelection) {
        switch selection {
        case .systemDefault:
            audioDeviceManager.selectInputMode(.systemDefault)
        case .device(let uid):
            guard let device = audioDeviceManager.availableDevices.first(where: { $0.uid == uid }) else {
                audioDeviceManager.selectInputMode(.systemDefault)
                return
            }
            audioDeviceManager.selectDeviceAndSwitchToCustomMode(id: device.id)
        }
    }

    private func selectSingleMicrophoneMode() {
        selectMicrophoneSource(microphoneSourceBeforePriorityOrder)
    }

    private func selectPriorityOrderMode() {
        if !usesPriorityOrder {
            microphoneSourceBeforePriorityOrder = currentMicrophoneSource
        }
        audioDeviceManager.selectInputMode(.prioritized)
    }

    private var selectedDeviceUID: String? {
        guard let selectedDeviceID = audioDeviceManager.selectedDeviceID else { return nil }
        return audioDeviceManager.availableDevices.first { $0.id == selectedDeviceID }?.uid
    }

    private var systemDefaultSourceTitle: String {
        guard let name = audioDeviceManager.getSystemDefaultDeviceName() else {
            return String(localized: "System Default")
        }
        return String(format: String(localized: "System Default (%@)"), name)
    }

    private func refreshMicrophones() {
        withAnimation(.easeInOut(duration: 0.35)) {
            refreshIconRotation += 360
        }
        audioDeviceManager.loadAvailableDevices()
    }

    private var usesPriorityOrder: Bool {
        audioDeviceManager.inputMode == .prioritized
    }

    private var prioritizedDevicesInDisplayOrder: [PrioritizedDevice] {
        audioDeviceManager.prioritizedDevices.sorted { $0.priority < $1.priority }
    }

    private var availableDevicesNotInPriorityOrder: [(id: AudioDeviceID, uid: String, name: String)] {
        audioDeviceManager.availableDevices.filter { device in
            !audioDeviceManager.prioritizedDevices.contains { $0.id == device.uid }
        }
    }

    private var resumeDelayMenu: some View {
        Picker("Resume Delay", selection: $mediaController.audioResumptionDelay) {
            Text("0s").tag(0.0)
            Text("1s").tag(1.0)
            Text("2s").tag(2.0)
            Text("3s").tag(3.0)
            Text("4s").tag(4.0)
            Text("5s").tag(5.0)
        }
        .pickerStyle(.menu)
        .labelsHidden()
    }

    private var canEditResumeDelay: Bool {
        mediaController.isSystemMuteEnabled || playbackController.isPauseMediaEnabled
    }

    private func movePrioritizedDeviceUp(_ device: PrioritizedDevice) {
        var devices = prioritizedDevicesInDisplayOrder
        guard let currentIndex = devices.firstIndex(where: { $0.id == device.id }),
            currentIndex > 0
        else { return }

        devices.swapAt(currentIndex, currentIndex - 1)
        updatePriorities(devices)
    }

    private func movePrioritizedDeviceDown(_ device: PrioritizedDevice) {
        var devices = prioritizedDevicesInDisplayOrder
        guard let currentIndex = devices.firstIndex(where: { $0.id == device.id }),
            currentIndex < devices.count - 1
        else { return }

        devices.swapAt(currentIndex, currentIndex + 1)
        updatePriorities(devices)
    }

    private func updatePriorities(_ devices: [PrioritizedDevice]) {
        let updatedDevices = devices.enumerated().map { index, device in
            PrioritizedDevice(id: device.id, name: device.name, priority: index, modelUID: device.modelUID)
        }
        audioDeviceManager.updatePriorities(devices: updatedDevices)
    }
}

private enum MicrophoneSourceSelection: Hashable {
    case systemDefault
    case device(String)
}

private enum InputRoute: Hashable {
    case singleMicrophone
    case priorityOrder
}
