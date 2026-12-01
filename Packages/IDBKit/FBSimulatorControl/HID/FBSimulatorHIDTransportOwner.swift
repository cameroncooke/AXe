import Foundation
@preconcurrency import FBControlCore

/// One optional idle transport for an explicit caller. Input ownership stays in each session.
/// Borrowed sessions must be closed. An abandoned reservation fails closed; it is never reused.
public actor FBSimulatorHIDTransportOwner {
  private struct Connection {
    let identifier: UUID
    let observation: FBSimulatorHIDSessionObservation
    let transport: FBSimulatorDTUHIDTransport
  }
  private struct Borrow {
    let identifier: UUID
    var allowsReuse: Bool
  }
  private var idle: Connection?
  private var borrowed: Borrow?
  private var closed = false
  private let startSetUpLog: (@Sendable () -> FBSimulatorDTUHIDSetUpLog?)?
  private var setUpLogAhead: FBSimulatorDTUHIDSetUpLog?
  private var keysExpected = false
  private var firstInputHoldExpected = false

  public init() { startSetUpLog = nil }

  /// An owner whose new connections read the simulator's log for their set-up, so the first key
  /// waits for it; see `FBSimulatorDTUHIDTransport.awaitSetUpBeforeFirstInput`. `startSetUpLog`
  /// starts a reader. A reader takes 10 to 50 ms to attach, so one is started now, ahead of the
  /// first connection, or the caller passes one it `started` earlier. Later connections get one
  /// only when the caller has said keys are coming, with `expectKeys()`, and then wait for it to
  /// attach; a connection opened for a touch is not delayed.
  public init(startSetUpLog: @escaping @Sendable () -> FBSimulatorDTUHIDSetUpLog?,
              started: FBSimulatorDTUHIDSetUpLog? = nil) {
    self.startSetUpLog = startSetUpLog
    setUpLogAhead = started ?? startSetUpLog()
  }

  /// The next session types. If it has to open a connection, that connection reads its set-up.
  public func expectKeys() { keysExpected = true }

  /// The next session goes straight from its first input to reading the screen, as a batch does.
  /// If it has to open a connection, that connection reads its set-up and holds its first input of
  /// any kind until the set-up is done, not only a first key.
  public func holdFirstInputOfNewConnection() { firstInputHoldExpected = true }

  /// The reader for a connection that is about to be opened, if it should have one.
  func setUpLogForNewConnection(keysExpected: Bool) -> FBSimulatorDTUHIDSetUpLog? {
    let ahead = setUpLogAhead
    setUpLogAhead = nil
    if let ahead, ahead.isRunning { return ahead }
    // For keys, a reader that has stopped is better than none: it still asks for the hold, which
    // the connection then keeps on the clock.
    return keysExpected ? startSetUpLog?() ?? ahead : nil
  }

  /// Discard idle transport. A current action retains its connection for owned cleanup,
  /// but cannot return that transport to this owner afterwards.
  public func invalidate() {
    idle?.transport.disconnect()
    idle = nil
    if borrowed != nil { borrowed?.allowsReuse = false }
  }

  /// Prevent new borrows and discard idle transport. Close active sessions first when
  /// waiting for all input cleanup; this method does not interrupt their release work.
  public func close() {
    closed = true
    setUpLogAhead?.stop()
    setUpLogAhead = nil
    invalidate()
  }

  func reserve(observation: FBSimulatorHIDSessionObservation) throws -> FBSimulatorHIDTransportReservation {
    guard !closed else { throw FBSimulatorHIDSessionError.closed }
    guard borrowed == nil else { throw FBSimulatorHIDSessionError.busy }
    let identifier = UUID()
    borrowed = Borrow(identifier: identifier, allowsReuse: true)
    let previous = idle
    idle = nil
    let keys = keysExpected, hold = firstInputHoldExpected
    keysExpected = false
    firstInputHoldExpected = false
    guard let previous else {
      return FBSimulatorHIDTransportReservation(identifier: identifier, connectionID: UUID(), transport: nil,
        keysExpected: keys, holdsFirstInput: hold)
    }
    guard previous.observation == observation else {
      previous.transport.disconnect()
      return FBSimulatorHIDTransportReservation(identifier: identifier, connectionID: UUID(), transport: nil,
        keysExpected: keys, holdsFirstInput: hold)
    }
    return FBSimulatorHIDTransportReservation(identifier: identifier,
      connectionID: previous.identifier, transport: previous.transport, keysExpected: keys, holdsFirstInput: hold)
  }

  func discard(_ identifier: UUID) {
    guard borrowed?.identifier == identifier else { return }
    borrowed = nil
  }

  func finish(_ lease: FBSimulatorHIDTransportLease, reusable: Bool) {
    guard let active = borrowed, active.identifier == lease.reservationID else {
      lease.transport.disconnect()
      return
    }
    borrowed = nil
    guard reusable, active.allowsReuse, !closed else {
      lease.transport.disconnect()
      FBControlCoreGlobalConfiguration.defaultLogger.log("Selected HID transport discarded connection=\(lease.connectionID)")
      return
    }
    idle = Connection(identifier: lease.connectionID, observation: lease.observation, transport: lease.transport)
    FBControlCoreGlobalConfiguration.defaultLogger.log("Selected HID transport returned connection=\(lease.connectionID)")
  }
}

struct FBSimulatorHIDTransportReservation: Sendable {
  let identifier: UUID
  let connectionID: UUID
  let transport: FBSimulatorDTUHIDTransport?
  /// The caller said this session types; see `FBSimulatorHIDTransportOwner.expectKeys()`.
  var keysExpected = false
  /// See `FBSimulatorHIDTransportOwner.holdFirstInputOfNewConnection()`.
  var holdsFirstInput = false
}

struct FBSimulatorHIDTransportLease: Sendable {
  let owner: FBSimulatorHIDTransportOwner
  let reservationID: UUID
  let connectionID: UUID
  let observation: FBSimulatorHIDSessionObservation
  let transport: FBSimulatorDTUHIDTransport

  func finish(reusable: Bool) async {
    await owner.finish(self, reusable: reusable)
  }
}
