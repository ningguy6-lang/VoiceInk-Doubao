import AVFoundation
import Atomics
import AudioToolbox
import CoreAudio
import Foundation
import os

// MARK: - Core Audio Recorder (AUHAL-based, does not change system default device)
struct CaptureReadinessSnapshot: Equatable, Sendable {
    let capturedCallbacks: UInt64
    let nonZeroSignalCallbacks: UInt64
    let failedRenderCallbacks: UInt64
    let lastRenderError: OSStatus
    let isAwaitingLiveSignal: Bool
}

struct RecordingStartOutcome: Equatable, Sendable {
    let usedWarmStandby: Bool
    let requiresLiveSignalGate: Bool
}

struct RecordingStopOutcome: Sendable {
    let fileURL: URL?
    let duration: TimeInterval
    let hasNonzeroSamples: Bool
    let keptStandby: Bool

    func isSilentRecording(at url: URL) -> Bool {
        fileURL == url && !hasNonzeroSamples
    }
}

final class CoreAudioRecorder: @unchecked Sendable {
    static let liveSignalPeakThreshold: Float = 1e-6
    static let standbyFreshnessNanoseconds: UInt64 = 350_000_000
    static let standbyLiveSignalFreshnessNanoseconds: UInt64 = 1_000_000_000

    private final class InputBufferSlot: @unchecked Sendable {
        let samples: UnsafeMutablePointer<Float32>
        let capacitySamples: UInt32
        var frameCount: UInt32 = 0
        var channelCount: UInt32 = 0
        var sampleRate: Double = 0

        init(capacitySamples: UInt32) {
            self.capacitySamples = capacitySamples
            self.samples = UnsafeMutablePointer<Float32>.allocate(capacity: Int(capacitySamples))
        }

        deinit {
            samples.deallocate()
        }
    }

    // MARK: - Properties

    private let logger = Logger(subsystem: "com.prakashjoshipax.voiceink", category: "CoreAudioRecorder")

    private var audioUnit: AudioUnit?
    private let output = RecordingPCMOutput()

    private var isRecording = false
    private var isStandbyActive = false
    private var isAudioUnitInitialized = false
    private var currentDeviceID: AudioDeviceID = 0
    private var recordingURL: URL?

    // Device format (what the hardware provides)
    private var deviceFormat = AudioStreamBasicDescription()
    private var captureChannelCount: UInt32 = 1
    private var captureChannelSelection = AudioInputChannelSelection(deviceChannelIndices: [])
    // Audio metering. Store bit patterns so the render callback never locks.
    private let averagePowerBits = ManagedAtomic<UInt32>(Float32(-160.0).bitPattern)
    private let peakPowerBits = ManagedAtomic<UInt32>(Float32(-160.0).bitPattern)

    var averagePower: Float {
        Float32(bitPattern: averagePowerBits.load(ordering: .relaxed))
    }

    var peakPower: Float {
        Float32(bitPattern: peakPowerBits.load(ordering: .relaxed))
    }

    // Pre-allocated render buffer (to avoid malloc in real-time callback)
    private var renderBuffer: UnsafeMutablePointer<Float32>?
    private var renderBufferSize: UInt32 = 0

    // Keep the render callback realtime-safe; processing is best-effort under sustained overload.
    private let audioProcessingQueue = DispatchQueue(
        label: "com.prakashjoshipax.voiceink.audioProcessing", qos: .userInitiated)
    private let audioProcessingQueueKey = DispatchSpecificKey<Void>()
    private let maxFramesPerRender: UInt32 = 4096
    private let inputRingSlotCount = 96
    private var inputBufferSlots: [InputBufferSlot] = []
    private var inputBufferCapacitySamples: UInt32 = 0
    private let inputWriteIndex = ManagedAtomic<UInt64>(0)
    private let inputReadIndex = ManagedAtomic<UInt64>(0)
    private let audioProcessingScheduled = ManagedAtomic(false)
    private let recordingActive = ManagedAtomic(false)
    private let standbyActive = ManagedAtomic(false)
    private let renderCallbacksInFlight = ManagedAtomic<UInt32>(0)
    private let capturedCallbacks = ManagedAtomic<UInt64>(0)
    var captureProgress: UInt64 { capturedCallbacks.load(ordering: .relaxed) }
    private let nonZeroSignalCallbacks = ManagedAtomic<UInt64>(0)
    private let failedRenderCallbacks = ManagedAtomic<UInt64>(0)
    private let lastRenderErrorStatus = ManagedAtomic<Int32>(noErr)
    private let awaitingLiveSignal = ManagedAtomic<Bool>(false)
    private let preparedSampleRateBits = ManagedAtomic<UInt64>(0)
    private let lastStandbyRenderUptimeNs = ManagedAtomic<UInt64>(0)
    private let lastStandbyNonZeroUptimeNs = ManagedAtomic<UInt64>(0)
    private let captureCallbacksInFlight = ManagedAtomic<UInt32>(0)
    private let droppedInputBuffersBackpressure = ManagedAtomic<UInt64>(0)
    private let droppedInputBuffersCapacity = ManagedAtomic<UInt64>(0)
    var recordedDurationSeconds: TimeInterval { output.duration }

    var captureReadinessSnapshot: CaptureReadinessSnapshot {
        CaptureReadinessSnapshot(
            capturedCallbacks: capturedCallbacks.load(ordering: .acquiring),
            nonZeroSignalCallbacks: nonZeroSignalCallbacks.load(ordering: .acquiring),
            failedRenderCallbacks: failedRenderCallbacks.load(ordering: .acquiring),
            lastRenderError: lastRenderErrorStatus.load(ordering: .acquiring),
            isAwaitingLiveSignal: awaitingLiveSignal.load(ordering: .acquiring)
        )
    }

    /// Releases the pre-SCO digital-silence gate if HAL callbacks are flowing continuously
    /// on a muted or hard-noise-gated Bluetooth microphone so recording never deadlocks.
    func releaseLiveSignalGate() {
        awaitingLiveSignal.store(false, ordering: .releasing)
    }

    /// Returns true when CoreAudio reports a different nominal sample rate than the prepared AUHAL format
    /// (common when Bluetooth switches from A2DP to HFP/SCO during AudioOutputUnitStart).
    func hasNominalSampleRateDrifted(for deviceID: AudioDeviceID) -> Bool {
        let preparedBits = preparedSampleRateBits.load(ordering: .acquiring)
        guard preparedBits != 0 else { return false }
        let preparedRate = Double(bitPattern: preparedBits)
        var address = AudioObjectPropertyAddress(
            mSelector: kAudioDevicePropertyNominalSampleRate,
            mScope: kAudioObjectPropertyScopeGlobal,
            mElement: kAudioObjectPropertyElementMain
        )
        var sampleRate: Double = 0
        var size = UInt32(MemoryLayout<Double>.size)
        guard AudioObjectGetPropertyData(deviceID, &address, 0, nil, &size, &sampleRate) == noErr else {
            return false
        }
        return sampleRate.isFinite && sampleRate > 0 && sampleRate != preparedRate
    }

