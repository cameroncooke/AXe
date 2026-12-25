import Foundation
import dnssd
import Darwin

/// Publishes an existing service identity through a listener on this device's IPv4 loopback.
/// The caller supplies the unchanged service name and raw TXT record from the real service.
final class LocalOnlyBonjourRegistrar {
    struct State {
        let addressRegistered: Bool
        let serviceRegistered: Bool
        let error: DNSServiceErrorType?
    }

    enum Failure: Error {
        case invalidName, invalidTXT, invalidPort, alreadyStarted, loopbackUnavailable
        case dns(DNSServiceErrorType)
    }

    let target: String
    private let name: String
    private let serviceType: String
    private let txtRecord: Data
    private let port: UInt16
    private let queue = DispatchQueue(label: "AXe.LocalOnlyBonjourRegistrar")
    private let queueKey = DispatchSpecificKey<Bool>()
    private var addressConnection: DNSServiceRef?
    private var service: DNSServiceRef?
    private var addressRegistered = false
    private var serviceRegistered = false
    private var lastError: DNSServiceErrorType?

    init(name: String, serviceType: String, txtRecord: Data, port: UInt16) {
        self.name = name
        self.serviceType = serviceType
        self.txtRecord = txtRecord
        self.port = port
        target = "axe-loopback-\(UUID().uuidString.lowercased()).local."
        queue.setSpecific(key: queueKey, value: true)
    }

    deinit { stop() }

    func start() throws {
        try onQueue {
            guard service == nil, addressConnection == nil else { throw Failure.alreadyStarted }
            guard (1...63).contains(name.utf8.count), !name.utf8.contains(0) else {
                throw Failure.invalidName
            }
            guard port != 0 else { throw Failure.invalidPort }
            guard !txtRecord.isEmpty, txtRecord.count <= Int(UInt16.max) else {
                throw Failure.invalidTXT
            }
            var offset = 0
            while offset < txtRecord.count {
                offset += 1 + Int(txtRecord[offset])
                guard offset <= txtRecord.count else { throw Failure.invalidTXT }
            }
            lastError = nil
            do {
                // Network.framework does not browse the special LocalOnly scope. Use the
                // actual loopback interface for both discovery and the address lookup.
                let interfaceIndex = try loopbackInterfaceIndex()
                try registerAddress(on: interfaceIndex)
                try registerService(on: interfaceIndex)
            } catch {
                stopOnQueue()
                throw error
            }
        }
    }

    func stop() {
        onQueue { stopOnQueue() }
    }

    func state() -> State {
        onQueue {
            State(addressRegistered: addressRegistered, serviceRegistered: serviceRegistered,
                  error: lastError)
        }
    }

    private func onQueue<T>(_ body: () throws -> T) rethrows -> T {
        if DispatchQueue.getSpecific(key: queueKey) == true { return try body() }
        return try queue.sync(execute: body)
    }

    private func loopbackInterfaceIndex() throws -> UInt32 {
        var addresses: UnsafeMutablePointer<ifaddrs>?
        guard getifaddrs(&addresses) == 0, let first = addresses else {
            throw Failure.loopbackUnavailable
        }
        defer { freeifaddrs(first) }
        var current: UnsafeMutablePointer<ifaddrs>? = first
        while let entry = current {
            let interface = entry.pointee
            if interface.ifa_flags & UInt32(IFF_LOOPBACK) != 0,
               interface.ifa_addr?.pointee.sa_family == UInt8(AF_INET) {
                let index = if_nametoindex(interface.ifa_name)
                guard index != 0 else { throw Failure.loopbackUnavailable }
                return index
            }
            current = interface.ifa_next
        }
        throw Failure.loopbackUnavailable
    }

    private func registerAddress(on interfaceIndex: UInt32) throws {
        try check(DNSServiceCreateConnection(&addressConnection))
        guard let addressConnection else { throw Failure.dns(DNSServiceErrorType(kDNSServiceErr_Unknown)) }
        var record: DNSRecordRef?
        let loopback: [UInt8] = [127, 0, 0, 1]
        let result = loopback.withUnsafeBytes { bytes in
            DNSServiceRegisterRecord(
                addressConnection, &record, DNSServiceFlags(kDNSServiceFlagsUnique),
                interfaceIndex, target,
                UInt16(kDNSServiceType_A), UInt16(kDNSServiceClass_IN),
                UInt16(bytes.count), bytes.baseAddress, 0,
                { _, _, _, error, context in
                    guard let context else { return }
                    let owner = Unmanaged<LocalOnlyBonjourRegistrar>.fromOpaque(context).takeUnretainedValue()
                    owner.addressRegistered = error == kDNSServiceErr_NoError
                    owner.received(error)
                }, Unmanaged.passUnretained(self).toOpaque())
        }
        try check(result)
        try check(DNSServiceSetDispatchQueue(addressConnection, queue))
    }

    private func registerService(on interfaceIndex: UInt32) throws {
        let result = txtRecord.withUnsafeBytes { bytes in
            DNSServiceRegister(
                &service, DNSServiceFlags(kDNSServiceFlagsNoAutoRename),
                interfaceIndex, name, serviceType, "local.", target,
                port.bigEndian, UInt16(bytes.count), bytes.baseAddress,
                { _, _, error, _, _, _, context in
                    guard let context else { return }
                    let owner = Unmanaged<LocalOnlyBonjourRegistrar>.fromOpaque(context).takeUnretainedValue()
                    owner.serviceRegistered = error == kDNSServiceErr_NoError
                    owner.received(error)
                }, Unmanaged.passUnretained(self).toOpaque())
        }
        try check(result)
        guard let service else { throw Failure.dns(DNSServiceErrorType(kDNSServiceErr_Unknown)) }
        try check(DNSServiceSetDispatchQueue(service, queue))
    }

    private func received(_ error: DNSServiceErrorType) {
        guard error != kDNSServiceErr_NoError else { return }
        lastError = error
        stopOnQueue()
    }

    private func stopOnQueue() {
        // The public API requires deallocation on the queue used for callbacks.
        if let service {
            DNSServiceRefDeallocate(service)
            self.service = nil
        }
        if let addressConnection {
            DNSServiceRefDeallocate(addressConnection)
            self.addressConnection = nil
        }
        addressRegistered = false
        serviceRegistered = false
    }

    private func check(_ result: DNSServiceErrorType) throws {
        guard result == kDNSServiceErr_NoError else { throw Failure.dns(result) }
    }
}
