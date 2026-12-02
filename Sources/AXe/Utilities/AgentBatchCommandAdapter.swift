import ArgumentParser
import Foundation

enum AgentBatchCommandAdapter {
    @MainActor
    static func run(file: String, expectedPID: Int32?, simulatorUDID: String) async throws {
        let url = URL(fileURLWithPath: file)
        guard try url.resourceValues(forKeys: [.isRegularFileKey]).isRegularFile == true else {
            throw ValidationError("Agent batch --file must be a regular JSON file.")
        }
        let handle = try FileHandle(forReadingFrom: url)
        defer { try? handle.close() }
        let bytes = try handle.read(upToCount: 16_385) ?? Data()
        try await run(data: bytes, expectedPID: expectedPID, simulatorUDID: simulatorUDID)
    }

    @MainActor
    static func run(data: Data, expectedPID: Int32?, simulatorUDID: String) async throws {
        // Agent batch steps carry no options, so every type step uses the simulator's own layout. A
        // physical device does not report its keyboard, and types US key positions.
        let layout = AutomationTarget.isPhysicalInputUDID(simulatorUDID) ? TypingLayout.us
            : try TypingLayout.resolve(TypingLayout.automatic, simulatorUDID: simulatorUDID)
        try await AgentModeCommandAdapter.send(request(data: data, expectedPID: expectedPID, layout: layout), simulatorUDID: simulatorUDID)
    }

    /// Both public input forms use the same bounded document and native request validation.
    static func request(data bytes: Data, expectedPID: Int32?, layout: TypingLayout? = nil) throws -> SelectedHIDRequest {
        guard !bytes.isEmpty, bytes.count <= 16_384 else {
            throw ValidationError("Agent batch JSON must contain 1...16384 bytes.")
        }
        let document: AgentBatchDocument
        do {
            document = try JSONDecoder().decode(AgentBatchDocument.self, from: bytes)
        } catch is DecodingError {
            // A malformed file is the caller's mistake, not a response AXe failed to read.
            throw ValidationError("Agent batch JSON is malformed or lacks a steps array.")
        }
        let batch = AgentBatchRequest(expectedPID: expectedPID, snapshotID: document.snapshotID, steps: document.steps, layout: layout)
        try batch.validate()
        let request = SelectedHIDRequest(version: SelectedHIDRequest.version, requestID: UUID(),
            screenID: nil, screenUUID: nil, operation: .complete, token: nil, payload: .agentBatch(batch))
        try request.validate()
        return request
    }
}
