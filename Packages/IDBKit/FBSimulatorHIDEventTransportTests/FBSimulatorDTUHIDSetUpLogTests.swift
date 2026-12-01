import CoreGraphics
import Foundation
import Testing
import XPC
@testable import FBSimulatorControl

/// Lines as iOS 27.3 wrote them (iPad, 30 Nov and 1 Dec 2026), with the process identifiers set.
private enum Line {
  static let marker = "0D6E8C1B-MARKER"
  static let processes = FBSimulatorDTUHIDSetUpProcesses(dtuhidd: 28159, backboardd: 27560)
  static let other = FBSimulatorDTUHIDSetUpProcesses(dtuhidd: 41604, backboardd: 40913)
  static let header = "Filtering the log data using \"(process == \"dtuhidd\" AND (composedMessage CONTAINS \"Began session for peer\" OR composedMessage CONTAINS \"Device opened\")) OR (process == \"backboardd\" AND composedMessage CONTAINS \"digitizer attached\") OR composedMessage CONTAINS \"\(marker)\"\""
  /// The reader's own line coming back through the stream.
  static let live = "2026-12-01 10:25:40.100 Df axe[5012:a1d000] [com.cameroncooke.axe:input-set-up] \(marker)"
  static func began(_ p: FBSimulatorDTUHIDSetUpProcesses = processes) -> String {
    "2026-12-01 10:25:40.598 Df dtuhidd[\(p.dtuhidd):a1d12d] [com.apple.dt.coredevice:IndigoHIDServer] Began session for peer 7AF88991-3D27-403B-BF3B-15EF1CB379D5"
  }
  static func opened(_ name: String, pending: Int = 0, _ p: FBSimulatorDTUHIDSetUpProcesses = processes) -> String {
    "2026-12-01 10:25:40.640 Df dtuhidd[\(p.dtuhidd):a1d12d] [com.apple.dt.coredevice:VirtualService] Service \(name)(0x200): Device opened, dispatched \(pending) pending events"
  }
  static func usable(_ p: FBSimulatorDTUHIDSetUpProcesses = processes) -> String {
    "2026-12-01 10:25:40.656 Df backboardd[\(p.backboardd):a1d0ef] [com.apple.BackBoard:TouchEvents] digitizer attached (sender 1101360000323) service:<BKIOHIDService: 0x11014df40; senderID: 0x1101360000323; eventSource: builtin; primaryUsagePage: 0xD; primaryUsage: 0x4; name: CoreDevice touchscreen(D0973AA5-3722-4A23-A1E6-6FAC36663E51); transport: CoreDevice; displayUUID: D0973AA5-3722-4A23-A1E6-6FAC36663E51>"
  }
  static func unusable(_ p: FBSimulatorDTUHIDSetUpProcesses = processes) -> String {
    "2026-11-30 22:51:03.669 Df backboardd[\(p.backboardd):99b654] [com.apple.BackBoard:TouchEvents] digitizer attached (sender 10C731E000049) service:<BKIOHIDService: 0x1099ada40; senderID: 0x10C731E000049; eventSource: externalAccessory; primaryUsagePage: 0x0; primaryUsage: 0x0; serviceStatus: matched>"
  }
  static let ignored = "2026-11-30 22:51:04.437 E  backboardd[27560:99ae60] [com.apple.BackBoard:TouchEvents] ignoring digitizer event for display <main> from unsupported service: (<BKIOHIDService: 0x1099ada40; senderID: 0x10C731E000049; eventSource: externalAccessory; primaryUsagePage: 0x0; primaryUsage: 0x0; serviceStatus: matched>):"
  static let devices = ["mainScreenButtons", "avpCustom", "mainKeyboard", "mainTouchscreen", "touchscreenGesture"]

  /// Everything a simulator says about one connection that it set up with a usable touchscreen.
  static func setUp(_ p: FBSimulatorDTUHIDSetUpProcesses = processes) -> String {
    ([began(p)] + devices.prefix(3).map { opened($0, p) } + [usable(p)] + devices.suffix(2).map { opened($0, p) })
      .joined(separator: "\n") + "\n"
  }
}