    /// Called from the recorder processing queue with raw PCM data (16-bit, 16kHz, mono) for streaming.
    private let audioChunkLock = NSLock()
    private var _onAudioChunk: ((_ data: Data) -> Void)?
    var onAudioChunk: ((_ data: Data) -> Void)? {
        get {
            audioChunkLock.lock()
            defer { audioChunkLock.unlock() }
            return _onAudioChunk
        }
        set {
            audioChunkLock.lock()
            _onAudioChunk = newValue
            audioChunkLock.unlock()
        }
    }

    // MARK: - Initialization

    init() {
        audioProcessingQueue.setSpecific(key: audioProcessingQueueKey, value: ())
    }

    deinit {
        teardown()
    }

    // MARK: - Public Interface

    /// Prepares AUHAL for the selected device without starting capture.
    func prepare(deviceID: AudioDeviceID, selectedInputChannels: [UInt32]? = nil) throws {
        guard !output.isOpen else { return }
        try prepareInput(deviceID: deviceID, selectedInputChannels: selectedInputChannels)
    }

    private func prepareInput(deviceID: AudioDeviceID, selectedInputChannels: [UInt32]?) throws {
        try validateDevice(deviceID)

        if isPrepared(for: deviceID, selectedInputChannels: selectedInputChannels) {
            return
        }

        if audioUnit != nil {
            logger.notice("Rebuilding prepared audio input for device \(deviceID, privacy: .public): device or capture format changed")
            teardownPreparedAudioUnit()
        }
        currentDeviceID = deviceID

        do {
            try createAudioUnit()

            try setInputDevice(deviceID)

            try configureFormats(selectedInputChannels: selectedInputChannels)

            try setupInputCallback()

            try initializeAudioUnit()
        } catch {
            teardownPreparedAudioUnit()
            throw error
        }

        DispatchQueue.global(qos: .utility).async { [weak self] in
            self?.logDeviceDetails(deviceID: deviceID)
        }
    }

    /// Keeps the AUHAL running in passive standby (draining HAL into a scratch buffer
    /// without writing files, streaming chunks, or computing meters) so Bluetooth HFP/SCO
    /// stays warm for ~1–2 ms hot-starts when the user explicitly opts in.
    func startStandby(deviceID: AudioDeviceID, selectedInputChannels: [UInt32]? = nil) throws {
        guard !output.isOpen else { return }

        if isStandbyActive && isDeviceAvailable(deviceID)
            && isPrepared(for: deviceID, selectedInputChannels: selectedInputChannels)
        {
            return
        }

        if isStandbyActive {
            stopStandby(teardown: true)
        }

        try prepare(deviceID: deviceID, selectedInputChannels: selectedInputChannels)

        guard let unit = audioUnit, isAudioUnitInitialized else {
            throw CoreAudioRecorderError.audioUnitNotInitialized
        }

        lastStandbyRenderUptimeNs.store(0, ordering: .releasing)
        lastStandbyNonZeroUptimeNs.store(0, ordering: .releasing)
        isStandbyActive = true
        standbyActive.store(true, ordering: .releasing)
        let status = AudioOutputUnitStart(unit)
        if status != noErr {
            isStandbyActive = false
            standbyActive.store(false, ordering: .releasing)
            teardownPreparedAudioUnit()
            logger.error("Failed to start standby AudioUnit: \(status, privacy: .public)")
            throw CoreAudioRecorderError.failedToStart(status: status)
        }
        logger.notice("🎙️ Started Bluetooth standby warm mode on device \(deviceID, privacy: .public)")
    }

    /// Stops passive standby mode and optionally disposes the AUHAL so Bluetooth returns to A2DP.
    func stopStandby(teardown: Bool = true) {
        guard !output.isOpen else { return }

        let wasStandby = isStandbyActive
        isStandbyActive = false
        standbyActive.store(false, ordering: .releasing)
        lastStandbyRenderUptimeNs.store(0, ordering: .releasing)
        lastStandbyNonZeroUptimeNs.store(0, ordering: .releasing)

        if wasStandby, let unit = audioUnit {
            let stopStatus = AudioOutputUnitStop(unit)
            if stopStatus != noErr {
                logger.warning("🎙️ Standby AudioOutputUnitStop returned \(stopStatus, privacy: .public)")
            }
            waitForRenderCallbacksToFinish()
        }

        if teardown {
            teardownPreparedAudioUnit()
            currentDeviceID = 0
            resetMeters()
        }
    }

    var isStandbyWarm: Bool { standbyActive.load(ordering: .acquiring) }

    /// Discards an idle prepared AUHAL (including any active standby) so the next recording creates a fresh connection.
    /// Active recordings keep their existing device-switching lifecycle.
    func invalidatePreparation() {
        guard !output.isOpen, audioUnit != nil || isStandbyActive else { return }

        teardownPreparedAudioUnit()
        currentDeviceID = 0
        resetMeters()
    }

    /// Starts recording from the specified device to the given URL (WAV format).
    /// When `requireLiveSignal` is true (e.g. Bluetooth cold start), leading pure-zero pre-SCO buffers
    /// are suppressed from WAV/streaming until the first non-zero audio packet arrives (or the gate is released).
    @discardableResult
    func startRecording(
        toOutputFile url: URL,
        deviceID: AudioDeviceID,
        selectedInputChannels: [UInt32]? = nil,
        requireLiveSignal: Bool = false
    ) throws -> RecordingStartOutcome {
        // Hot-swap path when Bluetooth standby is already running and HAL callbacks are confirmed alive.
        if isStandbyActive && !isRecording && isDeviceAvailable(deviceID)
            && isPrepared(for: deviceID, selectedInputChannels: selectedInputChannels)
            && hasRecentStandbyRender(withinNanoseconds: Self.standbyFreshnessNanoseconds)
        {
            let hadLiveStandbySignal = hasRecentStandbyNonZeroSignal(
                withinNanoseconds: Self.standbyLiveSignalFreshnessNanoseconds
            )
            let needsSignalGate = requireLiveSignal && !hadLiveStandbySignal
            do {
                try openRecordingFile(at: url)
                resetReadinessCounters(requireLiveSignal: needsSignalGate)
                isRecording = true
                recordingActive.store(true, ordering: .releasing)
                isStandbyActive = false
                standbyActive.store(false, ordering: .releasing)
                logger.notice(
                    "🎙️ Hot-started recording from standby on device \(deviceID, privacy: .public) liveSignalReady=\(hadLiveStandbySignal, privacy: .public)"
                )
                return RecordingStartOutcome(usedWarmStandby: true, requiresLiveSignalGate: needsSignalGate)
            } catch {
                isRecording = false
                recordingActive.store(false, ordering: .sequentiallyConsistent)
                awaitingLiveSignal.store(false, ordering: .releasing)
                teardownPreparedAudioUnit()
                output.close()
                recordingURL = nil
                throw error
            }
        }

        if isStandbyActive && !output.isOpen {
            logger.notice("🎙️ Standby audio stalled or mismatched on device \(deviceID, privacy: .public); rebuilding AUHAL")
            stopStandby(teardown: true)
        }

        // Stop any existing recording or mismatched standby session.
        _ = stopRecording(keepStandby: false)

        try prepare(deviceID: deviceID, selectedInputChannels: selectedInputChannels)

        do {
            try openRecordingFile(at: url)
            resetReadinessCounters(requireLiveSignal: requireLiveSignal)
            try startAudioUnit()
            return RecordingStartOutcome(usedWarmStandby: false, requiresLiveSignalGate: requireLiveSignal)
        } catch {
            isRecording = false
            recordingActive.store(false, ordering: .sequentiallyConsistent)
            awaitingLiveSignal.store(false, ordering: .releasing)
            teardownPreparedAudioUnit()
            output.close()
            recordingURL = nil
            throw error
        }
    }

