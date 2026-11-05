import XCTest
@testable import SiloWellApp

final class AppsRestorePlanTests: XCTestCase {
    private func comparison(_ id: Int, kind: AppsInventoryKind = .macOSApplication,
                            manager: AppsInventoryKind? = .homebrewCask, token: String? = "homebrew:cask:sample",
                            status: AppsBackupStatus = .missing) -> AppsBackupComparison {
        let entry = AppsBackupEntry(name: "Application \(id)", bundleIdentifier: kind == .macOSApplication ? "test.app.\(id)" : nil,
                                    version: "1.0", kind: kind, managerIdentifier: token, installationManager: manager)
        return AppsBackupComparison(id: id, entry: entry, status: status, installedVersions: [], installedCopies: [])
    }

    func testLinkedApplicationAndSeparateCaskProduceOneCommand() {
        let comparisons = [comparison(0), comparison(1, kind: .homebrewCask)]
        let rows = AppsRestorePlanner.rows(from: comparisons)
        XCTAssertEqual(rows.compactMap(\.command), ["brew install --cask sample"])
        XCTAssertEqual(rows.count, 1)
        XCTAssertEqual(rows.first?.comparisons, comparisons)
        XCTAssertEqual(AppsRestorePlanner.commands(for: rows, selectedIDs: [rows[0].id]), ["brew install --cask sample"])
        XCTAssertEqual(AppsRestorePlanner.brewfilePreview(for: comparisons, taps: []), "cask \"sample\"")
    }

    func testLinkedApplicationAloneAppearsInBothCommandsAndBrewfile() {
        let rows = AppsRestorePlanner.rows(from: [comparison(0)])
        XCTAssertEqual(rows.compactMap(\.command), ["brew install --cask sample"])
        XCTAssertEqual(AppsRestorePlanner.brewfilePreview(forPlan: rows, taps: []), "cask \"sample\"")
    }

    func testFormulaAndCaskWithSameTokenRemainDifferentOperations() {
        let rows = AppsRestorePlanner.rows(from: [
            comparison(0, kind: .homebrewFormula, manager: .homebrewFormula, token: "sample"),
            comparison(1, kind: .homebrewCask, token: "sample")
        ])
        XCTAssertEqual(rows.count, 2)
        XCTAssertEqual(AppsRestorePlanner.commands(for: rows, selectedIDs: [0, 1]),
                       ["brew install sample", "brew install --cask sample"])
        XCTAssertEqual(AppsRestorePlanner.brewfilePreview(forPlan: rows, taps: []), "brew \"sample\"\ncask \"sample\"")
    }

    func testDifferentTokensAndTapsAreNotGuessedToBeSameProduct() {
        let rows = AppsRestorePlanner.rows(from: [
            comparison(0, token: "sample"),
            comparison(1, token: "vendor/tools/sample"),
            comparison(2, token: "other/tools/sample"),
            comparison(3, token: "different")
        ])
        XCTAssertEqual(rows.count, 4)
        XCTAssertEqual(Set(rows.compactMap(\.command)).count, 4)
    }

    func testRepeatedFormulaUsesOneOperationAndRetainsAllSourceVersions() {
        var second = comparison(1, kind: .homebrewFormula, manager: .homebrewFormula, token: "git")
        let unknown = AppsBackupEntry(name: "Legacy git", bundleIdentifier: nil, version: "—", kind: .homebrewFormula,
                                      managerIdentifier: "git", installationManager: .homebrewFormula)
        second = AppsBackupComparison(id: second.id, entry: unknown, status: .missing, installedVersions: [], installedCopies: [])
        let input = [comparison(0, kind: .homebrewFormula, manager: .homebrewFormula, token: "git"), second]
        let rows = AppsRestorePlanner.rows(from: input)
        XCTAssertEqual(rows.count, 1)
        XCTAssertEqual(rows[0].comparisons, input)
        XCTAssertTrue(rows[0].requiresVersionReview)
        XCTAssertEqual(rows[0].command, "brew install git")
        XCTAssertEqual(AppsRestorePlanner.brewfilePreview(forPlan: rows, taps: []), "brew \"git\"")
    }

    func testUnreliableIdentifiersRemainSeparateWithoutCommands() {
        let input = [comparison(0, token: nil), comparison(1, token: nil),
                     comparison(2, token: "sample;touch injected"), comparison(3, token: "../sample")]
        let rows = AppsRestorePlanner.rows(from: input)
        XCTAssertEqual(rows.count, 4)
        XCTAssertEqual(rows.flatMap(\.comparisons), input)
        XCTAssertTrue(rows.compactMap(\.command).isEmpty)
        XCTAssertTrue(rows.allSatisfy { !$0.selectableByDefault })
        XCTAssertNil(AppsRestorePlanner.brewfilePreview(forPlan: rows, taps: []))
    }

    func testReviewAndInstalledEntriesAreNotMergedIntoMissingOperation() {
        let input = [comparison(0), comparison(1, status: .review), comparison(2, status: .installed)]
        let rows = AppsRestorePlanner.rows(from: input)
        XCTAssertEqual(rows.count, 3)
        XCTAssertEqual(rows.flatMap(\.comparisons), input)
        XCTAssertEqual(rows.compactMap(\.command), ["brew install --cask sample"])
        XCTAssertTrue(AppsRestorePlanner.commands(for: rows, selectedIDs: [1, 2]).isEmpty)
    }

    func testMixedPlanCommandsSelectionAndBrewfileUseSamePackages() {
        let input = [comparison(0, token: "homebrew:cask:vendor/tools/sample"),
                     comparison(1, kind: .homebrewCask, token: "vendor/tools/sample"),
                     comparison(2, kind: .homebrewFormula, manager: .homebrewFormula, token: "git"),
                     comparison(3, kind: .homebrewCask, token: "second")]
        let rows = AppsRestorePlanner.rows(from: input)
        XCTAssertEqual(rows.count, 3)
        XCTAssertEqual(rows.flatMap(\.comparisons).map(\.id), [0, 1, 2, 3])
        let commands = AppsRestorePlanner.commands(for: rows, selectedIDs: Set(rows.map(\.id)))
        XCTAssertEqual(commands, ["brew install --cask vendor/tools/sample", "brew install git", "brew install --cask second"])
        XCTAssertEqual(AppsRestorePlanner.commands(for: rows, selectedIDs: [0, 2]), Array(commands.prefix(2)))
        XCTAssertEqual(AppsRestorePlanner.brewfilePreview(forPlan: rows, taps: ["vendor/tools", "unused/tap"]),
                       "tap \"vendor/tools\"\nbrew \"git\"\ncask \"second\"\ncask \"vendor/tools/sample\"")
        XCTAssertEqual(AppsRestorePlanner.brewfilePreview(forPlan: rows, taps: ["vendor/tools"]),
                       AppsRestorePlanner.brewfilePreview(for: input, taps: ["vendor/tools"]))
    }
}
