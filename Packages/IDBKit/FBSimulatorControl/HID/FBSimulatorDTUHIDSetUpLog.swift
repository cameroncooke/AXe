import Darwin
import Foundation
import os

/// A line the simulator writes to its log while it sets up a new DTUHID connection.
///
/// `dtuhidd` gives every connection its own virtual devices and opens them one after another:
/// buttons, a custom device, the keyboard, the touchscreen and, last, the touchscreen's gesture
/// device. The DTUHID protocol reports none of this to the host; the guest barrier is answered
/// while devices are still opening. The log is the only place that says how far set-up has got.
enum FBSimulatorDTUHIDSetUpLine: Equatable, Sendable {
  /// `dtuhidd` accepted a connection.
  case sessionBegan
  /// `dtuhidd` opened one of the connection's devices, such as `mainKeyboard`.
  case deviceOpened(String)
  /// `backboardd` attached a connection's touchscreen. It is usable when it was attached as a
  /// digitizer (usage page 0xD). Attached with usage page 0, it stays "unsupported" and iOS ignores
  /// every touch the connection sends, however much later (measured on iOS 27.3).
  case touchscreenAttached(usable: Bool)

  /// The device `dtuhidd` opens last (measured on iOS 27.3, iPhone, iPad and Duo).
  static let lastDevice = "touchscreenGesture"

  /// Selects these lines, from every booted simulator, and the reader's own `marker` line; nothing
  /// else, so the stream stays quiet between connections.
  static func predicate(marker: String) -> String {
    """
    (process == "dtuhidd" AND (eventMessage CONTAINS "Began session for peer" \
    OR eventMessage CONTAINS "Device opened")) \
    OR (process == "backboardd" AND eventMessage CONTAINS "digitizer attached") \
    OR eventMessage CONTAINS "\(marker)"
    """
  }

  /// The `log` arguments that stream these lines. `timeout` ends the stream by itself, so one left
  /// behind by a killed AXe process does not run on.
  static func streamArguments(timeout seconds: Int, marker: String) -> [String] {
    ["stream", "--style", "compact", "--timeout", String(seconds), "--predicate", predicate(marker: marker)]
  }

  /// The line's meaning and the process that wrote it.
  static func parse(_ line: some StringProtocol) -> (process: pid_t, line: FBSimulatorDTUHIDSetUpLine)? {
    if let process = processIdentifier(after: "dtuhidd[", in: line) {
      if line.contains("Began session for peer") { return (process, .sessionBegan) }
      guard let opened = line.range(of: "): Device opened"),
            let service = line.range(of: "Service ", options: .backwards, range: line.startIndex..<opened.lowerBound),
            let bracket = line.range(of: "(", range: service.upperBound..<opened.upperBound) else { return nil }
      let name = line[service.upperBound..<bracket.lowerBound]
      return name.isEmpty ? nil : (process, .deviceOpened(String(name)))
    }
    if let process = processIdentifier(after: "backboardd[", in: line), line.contains("digitizer attached (sender") {
      return (process, .touchscreenAttached(usable: line.contains("primaryUsagePage: 0xD;")))
    }
    return nil
  }

  /// The process identifier in a compact log line's `name[pid:thread]`.
  private static func processIdentifier(after name: String, in line: some StringProtocol) -> pid_t? {
    guard let start = line.range(of: name)?.upperBound,
          let end = line.range(of: ":", range: start..<line.endIndex)?.lowerBound else { return nil }
    return pid_t(line[start..<end])
  }
}

/// The two processes of one simulator that write the set-up lines. The Mac's log carries every
/// booted simulator's lines, so a connection reads only those of its own simulator.
struct FBSimulatorDTUHIDSetUpProcesses: Equatable, Sendable {
  let dtuhidd: pid_t
  let backboardd: pid_t
}

