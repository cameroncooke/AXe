import Foundation
import FBSimulatorControl

/// The reader of the simulator's log for a new input connection.
///
/// Keys that reach the simulator while it is still setting a new connection up can leave its
/// touchscreen ignored or time the typing out. A touch sent that early lands only when set-up is
/// done, after a batch has gone on to read the screen for its next step. A connection with a reader
/// holds its first input until the log says set-up is done, or for 0.8 s when the log does not say;
/// see `FBSimulatorDTUHIDTransport`. The input service starts a reader for the connections it
/// opens. A batch that keeps a connection of its own, on a simulator the input service does not
/// serve, starts one before it connects; the reader takes 10 to 50 ms to attach.
enum ConnectionSetUpLog {
    /// Whether any step of a batch sends keys.
    static func sendsKeys(_ lines: [String]) -> Bool {
        lines.contains { line in
            guard let name = line.split(whereSeparator: \.isWhitespace).first,
                  let kind = BatchStepKind(rawValue: String(name)) else { return false }
            switch kind {
            case .type, .key, .keySequence, .keyCombo: return true
            case .tap, .swipe, .gesture, .draw, .touch, .button, .sleep: return false
            }
        }
    }

    /// A reader that cannot be started comes back ended, and the hold then runs on the clock.
    static func start() -> FBSimulatorDTUHIDSetUpLog {
        FBSimulatorDTUHIDSetUpLog.start()
    }
}
