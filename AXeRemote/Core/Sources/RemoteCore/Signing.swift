import Foundation
import Observation

/// The Signing settings: the App Store Connect key `axe` keeps, and the payload made from it for
/// a cloud agent. Everything is done by `axe signing`; this holds what the screen shows.
@MainActor @Observable
public final class SigningController {
    /// What `axe` keeps; nil until it has been read.
    public private(set) var status: SigningStatus? {
        didSet { if status != oldValue { onChange?(status) } }
    }
    /// Told when what `axe` keeps is read and found to have changed.
    @ObservationIgnored public var onChange: (@MainActor (SigningStatus?) -> Void)?
    /// Something asked for is being done.
    public private(set) var busy = false
    /// The last thing that went wrong, for the person who asked.
    public var notice: String?

    @ObservationIgnored private let axe: @MainActor () -> any AxeControlling

    /// `axe` is asked for each time, because Settings can change which copy is used.
    public init(axe: @escaping @MainActor () -> any AxeControlling) {
        self.axe = axe
    }

    public func refresh() async {
        await change { try await $0.signingStatus() }
    }

    /// True when the key was kept.
    @discardableResult
    public func add(file: URL, issuerID: String, keyID: String) async -> Bool {
        let typed = keyID.trimmingCharacters(in: .whitespaces)
        let issuer = issuerID.trimmingCharacters(in: .whitespaces)
        return await change { try await $0.addSigningKey(file: file, issuerID: issuer, keyID: typed.isEmpty ? nil : typed) }
    }

    public func remove() async {
        await change { try await $0.removeSigningKey() }
    }

    /// Writes the payload at `file` and returns it with the message to send; nil when it could not be made.
    public func makePayload(to file: URL) async -> SigningPayload? {
        await make { try await $0.signingPayload(to: file) }
    }

    /// The payload as one line to store as a secret; nil when it could not be made.
    public func makeSecret() async -> SigningSecret? {
        await make { try await $0.signingSecret() }
    }

    private func make<Made>(_ ask: (any AxeControlling) async throws -> Made) async -> Made? {
        busy = true
        defer { busy = false }
        do {
            let made = try await ask(axe())
            notice = nil
            return made
        } catch {
            notice = Self.sentence(for: error)
            // The key may have gone from the Keychain since it was last read.
            if let now = try? await axe().signingStatus() { status = now }
            return nil
        }
    }

    @discardableResult
    private func change(_ ask: (any AxeControlling) async throws -> SigningStatus) async -> Bool {
        busy = true
        defer { busy = false }
        do {
            status = try await ask(axe())
            notice = nil
            return true
        } catch {
            notice = Self.sentence(for: error)
            return false
        }
    }

    static func sentence(for error: Error) -> String {
        switch error as? AxeProblem {
        case .tooOld: "This copy of axe is too old to keep a signing key. Update it, or use the axe that comes with the app."
        case let problem?: problem.errorDescription ?? "axe could not do that."
        case nil: "axe could not do that."
        }
    }
}