    func openRecordingFile(at url: URL) throws {
        try output.open(at: url)
        recordingURL = url
        resetAudioProcessingState()
    }

    func configureReadinessForTesting(requireLiveSignal: Bool) {
        resetReadinessCounters(requireLiveSignal: requireLiveSignal)
    }

    private func resetReadinessCounters(requireLiveSignal: Bool) {
        capturedCallbacks.store(0, ordering: .releasing)
        nonZeroSignalCallbacks.store(0, ordering: .releasing)
        failedRenderCallbacks.store(0, ordering: .releasing)
        lastRenderErrorStatus.store(noErr, ordering: .releasing)
        awaitingLiveSignal.store(requireLiveSignal, ordering: .releasing)
    }

    private func hasRecentStandbyRender(withinNanoseconds maxAge: UInt64) -> Bool {
        let lastNs = lastStandbyRenderUptimeNs.load(ordering: .acquiring)
        guard lastNs > 0 else { return false }
        let nowNs = clock_gettime_nsec_np(CLOCK_UPTIME_RAW)
        return nowNs >= lastNs && (nowNs - lastNs) <= maxAge
    }

    private func hasRecentStandbyNonZeroSignal(withinNanoseconds maxAge: UInt64) -> Bool {
        let lastNs = lastStandbyNonZeroUptimeNs.load(ordering: .acquiring)
        guard lastNs > 0 else { return false }
        let nowNs = clock_gettime_nsec_np(CLOCK_UPTIME_RAW)
        return nowNs >= lastNs && (nowNs - lastNs) <= maxAge
    }

    /// Snapshot the finished WAV on the hardware queue, before the next recording can reset it.
    func stopAndSummarize(keepStandby: Bool = false) -> RecordingStopOutcome {
        let url = recordingURL
        let keptStandby = stopRecording(keepStandby: keepStandby)
        return RecordingStopOutcome(
            fileURL: url, duration: output.duration,
            hasNonzeroSamples: output.hasNonzeroSamples, keptStandby: keptStandby
        )
    }

    /// Stops the current recording. When `keepStandby` is true and audio capture was healthy,
    /// seamlessly hands off the running AUHAL into zero-write standby mode and returns `true`.
    @discardableResult
    func stopRecording(keepStandby: Bool = false) -> Bool {
        guard output.isOpen else {
            if isStandbyActive && !keepStandby {
                stopStandby(teardown: false)
            }
            return isStandbyActive
        }

        if keepStandby && isRecording && audioUnit != nil && isDeviceAvailable(currentDeviceID) {
            // Zero-gap atomic handoff from active capture to passive standby.
            let nowNs = clock_gettime_nsec_np(CLOCK_UPTIME_RAW)
            lastStandbyRenderUptimeNs.store(nowNs, ordering: .releasing)
            if nonZeroSignalCallbacks.load(ordering: .acquiring) > 0 {
                lastStandbyNonZeroUptimeNs.store(nowNs, ordering: .releasing)
            } else {
                lastStandbyNonZeroUptimeNs.store(0, ordering: .releasing)
            }
            awaitingLiveSignal.store(false, ordering: .releasing)
            isStandbyActive = true
            standbyActive.store(true, ordering: .releasing)
            isRecording = false
            recordingActive.store(false, ordering: .sequentiallyConsistent)

            waitForCaptureCallbacksToFinish()
            drainAudioProcessingQueue()
            logDroppedInputBufferCounters(context: "stop-standby")

            let shouldInvalidatePreparation = output.duration < 0.15
            output.close()
            recordingURL = nil
            resetMeters()

            if shouldInvalidatePreparation {
                logger.notice(
                    "Recording captured less than 150 ms of audio; stopping standby and discarding the prepared audio input"
                )
                stopStandby(teardown: true)
                return false
            }

            return true
        }

        let wasRecording = isRecording
        isRecording = false
        isStandbyActive = false
        standbyActive.store(false, ordering: .releasing)
        awaitingLiveSignal.store(false, ordering: .releasing)
        lastStandbyRenderUptimeNs.store(0, ordering: .releasing)
        lastStandbyNonZeroUptimeNs.store(0, ordering: .releasing)

        if wasRecording, let unit = audioUnit {
            stopCapturing(unit)

            let resetStatus = AudioUnitReset(unit, kAudioUnitScope_Global, 0)
            if resetStatus != noErr {
                logger.warning("🎙️ AudioUnitReset returned \(resetStatus, privacy: .public)")
            }
        }

        drainAudioProcessingQueue()
        logDroppedInputBufferCounters(context: "stop")

        let shouldInvalidatePreparation = output.duration < 0.15
        output.close()
        recordingURL = nil

        // Rebuild the input next time if too little audio was captured.
        if shouldInvalidatePreparation {
            logger.notice(
                "Recording captured less than 150 ms of audio; discarding the prepared audio input"
            )
            invalidatePreparation()
        }

        resetMeters()
        return false
    }

    /// Releases the prepared AUHAL and buffers. Use for app shutdown or hard recovery.
    func teardown() {
        stopRecording()
        teardownPreparedAudioUnit()
        recordingURL = nil
        currentDeviceID = 0
        resetMeters()
    }

    var isCurrentlyRecording: Bool { isRecording }
    var currentRecordingURL: URL? { recordingURL }
    var currentDevice: AudioDeviceID { currentDeviceID }

    /// Detach and drain the old input while keeping the same WAV and streaming consumer.
    /// A nil input suspends capture until a usable route appears, including one with the same device ID.
    func switchDevice(to newDeviceID: AudioDeviceID?, expectedUID: String? = nil,
                      selectedInputChannels: [UInt32]? = nil) throws {
        guard output.isOpen else { throw CoreAudioRecorderError.audioUnitNotInitialized }
        isRecording = false
        teardownPreparedAudioUnit()
        currentDeviceID = 0
        resetMeters()
        guard let newDeviceID else { return }
        do {
            if let expectedUID,
               getDeviceStringProperty(deviceID: newDeviceID, selector: kAudioDevicePropertyDeviceUID) != expectedUID {
                throw CoreAudioRecorderError.deviceNotAvailable
            }
            try prepareInput(deviceID: newDeviceID, selectedInputChannels: selectedInputChannels)
            awaitingLiveSignal.store(false, ordering: .releasing)
            try startAudioUnit()
        } catch {
            teardownPreparedAudioUnit()
            currentDeviceID = 0
            throw error
        }
    }

    // MARK: - AudioUnit Setup

