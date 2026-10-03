import Foundation
import ScreenCaptureKit
import CoreImage
import CoreMedia
import ImageIO

// Screen capture, tuned to be cheap on an old Mac:
//  - a display is captured only while a phone is polling it; ~10s after the
//    last request the SCStream is stopped and nothing runs at all;
//  - the stream is capped at a low frame rate (default 1 fps) and WindowServer
//    only hands us a frame when pixels actually changed;
//  - frames are kept as the raw pixel buffer and JPEG-encoded only on request,
//    cropped to the area the phone is looking at and scaled to its pixel size;
//  - a waiting phone is only woken when the changed (dirty) area overlaps the
//    area it is looking at, so a ticking clock elsewhere costs no traffic.

/// What to capture: a whole display, or one window (works even when it is covered).
enum CaptureSource: Hashable {
    case display(CGDirectDisplayID)
    case window(CGWindowID)
}

struct FrameRequest {
    /// Sequence number the client already has; -1 = "send the current frame now".
    var after: Int
    /// Area of the display in pixels (top-left origin); nil = whole display.
    var crop: CGRect?
    /// Width of the JPEG to produce; never upscaled past the crop.
    var outputWidth: Int
    var quality: Double
    /// Lossless PNG instead of JPEG (snapshots).
    var png = false
}

struct EncodedFrame {
    let seq: Int
    let image: Data         // JPEG, or PNG when requested
    let captured: Date
    let rect: CGRect        // the crop actually used, display pixels
    let sourceSize: CGSize  // whole display / window, pixels
}

enum FrameResult {
    case frame(EncodedFrame)
    case timeout
    case failed(String)
}

final class StreamHub {
    static let pollTimeout: TimeInterval = 25
    static let idleTimeout: TimeInterval = 10

    /// Max capture rate. `defaults write com.local.screenpeek fps 2` to change.
    static var maxFPS: Int32 {
        let fps = UserDefaults.standard.integer(forKey: "fps")
        return (1...15).contains(fps) ? Int32(fps) : 1
    }

    /// Called on the main queue when capture starts (true) or stops (false).
    var onWatchingChanged: ((Bool) -> Void)?

    fileprivate let queue = DispatchQueue(label: "screenpeek.capture")
    fileprivate static let encodeQueue = DispatchQueue(label: "screenpeek.encode", qos: .utility)
    fileprivate private(set) var lastSeq = 0
    private var streams: [CaptureSource: SourceStream] = [:]
    private var watching = false
    private var idleTimer: DispatchSourceTimer?

    init() {
        let timer = DispatchSource.makeTimerSource(queue: queue)
        timer.schedule(deadline: .now() + 5, repeating: 5)
        timer.setEventHandler { [weak self] in self?.stopIdleStreams() }
        timer.resume()
        idleTimer = timer
    }

    func frame(_ source: CaptureSource, _ request: FrameRequest,
               completion: @escaping (FrameResult) -> Void) {
        queue.async {
            let stream = self.streams[source] ?? {
                let stream = SourceStream(source: source, hub: self)
                self.streams[source] = stream
                return stream
            }()
            stream.request(request, completion: completion)
            self.updateWatching()
        }
    }

    fileprivate func takeSeq() -> Int {
        lastSeq += 1
        return lastSeq
    }

    private func stopIdleStreams() {
        let now = Date()
        for (source, stream) in streams
        where !stream.hasWaiters && now.timeIntervalSince(stream.lastRequest) > StreamHub.idleTimeout {
            stream.stop()
            streams[source] = nil   // windows come and go; don't keep one entry per window forever
        }
        updateWatching()
    }

    fileprivate func updateWatching() {
        let now = streams.values.contains { $0.isRunning }
        guard now != watching else { return }
        watching = now
        DispatchQueue.main.async { self.onWatchingChanged?(now) }
    }
}

/// One display's or window's capture. All state lives on `hub.queue`.
private final class SourceStream: NSObject, SCStreamOutput, SCStreamDelegate {
    private struct Latest {
        let seq: Int
        let buffer: CVPixelBuffer
        let captured: Date
        let size: CGSize
    }

    private final class Waiter {
        let request: FrameRequest
        let completion: (FrameResult) -> Void
        var timeout: DispatchWorkItem?
        init(_ request: FrameRequest, _ completion: @escaping (FrameResult) -> Void) {
            self.request = request
            self.completion = completion
        }
    }

    let source: CaptureSource
    private unowned let hub: StreamHub
    private var queue: DispatchQueue { hub.queue }

    private var stream: SCStream?
    private var starting = false
    private var latest: Latest?
    private var cached: (key: String, frame: EncodedFrame)?
    private var waiters: [Waiter] = []
    private var pixelsPerPoint: CGFloat = 1

    // Dirty rects of recent frames. Every frame of this stream with seq > historyFloor
    // is in `history`, so "did anything inside my crop change since seq N?" is exact.
    private var history: [(seq: Int, dirty: [CGRect]?)] = []
    private var historyFloor = 0
    private static let historyLimit = 120