private extension FBSimulatorDTUHIDSetUpLog {
  /// A fed reader whose marker is `Line.marker`.
  static func fed(live: Bool = true) -> FBSimulatorDTUHIDSetUpLog {
    let log = FBSimulatorDTUHIDSetUpLog(marker: Line.marker)
    if live { log.receive(Line.header + "\n" + Line.live + "\n") }
    return log
  }
  func setUp(_ index: Int, _ processes: FBSimulatorDTUHIDSetUpProcesses = Line.processes) -> FBSimulatorDTUHIDSetUp? {
    snapshot.setUp(at: index, of: processes)
  }
}

struct FBSimulatorDTUHIDSetUpLogTests {
  @Test func readsTheLinesTheSimulatorWrites() {
    func parsed(_ line: String) -> FBSimulatorDTUHIDSetUpLine? { FBSimulatorDTUHIDSetUpLine.parse(line)?.line }
    #expect(parsed(Line.began()) == .sessionBegan)
    #expect(parsed(Line.opened("mainKeyboard", pending: 12)) == .deviceOpened("mainKeyboard"))
    #expect(parsed(Line.usable()) == .touchscreenAttached(usable: true))
    #expect(parsed(Line.unusable()) == .touchscreenAttached(usable: false))
    #expect(FBSimulatorDTUHIDSetUpLine.parse(Line.began())?.process == 28159)
    #expect(FBSimulatorDTUHIDSetUpLine.parse(Line.usable())?.process == 27560)
    #expect(parsed(Line.header) == nil)
    #expect(parsed(Line.live) == nil)
    #expect(parsed(Line.ignored) == nil)
    #expect(parsed("Timestamp               Ty Process[PID:TID]") == nil)
  }

  @Test func theReaderIsLiveOnceItsOwnLineComesBack() {
    let log = FBSimulatorDTUHIDSetUpLog.fed(live: false)
    // The header quotes the marker and is printed before the stream is attached.
    log.receive(Line.header + "\n" + "Timestamp               Ty Process[PID:TID]\n")
    #expect(!log.snapshot.isLive)
    log.receive(Line.began() + "\n")
    #expect(!log.snapshot.isLive)
    log.receive(Line.live + "\n")
    #expect(log.snapshot.isLive)
  }

  @Test func aProcessWithLoggingTurnedOffLeavesTheMarkerToLogger() {
    #expect(FBSimulatorDTUHIDSetUpLog.processWritesToTheLog(environment: [:]))
    #expect(FBSimulatorDTUHIDSetUpLog.processWritesToTheLog(environment: ["OS_ACTIVITY_DT_MODE": "YES"]))
    #expect(FBSimulatorDTUHIDSetUpLog.processWritesToTheLog(environment: ["OS_ACTIVITY_MODE": "info"]))
    #expect(!FBSimulatorDTUHIDSetUpLog.processWritesToTheLog(environment: ["OS_ACTIVITY_MODE": "disable"]))
  }

  @Test func aConnectionIsSetUpOnceItsLastDeviceIsOpenAndItsTouchscreenHasAVerdict() {
    let log = FBSimulatorDTUHIDSetUpLog.fed()
    #expect(log.snapshot.sessionCount(of: Line.processes) == 0)
    log.receive(Line.began() + "\n" + Line.opened("mainKeyboard") + "\n" + Line.usable() + "\n")
    #expect(log.snapshot.sessionCount(of: Line.processes) == 1)
    #expect(log.setUp(0)?.touchscreenUsable == true)
    #expect(log.setUp(0)?.isComplete == false)
    log.receive(Line.opened("touchscreenGesture") + "\n")
    #expect(log.setUp(0)?.isComplete == true)
    #expect(log.setUp(1) == nil)
  }

  @Test func aLineSplitAcrossChunksIsReadOnce() {
    let log = FBSimulatorDTUHIDSetUpLog.fed()
    let text = Line.setUp()
    let middle = text.index(text.startIndex, offsetBy: text.count / 2)
    log.receive(String(text[..<middle]))
    log.receive(String(text[middle...]))
    #expect(log.snapshot.sessionCount(of: Line.processes) == 1)
    #expect(log.setUp(0)?.openedDevices == Set(Line.devices))
    #expect(log.setUp(0)?.isComplete == true)
  }

