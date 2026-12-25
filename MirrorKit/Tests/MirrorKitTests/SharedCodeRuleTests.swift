import Foundation
import Testing

/// The modules are shared by the iPhone and iPad app and the Mac app, so none of them may reach
/// for one platform. What differs goes through `MirrorPlatform` and `MirrorPlatformViews`.
@Suite("MirrorKit: the shared code stays shared")
struct SharedCodeRuleTests {
    private static let sources = URL(fileURLWithPath: #filePath)
        .deletingLastPathComponent().deletingLastPathComponent().deletingLastPathComponent()
        .appendingPathComponent("Sources")
    /// The one file that may tell the platforms apart: the modifiers they spell differently.
    private static let seam = "MirrorUI/PlatformViews.swift"

    private static func swiftFiles() throws -> [(name: String, text: String)] {
        let root = sources.resolvingSymlinksInPath().path
        var found: [(String, String)] = []
        for module in try FileManager.default.contentsOfDirectory(atPath: sources.path) {
            let folder = sources.appendingPathComponent(module).resolvingSymlinksInPath()
            for file in try FileManager.default.contentsOfDirectory(atPath: folder.path) where file.hasSuffix(".swift") {
                let text = try String(contentsOf: folder.appendingPathComponent(file), encoding: .utf8)
                found.append(("\(module)/\(file)", text))
            }
        }
        #expect(!found.isEmpty, "No sources under \(root)")
        return found
    }

    @Test("No module imports UIKit or AppKit")
    func noPlatformFrameworks() throws {
        for file in try Self.swiftFiles() {
            for line in file.text.split(separator: "\n") where line.hasPrefix("import ") {
                #expect(line != "import UIKit" && line != "import AppKit", "\(file.name) has \(line)")
            }
        }
    }

    @Test("Only the seam tells iOS from macOS")
    func noPlatformConditions() throws {
        for file in try Self.swiftFiles() where file.name != Self.seam {
            #expect(!file.text.contains("#if os("), "\(file.name) has a platform condition")
            #expect(!file.text.contains("canImport(UIKit)") && !file.text.contains("canImport(AppKit)"), "\(file.name) asks which framework is there")
        }
    }
}