/// What the log has said so far about one connection.
struct FBSimulatorDTUHIDSetUp: Equatable, Sendable {
  var openedDevices: Set<String> = []
  /// Nil until `backboardd` has attached the touchscreen. False once any touchscreen of the
  /// connection was attached unusable.
  var touchscreenUsable: Bool?

  /// Every device is open and the touchscreen has its verdict.
  var isComplete: Bool {
    touchscreenUsable != nil && openedDevices.contains(FBSimulatorDTUHIDSetUpLine.lastDevice)
  }
}

/// Reads the log for connection set-up, from a `log stream` child process.
///
/// Simulator processes write to the Mac's log, and the Mac's own `log stream` attaches in 10 to
/// 50 ms, against about 180 ms for one started inside the simulator with `simctl spawn` (iOS 27.3).
/// `log stream` needs an administrator account; without one it exits at once and every wait here
/// returns, so a connection holds its first key on the clock instead.
///
/// The lines do not name the connection they are about, so a connection is matched by order: the
/// first one of its simulator's `dtuhidd` that begins after the caller's count is the caller's. One
/// input owner at a time opens connections to a simulator, which keeps that order unambiguous.
public final class FBSimulatorDTUHIDSetUpLog: @unchecked Sendable {
  private let lock = NSLock()
  private let marker: String
  private var live = false
  private var ended = false
  private var entries: [Entry] = []
  private var partial = ""
  private var waiters: [UUID: Waiter] = [:]
  private var process: Process?
  private var watched = false

  fileprivate struct Entry: Sendable {
    let process: pid_t
    let line: FBSimulatorDTUHIDSetUpLine
  }

  /// What the reader knows at one moment; a waiter's condition is asked about this.
  struct Snapshot: Sendable {
    /// The reader has received its own marker line, so later log lines reach it.
    let isLive: Bool
    fileprivate let entries: [Entry]

    /// How many connections the simulator has been reported to begin.
    func sessionCount(of processes: FBSimulatorDTUHIDSetUpProcesses) -> Int {
      entries.reduce(0) { $0 + ($1.process == processes.dtuhidd && $1.line == .sessionBegan ? 1 : 0) }
    }

    /// The set-up of the simulator's connection at `index`, counted from the first one the reader saw.
    func setUp(at index: Int, of processes: FBSimulatorDTUHIDSetUpProcesses) -> FBSimulatorDTUHIDSetUp? {
      var sessions = -1
      var setUp: FBSimulatorDTUHIDSetUp?
      for entry in entries {
        switch entry.line {
        case .sessionBegan where entry.process == processes.dtuhidd:
          sessions += 1
          if sessions > index { return setUp }
          if sessions == index { setUp = FBSimulatorDTUHIDSetUp() }
        case let .deviceOpened(name) where entry.process == processes.dtuhidd:
          setUp?.openedDevices.insert(name)
        case let .touchscreenAttached(usable) where entry.process == processes.backboardd:
          if let known = setUp { setUp?.touchscreenUsable = (known.touchscreenUsable ?? true) && usable }
        default: break
        }
      }
      return setUp
    }
  }

  private struct Waiter {
    let condition: @Sendable (Snapshot) -> Bool
    let finish: (Bool) -> Void
  }

  /// A reader with no process behind it; `receive` feeds it.
  init(marker: String = UUID().uuidString) { self.marker = marker }

  /// How long the stream runs if nothing stops it, for one left behind by a killed AXe process.
  /// Longer than a reader is ever kept: `unwatchedTimeout` and then `watchTimeout`.
  static let streamTimeoutSeconds = 20
  /// How long a reader waits for the connection it was started for. One started ahead of a
  /// connection that is never opened, as on a simulator that takes Indigo input, stops after this.
  static let unwatchedTimeout: TimeInterval = 5
  /// How long a reader stays on for a connection that the log has not shown set up. While a stream
  /// is attached, processes log through it, so a reader is stopped as soon as it has said what it
  /// is for.
  static let watchTimeout: TimeInterval = 10
  /// How often, and for how long, the reader writes its marker line until it reads it back.
  static let markerInterval: TimeInterval = 0.004
  static let markerTimeout: TimeInterval = 2
  /// How many marker lines are written from this process before `/usr/bin/logger` writes them too.
  static let markersBeforeLogger = 10