  @Test func linesBelongToTheConnectionThatBeganLast() {
    let log = FBSimulatorDTUHIDSetUpLog.fed()
    // A touchscreen attached before any connection began is another reader's business.
    log.receive(Line.usable() + "\n")
    log.receive(Line.began() + "\n" + Line.unusable() + "\n" + Line.began() + "\n" + Line.usable() + "\n")
    #expect(log.setUp(0)?.touchscreenUsable == false)
    #expect(log.setUp(1)?.touchscreenUsable == true)
  }

  @Test func anotherSimulatorsLinesAreNotThisOnes() {
    let log = FBSimulatorDTUHIDSetUpLog.fed()
    log.receive(Line.began() + "\n" + Line.opened("mainKeyboard") + "\n")
    // A second simulator sets a connection up, broken, in the middle of this one's.
    log.receive(Line.began(Line.other) + "\n" + Line.unusable(Line.other) + "\n" + Line.opened("touchscreenGesture", Line.other) + "\n")
    #expect(log.setUp(0)?.touchscreenUsable == nil)
    #expect(log.setUp(0)?.isComplete == false)
    #expect(log.snapshot.sessionCount(of: Line.processes) == 1)
    #expect(log.setUp(0, Line.other)?.touchscreenUsable == false)
    log.receive(Line.usable() + "\n" + Line.opened("touchscreenGesture") + "\n")
    #expect(log.setUp(0)?.touchscreenUsable == true)
    #expect(log.setUp(0)?.isComplete == true)
  }

  @Test func oneUnusableTouchscreenMakesTheConnectionUnusable() {
    let log = FBSimulatorDTUHIDSetUpLog.fed()
    log.receive(Line.began() + "\n" + Line.usable() + "\n" + Line.unusable() + "\n" + Line.usable() + "\n")
    #expect(log.setUp(0)?.touchscreenUsable == false)
  }

  @Test func aWaitEndsWhenItsLineArrivesOrTheStreamEndsOrTimeRunsOut() async {
    let log = FBSimulatorDTUHIDSetUpLog.fed()
    let processes = Line.processes
    async let arrived = log.wait(timeout: 5) { $0.setUp(at: 0, of: processes)?.isComplete == true }
    try? await Task.sleep(nanoseconds: 20_000_000)
    log.receive(Line.setUp())
    #expect(await arrived)

    let started = ProcessInfo.processInfo.systemUptime
    #expect(await log.wait(timeout: 0.05) { $0.setUp(at: 1, of: processes) != nil } == false)
    #expect(ProcessInfo.processInfo.systemUptime - started < 1)

    async let afterEnd = log.wait(timeout: 5) { $0.setUp(at: 1, of: processes) != nil }
    try? await Task.sleep(nanoseconds: 20_000_000)
    log.stop()
    #expect(await afterEnd == false)
    #expect(!log.snapshot.isLive)
    // What was read stays readable, and a wait on it still succeeds.
    #expect(await log.wait(timeout: 5) { $0.setUp(at: 0, of: processes)?.isComplete == true })
  }

  @Test func aReaderThatCannotStartOrExitsAtOnceHasEnded() async {
    #expect(!FBSimulatorDTUHIDSetUpLog.start(executable: "/nonexistent/log").isRunning)
    // As `log stream` does without an administrator account.
    let exited = FBSimulatorDTUHIDSetUpLog.start(executable: "/usr/bin/false")
    #expect(await exited.wait(timeout: 2) { $0.isLive } == false)
    #expect(!exited.isRunning)
  }

  @Test func theStreamTimesOutByItselfAndAsksForTheMarker() {
    let arguments = FBSimulatorDTUHIDSetUpLine.streamArguments(timeout: 20, marker: Line.marker)
    #expect(arguments.prefix(5) == ["stream", "--style", "compact", "--timeout", "20"])
    #expect(arguments.last?.contains("eventMessage CONTAINS \"\(Line.marker)\"") == true)
  }
}

struct FBSimulatorDTUHIDSetUpOwnerTests {
  private static func observation() throws -> FBSimulatorHIDSessionObservation {
    let context = try FBSimulatorHIDDisplayContext(hidTarget: 1,
      nativePixelSize: CGSize(width: 600, height: 900), scale: 3, rotation: .rot0)
    return try FBSimulatorHIDSessionObservation(simulatorUDID: "set-up-owner", bootIdentity: "boot", screenID: 1,
      screenUniqueID: "769ED878-389B-4346-9C56-CB0703AB3E58", axDisplayID: 1,
      displayContext: context, poseRevision: "rigid")
  }

