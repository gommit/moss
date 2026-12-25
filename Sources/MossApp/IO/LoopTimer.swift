import Foundation

/// One beat of the playback timer, in sample time.
struct LoopTick {
    /// The sample being heard now. Use it for the playhead.
    var now: Int64
    /// Everything before this must be scheduled during this tick. Play events from the previous
    /// tick's horizon up to this one: `[previous.horizon, horizon)`.
    var horizon: Int64
}

/// Wakes every few milliseconds so the coordinator can hand upcoming notes to `AudioEngine`.
///
/// Timing: a dispatch timer normally fires within about a millisecond of its time, but can be
/// tens of milliseconds late on a busy Mac. That lateness is not heard, because notes are
/// scheduled ahead with an exact sample time and the sampler places them itself. Only a wake-up
/// later than `lookahead` makes notes late; they then play at once instead of being lost.
/// The price is that a change such as an undo takes up to `lookahead` to be heard.
/// With `AudioEngine.usesSampleAccurateScheduling` off, expect roughly 1-6 ms of jitter: timer
/// lateness plus rounding to the next audio buffer. That is acceptable for version 1.
///
/// Threading: `start()` and `stop()` on the main thread. `onTick` runs on a private
/// high-priority queue, one call at a time. A tick already running can finish after `stop()`.
final class LoopTimer {
    private let engine: AudioEngine
    private let interval: DispatchTimeInterval
    private let lookahead: TimeInterval
    private let onTick: (LoopTick) -> Void
    private let queue = DispatchQueue(label: "moss.loop.timer", qos: .userInteractive)
    private var timer: DispatchSourceTimer?
    private var activity: NSObjectProtocol?

    /// Skips ticks while the engine is not running.
    init(
        engine: AudioEngine,
        interval: DispatchTimeInterval = .milliseconds(3),
        lookahead: TimeInterval = 0.02,
        onTick: @escaping (LoopTick) -> Void
    ) {
        self.engine = engine
        self.interval = interval
        self.lookahead = lookahead
        self.onTick = onTick
    }

    deinit { stop() }

    func start() {
        guard timer == nil else { return }
        // Without this, App Nap may slow the timer when another window covers the app.
        activity = ProcessInfo.processInfo.beginActivity(
            options: [.userInitiatedAllowingIdleSystemSleep, .latencyCritical],
            reason: "Playing the loop"
        )

        let timer = DispatchSource.makeTimerSource(flags: .strict, queue: queue)
        timer.schedule(deadline: .now(), repeating: interval, leeway: .microseconds(500))
        var previous: LoopTick? // Only touched on `queue`.
        timer.setEventHandler { [engine, lookahead, onTick] in
            guard let raw = engine.tick(lookahead: lookahead) else { return }
            let tick = Self.smoothed(raw, after: previous, jumpLimit: Int64(engine.sampleRate / 2))
            previous = tick
            onTick(tick)
        }
        self.timer = timer
        timer.resume()
    }

    func stop() {
        timer?.cancel()
        timer = nil
        if let activity = activity { ProcessInfo.processInfo.endActivity(activity) }
        activity = nil
    }

    /// Estimates of "now" wobble by a few samples; never let them step back. A large step back is
    /// real: the engine restarted and its clock started over.
    static func smoothed(_ tick: LoopTick, after previous: LoopTick?, jumpLimit: Int64) -> LoopTick {
        guard let previous = previous, previous.now - tick.now < jumpLimit else { return tick }
        return LoopTick(
            now: max(tick.now, previous.now),
            horizon: max(tick.horizon, previous.horizon)
        )
    }
}
