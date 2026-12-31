import Foundation

/// A Mac's side of what a paired device says about its owner's signing key (`MirrorSigning.swift`):
/// it keeps the key the device sends where `axe signing` reads it, gives up one the device takes
/// back, and answers each time with what it then has.
enum MirrorHostSigning {
    /// `note` is told what changed, for the host's log. It is never told the key.
    static func answer(_ type: UInt8, _ payload: Data, in store: SigningImport, note: (String) -> Void = { _ in }) -> MirrorSigningState {
        var problem: String?
        switch type {
        case MirrorMessage.signingKey:
            do {
                // Decoding checks the key as this Mac would check one given by hand.
                let key = SigningKey(try JSONDecoder().decode(MirrorSigningKey.self, from: payload))
                if store.current()?.summary.keyID != key.keyID {
                    try store.save(key)
                    note("key \(MirrorSigningKey.short(key.keyID)) kept from a paired device")
                }
            } catch let error as MirrorSigningProblem {
                problem = error.message
            } catch is DecodingError {
                problem = "That is not a signing key."
            } catch {
                problem = "The key could not be saved on the Mac."
            }
        case MirrorMessage.signingRemove:
            // Only the key the device names: one this Mac was given another way stays.
            if let wanted = try? JSONDecoder().decode(MirrorSigningRemoval.self, from: payload),
               store.current()?.summary.keyID == wanted.keyID, (try? store.remove()) == true {
                note("key \(MirrorSigningKey.short(wanted.keyID)) taken back by a paired device")
            }
        default:
            break
        }
        let kept = store.current()?.summary
        return MirrorSigningState(keyID: kept?.keyID, issuerID: kept?.issuerID, problem: problem)
    }
}