  @Test func theFirstConnectionGetsTheReaderStartedAheadAndLaterOnesOnlyForKeys() async throws {
    let ahead = FBSimulatorDTUHIDSetUpLog()
    let later = FBSimulatorDTUHIDSetUpLog()
    let owner = FBSimulatorHIDTransportOwner(startSetUpLog: { later }, started: ahead)
    #expect(await owner.setUpLogForNewConnection(keysExpected: false) === ahead)
    #expect(await owner.setUpLogForNewConnection(keysExpected: false) == nil)
    #expect(await owner.setUpLogForNewConnection(keysExpected: true) === later)
  }

  @Test func aReaderThatStoppedBeforeItsConnectionIsNotHandedOut() async throws {
    let ahead = FBSimulatorDTUHIDSetUpLog()
    let owner = FBSimulatorHIDTransportOwner(startSetUpLog: { nil }, started: ahead)
    ahead.stop()
    #expect(await owner.setUpLogForNewConnection(keysExpected: false) == nil)
  }

  @Test func forKeysAStoppedReaderIsHandedOutWhenNoOtherCanBeStarted() async throws {
    let ahead = FBSimulatorDTUHIDSetUpLog()
    let owner = FBSimulatorHIDTransportOwner(startSetUpLog: { nil }, started: ahead)
    ahead.stop()
    // It still asks the connection to hold its first key, on the clock.
    #expect(await owner.setUpLogForNewConnection(keysExpected: true) === ahead)
    #expect(await owner.setUpLogForNewConnection(keysExpected: true) == nil)
  }

  @Test func expectedKeysApplyToTheNextSessionOnly() async throws {
    let owner = FBSimulatorHIDTransportOwner()
    await owner.expectKeys()
    let first = try await owner.reserve(observation: Self.observation())
    #expect(first.keysExpected)
    await owner.discard(first.identifier)
    let second = try await owner.reserve(observation: Self.observation())
    #expect(!second.keysExpected)
    await owner.discard(second.identifier)
    #expect(await owner.setUpLogForNewConnection(keysExpected: true) == nil)
  }

  @Test func aFirstInputHoldAppliesToTheNextSessionOnly() async throws {
    let owner = FBSimulatorHIDTransportOwner()
    await owner.holdFirstInputOfNewConnection()
    let first = try await owner.reserve(observation: Self.observation())
    #expect(first.holdsFirstInput && !first.keysExpected)
    await owner.discard(first.identifier)
    let second = try await owner.reserve(observation: Self.observation())
    #expect(!second.holdsFirstInput)
    await owner.discard(second.identifier)
  }

  @Test func closingTheOwnerStopsAReaderNobodyUsed() async {
    let ahead = FBSimulatorDTUHIDSetUpLog()
    let owner = FBSimulatorHIDTransportOwner(startSetUpLog: { nil }, started: ahead)
    await owner.close()
    #expect(!ahead.isRunning)
  }
}

/// The transport against a host XPC peer that answers barriers as `dtuhidd` does.
struct FBSimulatorDTUHIDSetUpHoldTests {
  @Test func theFirstKeyWaitsForSetUpAndLaterKeysDoNot() async throws {
    let log = FBSimulatorDTUHIDSetUpLog.fed()
    log.receive(Line.setUp())   // an earlier connection
    let fixture = SetUpFixture(log: log)
    defer { fixture.close() }
    try await fixture.transport.prepareConnection()
    let transport = fixture.transport
    let typing = Task { try await transport.sendKeyboard(direction: .down, keyCode: 4) }
    log.receive(Line.began() + "\n" + Line.opened("mainKeyboard") + "\n" + Line.usable() + "\n")
    try await Task.sleep(nanoseconds: 150_000_000)
    #expect(fixture.peer.messages.isEmpty)
    log.receive(Line.opened("touchscreenGesture") + "\n")
    try await typing.value
    #expect(fixture.peer.messages == ["IndigoKeyboardButtonEvent"])
    // Set up with a usable touchscreen: nothing is left to read, so the reader stops itself.
    #expect(await stopped(log))
    let started = ProcessInfo.processInfo.systemUptime
    try await transport.sendKeyboard(direction: .up, keyCode: 4)
    try await transport.sendTouch(direction: .down, x: 10, y: 10)
    #expect(ProcessInfo.processInfo.systemUptime - started < 0.09)
    #expect(fixture.peer.messages.count == 3)
  }

