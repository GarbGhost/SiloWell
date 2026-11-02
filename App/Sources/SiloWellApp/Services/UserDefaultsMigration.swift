import CoreFoundation
import Foundation

protocol UserDefaultsMigrationStore {
    func object(forKey key: String) -> Any?
    func setValue(_ value: Any, forKey key: String)
}

extension UserDefaults: UserDefaultsMigrationStore {
    func setValue(_ value: Any, forKey key: String) {
        set(value, forKey: key)
    }
}

/// Copies known preferences without deleting legacy values. Cosmetic values are
/// best-effort; the Downloads Undo guard is handled separately and fails closed.
struct UserDefaultsMigration {
    static let legacyBundleIdentifier = "com.tactra.app"
    static let targetBundleIdentifier = "com.silowell.app"

    struct KeyMapping: Equatable {
        let source: String
        let destination: String
        fileprivate let valueKind: ValueKind
    }

    struct Report: Equatable {
        let copied: [KeyMapping]
        let destinationAlreadyPresent: [KeyMapping]
        let sourceMissing: [KeyMapping]
        let sourceInvalid: [KeyMapping]
        let destinationInvalid: [KeyMapping]
        let restoredFileIdentifiers: RestoredFileIdentifiersState

        var cosmeticIssues: [String] {
            (sourceInvalid + destinationInvalid).map(\.source)
        }
    }

    enum RestoredFileIdentifiersIssue: Equatable {
        case malformedLegacyValue
        case malformedSiloWellValue
        case conflictingValues
        case failedWriteVerification
        case legacyDomainUnavailable
    }

    enum RestoredFileIdentifiersState: Equatable {
        case trusted([String])
        case unsafe(RestoredFileIdentifiersIssue)

        var isTrusted: Bool {
            if case .trusted = self { return true }
            return false
        }
    }

    fileprivate enum ValueKind {
        case palette
        case appearanceMode
        case menuBackground
        case menuMaterial
        case language
        case floatingPoint
        case stringArray
    }

    static let mappings: [KeyMapping] = [
        KeyMapping(source: "tactra.appearance.palette", destination: "silowell.appearance.palette", valueKind: .palette),
        KeyMapping(source: "tactra.appearance.mode", destination: "silowell.appearance.mode", valueKind: .appearanceMode),
        KeyMapping(source: "tactra.appearance.menuBackground", destination: "silowell.appearance.menuBackground", valueKind: .menuBackground),
        KeyMapping(source: "tactra.appearance.menuMaterial", destination: "silowell.appearance.menuMaterial", valueKind: .menuMaterial),
        KeyMapping(source: "tactra.appearance.menuTransparency", destination: "silowell.appearance.menuTransparency", valueKind: .floatingPoint),
        KeyMapping(source: "tactra.interfaceLanguage", destination: "silowell.interfaceLanguage", valueKind: .language),
        // Despite the legacy sandbox label, the live Downloads watcher uses this
        // list to keep files restored by Undo from being automatically sorted again.
        KeyMapping(
            source: "tactra.sandbox.restoredFileIdentifiers",
            destination: "silowell.sandbox.restoredFileIdentifiers",
            valueKind: .stringArray
        )
    ]

    private static var restoredFileIdentifiersMapping: KeyMapping {
        mappings[mappings.count - 1]
    }

    /// Uses legacy keys until the process actually runs under the new identity.
    /// Unknown and test-only keys remain unchanged and are never migrated.
    static func activeKey(forLegacyKey key: String, bundleIdentifier: String?) -> String {
        guard bundleIdentifier == targetBundleIdentifier else { return key }
        return mappings.first(where: { $0.source == key })?.destination ?? key
    }

    func migrate(from source: UserDefaultsMigrationStore?, to destination: UserDefaultsMigrationStore) -> Report {
        var copied: [KeyMapping] = []
        var destinationAlreadyPresent: [KeyMapping] = []
        var sourceMissing: [KeyMapping] = []
        var sourceInvalid: [KeyMapping] = []
        var destinationInvalid: [KeyMapping] = []

        for mapping in Self.mappings where mapping.source != Self.restoredFileIdentifiersMapping.source {
            if let existing = destination.object(forKey: mapping.destination) {
                destinationAlreadyPresent.append(mapping)
                if !Self.matches(existing, kind: mapping.valueKind) {
                    destinationInvalid.append(mapping)
                }
                continue
            }
            guard let value = source?.object(forKey: mapping.source) else {
                sourceMissing.append(mapping)
                continue
            }
            guard Self.matches(value, kind: mapping.valueKind) else {
                sourceInvalid.append(mapping)
                continue
            }

            destination.setValue(value, forKey: mapping.destination)
            copied.append(mapping)
        }

        let restoredState = Self.migrateRestoredFileIdentifiers(
            from: source,
            to: destination,
            copied: &copied,
            destinationAlreadyPresent: &destinationAlreadyPresent,
            sourceMissing: &sourceMissing
        )

        return Report(
            copied: copied,
            destinationAlreadyPresent: destinationAlreadyPresent,
            sourceMissing: sourceMissing,
            sourceInvalid: sourceInvalid,
            destinationInvalid: destinationInvalid,
            restoredFileIdentifiers: restoredState
        )
    }

