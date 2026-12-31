import CoreGraphics
import Foundation
import Testing
import XPC
@testable import FBSimulatorControl

struct FBSimulatorKeyboardReportTests {
  @Test func aReportHoldsOneBitForEachKeyThatIsDown() {
    #expect(FBSimulatorKeyboardReport.bytes(keys: []) == [1] + [UInt8](repeating: 0, count: 30))
    // Tab is usage 0x2B: bit 51, so bit 3 of byte 6. Left Shift is 0xE1: bit 233, so bit 1 of byte 29.
    var expected = [UInt8](repeating: 0, count: 31)
    expected[0] = 1; expected[6] = 1 << 3; expected[29] = 1 << 1
    #expect(FBSimulatorKeyboardReport.bytes(keys: [0x2B, 0xE1]) == expected)
    // An error code is not a key.
    #expect(FBSimulatorKeyboardReport.bytes(keys: [0x01]) == FBSimulatorKeyboardReport.bytes(keys: []))
  }

  @Test func onlyCharactersWithNoCommandKeyHeldAreText() {
    func keys(_ codes: UInt32...) -> [FBSimulatorHIDEvent] {
      codes.map { .keyboard(direction: $0 < 0x100 ? .down : .up, keyCode: $0 & 0xFF) }
    }
    let a: UInt32 = 0x04, h: UInt32 = 0x0B, tab: UInt32 = 0x2B, space: UInt32 = 0x2C, up: UInt32 = 0x100
    #expect(FBSimulatorKeyboardReport.typesText(keys(a, a | up)))
    #expect(FBSimulatorKeyboardReport.typesText(keys(0xE1, a, a | up, 0xE1 | up)))
    #expect(FBSimulatorKeyboardReport.typesText(keys(space, space | up, a, a | up)))
    // Tab, Space, an arrow, Return, Shift+Tab, Tab+H and Command+A.
    for command in [keys(tab, tab | up), keys(space, space | up), keys(0x51, 0x51 | up), keys(0x28, 0x28 | up),
                    keys(0xE1, tab, tab | up, 0xE1 | up), keys(tab, h, h | up, tab | up), keys(0xE3, a, a | up, 0xE3 | up)] {
      #expect(!FBSimulatorKeyboardReport.typesText(command))
    }
  }

  @Test func theSettingIsReadFromTheSimulatorsPreferences() throws {
    let directory = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
    let preferences = directory.appendingPathComponent("Library/Preferences")
    try FileManager.default.createDirectory(at: preferences, withIntermediateDirectories: true)
    defer { try? FileManager.default.removeItem(at: directory) }
    func isOn() -> Bool { FBSimulatorHardwareKeyboard.isFullKeyboardAccessOn(dataDirectory: directory.path) }
    func write(_ values: [String: Any]) throws {
      try PropertyListSerialization.data(fromPropertyList: values, format: .binary, options: 0)
        .write(to: preferences.appendingPathComponent("com.apple.Accessibility.plist"))
    }
    #expect(!isOn())
    try write(["VoiceOverTouchEnabled": true])
    #expect(!isOn())
    try write(["FullKeyboardAccessEnabled": true])
    #expect(isOn())
    try write(["FullKeyboardAccessEnabled": false])
    #expect(!isOn())
    #expect(!FBSimulatorHardwareKeyboard.isFullKeyboardAccessOn(dataDirectory: nil))
  }
}

/// The transport against stand-ins for `dtuhidd`'s two services.
struct FBSimulatorHardwareKeyboardTests {
  private static let tab: UInt32 = 0x2B, shift: UInt32 = 0xE1

  @Test func keysGoToTheDigitizerServiceWhileTheSettingIsOff() async throws {
    let fixture = KeyboardFixture(isOn: false)
    defer { fixture.close() }
    try await fixture.press(Self.tab)
    #expect(await fixture.digitizer.received(2) == ["input", "input"])
    #expect(fixture.keyboard.connectionCount == 0)
  }