    private func createAudioUnit() throws {
        var desc = AudioComponentDescription(
            componentType: kAudioUnitType_Output,
            componentSubType: kAudioUnitSubType_HALOutput,
            componentManufacturer: kAudioUnitManufacturer_Apple,
            componentFlags: 0,
            componentFlagsMask: 0
        )

        guard let component = AudioComponentFindNext(nil, &desc) else {
            logger.error("AudioUnit not found - HAL Output component unavailable")
            throw CoreAudioRecorderError.audioUnitNotFound
        }

        var unit: AudioUnit?
        var status = AudioComponentInstanceNew(component, &unit)
        guard status == noErr, let audioUnit = unit else {
            logger.error("Failed to create AudioUnit instance: \(status, privacy: .public)")
            throw CoreAudioRecorderError.failedToCreateAudioUnit(status: status)
        }

        self.audioUnit = audioUnit

        // Enable input on element 1 (input scope)
        var enableInput: UInt32 = 1
        status = AudioUnitSetProperty(
            audioUnit,
            kAudioOutputUnitProperty_EnableIO,
            kAudioUnitScope_Input,
            1,  // Element 1 = input
            &enableInput,
            UInt32(MemoryLayout<UInt32>.size)
        )

        if status != noErr {
            logger.error("Failed to enable audio input: \(status, privacy: .public)")
            throw CoreAudioRecorderError.failedToEnableInput(status: status)
        }

        // Disable output on element 0 (output scope)
        var disableOutput: UInt32 = 0
        status = AudioUnitSetProperty(
            audioUnit,
            kAudioOutputUnitProperty_EnableIO,
            kAudioUnitScope_Output,
            0,  // Element 0 = output
            &disableOutput,
            UInt32(MemoryLayout<UInt32>.size)
        )

        if status != noErr {
            logger.error("Failed to disable audio output: \(status, privacy: .public)")
            throw CoreAudioRecorderError.failedToDisableOutput(status: status)
        }
    }

    private func setInputDevice(_ deviceID: AudioDeviceID) throws {
        guard let audioUnit = audioUnit else {
            throw CoreAudioRecorderError.audioUnitNotInitialized
        }

        var device = deviceID
        let status = AudioUnitSetProperty(
            audioUnit,
            kAudioOutputUnitProperty_CurrentDevice,
            kAudioUnitScope_Global,
            0,
            &device,
            UInt32(MemoryLayout<AudioDeviceID>.size)
        )

        if status != noErr {
            logger.error("Failed to set input device \(deviceID, privacy: .public): \(status, privacy: .public)")
            throw CoreAudioRecorderError.failedToSetDevice(status: status)
        }
    }

    private func configureFormats(selectedInputChannels: [UInt32]?) throws {
        guard let audioUnit = audioUnit else {
            throw CoreAudioRecorderError.audioUnitNotInitialized
        }

        // Get the device's native format (input scope, element 1)
        var formatSize = UInt32(MemoryLayout<AudioStreamBasicDescription>.size)
        let status = AudioUnitGetProperty(
            audioUnit,
            kAudioUnitProperty_StreamFormat,
            kAudioUnitScope_Input,
            1,
            &deviceFormat,
            &formatSize
        )

        if status != noErr {
            logger.error("Failed to get device format: \(status, privacy: .public)")
            throw CoreAudioRecorderError.failedToGetDeviceFormat(status: status)
        }

        guard deviceFormat.mSampleRate.isFinite, deviceFormat.mSampleRate > 0 else {
            throw CoreAudioRecorderError.failedToGetDeviceFormat(status: kAudio_ParamError)
        }
        captureChannelCount = try configureCaptureFormat(
            deviceID: currentDeviceID,
            deviceFormat: deviceFormat,
            selectedInputChannels: selectedInputChannels
        )

        // Log format details
        let devSampleRate = deviceFormat.mSampleRate
        let devChannels = deviceFormat.mChannelsPerFrame
        let devBits = deviceFormat.mBitsPerChannel
        let outSampleRate = RecordingPCMOutput.sampleRate
        logger.notice(
            "🎙️ Device format: sampleRate=\(devSampleRate, privacy: .public), channels=\(devChannels, privacy: .public), bitsPerChannel=\(devBits, privacy: .public)"
        )
        logger.notice(
            "🎙️ Output format: sampleRate=\(outSampleRate, privacy: .public), channels=1, bitsPerChannel=16"
        )
        if devSampleRate != outSampleRate {
            logger.notice(
                "🎙️ Converting: \(Int(devSampleRate), privacy: .public)Hz → \(Int(outSampleRate), privacy: .public)Hz")
        }

        allocateAudioBuffers(
            maxFrames: renderFrameCapacity(for: currentDeviceID),
            channelCount: captureChannelCount,
            inputSampleRate: deviceFormat.mSampleRate
        )
        preparedSampleRateBits.store(deviceFormat.mSampleRate.bitPattern, ordering: .releasing)
    }

    private func configureCaptureFormat(
        deviceID: AudioDeviceID,
        deviceFormat: AudioStreamBasicDescription,
        selectedInputChannels: [UInt32]?
    ) throws -> UInt32 {
        guard let audioUnit else {
            throw CoreAudioRecorderError.audioUnitNotInitialized
        }

        let selection = AudioInputChannelSelection.resolve(
            deviceChannelCount: deviceFormat.mChannelsPerFrame,
            preferredStereoChannels: getPreferredInputChannels(deviceID: deviceID),
            selectedChannels: selectedInputChannels
        )
        let channelCount = UInt32(selection.deviceChannelIndices.count)
        guard channelCount > 0 else {
            throw CoreAudioRecorderError.failedToSetFormat(status: kAudio_ParamError)
        }

        var callbackFormat = AudioStreamBasicDescription(
            mSampleRate: deviceFormat.mSampleRate,
            mFormatID: kAudioFormatLinearPCM,
            mFormatFlags: kAudioFormatFlagIsFloat | kAudioFormatFlagIsPacked,
            mBytesPerPacket: UInt32(MemoryLayout<Float32>.size) * channelCount,
            mFramesPerPacket: 1,
            mBytesPerFrame: UInt32(MemoryLayout<Float32>.size) * channelCount,
            mChannelsPerFrame: channelCount,
            mBitsPerChannel: 32,
            mReserved: 0
        )

        var status = AudioUnitSetProperty(
            audioUnit,
            kAudioUnitProperty_StreamFormat,
            kAudioUnitScope_Output,
            1,
            &callbackFormat,
            UInt32(MemoryLayout<AudioStreamBasicDescription>.size)
        )
        guard status == noErr else {
            logger.error("Failed to set audio format: \(status, privacy: .public)")
            throw CoreAudioRecorderError.failedToSetFormat(status: status)
        }

        var channelMap = selection.deviceChannelIndices
        status = channelMap.withUnsafeMutableBytes { bytes in
            AudioUnitSetProperty(
                audioUnit,
                kAudioOutputUnitProperty_ChannelMap,
                kAudioUnitScope_Output,
                1,
                bytes.baseAddress,
                UInt32(bytes.count)
            )
        }
        guard status == noErr else {
            logger.error("Failed to map audio input channels: \(status, privacy: .public)")
            throw CoreAudioRecorderError.failedToSetFormat(status: status)
        }

        captureChannelSelection = selection
        let mappedChannels = selection.deviceChannelIndices.map { $0 + 1 }
        logger.notice("🎙️ Capturing device input channels: \(mappedChannels, privacy: .public)")
        return channelCount
    }

