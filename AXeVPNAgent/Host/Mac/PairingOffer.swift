import Foundation

/// Makes this Mac pairable while a device asks for it, and only then. It runs axe-pair-listen,
/// which has Apple's pairing service listen as Device Hub's "Pair Nearby Device" does, reads
/// the advert that service publishes on this Mac, and passes on the code it makes.
actor PairingOffer {
    struct Offer: Sendable {
        let descriptor: PairingDescriptor
        /// Where Apple's pairing service listens on this Mac for the offer.
        let port: UInt16
    }

    enum Failure: Error {
        case unavailable(String)
        /// What was asked for was taken away while it was being made: the device's VPN went,
        /// or the host is stopping. Nobody is left to tell.
        case withdrawn
    }

    /// How long this Mac may be offered to one VPN session. A Mac is not left open to pairing
    /// for good because a device somewhere keeps asking.
    static let longestOffer: Duration = .seconds(3600)
    /// How long after the last device stopped asking the Mac stays pairable. Longer than the
    /// longest pause a device takes between two askings.
    static let idleLimit: Duration = .seconds(45)

    private let helper: URL
    private let report: @Sendable (String) -> Void
    private var process: Process?
    private var input: Pipe?
    private var listening = false
    private var current: Offer?
    private var starting: Task<Offer, Error>?
    private var code: String?
    /// Xcode on this Mac trusts the device: there is nothing left to offer. True for one VPN
    /// session at a time, unless `known`: a pairing can be removed while the device is away.
    private var settled = false
    /// The bridge was started for a device Xcode knew, and stops by itself if Xcode forgets it.
    private var known = false
    private var recordSeen: ContinuousClock.Instant?
    private var users = 0
    /// Counts every time what is on offer is taken away, so that an asking that was waiting
    /// on something else when it happened can tell, and stops.
    private var epoch = 0
    /// "pair-offer listening" has been said and "withdrawn" has not.
    private var announced = false
    /// When this Mac was first offered to the VPN session that is connected now.
    private var offeredSince: ContinuousClock.Instant?
    /// Pairings that are being carried for the VPN's device at this moment. A code or an
    /// outcome that arrives with none under way belongs to a device on this Mac's own network.
    private var tries = 0
    private var idle: Task<Void, Never>?
    private var listeners: [UUID: AsyncStream<PairingEvent>.Continuation] = [:]

    init(helper: URL, report: @escaping @Sendable (String) -> Void) {
        self.helper = helper
        self.report = report
    }

    /// The device's own record reached this Mac. If Xcode already trusts the device, Apple's
    /// service says so within a moment of the bridge publishing that record.
    func sawDeviceRecord() {
        if recordSeen == nil { recordSeen = .now }
    }

    /// Xcode knows the device. Whatever was on offer is withdrawn. `forGood` is the bridge
    /// that only ever runs for a device Xcode knows; otherwise it holds until the VPN goes.
    func settle(forGood: Bool = false) {
        if forGood { known = true }
        guard !settled else { return }
        settled = true
        epoch += 1
        announced = false
        report("pair-settled")
        stopHelper()
        finishListeners(with: .paired)
    }

    func stop() {
        epoch += 1
        stopHelper()
        finishListeners(with: nil)
    }

    /// The device's VPN has gone, and with it anyone who could pair. Whether Xcode trusts the
    /// device is asked again when its VPN connects again: it is the same device, but its
    /// pairing may have been removed since, and a Mac that went on saying "nothing to pair"
    /// could then never be paired with again until its bridge was started anew.
    func withdraw() {
        if !known { settled = false }
        recordSeen = nil
        offeredSince = nil
        let wasAnnounced = announced
        announced = false
        stop()
        if wasAnnounced { report("pair-offer withdrawn") }
    }

    /// A device's VPN is asking. Counted, so the Mac stops being pairable once none is.
    func attach() -> Bool {
        guard users < 3 else { return false }
        users += 1
        idle?.cancel()
        idle = nil
        return true
    }

    func detach() {
        users = max(0, users - 1)
        guard users == 0, idle == nil else { return }
        idle = Task {
            do { try await Task.sleep(for: Self.idleLimit) } catch { return }
            self.idled()
        }
    }

    /// The device has stopped asking, whether or not a helper is still running: after a try
    /// that failed there is none, and the status would otherwise go on asking for a tap.
    private func idled() {
        idle = nil
        guard users == 0 else { return }
        stopHelper()
        guard announced else { return }
        announced = false
        report("pair-offer withdrawn")
    }

    /// A pairing is being carried for the VPN's device, from the tap to its outcome.
    func tryBegan() { tries += 1 }

    /// The carrying is over and the time for Apple's service to say how it went has passed.
    /// A code nobody is being asked for any more is not left showing, or shown again.
    func tryEnded() {
        tries = max(0, tries - 1)
        guard tries == 0, code != nil else { return }
        code = nil
        report("pair-failed")
        finishListeners(with: .failed)
    }

    /// What to tell a device that asks: nil when Xcode already trusts it.
    func offer() async throws -> Offer? {
        // A device that Xcode already trusts is recognised from its own record within a few
        // seconds of its VPN connecting. Waiting that long keeps a Mac that needs no pairing
        // from being listed on the device for a moment each time.
        let epoch = self.epoch
        let asked = ContinuousClock.now
        while !settled, epoch == self.epoch, asked.duration(to: .now) < .seconds(10) {
            if let recordSeen, recordSeen.duration(to: .now) >= .seconds(6) { break }
            try await Task.sleep(for: .milliseconds(200))
        }
        if settled { return nil }
        guard epoch == self.epoch else { throw Failure.withdrawn }
        if let offeredSince, offeredSince.duration(to: .now) >= Self.longestOffer {
            throw Failure.unavailable("Nobody paired within an hour. Turn Developer VPN off and on again to try again.")
        }
        if let current, process?.isRunning == true { return current }
        do {
            let offer: Offer
            if let starting {
                offer = try await starting.value
            } else {
                let task = Task { try await self.start() }
                starting = task
                defer { starting = nil }
                offer = try await task.value
            }
            // Either may have happened while the helper started.
            if settled { return nil }
            guard epoch == self.epoch else { throw Failure.withdrawn }
            return offer
        } catch {
            // Being settled or withdrawn stops the helper, which looks like a helper that
            // would not start. It is neither a failure nor something to report.
            if settled { return nil }
            guard epoch == self.epoch else { throw Failure.withdrawn }
            throw error
        }
    }

    /// The events of one device's asking: the code, then how it ended. Any code that is still
    /// current comes first. The stream ends when what was on offer no longer is.
    func events() -> (UUID, AsyncStream<PairingEvent>) {
        let id = UUID()
        let (stream, sink) = AsyncStream<PairingEvent>.makeStream()
        listeners[id] = sink
        if let code { sink.yield(.code(code)) }
        return (id, stream)
    }

    func forget(_ id: UUID) {
        listeners.removeValue(forKey: id)?.finish()
    }

    private func start() async throws -> Offer {
        let epoch = self.epoch
        stopHelper()
        let adverts = LocalAdvert(type: PairingDescriptor.serviceType)
        defer { adverts.stop() }
        let known: Set<String>
        do { known = try await adverts.names() } catch {
            throw Failure.unavailable("This Mac's Bonjour service did not answer.")
        }
        // Nothing is started for an asking that was answered while Bonjour was.
        guard epoch == self.epoch, !settled else { throw Failure.withdrawn }
        let process = Process()
        let input = Pipe(), output = Pipe()
        process.executableURL = helper
        process.standardInput = input
        process.standardOutput = output
        process.standardError = FileHandle.nullDevice
        do { try process.run() } catch {
            throw Failure.unavailable("axe-pair-listen did not start.")
        }
        self.process = process
        self.input = input
        listening = false
        let reading = output.fileHandleForReading
        let (lines, sink) = AsyncStream<String>.makeStream()
        reading.eachLine({ sink.yield($0) }, then: {
            process.waitUntilExit()
            sink.finish()
        })
        Task { [weak self] in
            for await line in lines { await self?.heard(line, from: process) }
            await self?.ended(process)
        }
        // Apple's service answers in well under a second when it is going to.
        for _ in 0..<100 where !listening {
            guard epoch == self.epoch else {
                abandon(process)
                throw Failure.withdrawn
            }
            guard self.process === process else {
                throw Failure.unavailable("Apple's pairing service would not listen. First-time pairing needs Xcode 27 or later on this Mac.")
            }
            try await Task.sleep(for: .milliseconds(100))
        }
        guard epoch == self.epoch else {
            abandon(process)
            throw Failure.withdrawn
        }
        guard listening, self.process === process else {
            abandon(process)
            throw Failure.unavailable("Apple's pairing service did not answer.")
        }
        do {
            let record = try await adverts.new(excluding: known, within: 5)
            let descriptor = PairingDescriptor(name: record.name, txt: record.txt)
            try descriptor.validate()
            let offer = Offer(descriptor: descriptor, port: record.port)
            guard epoch == self.epoch, self.process === process else { throw Failure.withdrawn }
            current = offer
            if offeredSince == nil { offeredSince = .now }
            announced = true
            report("pair-offer listening")
            return offer
        } catch let failure as Failure {
            abandon(process)
            throw failure
        } catch {
            abandon(process)
            throw Failure.unavailable("This Mac's pairing advert was not found.")
        }
    }

    /// Stops the helper this start made, and no other.
    private func abandon(_ started: Process) {
        if process === started {
            stopHelper()
        } else if started.isRunning {
            started.terminate()
        }
    }

    private func heard(_ line: String, from source: Process) {
        guard process === source else { return }
        let parts = line.split(separator: "\t", omittingEmptySubsequences: false).map(String.init)
        if line == "listening" {
            listening = true
        } else if parts.count >= 2, parts[0] == "show", let code = PairingEvent.code(parts[1]) {
            // While this Mac is pairable, a device on its own network can ask too. Its code is
            // not this device's to be shown, and is said nowhere.
            guard tries > 0 else {
                report("pair-relay other-device")
                return
            }
            self.code = code
            // The device's name is for whoever reads the Mac's status. It never goes back out.
            let device = parts.count > 2 ? parts[2].filter { !$0.isNewline } : ""
            report(device.isEmpty ? "pair-code \(code)" : "pair-code \(code) \(device)")
            for sink in listeners.values { sink.yield(.code(code)) }
        } else if line == "paired" {
            // Another device's pairing says nothing about this one: the bridge says so when
            // Xcode has the VPN's device.
            guard tries > 0 || code != nil else {
                report("pair-relay other-device")
                return
            }
            settled = true
            epoch += 1
            announced = false
            code = nil
            report("pair-complete")
            finishListeners(with: .paired)
        } else if line.hasPrefix("failed") {
            guard tries > 0 || code != nil else { return }
            code = nil
            report("pair-failed")
            finishListeners(with: .failed)
        }
    }

    private func ended(_ source: Process) {
        guard process === source else { return }
        process = nil
        input = nil
        current = nil
        listening = false
        // A helper that went without saying how a pairing ended leaves a code nobody can use.
        let hadCode = code != nil
        code = nil
        if hadCode { report("pair-failed") }
        // What was on offer is gone. Each device that was asking asks again.
        finishListeners(with: hadCode ? .failed : nil)
    }

    private func finishListeners(with event: PairingEvent?) {
        for sink in listeners.values {
            if let event { sink.yield(event) }
            sink.finish()
        }
        listeners.removeAll()
    }

    private func stopHelper() {
        guard let process else { return }
        self.process = nil
        current = nil
        listening = false
        code = nil
        // Closing its input stops it too, should the signal not reach it.
        try? input?.fileHandleForWriting.close()
        input = nil
        if process.isRunning { process.terminate() }
    }
}