  @Test func aChordIsHeldOnTheHardwareKeyboardWhileTheSettingIsOn() async throws {
    let fixture = KeyboardFixture(isOn: true)
    defer { fixture.close() }
    try await fixture.transport.sendKeyboard(direction: .down, keyCode: Self.shift)
    try await fixture.press(Self.tab)
    try await fixture.transport.sendKeyboard(direction: .up, keyCode: Self.shift)
    #expect(await fixture.keyboard.received(5) ==
      ["create", report(Self.shift), report(Self.shift, Self.tab), report(Self.shift), report()])
    #expect(fixture.keyboard.connectionCount == 1)
    #expect(fixture.digitizer.messages.isEmpty)
  }

  @Test func textStaysOnTheDigitizerServiceUnlessItCompletesAChord() async throws {
    let fixture = KeyboardFixture(isOn: true)
    defer { fixture.close() }
    await fixture.transport.willSend(typingText: true)
    try await fixture.press(0x04)
    #expect(await fixture.digitizer.received(2) == ["input", "input"])
    #expect(fixture.keyboard.connectionCount == 0)

    await fixture.transport.willSend(typingText: false)
    try await fixture.transport.sendKeyboard(direction: .down, keyCode: Self.tab)
    await fixture.transport.willSend(typingText: true)
    try await fixture.press(0x0B)
    try await fixture.transport.sendKeyboard(direction: .up, keyCode: Self.tab)
    #expect(await fixture.keyboard.received(5) ==
      ["create", report(Self.tab), report(Self.tab, 0x0B), report(Self.tab), report()])
    #expect(fixture.digitizer.messages.count == 2)
  }

  @Test func aKeyGoesUpWhereItWentDownWhenTheSettingChanges() async throws {
    let fixture = KeyboardFixture(isOn: true)
    defer { fixture.close() }
    try await fixture.transport.sendKeyboard(direction: .down, keyCode: Self.tab)
    fixture.setting.isOn = false
    try await fixture.transport.sendKeyboard(direction: .up, keyCode: Self.tab)
    #expect(await fixture.keyboard.received(3) == ["create", report(Self.tab), report()])

    // The next key finds the setting off, and leaves the last one time to arrive first.
    let start = ProcessInfo.processInfo.systemUptime
    try await fixture.transport.sendKeyboard(direction: .down, keyCode: Self.tab)
    #expect(ProcessInfo.processInfo.systemUptime - start > 0.3)
    fixture.setting.isOn = true
    try await fixture.transport.sendKeyboard(direction: .up, keyCode: Self.tab)
    #expect(await fixture.digitizer.received(2) == ["input", "input"])
    #expect(fixture.keyboard.messages.count == 3)
  }

  @Test func aHeldKeyIsReleasedOnTheKeyboardThatHoldsIt() async throws {
    let fixture = KeyboardFixture(isOn: true)
    defer { fixture.close() }
    try await fixture.transport.sendKeyboard(direction: .down, keyCode: Self.tab)
    try await fixture.transport.releaseOwnedInput(.key(Self.tab))
    #expect(await fixture.keyboard.received(3) == ["create", report(Self.tab), report()])
    #expect(fixture.digitizer.messages.isEmpty)
  }

  @Test func aKeyboardTheSimulatorDoesNotAttachIsAnErrorAndSendsNoKey() async throws {
    let fixture = KeyboardFixture(isOn: true, creates: false)
    defer { fixture.close() }
    do {
      try await fixture.transport.sendKeyboard(direction: .down, keyCode: Self.tab)
      Issue.record("The key must fail")
    } catch FBSimulatorHIDError.dtuhidKeyboardNotAttached {}
    #expect(await fixture.keyboard.received(1) == ["create"])
    #expect(fixture.digitizer.messages.isEmpty)
  }

  private func report(_ keys: UInt32...) -> String {
    KeyboardPeer.name(FBSimulatorKeyboardReport.bytes(keys: Set(keys)))
  }
}

private final class Setting: @unchecked Sendable {
  private let lock = NSLock()
  private var value: Bool
  init(_ value: Bool) { self.value = value }
  var isOn: Bool {
    get { lock.withLock { value } }
    set { lock.withLock { value = newValue } }
  }
}

