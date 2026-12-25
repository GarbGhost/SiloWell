import XCTest
@testable import SiloWellApp

final class ButtonInteractionRegressionTests: XCTestCase {
    private var sourcesRoot: URL {
        URL(fileURLWithPath: #filePath)
            .deletingLastPathComponent() // SiloWellTests
            .deletingLastPathComponent() // Tests
            .deletingLastPathComponent() // App
            .appendingPathComponent("Sources/SiloWellApp", isDirectory: true)
    }

    private func allSwiftFiles() throws -> [URL] {
        let fm = FileManager.default
        guard let enumerator = fm.enumerator(at: sourcesRoot, includingPropertiesForKeys: nil) else {
            return []
        }
        return enumerator.compactMap { $0 as? URL }.filter { $0.pathExtension == "swift" }
    }

    func testEditorialTactileButtonStyleDefaultsMatchUnifiedStandard() {
        let style = EditorialTactileButtonStyle()
        XCTAssertEqual(style.hoverScale, 1.03, accuracy: 0.0001)
        XCTAssertEqual(style.pressScale, 0.95, accuracy: 0.0001)
        XCTAssertEqual(style.hoverOffsetY, 0, accuracy: 0.0001)
        XCTAssertEqual(style.tiltDegrees, 0, accuracy: 0.0001)
    }

    func testNoLegacySystemButtonsOrMismatchedTiltInLiveViews() throws {
        let files = try allSwiftFiles()
        XCTAssertFalse(files.isEmpty)

        var violations: [String] = []
        for file in files where file.lastPathComponent != "LiquidGlassDesign.swift" {
            let content = try String(contentsOf: file, encoding: .utf8)
            for (index, line) in content.components(separatedBy: .newlines).enumerated() {
                if line.contains(".silowellGlassButton(") {
                    violations.append("\(file.lastPathComponent):\(index + 1): stray silowellGlassButton")
                }
                if line.contains("EditorialTactileButtonStyle(") && line.contains("tiltDegrees:") && !line.contains("tiltDegrees: 0") {
                    violations.append("\(file.lastPathComponent):\(index + 1): non-zero tiltDegrees")
                }
                if line.contains("EditorialTactileButtonStyle(") && line.contains("hoverOffsetY:") && !line.contains("hoverOffsetY: 0") {
                    violations.append("\(file.lastPathComponent):\(index + 1): non-zero hoverOffsetY")
                }
            }
        }
        XCTAssertTrue(violations.isEmpty, "Button consistency violations:\n" + violations.joined(separator: "\n"))
    }

    func testEveryPointingHandPushHasMatchingPop() throws {
        for file in try allSwiftFiles() {
            let content = try String(contentsOf: file, encoding: .utf8)
            let pushes = content.components(separatedBy: "NSCursor.pointingHand.push()").count - 1
            let pops = content.components(separatedBy: "NSCursor.pop()").count - 1
            XCTAssertEqual(pushes, pops, "Unbalanced NSCursor push/pop in \(file.lastPathComponent)")
        }
    }

    func testNoDoubleStackedInteractiveGlassInsideButtons() throws {
        for file in try allSwiftFiles() {
            let content = try String(contentsOf: file, encoding: .utf8)
            XCTAssertFalse(
                content.contains(".silowellGlassCard(") && content.contains("interactive: true"),
                "Avoid stacking interactive: true glass inside custom button styles in \(file.lastPathComponent)"
            )
            XCTAssertFalse(
                content.contains(".silowellGlassCapsule(interactive: true"),
                "Avoid stacking interactive: true glass capsule inside custom button styles in \(file.lastPathComponent)"
            )
        }
    }

    func testNoHardcodedLightColorSchemeOverrides() throws {
        var hits: [String] = []
        for file in try allSwiftFiles() {
            let content = try String(contentsOf: file, encoding: .utf8)
            for (index, line) in content.components(separatedBy: .newlines).enumerated() {
                if line.contains(".environment(\\.colorScheme, .light)") {
                    hits.append("\(file.lastPathComponent):\(index + 1)")
                }
            }
        }
        XCTAssertTrue(hits.isEmpty, "Hardcoded light colorScheme breaks Dark Mode popovers:\n" + hits.joined(separator: "\n"))
    }

    func testLoginAndSettingsLocalizationKeysExistInRussianAndEnglish() throws {
        let requiredKeys = ["login.title", "settings.section.general", "downloads.preview.automaticSorting"]
        for lang in ["ru", "en"] {
            let url = sourcesRoot.appendingPathComponent("Resources/\(lang).lproj/Localizable.strings")
            let content = try String(contentsOf: url, encoding: .utf8)
            for key in requiredKeys {
                XCTAssertTrue(content.contains("\"\(key)\" ="), "Missing key \(key) in \(lang).lproj/Localizable.strings")
            }
        }
    }
}