    func allocateAudioBuffers(
        maxFrames: UInt32,
        channelCount: UInt32,
        inputSampleRate: Double
    ) {
        let bufferSamples = maxFrames * channelCount

        if bufferSamples > renderBufferSize {
            renderBuffer?.deallocate()
            renderBuffer = UnsafeMutablePointer<Float32>.allocate(capacity: Int(bufferSamples))
            renderBufferSize = bufferSamples
        }

        if inputBufferCapacitySamples != bufferSamples || inputBufferSlots.count != inputRingSlotCount {
            inputBufferSlots.removeAll()
            inputBufferSlots = (0..<inputRingSlotCount).map { _ in
                InputBufferSlot(capacitySamples: bufferSamples)
            }
            inputBufferCapacitySamples = bufferSamples
        }

        output.configureInput(maxFrames: maxFrames, sampleRate: inputSampleRate)
    }

    private func setupInputCallback() throws {
        guard let audioUnit = audioUnit else {
            throw CoreAudioRecorderError.audioUnitNotInitialized
        }

        var callbackStruct = AURenderCallbackStruct(
            inputProc: inputCallback,
            inputProcRefCon: Unmanaged.passUnretained(self).toOpaque()
        )

        let status = AudioUnitSetProperty(
            audioUnit,
            kAudioOutputUnitProperty_SetInputCallback,
            kAudioUnitScope_Global,
            0,
            &callbackStruct,
            UInt32(MemoryLayout<AURenderCallbackStruct>.size)
        )

        if status != noErr {
            logger.error("Failed to set input callback: \(status, privacy: .public)")
            throw CoreAudioRecorderError.failedToSetCallback(status: status)
        }
    }

    private func initializeAudioUnit() throws {
        guard let audioUnit = audioUnit else {
            throw CoreAudioRecorderError.audioUnitNotInitialized
        }

        guard !isAudioUnitInitialized else { return }

        let status = AudioUnitInitialize(audioUnit)
        if status != noErr {
            logger.error("Failed to initialize AudioUnit: \(status, privacy: .public)")
            throw CoreAudioRecorderError.failedToInitialize(status: status)
        }
        isAudioUnitInitialized = true
    }

    private func startAudioUnit() throws {
        guard let audioUnit = audioUnit, isAudioUnitInitialized else {
            throw CoreAudioRecorderError.audioUnitNotInitialized
        }

        isRecording = true
        recordingActive.store(true, ordering: .releasing)
        let status = AudioOutputUnitStart(audioUnit)
        if status != noErr {
            isRecording = false
            recordingActive.store(false, ordering: .sequentiallyConsistent)
            logger.error("Failed to start AudioUnit: \(status, privacy: .public)")
            throw CoreAudioRecorderError.failedToStart(status: status)
        }
    }

    private func isPrepared(for deviceID: AudioDeviceID, selectedInputChannels: [UInt32]?) -> Bool {
        guard let audioUnit, isAudioUnitInitialized,
              currentDeviceID == deviceID else { return false }

        // A DAW or a Bluetooth route change can reconfigure an existing device
        // without changing its ID. The cached AUHAL client format then becomes
        // stale: starting still succeeds, but rendering can produce no audio.
        var address = AudioObjectPropertyAddress(
            mSelector: kAudioDevicePropertyNominalSampleRate,
            mScope: kAudioObjectPropertyScopeGlobal,
            mElement: kAudioObjectPropertyElementMain
        )
        var sampleRate: Double = 0
        var size = UInt32(MemoryLayout<Double>.size)
        guard AudioObjectGetPropertyData(deviceID, &address, 0, nil, &size, &sampleRate) == noErr,
              sampleRate == deviceFormat.mSampleRate else { return false }

        var currentFormat = AudioStreamBasicDescription()
        size = UInt32(MemoryLayout<AudioStreamBasicDescription>.size)
        guard AudioUnitGetProperty(
            audioUnit, kAudioUnitProperty_StreamFormat, kAudioUnitScope_Input, 1,
            &currentFormat, &size
        ) == noErr else { return false }

        guard currentFormat.mSampleRate == deviceFormat.mSampleRate,
            currentFormat.mChannelsPerFrame == deviceFormat.mChannelsPerFrame,
            renderFrameCapacity(for: deviceID) <= renderBufferSize / captureChannelCount
        else {
            return false
        }

        let preferredStereoChannels: [UInt32]? =
            (selectedInputChannels == nil && currentFormat.mChannelsPerFrame > 1)
            ? getPreferredInputChannels(deviceID: deviceID)
            : nil

        return captureChannelSelection == AudioInputChannelSelection.resolve(
            deviceChannelCount: currentFormat.mChannelsPerFrame,
            preferredStereoChannels: preferredStereoChannels,
            selectedChannels: selectedInputChannels
        )
    }

    private func validateDevice(_ deviceID: AudioDeviceID) throws {
        if deviceID == 0 {
            logger.error("Cannot start recording - no valid audio device (deviceID is 0)")
            throw CoreAudioRecorderError.failedToSetDevice(status: 0)
        }

        guard isDeviceAvailable(deviceID) else {
            logger.error("Cannot start recording - device \(deviceID, privacy: .public) is no longer available")
            throw CoreAudioRecorderError.deviceNotAvailable
        }
    }

    private func stopCapturing(_ unit: AudioUnit) {
        // HAL may deliver a final render during Stop. Leave the capture gate open until it returns.
        let status = AudioOutputUnitStop(unit)
        recordingActive.store(false, ordering: .sequentiallyConsistent)
        waitForRenderCallbacksToFinish()
        if status != noErr { logger.warning("AudioOutputUnitStop returned \(status, privacy: .public)") }
    }

    private func teardownPreparedAudioUnit() {
        standbyActive.store(false, ordering: .releasing)
        isStandbyActive = false
        awaitingLiveSignal.store(false, ordering: .releasing)
        preparedSampleRateBits.store(0, ordering: .releasing)
        lastStandbyRenderUptimeNs.store(0, ordering: .releasing)
        lastStandbyNonZeroUptimeNs.store(0, ordering: .releasing)
        if let unit = audioUnit {
            stopCapturing(unit)
            if isAudioUnitInitialized {
                AudioUnitUninitialize(unit)
            }
            AudioComponentInstanceDispose(unit)
            audioUnit = nil
        }
        drainAudioProcessingQueue()
        logDroppedInputBufferCounters(context: "teardown")
        isAudioUnitInitialized = false
        freeBuffers()
    }

    private func freeBuffers() {
        if let buffer = renderBuffer {
            buffer.deallocate()
            renderBuffer = nil
            renderBufferSize = 0
        }

        inputBufferSlots.removeAll()
        inputBufferCapacitySamples = 0
        resetAudioProcessingState()
    }