  /// The time limit these tests give the hold, in place of the 0.8 s a real connection has.
  private static let limit: TimeInterval = 0.25

  /// Sends a first key and a second, and returns how long each took.
  private static func keyTimes(_ fixture: SetUpFixture) async throws -> (first: TimeInterval, second: TimeInterval) {
    let started = ProcessInfo.processInfo.systemUptime
    try await fixture.transport.sendKeyboard(direction: .down, keyCode: 4)
    let first = ProcessInfo.processInfo.systemUptime - started
    try await fixture.transport.sendKeyboard(direction: .up, keyCode: 4)
    return (first, ProcessInfo.processInfo.systemUptime - started - first)
  }

  @Test(arguments: [
    "",                                                                      // other wording: nothing matches
    Line.began() + "\n",                                                     // the connection, and no more
    Line.began() + "\n" + Line.opened("mainKeyboard") + "\n" + Line.usable() + "\n", // never the last device
  ])
  func aLogThatNeverReportsSetUpHoldsTheFirstKeyUntilTheTimeLimit(lines: String) async throws {
    let log = FBSimulatorDTUHIDSetUpLog.fed()
    let fixture = SetUpFixture(log: log, setUpTimeout: Self.limit)
    defer { fixture.close() }
    try await fixture.transport.prepareConnection()
    log.receive(lines)
    let times = try await Self.keyTimes(fixture)
    #expect(times.first >= Self.limit - 0.03 && times.first < Self.limit + 0.3)
    #expect(times.second < 0.09)
    #expect(fixture.peer.messages.count == 2)
  }

  @Test func theLogEndsTheHoldBeforeTheTimeLimit() async throws {
    let log = FBSimulatorDTUHIDSetUpLog.fed()
    let fixture = SetUpFixture(log: log, setUpTimeout: 5)
    defer { fixture.close() }
    try await fixture.transport.prepareConnection()
    let transport = fixture.transport
    let started = ProcessInfo.processInfo.systemUptime
    let typing = Task { try await transport.sendKeyboard(direction: .down, keyCode: 4) }
    try await Task.sleep(nanoseconds: 50_000_000)
    log.receive(Line.setUp())
    try await typing.value
    #expect(ProcessInfo.processInfo.systemUptime - started < 1)
  }

  @Test func aReaderThatAttachedAfterTheConnectionOpenedHoldsTheFirstKeyUntilTheTimeLimit() async throws {
    let log = FBSimulatorDTUHIDSetUpLog.fed(live: false)
    let fixture = SetUpFixture(log: log, setUpTimeout: Self.limit)
    defer { fixture.close() }
    try await fixture.transport.prepareConnection()
    // Attached now, and told of a set-up: it cannot be this connection's, whose lines it missed.
    log.receive(Line.header + "\n" + Line.live + "\n" + Line.setUp())
    let times = try await Self.keyTimes(fixture)
    #expect(times.first >= Self.limit - 0.03 && times.first < Self.limit + 0.3)
    #expect(times.second < 0.09)
  }

  @Test func aReaderThatHasEndedHoldsTheFirstKeyUntilTheTimeLimit() async throws {
    let log = FBSimulatorDTUHIDSetUpLog()
    log.stop()
    let fixture = SetUpFixture(log: log, setUpTimeout: Self.limit)
    defer { fixture.close() }
    let started = ProcessInfo.processInfo.systemUptime
    try await fixture.transport.prepareConnection()
    // Nothing waits for a reader that cannot attach.
    #expect(ProcessInfo.processInfo.systemUptime - started < 0.09)
    let times = try await Self.keyTimes(fixture)
    #expect(times.first >= Self.limit - 0.03 && times.first < Self.limit + 0.3)
    #expect(times.second < 0.09)
  }