    private static func migrateRestoredFileIdentifiers(
        from source: UserDefaultsMigrationStore?,
        to destination: UserDefaultsMigrationStore,
        copied: inout [KeyMapping],
        destinationAlreadyPresent: inout [KeyMapping],
        sourceMissing: inout [KeyMapping]
    ) -> RestoredFileIdentifiersState {
        let mapping = restoredFileIdentifiersMapping
        let legacyValue = source?.object(forKey: mapping.source)
        let silowellValue = destination.object(forKey: mapping.destination)
        let legacy = parseIdentifierList(legacyValue)
        let silowell = parseIdentifierList(silowellValue)

        if silowellValue != nil { destinationAlreadyPresent.append(mapping) }
        if legacyValue == nil { sourceMissing.append(mapping) }

        switch (legacy, silowell) {
        case (.invalid, _):
            return .unsafe(.malformedLegacyValue)
        case (_, .invalid):
            return .unsafe(.malformedSiloWellValue)
        case (.absent, .absent):
            return .trusted([])
        case (.absent, .valid(let current)):
            return .trusted(current)
        case (.valid(let old), .absent):
            destination.setValue(old, forKey: mapping.destination)
            copied.append(mapping)
            guard case .valid(let written) = parseIdentifierList(destination.object(forKey: mapping.destination)),
                  Set(written) == Set(old) else {
                return .unsafe(.failedWriteVerification)
            }
            return .trusted(written)
        case (.valid(let old), .valid(let current)):
            guard Set(old) == Set(current) else { return .unsafe(.conflictingValues) }
            return .trusted(current)
        }
    }

    private enum IdentifierList {
        case absent
        case valid([String])
        case invalid
    }

    private static func parseIdentifierList(_ value: Any?) -> IdentifierList {
        guard let value else { return .absent }
        guard let identifiers = value as? [String], identifiers.allSatisfy({ !$0.isEmpty }) else {
            return .invalid
        }
        return .valid(identifiers)
    }

    private static func matches(_ value: Any, kind: ValueKind) -> Bool {
        switch kind {
        case .palette:
            guard let rawValue = value as? String else { return false }
            return SiloWellPalette(rawValue: rawValue) != nil
        case .appearanceMode:
            guard let rawValue = value as? String else { return false }
            return SiloWellAppearanceMode(rawValue: rawValue) != nil
        case .menuBackground:
            guard let rawValue = value as? String else { return false }
            return SiloWellMenuBackground(rawValue: rawValue) != nil
        case .menuMaterial:
            guard let rawValue = value as? String else { return false }
            return SiloWellMenuMaterial(rawValue: rawValue) != nil
        case .language:
            guard let rawValue = value as? String else { return false }
            return InterfaceLanguage(rawValue: rawValue) != nil
        case .floatingPoint:
            guard let number = value as? NSNumber,
                  CFGetTypeID(number) == CFNumberGetTypeID() else { return false }
            return number.doubleValue.isFinite
                && (0...AppearanceSettings.maximumMenuTransparency).contains(number.doubleValue)
        case .stringArray:
            guard case .valid = parseIdentifierList(value) else { return false }
            return true
        }
    }
}

enum UserDefaultsMigrationBootstrap {
    enum Status: Equatable {
        case inactive
        case legacyDomainAbsent
        case migrated(keys: [String])
        case unchanged
        case failed
    }

    struct Outcome: Equatable {
        let status: Status
        let report: UserDefaultsMigration.Report?

        var allowsLiveAutomaticSorting: Bool {
            switch status {
            case .inactive:
                true
            case .failed:
                false
            case .legacyDomainAbsent, .migrated, .unchanged:
                report?.restoredFileIdentifiers.isTrusted == true
            }
        }
    }

    private enum DomainError: Error {
        case legacyDomainUnavailable
    }

    /// Runs only after an explicit identity switch and never in isolated test mode.
    /// Both factories are deferred so inactive runs cannot touch real preferences.
    static func prepare(
        bundleIdentifier: String?,
        isIsolatedTest: Bool,
        migration: UserDefaultsMigration = UserDefaultsMigration(),
        openLegacyDomain: () throws -> UserDefaultsMigrationStore?,
        openDestination: () -> UserDefaultsMigrationStore
    ) -> Outcome {
        guard !isIsolatedTest,
              bundleIdentifier == UserDefaultsMigration.targetBundleIdentifier else {
            return Outcome(status: .inactive, report: nil)
        }

        do {
            let source = try openLegacyDomain()
            let report = migration.migrate(from: source, to: openDestination())
            if case nil = source {
                return Outcome(status: .legacyDomainAbsent, report: report)
            }
            let copiedKeys = report.copied.map(\.source)
            let status: Status = copiedKeys.isEmpty ? .unchanged : .migrated(keys: copiedKeys)
            return Outcome(status: status, report: report)
        } catch {
            return Outcome(status: .failed, report: nil)
        }
    }

    /// Returns nil only when the legacy app domain does not exist. Opening failures
    /// are surfaced as `.failed` by `prepare`; source values are never removed.
    static func openLegacyDefaultsDomain() throws -> UserDefaultsMigrationStore? {
        guard let defaults = UserDefaults(suiteName: UserDefaultsMigration.legacyBundleIdentifier) else {
            throw DomainError.legacyDomainUnavailable
        }
        guard defaults.persistentDomain(forName: UserDefaultsMigration.legacyBundleIdentifier) != nil else {
            return nil
        }
        return defaults
    }
}
