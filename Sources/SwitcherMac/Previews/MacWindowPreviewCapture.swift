import CoreGraphics
import CoreMedia
import CoreVideo
import Dispatch
@preconcurrency import ScreenCaptureKit
import Synchronization
import SwitcherCore

/// Streams small live frames of on-screen windows with ScreenCaptureKit.
/// Each call to `start` begins a new capture session and ends the previous one.
@MainActor
public final class MacWindowPreviewCapture {
    /// The largest frame size in pixels. Frames keep the window's aspect ratio.
    public static let maxFrameSize = CGSize(width: 400, height: 240)
    /// The fastest rate for each window. Unchanged windows send no new frames.
    public static let framesPerSecond: Int32 = 5

    private var session: CaptureSession?

    public init() {}

    /// Checks Screen Recording access off the main thread, then captures the windows.
    /// `onAccess` reports the access check. `onFrame` receives copied frames.
    /// Both run on the main actor. Windows that are not on screen are skipped.
    public func start(
        windows: [WindowID],
        onAccess: @escaping @MainActor (Bool) -> Void,
        onFrame: @escaping @MainActor (WindowID, CGImage) -> Void
    ) {
        stop()
        let session = CaptureSession(onFrame: onFrame)
        self.session = session
        session.run(windows: windows, onAccess: onAccess)
    }

    /// Stops every stream of the current session. Late frames are dropped.
    public func stop() {
        session?.cancel()
        session = nil
    }
}

@MainActor
private final class CaptureSession {
    private struct Capture {
        let stream: SCStream
        let output: FrameOutput
    }

    private let onFrame: @MainActor (WindowID, CGImage) -> Void
    private var cancelled = false
    private var task: Task<Void, Never>?
    private var captures: [Capture] = []

    init(onFrame: @escaping @MainActor (WindowID, CGImage) -> Void) {
        self.onFrame = onFrame
    }

    func run(windows: [WindowID], onAccess: @escaping @MainActor (Bool) -> Void) {
        task = Task { [weak self] in
            // The access check can take several milliseconds, so it stays off the main thread.
            let allowed = await Task.detached { CGPreflightScreenCaptureAccess() }.value
            onAccess(allowed)
            guard allowed, !windows.isEmpty, let self, !self.cancelled else { return }

            // Asking for shareable content without access can show a system prompt.
            // The check above prevents that.
            guard let content = try? await SCShareableContent.excludingDesktopWindows(
                true, onScreenWindowsOnly: true
            ), !self.cancelled else { return }

            var byNumber: [CGWindowID: SCWindow] = [:]
            for window in content.windows { byNumber[window.windowID] = window }
            for id in windows {
                guard let number = Self.windowNumber(id), let window = byNumber[number] else { continue }
                self.startStream(window: window, id: id)
            }
        }
    }

    func cancel() {
        cancelled = true
        task?.cancel()
        let captures = self.captures
        self.captures = []
        for capture in captures {
            capture.output.close()
            Task { try? await capture.stream.stopCapture() }
        }
    }

    private func startStream(window: SCWindow, id: WindowID) {
        let config = SCStreamConfiguration()
        let maxSize = MacWindowPreviewCapture.maxFrameSize
        let frame = window.frame
        let scale = min(maxSize.width / max(frame.width, 1), maxSize.height / max(frame.height, 1))
        config.width = max(2, Int((frame.width * scale).rounded()))
        config.height = max(2, Int((frame.height * scale).rounded()))
        config.minimumFrameInterval = CMTime(value: 1, timescale: MacWindowPreviewCapture.framesPerSecond)
        config.pixelFormat = kCVPixelFormatType_32BGRA
        config.colorSpaceName = CGColorSpace.sRGB
        config.showsCursor = false
        config.queueDepth = 3
        config.ignoreShadowsSingleWindow = true

        let output = FrameOutput(id: id, onFrame: onFrame)
        let stream = SCStream(
            filter: SCContentFilter(desktopIndependentWindow: window), configuration: config, delegate: output
        )
        do {
            try stream.addStreamOutput(output, type: .screen, sampleHandlerQueue: output.queue)
        } catch {
            return
        }
        captures.append(Capture(stream: stream, output: output))
        Task { [weak self] in
            // The session may have ended before this task ran. Skip starting the stream.
            if self?.cancelled ?? true {
                output.close()
                return
            }
            do {
                try await stream.startCapture()
            } catch {
                // The window may have closed. Its tile keeps the last frame.
                output.close()
                return
            }
            // The session may have ended while the stream was starting.
            if self?.cancelled ?? true {
                output.close()
                try? await stream.stopCapture()
            }
        }
    }