    private(set) var lastRequest = Date()
    var isRunning: Bool { stream != nil || starting }
    var hasWaiters: Bool { !waiters.isEmpty }

    init(source: CaptureSource, hub: StreamHub) {
        self.source = source
        self.hub = hub
    }

    // MARK: Requests

    func request(_ request: FrameRequest, completion: @escaping (FrameResult) -> Void) {
        lastRequest = Date()
        if !isRunning { start() }

        if let latest = latest, changed(since: request.after, in: request.crop) {
            deliver(latest, request, to: completion)
            return
        }
        let waiter = Waiter(request, completion)
        let timeout = DispatchWorkItem { [weak self, weak waiter] in
            guard let self = self, let waiter = waiter else { return }
            self.waiters.removeAll { $0 === waiter }
            waiter.completion(.timeout)
        }
        waiter.timeout = timeout
        waiters.append(waiter)
        queue.asyncAfter(deadline: .now() + StreamHub.pollTimeout, execute: timeout)
    }

    private func changed(since after: Int, in crop: CGRect?) -> Bool {
        guard let latest = latest, latest.seq > after else { return false }
        if after < historyFloor { return true }
        guard let crop = crop else { return true }
        // Dirty rects should be in buffer pixels; also test the crop in points so
        // a mismatch can only cause an extra frame, never a missed one.
        let cropInPoints = CGRect(x: crop.minX / pixelsPerPoint, y: crop.minY / pixelsPerPoint,
                                  width: crop.width / pixelsPerPoint, height: crop.height / pixelsPerPoint)
        for entry in history where entry.seq > after {
            guard let dirty = entry.dirty else { return true }
            if dirty.contains(where: { $0.intersects(crop) || $0.intersects(cropInPoints) }) { return true }
        }
        return false
    }

    private func deliver(_ frame: Latest, _ request: FrameRequest,
                         to completion: @escaping (FrameResult) -> Void) {
        let bounds = CGRect(origin: .zero, size: frame.size)
        let rect = (request.crop ?? bounds).integral.intersection(bounds)
        guard !rect.isEmpty else { completion(.failed("Empty crop")); return }
        let outputWidth = max(16, min(request.outputWidth, Int(rect.width)))

        let key = "\(frame.seq) \(rect) \(outputWidth) \(request.quality) \(request.png)"
        if let cached = cached, cached.key == key {
            completion(.frame(cached.frame))
            return
        }
        StreamHub.encodeQueue.async { [weak self] in
            guard let image = ImageEncoder.encode(frame.buffer, crop: rect, outputWidth: outputWidth,
                                                  quality: request.quality, png: request.png) else {
                completion(.failed("Image encoding failed"))
                return
            }
            let encoded = EncodedFrame(seq: frame.seq, image: image, captured: frame.captured,
                                       rect: rect, sourceSize: frame.size)
            completion(.frame(encoded))
            self?.queue.async {
                if self?.latest?.seq == frame.seq { self?.cached = (key, encoded) }
            }
        }
    }

    // MARK: Capture lifecycle

    private func start() {
        starting = true
        historyFloor = hub.lastSeq
        history = []
        // Off-screen windows too: a window on another Space can still be captured.
        SCShareableContent.getExcludingDesktopWindows(false, onScreenWindowsOnly: false) { [weak self] content, error in
            guard let self = self else { return }
            self.queue.async { self.configure(content, error) }
        }
    }

    private func configure(_ content: SCShareableContent?, _ error: Error?) {
        guard starting else { return }   // stopped while we were asking
        let config = SCStreamConfiguration()
        let filter: SCContentFilter
        switch source {
        case .display(let displayID):
            guard let display = content?.displays.first(where: { $0.displayID == displayID }) else {
                fail(error?.localizedDescription ?? "Display \(displayID) not found")
                return
            }
            // Native pixels, so zooming in on the phone stays sharp.
            if let mode = CGDisplayCopyDisplayMode(displayID) {
                config.width = mode.pixelWidth
                config.height = mode.pixelHeight
            } else {
                config.width = display.width
                config.height = display.height
            }
            pixelsPerPoint = max(1, CGFloat(config.width) / CGFloat(max(1, display.width)))
            filter = SCContentFilter(display: display, excludingWindows: [])

        case .window(let windowID):
            guard let window = content?.windows.first(where: { $0.windowID == windowID }) else {
                fail(error?.localizedDescription ?? "That window is gone (closed?)")
                return
            }
            pixelsPerPoint = SourceStream.backingScale(at: window.frame)
            config.width = max(16, Int(window.frame.width * pixelsPerPoint))
            config.height = max(16, Int(window.frame.height * pixelsPerPoint))
            filter = SCContentFilter(desktopIndependentWindow: window)
        }
        config.minimumFrameInterval = CMTime(value: 1, timescale: StreamHub.maxFPS)
        config.queueDepth = 3
        config.showsCursor = false   // a moving pointer would only cost frames
        config.pixelFormat = kCVPixelFormatType_32BGRA

        let stream = SCStream(filter: filter, configuration: config, delegate: self)
        do {
            try stream.addStreamOutput(self, type: .screen, sampleHandlerQueue: queue)
        } catch {
            fail(error.localizedDescription)
            return
        }
        self.stream = stream
        stream.startCapture { [weak self] error in
            guard let self = self else { return }
            self.queue.async {
                self.starting = false
                if let error = error, stream === self.stream {
                    self.stream = nil
                    self.fail(error.localizedDescription)
                }
                self.hub.updateWatching()
            }
        }
    }

