import AppKit

/// Tile-sized previews captured ahead of time, live refresh while the panel is open, and the full-size
/// picture of the selected window. Everything stays in memory.
@MainActor
final class Previews {
    let engine = CaptureEngine()
    private(set) var images: [CGWindowID: CGImage] = [:]
    /// Full-size picture and the window frame (CG coordinates) it was taken at.
    private(set) var fullSize: (wid: CGWindowID, image: CGImage, frame: CGRect)?
    private var fingerprints: [CGWindowID: UInt64] = [:]
    private var stillCount: [CGWindowID: Int] = [:]
    private var lastCapture: [CGWindowID: Date] = [:]
    private var scheduled: [CGWindowID: DispatchWorkItem] = [:]
    private var liveTimer: Timer?
    private var liveVisible: () -> [CGWindowID] = { [] }
    private var lastKey = Date()
    private var fullSizeGeneration = 0

    var enabled = false
    /// Preview height in points, from the current layout.
    var tileHeight: CGFloat = 200
    var window: (CGWindowID) -> WindowInfo? = { _ in nil }
    var onImage: (CGWindowID) -> Void = { _ in }

    private var scale: CGFloat { NSScreen.screens.map(\.backingScaleFactor).max() ?? 2 }

    // MARK: Tile previews

    /// Captures `wid` after `delay`. A pending first capture is never cancelled; later requests replace each other.
    func schedule(_ wid: CGWindowID, after delay: TimeInterval = 0.3) {
        guard enabled else { return }
        if scheduled[wid] != nil && images[wid] == nil { return }
        scheduled[wid]?.cancel()
        let work = DispatchWorkItem { [weak self] in
            MainActor.assumeIsolated {
                self?.scheduled[wid] = nil
                self?.capture(wid)
            }
        }
        scheduled[wid] = work
        DispatchQueue.main.asyncAfter(deadline: .now() + delay, execute: work)
    }

    func capture(_ wid: CGWindowID, attempt: Int = 0) {
        guard enabled, let info = window(wid) else { return }
        if info.sharingDisabled {
            // The app forbids capture: drop the picture and show its icon.
            if images.removeValue(forKey: wid) != nil { onImage(wid) }
            return
        }
        guard !info.isMinimized || images[wid] == nil else { return }  // A minimized window's picture can't change.
        let h = (tileHeight * scale).rounded()
        let aspect = info.frame.height > 0 ? info.frame.width / info.frame.height : 1.6
        let size = CGSize(width: max(1, (h * aspect).rounded()), height: h)
        lastCapture[wid] = Date()
        engine.capture(wid: wid, pixelSize: size, key: "tile-\(wid)") { [weak self] result in
            DispatchQueue.main.async {
                MainActor.assumeIsolated { self?.received(result, wid: wid, attempt: attempt) }
            }
        }
    }

    private func received(_ result: CaptureResult, wid: CGWindowID, attempt: Int) {
        switch result {
        case .image(let img):
            let fp = img.fingerprint
            stillCount[wid] = fingerprints[wid] == fp ? (stillCount[wid] ?? 0) + 1 : 0
            let changed = fingerprints[wid] != fp || images[wid] == nil
            fingerprints[wid] = fp
            images[wid] = img
            if changed { onImage(wid) }
            if fullSize?.wid == wid && changed { refreshFullSize(wid) }
        case .offStage:
            // Stage Manager: keep the last picture. A window coming on stage gets a few more tries.
            if attempt < 4 {
                DispatchQueue.main.asyncAfter(deadline: .now() + 0.3) { [weak self] in
                    MainActor.assumeIsolated { self?.capture(wid, attempt: attempt + 1) }
                }
            }
        case .failed:
            break
        }
    }

    func forget(_ wid: CGWindowID) {
        images[wid] = nil; fingerprints[wid] = nil; stillCount[wid] = nil; lastCapture[wid] = nil
        scheduled.removeValue(forKey: wid)?.cancel()
        if fullSize?.wid == wid { fullSize = nil }
    }

    /// After unlock a password manager may have locked meanwhile: drop and retake every picture.
    func dropAll(recapture ids: [CGWindowID]) {
        images = [:]; fingerprints = [:]; stillCount = [:]; fullSize = nil
        engine.invalidateContent()
        for (i, wid) in ids.enumerated() { schedule(wid, after: 0.3 + Double(i) * 0.02) }
    }

    // MARK: Full-size picture

    /// Takes the full-size picture of the selected window while the trigger is held.
    func refreshFullSize(_ wid: CGWindowID) {
        guard enabled, let info = window(wid), !info.isMinimized, !info.appHidden, !info.onOtherSpace,
              !info.sharingDisabled else {
            if fullSize?.wid != wid { fullSize = nil }
            return
        }
        fullSizeGeneration += 1
        let gen = fullSizeGeneration
        let s = scale
        let frame = info.frame
        if fullSize?.wid != wid { fullSize = nil }
        let size = CGSize(width: (frame.width * s).rounded(), height: (frame.height * s).rounded())
        engine.capture(wid: wid, pixelSize: size, key: "full", urgent: true) { [weak self] result in
            DispatchQueue.main.async {
                MainActor.assumeIsolated {
                    guard let self, gen == self.fullSizeGeneration, case .image(let img) = result else { return }
                    self.fullSize = (wid, img, frame)
                }
            }
        }
    }

    func clearFullSize() { fullSizeGeneration += 1; fullSize = nil }

    // MARK: Live refresh

    /// Once the user pauses on the open panel, refresh changing windows at 12 fps and still ones every 2 s.
    func noteKey() {
        lastKey = Date()
        liveTimer?.invalidate()
        liveTimer = nil
        DispatchQueue.main.asyncAfter(deadline: .now() + 0.35) { [weak self] in
            MainActor.assumeIsolated {
                guard let self, Date().timeIntervalSince(self.lastKey) >= 0.34, self.liveActive else { return }
                self.startLiveTimer()
            }
        }
    }

    private var liveActive = false

    func startLive(visible: @escaping () -> [CGWindowID]) {
        liveVisible = visible
        liveActive = true
        noteKey()
    }

    func stopLive() {
        liveActive = false
        liveTimer?.invalidate()
        liveTimer = nil
    }

    private func startLiveTimer() {
        liveTimer?.invalidate()
        let t = Timer(timeInterval: 1.0 / 12, repeats: true) { [weak self] _ in
            MainActor.assumeIsolated { self?.liveTick() }
        }
        RunLoop.main.add(t, forMode: .common)
        liveTimer = t
    }

    private func liveTick() {
        guard liveActive, enabled else { stopLive(); return }
        if Date().timeIntervalSince(lastKey) > 20 { liveTimer?.invalidate(); liveTimer = nil; return }
        let now = Date()
        for wid in liveVisible() {
            guard let info = window(wid), !info.isMinimized, !info.sharingDisabled else { continue }
            if engine.isBusy(key: "tile-\(wid)") { continue }
            let still = (stillCount[wid] ?? 0) >= 2
            let since = now.timeIntervalSince(lastCapture[wid] ?? .distantPast)
            if still && since < 2 { continue }
            capture(wid)
        }
    }
}