    private func resetMeters() {
        averagePowerBits.store(Float32(-160.0).bitPattern, ordering: .relaxed)
        peakPowerBits.store(Float32(-160.0).bitPattern, ordering: .relaxed)
    }

    // MARK: - Input Callback

    private let inputCallback: AURenderCallback = {
        (
            inRefCon,
            ioActionFlags,
            inTimeStamp,
            inBusNumber,
            inNumberFrames,
            ioData
        ) -> OSStatus in

        let recorder = Unmanaged<CoreAudioRecorder>.fromOpaque(inRefCon).takeUnretainedValue()
        return recorder.handleInputBuffer(
            ioActionFlags: ioActionFlags,
            inTimeStamp: inTimeStamp,
            inBusNumber: inBusNumber,
            inNumberFrames: inNumberFrames
        )
    }

    private func handleInputBuffer(
        ioActionFlags: UnsafeMutablePointer<AudioUnitRenderActionFlags>,
        inTimeStamp: UnsafePointer<AudioTimeStamp>,
        inBusNumber: UInt32,
        inNumberFrames: UInt32
    ) -> OSStatus {

        renderCallbacksInFlight.wrappingIncrement(ordering: .acquiringAndReleasing)
        defer {
            renderCallbacksInFlight.wrappingDecrement(ordering: .acquiringAndReleasing)
        }

        guard let audioUnit = audioUnit else {
            return noErr
        }

        // Enroll before observing the gate. A hot stop must wait for callbacks that saw it open.
        captureCallbacksInFlight.wrappingIncrement(ordering: .sequentiallyConsistent)
        let isCapturing = recordingActive.load(ordering: .sequentiallyConsistent)
        if !isCapturing { captureCallbacksInFlight.wrappingDecrement(ordering: .sequentiallyConsistent) }
        defer {
            if isCapturing { captureCallbacksInFlight.wrappingDecrement(ordering: .sequentiallyConsistent) }
        }
        guard isCapturing || standbyActive.load(ordering: .acquiring) else { return noErr }

        let channelCount = captureChannelCount
        let inputSampleRate = deviceFormat.mSampleRate
        let requiredSamples = inNumberFrames * channelCount

        guard let renderBuf = renderBuffer,
            requiredSamples <= renderBufferSize,
            requiredSamples <= inputBufferCapacitySamples
        else {
            if isCapturing {
                droppedInputBuffersCapacity.wrappingIncrement(ordering: .relaxed)
            }
            return noErr
        }

        let bytesPerFrame = UInt32(MemoryLayout<Float32>.size) * channelCount
        let bufferSize = inNumberFrames * bytesPerFrame

        var bufferList = AudioBufferList(
            mNumberBuffers: 1,
            mBuffers: AudioBuffer(
                mNumberChannels: channelCount,
                mDataByteSize: bufferSize,
                mData: renderBuf
            )
        )

        // Render audio from the input (draining HAL cleanly even during passive standby)
        let status = AudioUnitRender(
            audioUnit,
            ioActionFlags,
            inTimeStamp,
            inBusNumber,
            inNumberFrames,
            &bufferList
        )

        if status != noErr {
            if isCapturing {
                lastRenderErrorStatus.store(status, ordering: .releasing)
                failedRenderCallbacks.wrappingIncrement(ordering: .relaxed)
            }
            return status
        }

        if !isCapturing {
            // Passive standby: record liveness heartbeat so hot-start can verify SCO hasn't silently stalled.
            let nowNs = clock_gettime_nsec_np(CLOCK_UPTIME_RAW)
            lastStandbyRenderUptimeNs.store(nowNs, ordering: .releasing)
            if bufferHasLiveSignal(&bufferList, frameCount: inNumberFrames) {
                lastStandbyNonZeroUptimeNs.store(nowNs, ordering: .releasing)
            }
            return noErr
        }

        processCapturedRenderBuffer(
            &bufferList,
            frameCount: inNumberFrames,
            inputSampleRate: inputSampleRate
        )

        return noErr
    }

    func processCapturedRenderBuffer(
        _ bufferList: inout AudioBufferList,
        frameCount: UInt32,
        inputSampleRate: Double
    ) {
        capturedCallbacks.wrappingIncrement(ordering: .releasing)

        let metrics = measureBuffer(&bufferList, frameCount: frameCount)
        let hasLiveSignal = metrics.peak > Self.liveSignalPeakThreshold

        if hasLiveSignal {
            nonZeroSignalCallbacks.wrappingIncrement(ordering: .releasing)
            if awaitingLiveSignal.load(ordering: .acquiring) {
                awaitingLiveSignal.store(false, ordering: .releasing)
            }
        } else if awaitingLiveSignal.load(ordering: .acquiring) {
            // Pre-SCO Bluetooth warmup buffers are pure digital silence:
            // suppress WAV/streaming output and keep meters flat until real audio arrives
            // (or the bounded silence ceiling releases the gate).
            return
        }

        averagePowerBits.store(metrics.avgDb.bitPattern, ordering: .relaxed)
        peakPowerBits.store(metrics.peakDb.bitPattern, ordering: .relaxed)

        enqueueInputBuffer(
            &bufferList,
            frameCount: frameCount,
            inputSampleRate: inputSampleRate
        )
    }

    private func bufferHasLiveSignal(_ bufferList: inout AudioBufferList, frameCount: UInt32) -> Bool {
        guard let data = bufferList.mBuffers.mData, frameCount > 0 else { return false }
        let totalSamples = Int(frameCount) * Int(bufferList.mBuffers.mNumberChannels)
        guard totalSamples > 0 else { return false }

        let samples = data.assumingMemoryBound(to: Float32.self)
        for i in 0..<totalSamples {
            let raw = samples[i]
            if raw.isFinite && abs(raw) > Self.liveSignalPeakThreshold {
                return true
            }
        }
        return false
    }

    private func measureBuffer(
        _ bufferList: inout AudioBufferList,
        frameCount: UInt32
    ) -> (avgDb: Float, peakDb: Float, peak: Float) {
        guard let data = bufferList.mBuffers.mData, frameCount > 0 else {
            return (-160.0, -160.0, 0.0)
        }

        let samples = data.assumingMemoryBound(to: Float32.self)
        let channelCount = Int(bufferList.mBuffers.mNumberChannels)
        let totalSamples = Int(frameCount) * channelCount

        guard totalSamples > 0 else {
            return (-160.0, -160.0, 0.0)
        }

        var sum: Float = 0.0
        var peak: Float = 0.0

        for i in 0..<totalSamples {
            let raw = samples[i]
            guard raw.isFinite else { continue }
            let sample = abs(raw)
            sum += sample * sample
            if sample > peak {
                peak = sample
            }
        }

        let rms = sqrt(sum / Float(totalSamples))
        let avgDb = 20.0 * log10(max(rms, 0.000001))
        let peakDb = 20.0 * log10(max(peak, 0.000001))
        return (avgDb, peakDb, peak)
    }

