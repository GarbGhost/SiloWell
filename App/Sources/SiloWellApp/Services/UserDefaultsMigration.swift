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

/// Copies the allowlisted legacy preferences into a caller-supplied destination.
/// It never removes source values and is not connected to application startup.
struct UserDefaultsMigration {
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

    func migrate(from source: UserDefaultsMigrationStore, to destination: UserDefaultsMigrationStore) -> Report {
        var copied: [KeyMapping] = []
        var destinationAlreadyPresent: [KeyMapping] = []
        var sourceMissing: [KeyMapping] = []
        var sourceInvalid: [KeyMapping] = []

        for mapping in Self.mappings {
            guard destination.object(forKey: mapping.destination) == nil else {
                destinationAlreadyPresent.append(mapping)
                continue
            }
            guard let value = source.object(forKey: mapping.source) else {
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

        return Report(
            copied: copied,
            destinationAlreadyPresent: destinationAlreadyPresent,
            sourceMissing: sourceMissing,
            sourceInvalid: sourceInvalid
        )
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
            return CFNumberIsFloatType(number as CFNumber)
        case .stringArray:
            guard let values = value as? [Any] else { return false }
            return values.allSatisfy { $0 is String }
        }
    }
}
