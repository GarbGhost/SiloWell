import XCTest
@testable import SiloWellApp

final class AppsLibraryPresentationTests: XCTestCase {
    private func app(_ name: String, bundleID: String, version: String = "1.0",
                     cask: String? = nil, caskName: String? = nil, caskVersion: String? = nil) -> AppsInventoryItem {
        AppsInventoryItem(path: "/Applications/\(name).app", bundleIdentifier: bundleID,
                          displayName: name, version: version, sourcePath: "/Applications",
                          managerIdentifier: cask.map { "homebrew:cask:\($0)" },
                          installationManager: cask == nil ? nil : .homebrewCask,
                          installationManagerName: caskName,
                          installationManagerVersion: caskVersion)
    }

    private func standaloneCask(_ token: String, name: String) -> AppsInventoryItem {
        AppsInventoryItem(path: "package://homebrew:cask:\(token)", bundleIdentifier: "",
                          displayName: name, version: "1.0", sourcePath: "Homebrew Cask",
                          kind: .homebrewCask, managerIdentifier: "homebrew:cask:\(token)",
                          installationManager: .homebrewCask)
    }

    func testHomebrewPresentationReconstructsFiveLinkedAndKeepsTwoStandaloneCasks() {
        let linkedTokens = ["caskhub", "loop", "maccy", "wailbrew", "wallspace"]
        let linkedApps = linkedTokens.map { token in
            app(token.capitalized, bundleID: "example.\(token)", cask: token,
                caskName: token.capitalized, caskVersion: "2.0")
        }
        let items = linkedApps + [standaloneCask("font-hack-nerd-font", name: "Hack Nerd Font"),
                                  standaloneCask("font-meslo-lg-nerd-font", name: "Meslo Nerd Font")]

        let allCasks = AppsLibraryPresentation.casks(in: items, query: "", filter: .all, sort: .name)
        XCTAssertEqual(allCasks.count, 7)
        XCTAssertEqual(AppsLibraryPresentation.casks(in: items, query: "", filter: .linked, sort: .name).count, 5)
        XCTAssertEqual(AppsLibraryPresentation.casks(in: items, query: "", filter: .standalone, sort: .name).count, 2)
        XCTAssertEqual(AppsCaskInventoryCounts.count(items),
                       AppsCaskInventoryCounts(listedSeparately: 2, installed: 7, linkedToApplications: 5))
        XCTAssertEqual(AppsLibraryPresentation.applications(in: items, query: "", filter: .all, sort: .name).count, 5,
                       "Linked Cask packages do not create extra app tiles.")
        XCTAssertEqual(Set(allCasks.map(\.managerIdentifier)).count, 7)
        XCTAssertEqual(Set(allCasks.compactMap(\.managerIdentifier)),
                       Set((linkedTokens + ["font-hack-nerd-font", "font-meslo-lg-nerd-font"]).map { "homebrew:cask:\($0)" }))
    }

    func testSearchIncludesBundleIDAndConfirmedInstallationSource() {
        let linked = app("Loop", bundleID: "com.example.loop", cask: "loop",
                         caskName: "Loop Cask", caskVersion: "1.2")
        XCTAssertEqual(AppsLibraryPresentation.applications(in: [linked], query: "com.example.loop", filter: .applications, sort: .name).count, 1)
        XCTAssertEqual(AppsLibraryPresentation.applications(in: [linked], query: "Loop Cask", filter: .all, sort: .name).count, 1)
        XCTAssertEqual(AppsLibraryPresentation.casks(in: [linked], query: "homebrew:cask:loop", filter: .all, sort: .name).count, 1)
    }

    func testTwoStrataCopiesWithSameBundleIDStaySeparateAndSourceSortIsDeterministic() {
        let first = app("Strata 0.1.0", bundleID: "dev.strata.app", version: "0.1.0")
        let second = app("Strata 0.7.5", bundleID: "dev.strata.app", version: "0.7.5")
        let cask = standaloneCask("strata", name: "Strata Cask")
        let items = [second, cask, first]
        let displayed = AppsLibraryPresentation.applications(in: items, query: "", filter: .applications, sort: .name)
        XCTAssertEqual(displayed.map(\.version), ["0.1.0", "0.7.5"])
        XCTAssertEqual(Set(displayed.map(\.path)).count, 2)
        let bySource = AppsLibraryPresentation.casks(in: items, query: "", filter: .all, sort: .source)
        XCTAssertEqual(bySource.map(\.managerIdentifier), ["homebrew:cask:strata"])
    }

    func testCaskLinkOnlyOpensApplicationWhenMatchingProvenanceExists() {
        let appItem = app("Cask App", bundleID: "com.example.cask", cask: "cask-app",
                          caskName: "Cask App", caskVersion: "3.0")
        let unrelated = app("Other", bundleID: "com.example.other")
        let linkedCask = AppsLibraryPresentation.casks(in: [appItem, unrelated], query: "", filter: .all, sort: .name)[0]
        XCTAssertEqual(AppsLibraryPresentation.linkedApplication(for: linkedCask, in: [appItem, unrelated])?.path, appItem.path)
        let standalone = standaloneCask("font", name: "Font")
        XCTAssertNil(AppsLibraryPresentation.linkedApplication(for: standalone, in: [appItem, unrelated]))
    }
}