    private static func windowNumber(_ id: WindowID) -> CGWindowID? {
        // The window adapters build IDs as "pid:window number".
        guard let number = id.rawValue.split(separator: ":").last else { return nil }
        return CGWindowID(number)
    }
}

private final class FrameOutput: NSObject, SCStreamOutput, SCStreamDelegate, Sendable {
    let queue = DispatchQueue(label: "AlternativeTab.PreviewFrames", qos: .userInitiated)
    private let id: WindowID
    private let onFrame: @MainActor (WindowID, CGImage) -> Void
    private let closed = Mutex(false)

    init(id: WindowID, onFrame: @escaping @MainActor (WindowID, CGImage) -> Void) {
        self.id = id
        self.onFrame = onFrame
    }

    func close() {
        closed.withLock { $0 = true }
    }

    func stream(_ stream: SCStream, didOutputSampleBuffer sampleBuffer: CMSampleBuffer, of type: SCStreamOutputType) {
        guard type == .screen, !closed.withLock({ $0 }),
              Self.isComplete(sampleBuffer),
              let pixels = sampleBuffer.imageBuffer,
              let image = Self.copyImage(pixels) else { return }
        DispatchQueue.main.async { [self] in
            guard !closed.withLock({ $0 }) else { return }
            MainActor.assumeIsolated { onFrame(id, image) }
        }
    }

    func stream(_ stream: SCStream, didStopWithError error: any Error) {
        // The window closed or capture ended. Keep the last frame on screen.
        close()
    }

    private static func isComplete(_ sampleBuffer: CMSampleBuffer) -> Bool {
        guard let attachments = CMSampleBufferGetSampleAttachmentsArray(sampleBuffer, createIfNecessary: false)
                as? [[SCStreamFrameInfo: Any]],
              let raw = attachments.first?[.status] as? Int,
              let status = SCFrameStatus(rawValue: raw) else { return false }
        return status == .complete
    }

    /// Copies the pixels so the stream can reuse its buffer right away.
    private static func copyImage(_ pixels: CVPixelBuffer) -> CGImage? {
        guard CVPixelBufferLockBaseAddress(pixels, .readOnly) == kCVReturnSuccess else { return nil }
        defer { CVPixelBufferUnlockBaseAddress(pixels, .readOnly) }
        guard let base = CVPixelBufferGetBaseAddress(pixels),
              let colorSpace = CGColorSpace(name: CGColorSpace.sRGB) else { return nil }
        let width = CVPixelBufferGetWidth(pixels)
        let height = CVPixelBufferGetHeight(pixels)
        let bytesPerRow = CVPixelBufferGetBytesPerRow(pixels)
        let data = Data(bytes: base, count: bytesPerRow * height)
        guard let provider = CGDataProvider(data: data as CFData) else { return nil }
        return CGImage(
            width: width, height: height, bitsPerComponent: 8, bitsPerPixel: 32, bytesPerRow: bytesPerRow,
            space: colorSpace,
            bitmapInfo: CGBitmapInfo(rawValue: CGImageAlphaInfo.premultipliedFirst.rawValue)
                .union(.byteOrder32Little),
            provider: provider, decode: nil, shouldInterpolate: true, intent: .defaultIntent
        )
    }
}
