import Foundation
import dnssd

/// Reads this device's native service from the local DNS-SD authoritative cache.
/// No network-wide browse, service registration or Apple protocol request is made.
final class PhoneDeviceDiscovery {
    private struct Candidate {
        let resolver: DNSServiceRef
        var record: DeviceDiscoveryRecord?
    }

    private let queue = DispatchQueue(label: "AXe.PhoneDeviceDiscovery")
    private let queueKey = DispatchSpecificKey<Bool>()
    private let record: (DeviceDiscoveryRecord) -> Void
    private let diagnostic: (String) -> Void
    private var browser: DNSServiceRef?
    private var candidates: [String: Candidate] = [:]
    private var timer: DispatchSourceTimer?
    private var published: DeviceDiscoveryRecord?
    private var lastDiagnostic: String?
    private var stopped = false

    init(record: @escaping (DeviceDiscoveryRecord) -> Void,
         diagnostic: @escaping (String) -> Void) {
        self.record = record
        self.diagnostic = diagnostic
        queue.setSpecific(key: queueKey, value: true)
    }

    deinit { stop() }

    func start() {
        onQueue {
            guard !stopped, browser == nil else { return }
            let result = DNSServiceBrowse(
                &browser, 0, kDNSServiceInterfaceIndexLocalOnly,
                "_remotepairing._tcp", "local.", {
                    _, flags, _, error, name, type, domain, context in
                    guard let context else { return }
                    let owner = Unmanaged<PhoneDeviceDiscovery>.fromOpaque(context).takeUnretainedValue()
                    guard error == kDNSServiceErr_NoError else {
                        owner.note("browse error=\(error)")
                        owner.stopOnQueue()
                        return
                    }
                    guard let name, let type, let domain else { return }
                    owner.browsed(name: String(cString: name), type: String(cString: type),
                                  domain: String(cString: domain),
                                  added: flags & DNSServiceFlags(kDNSServiceFlagsAdd) != 0)
                }, Unmanaged.passUnretained(self).toOpaque())
            guard result == kDNSServiceErr_NoError, let browser else {
                note("browse start error=\(result)")
                stopOnQueue()
                return
            }
            let scheduled = DNSServiceSetDispatchQueue(browser, queue)
            guard scheduled == kDNSServiceErr_NoError else {
                note("browse queue error=\(scheduled)")
                stopOnQueue()
                return
            }
            let timer = DispatchSource.makeTimerSource(queue: queue)
            timer.setEventHandler { [weak self] in self?.publish(repeatRecord: true) }
            timer.schedule(deadline: .now() + 5, repeating: 5)
            self.timer = timer
            timer.resume()
            note("waiting")
        }
    }

    func stop() {
        onQueue { stopOnQueue() }
    }

    private func browsed(name: String, type: String, domain: String, added: Bool) {
        if !added {
            if let candidate = candidates.removeValue(forKey: name) {
                DNSServiceRefDeallocate(candidate.resolver)
            }
            publish()
            return
        }
        guard candidates[name] == nil else { return }
        guard candidates.count < 8 else {
            note("too many local services")
            stopOnQueue()
            return
        }
        var resolver: DNSServiceRef?
        // LocalOnly is deliberate here too: only this machine's authoritative
        // records are used, even when browse reports interface index zero (Any).
        let result = DNSServiceResolve(
            &resolver, 0, kDNSServiceInterfaceIndexLocalOnly, name, type, domain, {
                ref, _, _, error, _, _, port, length, txt, context in
                guard let context, let ref else { return }
                let owner = Unmanaged<PhoneDeviceDiscovery>.fromOpaque(context).takeUnretainedValue()
                owner.resolved(ref, error: error, port: UInt16(bigEndian: port),
                               txt: txt.map { Data(bytes: $0, count: Int(length)) } ?? Data())
            }, Unmanaged.passUnretained(self).toOpaque())
        guard result == kDNSServiceErr_NoError, let resolver else {
            note("resolve start error=\(result)")
            stopOnQueue()
            return
        }
        candidates[name] = Candidate(resolver: resolver)
        let scheduled = DNSServiceSetDispatchQueue(resolver, queue)
        guard scheduled == kDNSServiceErr_NoError else {
            note("resolve queue error=\(scheduled)")
            stopOnQueue()
            return
        }
        publish()
    }

    private func resolved(_ resolver: DNSServiceRef, error: DNSServiceErrorType,
                          port: UInt16, txt: Data) {
        guard let name = candidates.first(where: { $0.value.resolver == resolver })?.key else { return }
        guard error == kDNSServiceErr_NoError else {
            candidates[name]?.record = nil
            published = nil
            note("resolve error=\(error)")
            return
        }
        let value = DeviceDiscoveryRecord(name: name, port: port, txt: txt)
        do {
            _ = try value.datagram()
            candidates[name]?.record = value
            publish()
        } catch {
            candidates[name]?.record = nil
            published = nil
            note("invalid local record")
        }
    }

    private func publish(repeatRecord: Bool = false) {
        guard !stopped else { return }
        guard candidates.count == 1, let value = candidates.values.first?.record else {
            published = nil
            note(candidates.count > 1 ? "ambiguous local services" : "waiting")
            return
        }
        guard repeatRecord || published != value else { return }
        published = value
        note("record port=\(value.port) txt-bytes=\(value.txt.count)")
        record(value)
    }

    private func note(_ message: String) {
        guard message != lastDiagnostic else { return }
        lastDiagnostic = message
        diagnostic("device-discovery \(message)")
    }

    private func stopOnQueue() {
        stopped = true
        timer?.setEventHandler {}
        timer?.cancel()
        timer = nil
        for candidate in candidates.values { DNSServiceRefDeallocate(candidate.resolver) }
        candidates.removeAll()
        if let browser { DNSServiceRefDeallocate(browser) }
        browser = nil
        published = nil
    }

    private func onQueue(_ body: () -> Void) {
        if DispatchQueue.getSpecific(key: queueKey) == true { body() }
        else { queue.sync(execute: body) }
    }
}