    /// Pixels per point of the display showing the middle of `frame` (global, top-left origin).
    private static func backingScale(at frame: CGRect) -> CGFloat {
        var displayID: CGDirectDisplayID = 0
        var count: UInt32 = 0
        let center = CGPoint(x: frame.midX, y: frame.midY)
        if CGGetDisplaysWithPoint(center, 1, &displayID, &count) != .success || count == 0 {
            displayID = CGMainDisplayID()
        }
        guard let mode = CGDisplayCopyDisplayMode(displayID), mode.width > 0 else { return 1 }
        return max(1, CGFloat(mode.pixelWidth) / CGFloat(mode.width))
    }

    func stop() {
        stream?.stopCapture(completionHandler: nil)
        stream = nil
        starting = false
        latest = nil
        cached = nil
        history = []
    }

    private func fail(_ message: String) {
        starting = false
        let pending = waiters
        waiters = []
        for waiter in pending {
            waiter.timeout?.cancel()
            waiter.completion(.failed(message))
        }
        hub.updateWatching()
    }

    // MARK: SCStreamOutput / SCStreamDelegate (called on `queue`, except didStop)

    func stream(_ stream: SCStream, didOutputSampleBuffer sampleBuffer: CMSampleBuffer,
                of type: SCStreamOutputType) {
        guard type == .screen, stream === self.stream, sampleBuffer.isValid,
              let infos = CMSampleBufferGetSampleAttachmentsArray(sampleBuffer, createIfNecessary: false)
                as? [[SCStreamFrameInfo: Any]],
              let info = infos.first,
              let rawStatus = info[.status] as? Int,
              SCFrameStatus(rawValue: rawStatus) == .complete,
              let buffer = sampleBuffer.imageBuffer else { return }

        let dirty = (info[.dirtyRects] as? [NSDictionary])?
            .compactMap { CGRect(dictionaryRepresentation: $0 as CFDictionary) }
        let size = CGSize(width: CVPixelBufferGetWidth(buffer), height: CVPixelBufferGetHeight(buffer))
        let frame = Latest(seq: hub.takeSeq(), buffer: buffer, captured: Date(), size: size)
        latest = frame
        cached = nil
        history.append((frame.seq, dirty))
        if history.count > SourceStream.historyLimit {
            historyFloor = history.removeFirst().seq
        }

        let ready = waiters.filter { changed(since: $0.request.after, in: $0.request.crop) }
        guard !ready.isEmpty else { return }
        waiters.removeAll { waiter in ready.contains { $0 === waiter } }
        for waiter in ready {
            waiter.timeout?.cancel()
            deliver(frame, waiter.request, to: waiter.completion)
        }
    }

    func stream(_ stream: SCStream, didStopWithError error: Error) {
        queue.async {
            guard stream === self.stream else { return }
            self.stop()
            self.fail(error.localizedDescription)
        }
    }
}

enum ImageEncoder {
    private static let context = CIContext(options: [.cacheIntermediates: false])
    private static let sRGB = CGColorSpace(name: CGColorSpace.sRGB)!

    /// `crop` is in buffer pixels with a top-left origin.
    static func encode(_ buffer: CVPixelBuffer, crop: CGRect, outputWidth: Int,
                       quality: Double, png: Bool) -> Data? {
        let full = CIImage(cvPixelBuffer: buffer)
        // Core Image has a bottom-left origin.
        let ciRect = CGRect(x: crop.minX, y: full.extent.height - crop.maxY,
                            width: crop.width, height: crop.height)
        var image = full.cropped(to: ciRect)
            .transformed(by: CGAffineTransform(translationX: -ciRect.minX, y: -ciRect.minY))

        let scale = min(1, CGFloat(outputWidth) / crop.width)
        if scale < 1 {
            image = image.applyingFilter("CILanczosScaleTransform", parameters: [
                kCIInputScaleKey: scale,
                kCIInputAspectRatioKey: 1.0,
            ])
            image = image.cropped(to: CGRect(x: 0, y: 0,
                                             width: floor(crop.width * scale),
                                             height: floor(crop.height * scale)))
        }
        if png {
            return context.pngRepresentation(of: image, format: .RGBA8, colorSpace: sRGB, options: [:])
        }
        let key = CIImageRepresentationOption(rawValue: kCGImageDestinationLossyCompressionQuality as String)
        return context.jpegRepresentation(of: image, colorSpace: sRGB, options: [key: quality])
    }
}
