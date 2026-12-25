// axe-pair-listen: makes this Mac accept a first-time Xcode pairing started from a device's
// Settings › Privacy & Security › Developer Mode, as Device Hub's "Pair Nearby Device" does, with
// nobody at this Mac's screen. Apple's pairing service does the pairing and checks the code; this
// only asks it to listen and prints what it reports, a line at a time:
//
//   listening            the Mac can be paired with
//   show <code> <name>   the code to type on the device, tab separated, with the device's name
//   paired               done (exit 0)
//   failed <reason>      the attempt ended (exit 2)
//   unavailable <reason> the service would not listen (exit 1)
//   stopped              told to stop (exit 0)
//
// It stops on SIGTERM, and when its input closes: the bridge holds that open, so a bridge that
// dies does not leave this Mac open to pairing.
import Foundation
import RemotePairing

setvbuf(stdout, nil, _IOLBF, 0)
let queue = DispatchQueue(label: "axe.pair-listen")
var session: DeviceInitiatedPairingBeaconingSession?

func end(_ line: String, _ code: Int32) -> Never {
    session?.endSession()
    print(line)
    exit(code)
}

/// One line, whatever the text holds.
func flat(_ text: String) -> String {
    String(text.unicodeScalars.map { $0.properties.generalCategory == .control ? " " : Character($0) })
}

DeviceInitiatedPairingBeaconingSession.initiateSession(withQueue: queue, completionHandler: { result in
    switch result {
    case .success(let started):
        session = started
        print("listening")
    case .failure(let error):
        end("unavailable \(flat(String(describing: error)))", 1)
    }
}, eventHandler: { event in
    switch event {
    case .show(let code, let device): print("show\t\(flat(code))\t\(flat(device ?? ""))")
    case .failure(let error): end("failed \(flat(String(describing: error)))", 2)
    case .success: end("paired", 0)
    @unknown default: break
    }
})

signal(SIGTERM, SIG_IGN)
let terminate = DispatchSource.makeSignalSource(signal: SIGTERM, queue: queue)
terminate.setEventHandler { end("stopped", 0) }
terminate.resume()

let input = DispatchSource.makeReadSource(fileDescriptor: STDIN_FILENO, queue: queue)
input.setEventHandler {
    var buffer = [UInt8](repeating: 0, count: 256)
    if read(STDIN_FILENO, &buffer, buffer.count) <= 0 { end("stopped", 0) }
}
input.resume()
dispatchMain()