  @Test func aReaderThatEndsDuringTheHoldLeavesTheTimeLimitToRun() async throws {
    let log = FBSimulatorDTUHIDSetUpLog.fed()
    let fixture = SetUpFixture(log: log, setUpTimeout: Self.limit)
    defer { fixture.close() }
    try await fixture.transport.prepareConnection()
    let transport = fixture.transport
    let started = ProcessInfo.processInfo.systemUptime
    let typing = Task { try await transport.sendKeyboard(direction: .down, keyCode: 4) }
    try await Task.sleep(nanoseconds: 30_000_000)
    log.stop()
    try await typing.value
    #expect(ProcessInfo.processInfo.systemUptime - started >= Self.limit - 0.03)
  }

  @Test func aHoldAskedForWithoutALogRunsOnTheClockAndHoldsNoTouch() async throws {
    let fixture = SetUpFixture(log: nil, hold: .key, setUpTimeout: Self.limit)
    defer { fixture.close() }
    try await fixture.transport.prepareConnection()
    let started = ProcessInfo.processInfo.systemUptime
    try await fixture.transport.sendTouch(direction: .down, x: 10, y: 10)
    try await fixture.transport.sendTouch(direction: .up, x: 10, y: 10)
    #expect(ProcessInfo.processInfo.systemUptime - started < 0.09)
    try await fixture.transport.sendKeyboard(direction: .down, keyCode: 4)
    let waited = ProcessInfo.processInfo.systemUptime - started
    #expect(waited >= Self.limit - 0.03 && waited < Self.limit + 0.3)
    #expect(fixture.peer.messages.count == 3)
  }

  @Test func aConnectionThatHoldsEveryFirstInputHoldsItsFirstTouchUntilSetUp() async throws {
    let log = FBSimulatorDTUHIDSetUpLog.fed()
    let fixture = SetUpFixture(log: log, hold: .anyInput, setUpTimeout: 5)
    defer { fixture.close() }
    try await fixture.transport.prepareConnection()
    let transport = fixture.transport
    let tapping = Task { try await transport.sendTouch(direction: .down, x: 10, y: 10) }
    log.receive(Line.began() + "\n" + Line.opened("mainKeyboard") + "\n" + Line.usable() + "\n")
    try await Task.sleep(nanoseconds: 100_000_000)
    #expect(fixture.peer.messages.isEmpty)
    log.receive(Line.opened("touchscreenGesture") + "\n")
    try await tapping.value
    // Only the first input waits: the rest of the tap and a key go out at once.
    let started = ProcessInfo.processInfo.systemUptime
    try await transport.sendTouch(direction: .up, x: 10, y: 10)
    try await transport.sendKeyboard(direction: .down, keyCode: 4)
    #expect(ProcessInfo.processInfo.systemUptime - started < 0.09)
    #expect(fixture.peer.messages == ["IndigoDigitizerEvent", "IndigoDigitizerEvent", "IndigoKeyboardButtonEvent"])
  }

  @Test func aConnectionThatHoldsEveryFirstInputHoldsAFirstButtonUntilTheTimeLimit() async throws {
    let fixture = SetUpFixture(log: nil, hold: .anyInput, setUpTimeout: Self.limit)
    defer { fixture.close() }
    try await fixture.transport.prepareConnection()
    let started = ProcessInfo.processInfo.systemUptime
    try await fixture.transport.sendButton(direction: .down, button: .homeButton)
    let waited = ProcessInfo.processInfo.systemUptime - started
    #expect(waited >= Self.limit - 0.03 && waited < Self.limit + 0.3)
    try await fixture.transport.sendButton(direction: .up, button: .homeButton)
    #expect(ProcessInfo.processInfo.systemUptime - started < waited + 0.09)
    #expect(fixture.peer.messages == ["IndigoButtonEvent", "IndigoButtonEvent"])
  }

  @Test func aTouchThatWaitedForSetUpIsRefusedWhenTheTouchscreenCameUpUnusable() async throws {
    let log = FBSimulatorDTUHIDSetUpLog.fed()
    let fixture = SetUpFixture(log: log, hold: .anyInput, setUpTimeout: 5)
    defer { fixture.close() }
    try await fixture.transport.prepareConnection()
    log.receive(Line.began() + "\n" + Line.unusable() + "\n" + Line.opened("touchscreenGesture") + "\n")
    do {
      try await fixture.transport.sendTouch(direction: .down, x: 10, y: 10)
      Issue.record("The touch must be refused")
    } catch FBSimulatorHIDError.dtuhidTouchscreenUnusable {}
    #expect(fixture.peer.messages.isEmpty)
  }

