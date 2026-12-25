// The key the AXe app's updates are signed with, in the form Sparkle uses, without touching the keychain.
//
//   swift Tools/update-key.swift make <private key file>     makes a key pair; prints the public key
//   swift Tools/update-key.swift public <private key file>   prints the public key of a private key
//
// `make` is for a dry run or a test. The real key is made once, by the owner (see AXeRemote/README.md).
import CryptoKit
import Foundation

func fail(_ message: String) -> Never {
    FileHandle.standardError.write(Data((message + "\n").utf8))
    exit(1)
}

let arguments = CommandLine.arguments
guard arguments.count == 3, ["make", "public"].contains(arguments[1]) else {
    fail("usage: update-key.swift make|public <private key file>")
}
let file = URL(fileURLWithPath: arguments[2])

if arguments[1] == "make" {
    let key = Curve25519.Signing.PrivateKey()
    do {
        try Data(key.rawRepresentation.base64EncodedString().utf8).write(to: file, options: .atomic)
        try FileManager.default.setAttributes([.posixPermissions: 0o600], ofItemAtPath: file.path)
    } catch {
        fail("Could not write \(file.path): \(error.localizedDescription)")
    }
    print(key.publicKey.rawRepresentation.base64EncodedString())
} else {
    guard let text = try? String(contentsOf: file, encoding: .utf8),
          let data = Data(base64Encoded: text.trimmingCharacters(in: .whitespacesAndNewlines)) else {
        fail("\(file.path) is not a private key: it should hold one line of base64.")
    }
    // Sparkle has exported two forms: the 32-byte seed, and before that the 64-byte key followed by the public key.
    switch data.count {
    case 32:
        guard let key = try? Curve25519.Signing.PrivateKey(rawRepresentation: data) else { fail("The private key is not valid.") }
        print(key.publicKey.rawRepresentation.base64EncodedString())
    case 96:
        print(data.suffix(32).base64EncodedString())
    default:
        fail("The private key is \(data.count) bytes; Sparkle's are 32 or 96.")
    }
}
