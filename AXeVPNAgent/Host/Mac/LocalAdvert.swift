import Foundation
import dnssd

/// Reads the adverts this Mac itself publishes, from its own DNS-SD records. Nothing is sent on
/// a network and no other machine's advert is ever returned.
final class LocalAdvert: @unchecked Sendable {
    struct Record: Equatable, Sendable {
        let name: String
        let port: UInt16
        let txt: Data
    }

    enum Failure: Error { case dns(DNSServiceErrorType), timeout }

    private let type: String
    private let queue = DispatchQueue(label: "AXe.LocalAdvert")
    private var browser: DNSServiceRef?
    private var resolvers: [String: DNSServiceRef] = [:]
    private var names: Set<String> = []
    private var records: [String: Record] = [:]
    private var waiters: [(UUID, (Set<String>, [String: Record]) -> Bool)] = []

    init(type: String) { self.type = type }

    /// The names published now. The browse answers from this Mac's own records at once, so a
    /// short wait is the whole list.
    func names(within seconds: Double = 0.5) async throws -> Set<String> {
        try start()
        try? await Task.sleep(for: .seconds(seconds))
        return queue.sync { names }
    }

    /// The first resolved advert whose name is not in `known`.
    func new(excluding known: Set<String>, within seconds: Double) async throws -> Record {
        try start()
        return try await withCheckedThrowingContinuation { continuation in
            let id = UUID()
            var finished = false
            queue.async {
                func settle(_ result: Result<Record, Error>) {
                    guard !finished else { return }
                    finished = true
                    self.waiters.removeAll { $0.0 == id }
                    continuation.resume(with: result)
                }
                let check: (Set<String>, [String: Record]) -> Bool = { _, records in
                    guard let found = records.first(where: { !known.contains($0.key) })?.value else { return false }
                    settle(.success(found))
                    return true
                }
                if check(self.names, self.records) { return }
                self.waiters.append((id, check))
                self.queue.asyncAfter(deadline: .now() + seconds) { settle(.failure(Failure.timeout)) }
            }
        }
    }

    func stop() { queue.sync { stopOnQueue() } }

    private func start() throws {
        try queue.sync {
            guard browser == nil else { return }
            let result = DNSServiceBrowse(
                &browser, 0, kDNSServiceInterfaceIndexLocalOnly, type, "local.", {
                    _, flags, _, error, name, type, domain, context in
                    guard let context, error == kDNSServiceErr_NoError, let name, let type, let domain else { return }
                    let owner = Unmanaged<LocalAdvert>.fromOpaque(context).takeUnretainedValue()
                    owner.browsed(String(cString: name), type: String(cString: type), domain: String(cString: domain),
                                  added: flags & DNSServiceFlags(kDNSServiceFlagsAdd) != 0)
                }, Unmanaged.passUnretained(self).toOpaque())
            guard result == kDNSServiceErr_NoError, let browser else {
                stopOnQueue()
                throw Failure.dns(result)
            }
            let scheduled = DNSServiceSetDispatchQueue(browser, queue)
            guard scheduled == kDNSServiceErr_NoError else {
                stopOnQueue()
                throw Failure.dns(scheduled)
            }
        }
    }

    private func browsed(_ name: String, type: String, domain: String, added: Bool) {
        guard added else {
            names.remove(name)
            records[name] = nil
            if let resolver = resolvers.removeValue(forKey: name) { DNSServiceRefDeallocate(resolver) }
            return
        }
        names.insert(name)
        guard resolvers[name] == nil, resolvers.count < 16 else { return }
        var resolver: DNSServiceRef?
        let result = DNSServiceResolve(
            &resolver, 0, kDNSServiceInterfaceIndexLocalOnly, name, type, domain, {
                ref, _, _, error, _, _, port, length, txt, context in
                guard let context, let ref, error == kDNSServiceErr_NoError else { return }
                let owner = Unmanaged<LocalAdvert>.fromOpaque(context).takeUnretainedValue()
                owner.resolved(ref, port: UInt16(bigEndian: port),
                               txt: txt.map { Data(bytes: $0, count: Int(length)) } ?? Data())
            }, Unmanaged.passUnretained(self).toOpaque())
        guard result == kDNSServiceErr_NoError, let resolver else { return }
        resolvers[name] = resolver
        if DNSServiceSetDispatchQueue(resolver, queue) != kDNSServiceErr_NoError {
            resolvers[name] = nil
            DNSServiceRefDeallocate(resolver)
        }
    }

    private func resolved(_ resolver: DNSServiceRef, port: UInt16, txt: Data) {
        guard let name = resolvers.first(where: { $0.value == resolver })?.key, port != 0 else { return }
        records[name] = Record(name: name, port: port, txt: txt)
        for (_, check) in waiters { _ = check(names, records) }
    }

    private func stopOnQueue() {
        for resolver in resolvers.values { DNSServiceRefDeallocate(resolver) }
        resolvers.removeAll()
        if let browser { DNSServiceRefDeallocate(browser) }
        browser = nil
        names.removeAll()
        records.removeAll()
    }
}