  /// Stops the reader once the watched connection is set up with a usable touchscreen, or after
  /// `watchTimeout`. An unusable touchscreen keeps it on for the connection that replaces that one.
  func stop(afterUsableSetUpAt index: Int, of processes: FBSimulatorDTUHIDSetUpProcesses) {
    lock.lock(); watched = true; lock.unlock()
    Task.detached(priority: .userInitiated) { [self] in
      _ = await wait(timeout: Self.watchTimeout) {
        guard let setUp = $0.setUp(at: index, of: processes) else { return false }
        return setUp.isComplete && setUp.touchscreenUsable == true
      }
      stop()
    }
  }

  /// Starts the Mac's `log stream` for the set-up lines. When it cannot be started, or exits at
  /// once, the reader returned has ended: it still asks a connection to hold its first key, and
  /// the connection then holds it on the clock; see `FBSimulatorDTUHIDTransport.setUpTimeout`.
  public static func start() -> FBSimulatorDTUHIDSetUpLog { start(executable: "/usr/bin/log") }

  static func start(executable: String) -> FBSimulatorDTUHIDSetUpLog {
    let log = FBSimulatorDTUHIDSetUpLog()
    let process = Process()
    process.executableURL = URL(fileURLWithPath: executable)
    process.arguments = FBSimulatorDTUHIDSetUpLine.streamArguments(timeout: streamTimeoutSeconds, marker: log.marker)
    let output = Pipe()
    process.standardOutput = output
    process.standardError = FileHandle.nullDevice
    process.standardInput = FileHandle.nullDevice
    output.fileHandleForReading.readabilityHandler = { [weak log] handle in
      let data = handle.availableData
      guard !data.isEmpty else {
        handle.readabilityHandler = nil
        log?.end()
        return
      }
      log?.receive(String(decoding: data, as: UTF8.self))
    }
    do { try process.run() } catch {
      output.fileHandleForReading.readabilityHandler = nil
      log.end()
      return log
    }
    log.lock.lock()
    log.process = process
    log.lock.unlock()
    log.writeMarkerUntilLive()
    DispatchQueue.global(qos: .utility).asyncAfter(deadline: .now() + unwatchedTimeout) { [weak log] in
      guard let log else { return }
      log.lock.lock(); let unused = !log.watched; log.lock.unlock()
      if unused { log.stop() }
    }
    return log
  }

  /// `log stream` prints its header before it is attached, and says nothing when it is. So the
  /// reader writes a line of its own to the log until that line comes back through the stream:
  /// from then on it misses nothing.
  ///
  /// The line is written from this process, which costs nothing. A process started with
  /// `OS_ACTIVITY_MODE=disable` writes nothing to the log, so `/usr/bin/logger` writes the line as
  /// well: from the start when that variable says so, and otherwise once this process's own lines
  /// have not come back.
  private func writeMarkerUntilLive() {
    let marker = marker
    let logger = Logger(subsystem: "com.cameroncooke.axe", category: "input-set-up")
    let ownLinesAreWritten = Self.processWritesToTheLog(environment: ProcessInfo.processInfo.environment)
    Task.detached(priority: .userInitiated) { [weak self] in
      let deadline = ProcessInfo.processInfo.systemUptime + Self.markerTimeout
      var written = 0
      while ProcessInfo.processInfo.systemUptime < deadline {
        guard let self, self.isRunning, !self.snapshot.isLive else { return }
        if ownLinesAreWritten { logger.notice("\(marker, privacy: .public)") }
        if !ownLinesAreWritten || written >= Self.markersBeforeLogger, written % Self.markersBeforeLogger == 0 {
          Self.writeWithLogger(marker)
        }
        written += 1
        try? await Task.sleep(nanoseconds: UInt64(Self.markerInterval * 1_000_000_000))
      }
    }
  }