    func enqueueInputBuffer(
        _ inputBuffer: inout AudioBufferList,
        frameCount: UInt32,
        inputSampleRate: Double
    ) {
        guard !inputBufferSlots.isEmpty,
            let inputData = inputBuffer.mBuffers.mData
        else {
            return
        }

        let channelCount = inputBuffer.mBuffers.mNumberChannels
        let sampleCount = frameCount * channelCount

        guard sampleCount <= inputBufferCapacitySamples else {
            droppedInputBuffersCapacity.wrappingIncrement(ordering: .relaxed)
            return
        }

        let writeIndex = inputWriteIndex.load(ordering: .relaxed)
        let readIndex = inputReadIndex.load(ordering: .acquiring)
        guard writeIndex - readIndex < UInt64(inputBufferSlots.count) else {
            droppedInputBuffersBackpressure.wrappingIncrement(ordering: .relaxed)
            return
        }

        let slot = inputBufferSlots[Int(writeIndex % UInt64(inputBufferSlots.count))]
        slot.frameCount = frameCount
        slot.channelCount = channelCount
        slot.sampleRate = inputSampleRate

        let inputSamples = inputData.assumingMemoryBound(to: Float32.self)
        slot.samples.update(from: inputSamples, count: Int(sampleCount))

        inputWriteIndex.store(writeIndex + 1, ordering: .releasing)
        scheduleAudioProcessing()
    }

    private func scheduleAudioProcessing() {
        let wasScheduled = audioProcessingScheduled.exchange(true, ordering: .acquiringAndReleasing)
        guard !wasScheduled else { return }

        audioProcessingQueue.async { [weak self] in
            self?.processQueuedInputBuffers()
        }
    }

    private func processQueuedInputBuffers(maxBuffers: Int? = nil) {
        var processedBuffers = 0

        while maxBuffers.map({ processedBuffers < $0 }) ?? true {
            let readIndex = inputReadIndex.load(ordering: .relaxed)
            let writeIndex = inputWriteIndex.load(ordering: .acquiring)

            guard readIndex < writeIndex, !inputBufferSlots.isEmpty else {
                audioProcessingScheduled.store(false, ordering: .releasing)

                let latestReadIndex = inputReadIndex.load(ordering: .acquiring)
                let latestWriteIndex = inputWriteIndex.load(ordering: .acquiring)
                if latestReadIndex < latestWriteIndex {
                    scheduleAudioProcessing()
                }
                return
            }

            let slot = inputBufferSlots[Int(readIndex % UInt64(inputBufferSlots.count))]
            output.append(
                inputSamples: slot.samples,
                frameCount: slot.frameCount,
                inputChannels: slot.channelCount,
                inputSampleRate: slot.sampleRate,
                onChunk: onAudioChunk
            )
            inputReadIndex.store(readIndex + 1, ordering: .releasing)
            processedBuffers += 1
        }

        if maxBuffers != nil,
            inputReadIndex.load(ordering: .acquiring) < inputWriteIndex.load(ordering: .acquiring)
        {
            scheduleAudioProcessing()
        }
    }

    private func drainAudioProcessingQueue() {
        if DispatchQueue.getSpecific(key: audioProcessingQueueKey) != nil {
            processQueuedInputBuffers()
        } else {
            audioProcessingQueue.sync {
                processQueuedInputBuffers()
            }
        }
    }

    private func waitForRenderCallbacksToFinish() {
        while renderCallbacksInFlight.load(ordering: .acquiring) > 0 {
            usleep(200)
        }
    }

    private func waitForCaptureCallbacksToFinish() {
        while captureCallbacksInFlight.load(ordering: .sequentiallyConsistent) > 0 {
            usleep(200)
        }
    }

    private func logDroppedInputBufferCounters(context: String) {
        let backpressureDrops = droppedInputBuffersBackpressure.exchange(0, ordering: .acquiringAndReleasing)
        let capacityDrops = droppedInputBuffersCapacity.exchange(0, ordering: .acquiringAndReleasing)

        if backpressureDrops > 0 || capacityDrops > 0 {
            logger.warning(
                "🎙️ Dropped input buffers context=\(context, privacy: .public) backpressure=\(backpressureDrops, privacy: .public) capacity=\(capacityDrops, privacy: .public)"
            )
        }
    }

    private func resetAudioProcessingState() {
        inputWriteIndex.store(0, ordering: .relaxed)
        inputReadIndex.store(0, ordering: .relaxed)
        audioProcessingScheduled.store(false, ordering: .relaxed)
    }

    private func renderFrameCapacity(for deviceID: AudioDeviceID) -> UInt32 {
        max(maxFramesPerRender, getBufferFrameSize(deviceID: deviceID) ?? maxFramesPerRender)
    }

    // MARK: - Device Info Logging

    private func logDeviceDetails(deviceID: AudioDeviceID) {
        // Get device name
        let deviceName =
            getDeviceStringProperty(deviceID: deviceID, selector: kAudioDevicePropertyDeviceNameCFString) ?? "Unknown"

        // Get device UID
        let deviceUID =
            getDeviceStringProperty(deviceID: deviceID, selector: kAudioDevicePropertyDeviceUID) ?? "Unknown"

        // Get transport type
        let transportType = getTransportType(deviceID: deviceID)

        // Get manufacturer
        let manufacturer =
            getDeviceStringProperty(deviceID: deviceID, selector: kAudioDevicePropertyDeviceManufacturerCFString)
            ?? "Unknown"

        logger.notice("🎙️ Device info: name=\(deviceName, privacy: .private), uid=\(deviceUID, privacy: .private)")
        logger.notice(
            "🎙️ Device details: transport=\(transportType, privacy: .public), manufacturer=\(manufacturer, privacy: .public)"
        )

        // Get buffer frame size
        if let bufferSize = getBufferFrameSize(deviceID: deviceID) {
            let latencyMs = (Double(bufferSize) / 48000.0) * 1000.0  // Approximate latency assuming 48kHz
            logger.notice(
                "🎙️ Buffer size: \(bufferSize, privacy: .public) frames, ~latency: \(String(format: "%.1f", latencyMs), privacy: .public)ms"
            )
        }
    }

    private func getDeviceStringProperty(deviceID: AudioDeviceID, selector: AudioObjectPropertySelector) -> String? {
        var address = AudioObjectPropertyAddress(
            mSelector: selector,
            mScope: kAudioObjectPropertyScopeGlobal,
            mElement: kAudioObjectPropertyElementMain
        )

        var property: Unmanaged<CFString>?
        var propertySize = UInt32(MemoryLayout.size(ofValue: property))

        let status = AudioObjectGetPropertyData(
            deviceID,
            &address,
            0,
            nil,
            &propertySize,
            &property
        )

        if status == noErr {
            return property?.takeRetainedValue() as String?
        }
        return nil
    }