private final class KeyboardFixture {
  let setting: Setting
  let digitizer = KeyboardPeer(creates: false)
  let keyboard: KeyboardPeer
  let transport: FBSimulatorDTUHIDTransport

  init(isOn: Bool, creates: Bool = true) {
    let setting = Setting(isOn), keyboard = KeyboardPeer(creates: creates)
    self.setting = setting
    self.keyboard = keyboard
    transport = FBSimulatorDTUHIDTransport(connection: digitizer.connection(),
      mainScreenSize: CGSize(width: 600, height: 900), mainScreenScale: 3, ownedCleanup: true,
      hardwareKeyboard: FBSimulatorHardwareKeyboard(isWanted: { setting.isOn }, connect: { keyboard.connection() }))
  }

  func press(_ key: UInt32) async throws {
    try await transport.sendKeyboard(direction: .down, keyCode: key)
    try await transport.sendKeyboard(direction: .up, keyCode: key)
  }

  func close() {
    transport.disconnect()
    digitizer.close()
    keyboard.close()
  }
}

/// Records what one service is sent, and answers barriers and requests to create a keyboard.
private final class KeyboardPeer: @unchecked Sendable {
  private let lock = NSLock()
  private let listener = xpc_connection_create(nil, nil)
  private let creates: Bool
  private var connections: [xpc_connection_t] = []
  private var log: [String] = []
  var messages: [String] { lock.withLock { log } }
  var connectionCount: Int { lock.withLock { connections.count } }

  init(creates: Bool) {
    self.creates = creates
    xpc_connection_set_event_handler(listener) { [weak self] connection in
      guard xpc_get_type(connection) == XPC_TYPE_CONNECTION else { return }
      self?.accept(connection)
    }
    xpc_connection_resume(listener)
  }

  static func name(_ report: [UInt8]) -> String { report.map { String(format: "%02x", $0) }.joined() }

  func connection() -> xpc_connection_t { xpc_connection_create_from_endpoint(xpc_endpoint_create(listener)) }

  /// The messages once `count` have arrived, or whatever has after a second.
  func received(_ count: Int) async -> [String] {
    let deadline = ProcessInfo.processInfo.systemUptime + 1
    while messages.count < count, ProcessInfo.processInfo.systemUptime < deadline {
      try? await Task.sleep(nanoseconds: 1_000_000)
    }
    return messages
  }

  func close() {
    for connection in lock.withLock({ connections }) { xpc_connection_cancel(connection) }
    xpc_connection_cancel(listener)
  }

  private func accept(_ connection: xpc_connection_t) {
    lock.withLock { connections.append(connection) }
    xpc_connection_set_event_handler(connection) { [weak self] message in
      guard let self, xpc_get_type(message) == XPC_TYPE_DICTIONARY else { return }
      if xpc_dictionary_get_bool(message, "isBarrier") {
        if let reply = xpc_dictionary_create_reply(message) { xpc_connection_send_message(connection, reply) }
        return
      }
      let payload = xpc_dictionary_get_dictionary(message, "payload")
      let isCreate = payload.flatMap { xpc_dictionary_get_dictionary($0, "createService") } != nil
      let name = isCreate ? "create" : payload.flatMap(Self.report) ?? "input"
      self.lock.withLock { self.log.append(name) }
      if isCreate, let reply = xpc_dictionary_create_reply(message) {
        if self.creates { xpc_dictionary_set_uint64(reply, "serviceID", FBSimulatorKeyboardReport.serviceID) }
        xpc_connection_send_message(connection, reply)
      }
    }
    xpc_connection_resume(connection)
  }

  private static func report(in payload: xpc_object_t) -> String? {
    guard let send = xpc_dictionary_get_dictionary(payload, "send"),
          xpc_dictionary_get_uint64(send, "_1") == FBSimulatorKeyboardReport.serviceID else { return nil }
    var length = 0
    guard let bytes = xpc_dictionary_get_data(send, "_0", &length) else { return nil }
    return name([UInt8](UnsafeRawBufferPointer(start: bytes, count: length)))
  }
}
