import ArgumentParser
import Foundation
import Testing
@testable import AXe

/// `axe wait`: its options, what counts as present, and the polling loop, without a simulator.
@Suite("Wait command")
struct WaitCommandTests {
    private static let udid = "4A4D3F14-5E8B-4C5B-9D1E-4F2A5B6C7D8E"
    private static let snapshot = "0B7C9E64-6B1F-4E0B-9A55-2F0E6C1D3A10"

    private func refusal(_ arguments: [String]) -> String? {
        do {
            _ = try Wait.parse(arguments + ["--udid", Self.udid])
            return nil
        } catch {
            return Wait.message(for: error)
        }
    }

    private func roots(_ json: String) throws -> [AccessibilityElement] {
        try JSONDecoder().decode([AccessibilityElement].self, from: Data(json.utf8))
    }

    @Test("wait refuses a missing, repeated or empty selector and out-of-range timing", arguments: [
        ([], "Use exactly one of --id, --label, or --value."),
        (["--id", "Saved", "--label", "Saved"], "Use exactly one of --id, --label, or --value."),
        (["--id", "  "], "--id must not be empty."),
        (["--id", "Saved", "--element-type", " "], "--element-type must not be empty."),
        (["--id", "Saved", "--timeout", "31"], "--timeout must be 0 to 30 seconds."),
        (["--id", "Saved", "--timeout=-1"], "--timeout must be 0 to 30 seconds."),
        (["--id", "Saved", "--poll-interval", "0.01"], "--poll-interval must be 0.05 to 30 seconds."),
        (["--id", "Saved", "--agent", "--snapshot-id", snapshot, "--ref", "e3"],
         "wait takes a selector, not --snapshot-id or --ref."),
    ])
    func refusals(arguments: [String], message: String) {
        #expect(refusal(arguments)?.contains(message) == true)
    }

    @Test("wait takes each selector, both states and agent mode")
    func validOptions() throws {
        #expect(try Wait.parse(["--id", "Saved", "--udid", Self.udid]).state == .present)
        let absent = try Wait.parse(["--label", "Loading", "--element-type", "StaticText", "--state", "absent",
            "--timeout", "0", "--poll-interval", "0.05", "--udid", Self.udid])
        #expect(absent.state == .absent && absent.timeout == 0)
        _ = try Wait.parse(["--value", "ready", "--agent", "--udid", Self.udid])
    }

    @Test("With --agent the wait ends in a capture of the active screen, as describe-ui --agent takes it")
    func agentCapture() throws {
        let request = try Wait.parse(["--id", "Saved", "--agent", "--udid", Self.udid]).captureRequest()
        let capture = try #require(request.agent)
        #expect(capture.kind == .describe && capture.snapshotID == nil && capture.ref == nil)
        #expect(request.screenID == nil && request.screenUUID == nil)
    }