  @Test func aFirstKeySentAfterTheTimeLimitIsNotHeld() async throws {
    let log = FBSimulatorDTUHIDSetUpLog.fed()
    let fixture = SetUpFixture(log: log, setUpTimeout: 0.05)
    defer { fixture.close() }
    try await fixture.transport.prepareConnection()
    try await Task.sleep(nanoseconds: 80_000_000)
    let times = try await Self.keyTimes(fixture)
    #expect(times.first < 0.04)
  }

  @Test func aTouchTheSimulatorWouldIgnoreIsRefusedBeforeItIsSent() async throws {
    let log = FBSimulatorDTUHIDSetUpLog.fed()
    let fixture = SetUpFixture(log: log)
    defer { fixture.close() }
    try await fixture.transport.prepareConnection()
    log.receive(Line.began() + "\n" + Line.opened("mainKeyboard") + "\n")
    // No verdict yet: the touch goes out as it always has.
    try await fixture.transport.sendTouch(direction: .down, x: 10, y: 10)
    try await fixture.transport.sendTouch(direction: .up, x: 10, y: 10)
    #expect(fixture.peer.messages.count == 2)
    log.receive(Line.unusable() + "\n" + Line.opened("touchscreenGesture") + "\n")
    do {
      try await fixture.transport.sendTouch(direction: .down, x: 10, y: 10)
      Issue.record("The touch must be refused")
    } catch FBSimulatorHIDError.dtuhidTouchscreenUnusable {}
    #expect(fixture.peer.messages.count == 2)
    // The reader stays on for the connection that replaces this one.
    #expect(log.snapshot.isLive)
    #expect(await fixture.transport.awaitUsableTouchscreen() == false)
  }

  @Test func aReplacementConnectionIsUsedOnlyOnceItsTouchscreenIsUsable() async throws {
    let log = FBSimulatorDTUHIDSetUpLog.fed()
    log.receive(Line.began() + "\n" + Line.unusable() + "\n")
    let fixture = SetUpFixture(log: log)
    defer { fixture.close() }
    try await fixture.transport.prepareConnection()
    let transport = fixture.transport
    let ready = Task { await transport.awaitUsableTouchscreen() }
    try await Task.sleep(nanoseconds: 50_000_000)
    log.receive(Line.setUp())
    #expect(await ready.value)
    try await transport.sendTouch(direction: .down, x: 10, y: 10)
    #expect(fixture.peer.messages == ["IndigoDigitizerEvent"])
  }

  @Test func aConnectionWithoutAReaderSendsAtOnce() async throws {
    let fixture = SetUpFixture(log: nil)
    defer { fixture.close() }
    let started = ProcessInfo.processInfo.systemUptime
    try await fixture.transport.prepareConnection()
    try await fixture.transport.sendKeyboard(direction: .down, keyCode: 4)
    try await fixture.transport.sendTouch(direction: .down, x: 10, y: 10)
    #expect(ProcessInfo.processInfo.systemUptime - started < 0.09)
    #expect(fixture.peer.messages.count == 2)
  }
}

/// An owned session, as the long-running helper holds, over the same transport.
struct FBSimulatorDTUHIDSetUpSessionTests {
  @Test func aRefusedTouchLeavesTheSessionNothingToRelease() async throws {
    let log = FBSimulatorDTUHIDSetUpLog.fed()
    let context = try FBSimulatorHIDDisplayContext(hidTarget: 1,
      nativePixelSize: CGSize(width: 600, height: 900), scale: 3, rotation: .rot0)
    let observation = try FBSimulatorHIDSessionObservation(simulatorUDID: "set-up-session", bootIdentity: "boot",
      screenID: 1, screenUniqueID: "769ED878-389B-4346-9C56-CB0703AB3E58", axDisplayID: 1,
      displayContext: context, poseRevision: "rigid")
    let fixture = SetUpFixture(log: log, displayContext: context, ownedCleanup: true)
    defer { fixture.close() }
    try await fixture.transport.prepareConnection()
    log.receive(Line.began() + "\n" + Line.unusable() + "\n" + Line.opened("touchscreenGesture") + "\n")
    let provider = SetUpProvider(observation)
    let session = FBSimulatorHIDSession(transport: fixture.transport, observation: observation,
      freshnessProvider: provider, liveProvider: provider)
    do {
      _ = try await session.execute(.tapAt(x: 10, y: 10))
      Issue.record("The tap must be refused")
    } catch let FBSimulatorHIDSessionError.interrupted(reason, cleanup) {
      // Nothing was sent, so there is no release to be uncertain about and input is not quarantined.
      #expect(cleanup == .notNeeded)
      guard case let .transportFailure(message) = reason else { Issue.record("Unexpected reason \(reason)"); return }
      #expect(message.contains("dtuhidTouchscreenUnusable"))
    }
    #expect(fixture.peer.messages.isEmpty)
    #expect(await session.status().enqueuedEventCount == 0)
  }
}

