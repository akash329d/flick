@preconcurrency import ScreenCaptureKit
import CoreMedia
import VideoToolbox

enum CaptureResult: @unchecked Sendable {
    case image(CGImage)
    /// Stage Manager has the window off stage: captures would be a skewed thumbnail. Keep the old picture.
    case offStage
    case failed
}

/// Serializes ScreenCaptureKit work: at most two captures at once, a cached SCShareableContent,
/// and a 5 s cap on every call because a hung call can't be cancelled and would block the queue.
final class CaptureEngine: @unchecked Sendable {
    struct Job {
        let wid: CGWindowID
        let pixelSize: CGSize
        let key: String
        let completion: @Sendable (CaptureResult) -> Void
    }

    private let queue = DispatchQueue(label: "capture", qos: .userInitiated)
    private var content: SCShareableContent?
    private var contentStale = true
    private var fetchWaiters: [@Sendable () -> Void] = []
    private var fetching = false
    private var lastFetch = Date.distantPast
    private var pending: [Job] = []
    private var running: Set<String> = []
    private let maxConcurrent = 2

    /// Queues a capture. A job with the same key that has not started yet is replaced.
    /// `urgent` jobs (the full-size picture) jump the queue.
    func capture(wid: CGWindowID, pixelSize: CGSize, key: String, urgent: Bool = false,
                 completion: @escaping @Sendable (CaptureResult) -> Void) {
        queue.async {
            let job = Job(wid: wid, pixelSize: pixelSize, key: key, completion: completion)
            // The newer job supersedes one not started yet; the window still gets captured once.
            self.pending.removeAll { $0.key == key }
            if urgent { self.pending.insert(job, at: 0) } else { self.pending.append(job) }
            self.pump()
        }
    }

    func isBusy(key: String) -> Bool { queue.sync { running.contains(key) || pending.contains { $0.key == key } } }

    /// Refetch SCShareableContent before the next capture (new or moved window, unlock…).
    func invalidateContent() { queue.async { self.contentStale = true } }

    /// Triggers the Screen Recording prompt if it hasn't been shown.
    func requestAccess(_ done: @escaping @Sendable (Bool) -> Void) {
        SCShareableContent.getExcludingDesktopWindows(false, onScreenWindowsOnly: true) { c, _ in done(c != nil) }
    }

    private func pump() {
        while running.count < maxConcurrent, let i = pending.firstIndex(where: { !running.contains($0.key) }) {
            let job = pending.remove(at: i)
            running.insert(job.key)
            run(job) { [weak self] result in
                guard let self else { return }
                self.queue.async {
                    self.running.remove(job.key)
                    job.completion(result)
                    self.pump()
                }
            }
        }
    }

    private func run(_ job: Job, done: @escaping @Sendable (CaptureResult) -> Void) {
        withWindow(job.wid) { window in
            guard let window else { done(.failed); return }
            if Self.isOffStage(job.wid) { done(.offStage); return }
            let filter = SCContentFilter(desktopIndependentWindow: window)
            self.screenshot(filter, size: job.pixelSize) { image in
                if let image {
                    done(Self.isOffStage(job.wid) ? .offStage : .image(image))
                } else {
                    self.queue.async { self.contentStale = true }
                    done(.failed)
                }
            }
        }
    }

    /// Finds the SCWindow, refetching the shareable content only when the window is unknown or after a failure.
    private func withWindow(_ wid: CGWindowID, _ body: @escaping @Sendable (SCWindow?) -> Void) {
        queue.async {
            if !self.contentStale, let w = self.content?.windows.first(where: { $0.windowID == wid }) {
                body(w); return
            }
            if Date().timeIntervalSince(self.lastFetch) < 0.3, !self.fetching {
                body(self.content?.windows.first(where: { $0.windowID == wid })); return
            }
            self.fetchWaiters.append {
                body(self.content?.windows.first(where: { $0.windowID == wid }))
            }
            guard !self.fetching else { return }
            self.fetching = true
            let once = Once()
            let finish: @Sendable (SCShareableContent?) -> Void = { c in
                guard once.claim() else { return }
                self.queue.async {
                    if let c { self.content = c; self.contentStale = false }
                    self.lastFetch = Date()
                    self.fetching = false
                    let waiters = self.fetchWaiters
                    self.fetchWaiters = []
                    waiters.forEach { $0() }
                }
            }
            SCShareableContent.getExcludingDesktopWindows(false, onScreenWindowsOnly: false) { c, _ in finish(c) }
            self.queue.asyncAfter(deadline: .now() + 5) { finish(nil) }
        }
    }

    /// captureScreenshot, falling back to captureSampleBuffer. captureImage is not tried: it fails the same
    /// way (-3811) for a full-screen window on another desktop.
    private func screenshot(_ filter: SCContentFilter, size: CGSize, done: @escaping @Sendable (CGImage?) -> Void) {
        let once = Once()
        let finish: @Sendable (CGImage?) -> Void = { img in if once.claim() { done(img) } }
        queue.asyncAfter(deadline: .now() + 5) { finish(nil) }

        let config = SCScreenshotConfiguration()
        config.width = max(1, Int(size.width))
        config.height = max(1, Int(size.height))
        config.showsCursor = false
        config.ignoreShadows = true
        SCScreenshotManager.captureScreenshot(contentFilter: filter, configuration: config) { output, _ in
            if let img = output?.sdrImage { finish(img); return }
            let sc = SCStreamConfiguration()
            sc.width = max(1, Int(size.width))
            sc.height = max(1, Int(size.height))
            sc.pixelFormat = kCVPixelFormatType_32BGRA
            sc.showsCursor = false
            sc.ignoreShadowsSingleWindow = true
            SCScreenshotManager.captureSampleBuffer(contentFilter: filter, configuration: sc) { buffer, _ in
                guard let buffer, let pixels = CMSampleBufferGetImageBuffer(buffer) else { finish(nil); return }
                var image: CGImage?
                VTCreateCGImageFromCVPixelBuffer(pixels, options: nil, imageOut: &image)
                finish(image)
            }
        }
    }

    /// Stage Manager: an off-stage window's kCGWindowBounds is narrower than its real bounds.
    static func isOffStage(_ wid: CGWindowID) -> Bool {
        guard let cg = CGInfo.describe([wid])[wid], let real = WindowServer.bounds(of: wid), real.width > 0 else { return false }
        return cg.bounds.width < real.width * 0.98
    }
}

/// A thread-safe one-shot flag.
final class Once: @unchecked Sendable {
    private var done = false
    private let lock = NSLock()
    func claim() -> Bool { lock.lock(); defer { lock.unlock() }; if done { return false }; done = true; return true }
}

extension CGImage {
    /// A cheap fingerprint of the pixels, to tell still windows from changing ones.
    var fingerprint: UInt64 {
        guard let data = dataProvider?.data, let p = CFDataGetBytePtr(data) else { return 0 }
        let n = CFDataGetLength(data)
        var h: UInt64 = 1469598103934665603
        let step = max(4, n / 4096) & ~3
        var i = 0
        while i < n { h = (h ^ UInt64(p[i]) ^ (UInt64(p[i + 1 < n ? i + 1 : i]) << 8)) &* 1099511628211; i += step }
        return h
    }
}