    @Test("An element is present when the tree holds it and neither it nor a parent is hidden")
    func presence() throws {
        let tree = try roots(#"""
            [{"type":"Application","children":[
                {"type":"Button","AXUniqueId":"save","AXLabel":"Save","AXValue":"ready"},
                {"type":"Group","hidden":true,"children":[{"type":"StaticText","AXUniqueId":"spinner"}]},
                {"type":"StaticText","AXUniqueId":"banner","hidden":true}]}]
            """#)
        #expect(AccessibilityQuery.id("save").isPresent(in: tree, elementType: nil))
        #expect(AccessibilityQuery.label(" Save ").isPresent(in: tree, elementType: "Button"))
        #expect(AccessibilityQuery.value("ready").isPresent(in: tree, elementType: nil))
        #expect(!AccessibilityQuery.id("save").isPresent(in: tree, elementType: "Switch"))
        #expect(!AccessibilityQuery.id("spinner").isPresent(in: tree, elementType: nil))
        #expect(!AccessibilityQuery.id("banner").isPresent(in: tree, elementType: nil))
        #expect(!AccessibilityQuery.id("missing").isPresent(in: tree, elementType: nil))
    }

    @Test("A tree without its content is no proof that an element is gone")
    func emptyTrees() throws {
        #expect(!ElementWait.holdsContent([]))
        // An application that is still starting.
        #expect(try !ElementWait.holdsContent(roots(#"[{"type":"Application","pid":1,"children":[]}]"#)))
        #expect(try !ElementWait.holdsContent(roots(#"[{"type":"Application","pid":1}]"#)))
        #expect(try ElementWait.holdsContent(roots(#"[{"type":"Application","pid":1,"children":[{"type":"Button"}]}]"#)))
        // Two apps side by side: one that came back empty hides whatever it shows.
        #expect(try !ElementWait.holdsContent(roots(#"""
            [{"type":"Application","pid":1,"children":[{"type":"Button"}]},{"type":"Application","pid":2,"children":[]}]
            """#)))
        #expect(try ElementWait.holdsContent(roots(#"""
            [{"type":"Application","pid":1,"children":[{"type":"Button"}]},
             {"type":"Application","pid":2,"children":[{"type":"StaticText"}]}]
            """#)))
    }

    @MainActor
    @Test("An empty tree keeps the wait going for either state, and is not reported as the element gone")
    func emptyReads() async throws {
        let empty = try roots(#"[{"type":"Application","pid":1,"children":[]}]"#)
        let without = try roots(#"[{"type":"Application","pid":1,"children":[{"type":"Button","AXUniqueId":"other"}]}]"#)
        let with = try roots(#"[{"type":"Application","pid":1,"children":[{"type":"Button","AXUniqueId":"target"}]}]"#)

        // Gone only once a tree with content lacks it: the empty first read does not count.
        var reads = 0
        let gone = try await ElementWait.observing(for: .absent, query: .id("target"), elementType: nil,
                                                   timeout: 5, pollInterval: 0.05) {
            reads += 1
            return reads == 1 ? empty : without
        }
        #expect(gone.reads == 2)

        // Still empty at the deadline: the tree was unreadable, which is not a timeout of the wait.
        do {
            _ = try await ElementWait.observing(for: .absent, query: .id("target"), elementType: nil,
                                                timeout: 0.1, pollInterval: 0.05) { empty }
            Issue.record("An empty tree was taken as the element gone.")
        } catch let error as CLIError {
            #expect(error.code == .treeUnavailable)
        }

        // An element that is still there is a timeout, as before.
        do {
            _ = try await ElementWait.observing(for: .absent, query: .id("target"), elementType: nil,
                                                timeout: 0.1, pollInterval: 0.05) { with }
            Issue.record("The wait did not time out.")
        } catch let error as CLIError {
            #expect(error.code == .timeout)
        }

        // Waiting for an element to appear reads on through empty trees, and times out as a timeout.
        reads = 0
        let appeared = try await ElementWait.observing(for: .present, query: .id("target"), elementType: nil,
                                                       timeout: 5, pollInterval: 0.05) {
            reads += 1
            return reads < 3 ? empty : with
        }
        #expect(appeared.reads == 3)
        do {
            _ = try await ElementWait.observing(for: .present, query: .id("target"), elementType: nil,
                                                timeout: 0.1, pollInterval: 0.05) { empty }
            Issue.record("The wait did not time out.")
        } catch let error as CLIError {
            #expect(error.code == .timeout)
        }
    }

    @MainActor
    @Test("A read that fails after an empty one ends the wait with its own error, a reader's timeout included")
    func readerTimeoutIsNotAnEmptyTree() async throws {
        let empty = try roots(#"[{"type":"Application","pid":1,"children":[]}]"#)
        var reads = 0
        do {
            _ = try await ElementWait.observing(for: .absent, query: .id("target"), elementType: nil,
                                                timeout: 5, pollInterval: 0.05) {
                reads += 1
                if reads > 1 { throw CLIError(errorDescription: "The reader timed out.", code: .timeout) }
                return empty
            }
            Issue.record("The failed read did not end the wait.")
        } catch let error as CLIError {
            #expect(error.code == .timeout && error.errorDescription == "The reader timed out." && reads == 2)
        }
    }

    @MainActor
    @Test("A device's unavailable tree is read again, and is the wait's own error when the time runs out",
          arguments: [ElementWait.State.present, ElementWait.State.absent])
    func deviceUnavailableTree(state: ElementWait.State) async throws {
        let message = "AXe could not read a complete accessibility tree. Close any blocking alert on the device and retry."
        let unavailable = CLIOutputFailure(code: "treeUnavailable", message: message)
        let other = try roots(#"[{"type":"Application","pid":1,"children":[{"type":"Button","AXUniqueId":"other"}]}]"#)
        let target = try roots(#"[{"type":"Application","pid":1,"children":[{"type":"Button","AXUniqueId":"target"}]}]"#)

        // An app that is still starting: unavailable, then its tree in the state waited for.
        var reads = 0
        let outcome = try await ElementWait.observing(for: state, query: .id("target"), elementType: nil,
                                                      timeout: 5, pollInterval: 0.05) {
            reads += 1
            if reads == 1 { throw unavailable }
            return state == .present ? target : other
        }
        #expect(outcome.reads == 2)

        // Never readable: the device's own failure and its advice, not a timeout of the wait.
        do {
            _ = try await ElementWait.observing(for: state, query: .id("target"), elementType: nil,
                                                timeout: 0.1, pollInterval: 0.05) { throw unavailable }
            Issue.record("An unreadable tree ended the wait as a success.")
        } catch let failure as CLIOutputFailure {
            #expect(failure.code == "treeUnavailable" && failure.message == message)
        }

        // Any other failure of a read ends the wait at once.
        reads = 0
        do {
            _ = try await ElementWait.observing(for: state, query: .id("target"), elementType: nil,
                                                timeout: 5, pollInterval: 0.05) {
                reads += 1
                throw CLIOutputFailure(code: "targetNotFound", message: "No device.")
            }
            Issue.record("A failed read did not end the wait.")
        } catch let failure as CLIOutputFailure {
            #expect(failure.code == "targetNotFound" && reads == 1)
        }
    }

    @MainActor
    @Test("A state that already holds succeeds on the first read", arguments: [
        (ElementWait.State.present, true), (ElementWait.State.absent, false),
    ])
    func alreadyThere(state: ElementWait.State, present: Bool) async throws {
        var reads = 0
        let outcome = try await ElementWait.poll(for: state, query: .id("target"), timeout: 5, pollInterval: 5) {
            reads += 1
            return present
        }
        // Well under the 5 s poll interval: nothing was waited for.
        #expect(outcome.reads == 1 && reads == 1 && outcome.elapsed < 2.5)
    }

    @MainActor
    @Test("wait reads again until the element appears or goes", arguments: [
        ElementWait.State.present, ElementWait.State.absent,
    ])
    func changesWhilePolling(state: ElementWait.State) async throws {
        var reads = 0
        let outcome = try await ElementWait.poll(for: state, query: .id("target"), timeout: 5, pollInterval: 0.05) {
            reads += 1
            // Present from the third read for `present`; gone from the third read for `absent`.
            return (reads >= 3) == (state == .present)
        }
        #expect(outcome.reads == 3 && outcome.elapsed >= 0.1)
    }

    @MainActor
    @Test("wait fails with timeout, after a last read at the deadline", arguments: [
        (ElementWait.State.present, "No accessibility element matched --id 'target' within 0.2 s."),
        (ElementWait.State.absent, "An accessibility element still matched --id 'target' after 0.2 s."),
    ])
    func timesOut(state: ElementWait.State, message: String) async throws {
        var reads = 0
        let started = ContinuousClock.now
        do {
            _ = try await ElementWait.poll(for: state, query: .id("target"), timeout: 0.2, pollInterval: 0.05) {
                reads += 1
                return state == .absent
            }
            Issue.record("The wait did not time out.")
        } catch let error as CLIError {
            #expect(error.code == .timeout && error.errorDescription == message)
        }
        // The first read and the one at the deadline always happen; how many fit between them depends
        // on how busy the Mac is.
        #expect(reads >= 2 && started.duration(to: .now) >= .milliseconds(200))
    }

    @MainActor
    @Test("--timeout 0 reads the screen once")
    func singleRead() async throws {
        var reads = 0
        do {
            _ = try await ElementWait.poll(for: .present, query: .label("Saved"), timeout: 0, pollInterval: 0.05) {
                reads += 1
                return false
            }
            Issue.record("The single read did not fail.")
        } catch let error as CLIError {
            #expect(error.code == .timeout && error.errorDescription == "No accessibility element matches --label 'Saved'.")
        }
        #expect(reads == 1)
    }

    @MainActor
    @Test("A failed read ends the wait with that failure")
    func readFailure() async throws {
        await #expect(throws: CLIError.self) {
            _ = try await ElementWait.poll(for: .present, query: .id("target"), timeout: 5, pollInterval: 0.05) {
                throw CLIError(errorDescription: "The tree could not be read.", code: .treeUnavailable)
            }
        }
    }

    @Test("The result names the state, the time it took and the reads")
    func output() {
        let output = WaitOutput(udid: Self.udid, state: .absent, outcome: .init(reads: 5, elapsed: 1.2349))
        #expect(output.elapsedSeconds == 1.235 && output.reads == 5)
        #expect(output.text(for: .id("LoadingSpinner")) == "--id 'LoadingSpinner' is absent after 1.2 s (5 reads)")
        let first = WaitOutput(udid: Self.udid, state: .present, outcome: .init(reads: 1, elapsed: 0.04))
        #expect(first.text(for: .label("Saved")) == "--label 'Saved' is present after 0 s (1 read)")
    }
}
