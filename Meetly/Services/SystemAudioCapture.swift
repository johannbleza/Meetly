import AppKit
import AVFoundation
import Foundation
import ScreenCaptureKit

@MainActor
final class SystemAudioCapture: NSObject, SCStreamOutput, SCStreamDelegate, SCContentSharingPickerObserver {
    private var stream: SCStream?
    private var isRunning = false
    private var pickerContinuation: CheckedContinuation<Void, Error>?
    private var isObservingPicker = false
    /// Echo cancellation needs the playback reference in capture order.
    private static let audioQueue = DispatchQueue(label: "Meetly.SystemAudio", qos: .userInteractive)

    /// The stream only wants audio, but ScreenCaptureKit logs an error for every video frame
    /// nothing takes; they're 2×2 pixels, once a second, and dropped here.
    private static let frameQueue = DispatchQueue(label: "Meetly.ScreenFrames", qos: .utility)

    /// Invoked on the ScreenCaptureKit sample-handler queue — keep handlers off the main actor.
    nonisolated(unsafe) var onBuffer: ((AVAudioPCMBuffer) -> Void)?

    func start() async throws {
        guard !isRunning else { return }
        try await startProgrammatic()
    }

    /// Presents the system content picker so the user can grant capture without Screen Recording TCC.
    func startViaContentPicker() async throws {
        guard !isRunning else { return }

        let picker = SCContentSharingPicker.shared
        if !isObservingPicker {
            picker.add(self)
            isObservingPicker = true
        }
        picker.isActive = true

        var pickerConfiguration = SCContentSharingPickerConfiguration()
        pickerConfiguration.allowedPickerModes = [.singleDisplay]
        if let bundleID = Bundle.main.bundleIdentifier {
            pickerConfiguration.excludedBundleIDs = [bundleID]
        }
        picker.defaultConfiguration = pickerConfiguration

        try await withCheckedThrowingContinuation { (continuation: CheckedContinuation<Void, Error>) in
            pickerContinuation = continuation
            picker.present(using: .display)
        }
    }

    func stop() async {
        if isObservingPicker {
            SCContentSharingPicker.shared.remove(self)
            isObservingPicker = false
        }
        SCContentSharingPicker.shared.isActive = false

        guard isRunning, let stream else { return }
        do {
            try await stream.stopCapture()
        } catch {
            // Best-effort stop.
        }
        self.stream = nil
        isRunning = false
    }

    // MARK: - Programmatic capture

    private func startProgrammatic() async throws {
        let content = try await SCShareableContent.excludingDesktopWindows(false, onScreenWindowsOnly: true)
        // `displays` isn't ordered by main display; prefer the screen the user is on.
        let preferredID = DisplayLocator.displayUnderPointer() ?? CGMainDisplayID()
        guard let display = content.displays.first(where: { $0.displayID == preferredID })
            ?? content.displays.first else {
            throw CaptureError.noDisplayAvailable
        }

        let excludingApps = content.applications.filter {
            $0.bundleIdentifier == Bundle.main.bundleIdentifier
        }
        let filter = SCContentFilter(display: display, excludingApplications: excludingApps, exceptingWindows: [])
        try await startStream(with: filter)
    }

    private func startStream(with filter: SCContentFilter) async throws {
        let configuration = makeStreamConfiguration()
        let stream = SCStream(filter: filter, configuration: configuration, delegate: self)
        try stream.addStreamOutput(self, type: .audio, sampleHandlerQueue: Self.audioQueue)
        try stream.addStreamOutput(self, type: .screen, sampleHandlerQueue: Self.frameQueue)
        try await stream.startCapture()
        self.stream = stream
        isRunning = true
    }

    private func makeStreamConfiguration() -> SCStreamConfiguration {
        let configuration = SCStreamConfiguration()
        configuration.capturesAudio = true
        configuration.excludesCurrentProcessAudio = true
        configuration.sampleRate = 48_000
        configuration.channelCount = 2
        configuration.width = 2
        configuration.height = 2
        configuration.minimumFrameInterval = CMTime(value: 1, timescale: 1)
        configuration.showsCursor = false
        return configuration
    }

    // MARK: - SCContentSharingPickerObserver

    func contentSharingPicker(_ picker: SCContentSharingPicker, didUpdateWith filter: SCContentFilter, for stream: SCStream?) {
        Task { @MainActor in
            do {
                if let stream {
                    try await stream.updateContentFilter(filter)
                    self.stream = stream
                    if !isRunning {
                        try await stream.startCapture()
                    }
                } else {
                    try await startStream(with: filter)
                }
                isRunning = true
                resumePickerContinuation()
            } catch {
                failPickerContinuation(error)
            }
        }
    }

    func contentSharingPicker(_ picker: SCContentSharingPicker, didCancelFor stream: SCStream?) {
        Task { @MainActor in
            failPickerContinuation(CaptureError.pickerCancelled)
        }
    }

    func contentSharingPickerStartDidFailWithError(_ error: Error) {
        Task { @MainActor in
            failPickerContinuation(error)
        }
    }

    private func resumePickerContinuation() {
        pickerContinuation?.resume()
        pickerContinuation = nil
    }

    private func failPickerContinuation(_ error: Error) {
        pickerContinuation?.resume(throwing: error)
        pickerContinuation = nil
    }

    // MARK: - SCStreamOutput

    nonisolated func stream(_ stream: SCStream, didOutputSampleBuffer sampleBuffer: CMSampleBuffer, of type: SCStreamOutputType) {
        guard type == .audio else { return }
        guard CMSampleBufferDataIsReady(sampleBuffer) else { return }

        guard let formatDescription = CMSampleBufferGetFormatDescription(sampleBuffer),
              let streamDescription = CMAudioFormatDescriptionGetStreamBasicDescription(formatDescription),
              let sourceFormat = AVAudioFormat(streamDescription: streamDescription) else {
            return
        }

        let frameCount = CMSampleBufferGetNumSamples(sampleBuffer)
        guard frameCount > 0,
              let sourceBuffer = AVAudioPCMBuffer(
                pcmFormat: sourceFormat,
                frameCapacity: AVAudioFrameCount(frameCount)
              ) else {
            return
        }

        sourceBuffer.frameLength = AVAudioFrameCount(frameCount)
        let copyStatus = CMSampleBufferCopyPCMDataIntoAudioBufferList(
            sampleBuffer,
            at: 0,
            frameCount: Int32(frameCount),
            into: sourceBuffer.mutableAudioBufferList
        )
        guard copyStatus == noErr else { return }
        onBuffer?(sourceBuffer)
    }

    enum CaptureError: LocalizedError {
        case noDisplayAvailable
        case pickerCancelled

        var errorDescription: String? {
            switch self {
            case .noDisplayAvailable:
                "No display available for system audio capture."
            case .pickerCancelled:
                ScreenCapturePermission.pickerCancelledMessage
            }
        }
    }
}

enum DisplayLocator {
    /// The display containing the mouse pointer, i.e. the screen the user is looking at.
    @MainActor
    static func displayUnderPointer() -> CGDirectDisplayID? {
        let location = NSEvent.mouseLocation
        let screen = NSScreen.screens.first { NSMouseInRect(location, $0.frame, false) } ?? NSScreen.main
        return (screen?.deviceDescription[NSDeviceDescriptionKey("NSScreenNumber")] as? NSNumber)?.uint32Value
    }
}