private final class SetUpProvider: FBSimulatorHIDLiveFreshnessProvider, @unchecked Sendable {
  let value: FBSimulatorHIDSessionObservation
  init(_ value: FBSimulatorHIDSessionObservation) { self.value = value }
  func observation() async throws -> FBSimulatorHIDSessionObservation { value }
  func validateCurrentRevision(expected: FBSimulatorHIDSessionObservation) throws {
    guard expected == value else {
      throw FBSimulatorHIDSessionError.interrupted(reason: .staleContext, cleanup: .notNeeded)
    }
  }
  func close() {}
}

/// Whether the reader stopped within a second.
private func stopped(_ log: FBSimulatorDTUHIDSetUpLog) async -> Bool {
  let deadline = ProcessInfo.processInfo.systemUptime + 1
  while log.snapshot.isLive {
    guard ProcessInfo.processInfo.systemUptime < deadline else { return false }
    try? await Task.sleep(nanoseconds: 1_000_000)
  }
  return true
}

private final class SetUpFixture {
  let peer = SetUpPeer()
  let listener: xpc_connection_t
  let transport: FBSimulatorDTUHIDTransport

  init(log: FBSimulatorDTUHIDSetUpLog?, displayContext: FBSimulatorHIDDisplayContext? = nil, ownedCleanup: Bool = false,
       hold: FBSimulatorDTUHIDFirstInputHold? = nil, setUpTimeout: TimeInterval = FBSimulatorDTUHIDTransport.setUpTimeout) {
    let peer = self.peer
    let listener = xpc_connection_create(nil, nil)
    self.listener = listener
    xpc_connection_set_event_handler(listener) { connection in
      guard xpc_get_type(connection) == XPC_TYPE_CONNECTION else { return }
      peer.accept(connection)
    }
    xpc_connection_resume(listener)
    let connection = xpc_connection_create_from_endpoint(xpc_endpoint_create(listener))
    transport = FBSimulatorDTUHIDTransport(connection: connection,
      mainScreenSize: CGSize(width: 600, height: 900), mainScreenScale: 3,
      displayContext: displayContext, ownedCleanup: ownedCleanup,
      setUp: log.map { FBSimulatorDTUHIDSetUpWatch(watching: $0, processes: Line.processes) },
      hold: hold, setUpTimeout: setUpTimeout)
  }

  func close() {
    transport.disconnect()
    xpc_connection_cancel(listener)
    peer.close()
  }
}

private final class SetUpPeer: @unchecked Sendable {
  private let lock = NSLock()
  private var connections: [xpc_connection_t] = []
  private var received: [String] = []
  /// The message type of every input message, in order.
  var messages: [String] { lock.lock(); defer { lock.unlock() }; return received }

  func accept(_ connection: xpc_connection_t) {
    lock.lock(); connections.append(connection); lock.unlock()
    xpc_connection_set_event_handler(connection) { [weak self] message in
      guard xpc_get_type(message) == XPC_TYPE_DICTIONARY, let self else { return }
      if xpc_dictionary_get_bool(message, "isBarrier") {
        if let reply = xpc_dictionary_create_reply(message) { xpc_connection_send_message(connection, reply) }
        return
      }
      let type = xpc_dictionary_get_string(message, "messageType").map { String(cString: $0) } ?? "?"
      self.lock.lock(); self.received.append(type); self.lock.unlock()
    }
    xpc_connection_resume(connection)
  }

  func close() {
    lock.lock(); let peers = connections; connections.removeAll(); lock.unlock()
    for peer in peers { xpc_connection_cancel(peer) }
  }
}