    private func getTransportType(deviceID: AudioDeviceID) -> String {
        var address = AudioObjectPropertyAddress(
            mSelector: kAudioDevicePropertyTransportType,
            mScope: kAudioObjectPropertyScopeGlobal,
            mElement: kAudioObjectPropertyElementMain
        )

        var transportType: UInt32 = 0
        var propertySize = UInt32(MemoryLayout<UInt32>.size)

        let status = AudioObjectGetPropertyData(
            deviceID,
            &address,
            0,
            nil,
            &propertySize,
            &transportType
        )

        if status != noErr {
            return "Unknown"
        }

        switch transportType {
        case kAudioDeviceTransportTypeBuiltIn:
            return "Built-in"
        case kAudioDeviceTransportTypeUSB:
            return "USB"
        case kAudioDeviceTransportTypeBluetooth:
            return "Bluetooth"
        case kAudioDeviceTransportTypeBluetoothLE:
            return "Bluetooth LE"
        case kAudioDeviceTransportTypeAggregate:
            return "Aggregate"
        case kAudioDeviceTransportTypeVirtual:
            return "Virtual"
        case kAudioDeviceTransportTypePCI:
            return "PCI"
        case kAudioDeviceTransportTypeFireWire:
            return "FireWire"
        case kAudioDeviceTransportTypeDisplayPort:
            return "DisplayPort"
        case kAudioDeviceTransportTypeHDMI:
            return "HDMI"
        case kAudioDeviceTransportTypeAVB:
            return "AVB"
        case kAudioDeviceTransportTypeThunderbolt:
            return "Thunderbolt"
        default:
            return "Other (\(transportType))"
        }
    }

    private func getBufferFrameSize(deviceID: AudioDeviceID) -> UInt32? {
        var address = AudioObjectPropertyAddress(
            mSelector: kAudioDevicePropertyBufferFrameSize,
            mScope: kAudioObjectPropertyScopeGlobal,
            mElement: kAudioObjectPropertyElementMain
        )

        var bufferSize: UInt32 = 0
        var propertySize = UInt32(MemoryLayout<UInt32>.size)

        let status = AudioObjectGetPropertyData(
            deviceID,
            &address,
            0,
            nil,
            &propertySize,
            &bufferSize
        )

        return status == noErr ? bufferSize : nil
    }

    private func getPreferredInputChannels(deviceID: AudioDeviceID) -> [UInt32]? {
        var address = AudioObjectPropertyAddress(
            mSelector: kAudioDevicePropertyPreferredChannelsForStereo,
            mScope: kAudioDevicePropertyScopeInput,
            mElement: kAudioObjectPropertyElementMain
        )
        guard AudioObjectHasProperty(deviceID, &address) else { return nil }

        var channels = [UInt32](repeating: 0, count: 2)
        var propertySize = UInt32(MemoryLayout<UInt32>.size * channels.count)
        let status = channels.withUnsafeMutableBytes { bytes in
            AudioObjectGetPropertyData(
                deviceID,
                &address,
                0,
                nil,
                &propertySize,
                bytes.baseAddress!
            )
        }

        return status == noErr ? channels : nil
    }

    /// Checks if a device is currently available using Apple's kAudioDevicePropertyDeviceIsAlive
    private func isDeviceAvailable(_ deviceID: AudioDeviceID) -> Bool {
        var address = AudioObjectPropertyAddress(
            mSelector: kAudioDevicePropertyDeviceIsAlive,
            mScope: kAudioObjectPropertyScopeGlobal,
            mElement: kAudioObjectPropertyElementMain
        )

        var isAlive: UInt32 = 0
        var propertySize = UInt32(MemoryLayout<UInt32>.size)

        let status = AudioObjectGetPropertyData(
            deviceID,
            &address,
            0,
            nil,
            &propertySize,
            &isAlive
        )

        return status == noErr && isAlive == 1
    }
}

// MARK: - Error Types

enum CoreAudioRecorderError: LocalizedError {
    case audioUnitNotFound
    case audioUnitNotInitialized
    case deviceNotAvailable
    case failedToCreateAudioUnit(status: OSStatus)
    case failedToEnableInput(status: OSStatus)
    case failedToDisableOutput(status: OSStatus)
    case failedToSetDevice(status: OSStatus)
    case failedToGetDeviceFormat(status: OSStatus)
    case failedToSetFormat(status: OSStatus)
    case failedToSetCallback(status: OSStatus)
    case failedToCreateFile(status: OSStatus)
    case failedToSetFileFormat(status: OSStatus)
    case failedToInitialize(status: OSStatus)
    case failedToStart(status: OSStatus)
    case captureStartTimedOut
    case captureFormatChangedDuringStart
    case renderFailedDuringStart(status: OSStatus)

    var status: OSStatus? {
        switch self {
        case .audioUnitNotFound, .audioUnitNotInitialized, .deviceNotAvailable,
            .captureStartTimedOut, .captureFormatChangedDuringStart:
            return nil
        case .failedToCreateAudioUnit(let status), .failedToEnableInput(let status),
            .failedToDisableOutput(let status), .failedToSetDevice(let status),
            .failedToGetDeviceFormat(let status), .failedToSetFormat(let status),
            .failedToSetCallback(let status), .failedToCreateFile(let status),
            .failedToSetFileFormat(let status), .failedToInitialize(let status),
            .failedToStart(let status), .renderFailedDuringStart(let status):
            return status
        }
    }

    /// True when coreaudiod has stopped answering and macOS audio needs a restart.
    static func isAudioSystemNotRunning(_ error: Error) -> Bool {
        (error as? CoreAudioRecorderError)?.status == kAudioHardwareNotRunningError
    }

    var errorDescription: String? {
        switch self {
        case .audioUnitNotFound:
            return String(localized: "HAL Output AudioUnit not found")
        case .audioUnitNotInitialized:
            return String(localized: "AudioUnit not initialized")
        case .deviceNotAvailable:
            return String(localized: "Audio device is no longer available")
        case .captureStartTimedOut:
            return String(localized: "Microphone did not deliver audio frames in time")
        case .captureFormatChangedDuringStart:
            return String(localized: "Microphone stream format changed during startup")
        case .renderFailedDuringStart(let status):
            return String(format: String(localized: "AudioUnit render failed during startup: %lld"), Int64(status))
        case .failedToCreateAudioUnit(let status):
            return String(format: String(localized: "Failed to create AudioUnit: %lld"), Int64(status))
        case .failedToEnableInput(let status):
            return String(format: String(localized: "Failed to enable input: %lld"), Int64(status))
        case .failedToDisableOutput(let status):
            return String(format: String(localized: "Failed to disable output: %lld"), Int64(status))
        case .failedToSetDevice(let status):
            return String(format: String(localized: "Failed to set input device: %lld"), Int64(status))
        case .failedToGetDeviceFormat(let status):
            return String(format: String(localized: "Failed to get device format: %lld"), Int64(status))
        case .failedToSetFormat(let status):
            return String(format: String(localized: "Failed to set audio format: %lld"), Int64(status))
        case .failedToSetCallback(let status):
            return String(format: String(localized: "Failed to set input callback: %lld"), Int64(status))
        case .failedToCreateFile(let status):
            return String(format: String(localized: "Failed to create audio file: %lld"), Int64(status))
        case .failedToSetFileFormat(let status):
            return String(format: String(localized: "Failed to set file format: %lld"), Int64(status))
        case .failedToInitialize(let status):
            return String(format: String(localized: "Failed to initialize AudioUnit: %lld"), Int64(status))
        case .failedToStart(let status):
            return String(format: String(localized: "Failed to start AudioUnit: %lld"), Int64(status))
        }
    }
}
