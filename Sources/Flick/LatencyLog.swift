import Foundation
import os

/// Logs the time from an input event to the frame that shows its result being committed.
/// Off unless turned on with `defaults write io.github.akash329d.Flick latencyLog -bool true`.
/// Writes to ~/Library/Logs/Flick/latency.log off the main thread, and to the unified log.
enum LatencyLog {
    static let enabled = UserDefaults.standard.bool(forKey: "latencyLog")
    private static let queue = DispatchQueue(label: "latency-log", qos: .utility)
    private static let logger = Logger(subsystem: "io.github.akash329d.Flick", category: "latency")
    nonisolated(unsafe) private static var handle: FileHandle?
    static let url: URL = {
        let dir = FileManager.default.homeDirectoryForCurrentUser.appendingPathComponent("Library/Logs/Flick")
        try? FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
        return dir.appendingPathComponent("latency.log")
    }()

    /// Nanoseconds on the same clock as CGEvent timestamps.
    static func now() -> UInt64 { clock_gettime_nsec_np(CLOCK_UPTIME_RAW) }

    /// - Parameters:
    ///   - what: the step, e.g. "tab-highlight".
    ///   - since: event timestamp in ns (CGEventGetTimestamp).
    ///   - expected: deliberate delay included in the measurement (the reveal delay), reported separately.
    static func record(_ what: String, since: UInt64, expectedMs: Double = 0) {
        guard enabled else { return }
        let t = now()
        guard since > 0, t >= since else { return }
        let ms = Double(t - since) / 1_000_000
        let overhead = ms - expectedMs
        logger.debug("\(what, privacy: .public) \(ms, format: .fixed(precision: 2)) ms")
        queue.async {
            if handle == nil {
                if !FileManager.default.fileExists(atPath: url.path) { FileManager.default.createFile(atPath: url.path, contents: nil) }
                handle = try? FileHandle(forWritingTo: url)
                _ = try? handle?.seekToEnd()
            }
            let line = String(format: "%@ %-18@ %7.2f ms  (beyond delay %6.2f)\n",
                              ISO8601DateFormatter().string(from: Date()), what, ms, overhead)
            handle?.write(Data(line.utf8))
        }
    }
}