  /// False when the environment turns this process's logging off.
  static func processWritesToTheLog(environment: [String: String]) -> Bool {
    environment["OS_ACTIVITY_MODE"]?.lowercased().contains("disable") != true
  }

  private static func writeWithLogger(_ marker: String) {
    let process = Process()
    process.executableURL = URL(fileURLWithPath: "/usr/bin/logger")
    process.arguments = [marker]
    var environment = ProcessInfo.processInfo.environment
    environment["OS_ACTIVITY_MODE"] = nil
    process.environment = environment
    process.standardOutput = FileHandle.nullDevice
    process.standardError = FileHandle.nullDevice
    process.standardInput = FileHandle.nullDevice
    try? process.run()
  }

  deinit { process?.terminate() }

  /// Ends the stream. Safe to call more than once.
  public func stop() {
    lock.lock()
    let running = process
    process = nil
    lock.unlock()
    running?.terminate()
    end()
  }

  // MARK: Reading

  var snapshot: Snapshot { lock.lock(); defer { lock.unlock() }; return current }

  /// The stream has not ended or been stopped, so lines can still arrive.
  var isRunning: Bool { lock.lock(); defer { lock.unlock() }; return !ended }

  /// Waits until `condition` holds, and returns whether it did within `timeout`. Returns at once
  /// when the stream has ended, since no line can still arrive.
  func wait(timeout: TimeInterval, until condition: @escaping @Sendable (Snapshot) -> Bool) async -> Bool {
    let identifier = UUID()
    return await withTaskCancellationHandler {
      await withCheckedContinuation { (continuation: CheckedContinuation<Bool, Never>) in
        lock.lock()
        let met = condition(current)
        if met || ended || Task.isCancelled {
          lock.unlock()
          continuation.resume(returning: met)
          return
        }
        waiters[identifier] = Waiter(condition: condition) { continuation.resume(returning: $0) }
        lock.unlock()
        DispatchQueue.global(qos: .userInitiated).asyncAfter(deadline: .now() + timeout) { [weak self] in
          self?.finish(identifier, met: false)
        }
      }
    } onCancel: {
      finish(identifier, met: false)
    }
  }

  // MARK: Feeding

  /// Takes the stream's output as it arrives; a chunk may end in the middle of a line.
  func receive(_ text: String) {
    lock.lock()
    partial += text
    var lines = partial.split(separator: "\n", omittingEmptySubsequences: false)
    partial = String(lines.removeLast())
    for line in lines where !line.isEmpty {
      if let parsed = FBSimulatorDTUHIDSetUpLine.parse(line) {
        entries.append(Entry(process: parsed.process, line: parsed.line))
      } else if !live, line.contains(marker), !line.hasPrefix("Filtering") {
        // The stream's header quotes the filter, marker included; only a log line counts.
        live = true
      }
    }
    let now = current
    let met = waiters.filter { $0.value.condition(now) }
    for identifier in met.keys { waiters.removeValue(forKey: identifier) }
    lock.unlock()
    for waiter in met.values { waiter.finish(true) }
  }

  /// The stream is over; nobody waits for lines that cannot come.
  func end() {
    lock.lock()
    ended = true
    let waiting = waiters
    waiters.removeAll()
    lock.unlock()
    for waiter in waiting.values { waiter.finish(false) }
  }

  // MARK: Private

  private func finish(_ identifier: UUID, met: Bool) {
    lock.lock()
    let waiter = waiters.removeValue(forKey: identifier)
    lock.unlock()
    waiter?.finish(met)
  }

  /// Call with the lock held.
  private var current: Snapshot { Snapshot(isLive: live && !ended, entries: entries) }
}
