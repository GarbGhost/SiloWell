import XCTest
@testable import SiloWellApp

@MainActor
final class LocalizationTests: XCTestCase {
    private final class MemoryPreferences: LanguagePreferenceStore {
        var values: [String: Any] = [:]
        func string(forKey key: String) -> String? { values[key] as? String }
        func set(_ value: Any?, forKey key: String) { values[key] = value }
    }

    func testLanguageOverridePersistsAndSystemDefaultClearsIt() {
        let preferences = MemoryPreferences()
        let settings = LanguageSettings(isIsolatedTest: false, preferences: preferences)
        XCTAssertEqual(settings.language, .system)
        settings.language = .english
        XCTAssertEqual(preferences.string(forKey: LanguageSettings.defaultsKey), "english")
        XCTAssertEqual(LanguageSettings(isIsolatedTest: false, preferences: preferences).language, .english)
        settings.language = .system
        XCTAssertNil(preferences.string(forKey: LanguageSettings.defaultsKey))
    }

    func testIsolatedLanguageSettingsNeverWritePreferences() {
        let settings = LanguageSettings(isIsolatedTest: true)
        settings.language = .english
        XCTAssertEqual(settings.language, .english)
        XCTAssertEqual(settings.locale.identifier, "en")
        settings.language = .russian
        XCTAssertEqual(settings.locale.identifier, "ru")
        settings.language = .system
        XCTAssertNil(IsolatedLanguagePreferenceStore().string(forKey: LanguageSettings.defaultsKey))
    }

    func testSystemDefaultUsesCurrentSystemLocale() {
        XCTAssertEqual(InterfaceLanguage.system.resolvedLocale.identifier, Locale.autoupdatingCurrent.identifier)
        XCTAssertEqual(InterfaceLanguage.selectableLanguages, [.russian, .english])
    }

    func testDownloadsPreviewOverviewAndOtherExtensionsResolveInBothLanguages() {
        let keys = ["downloads.preview.sandboxTitle", "downloads.preview.folderTitle",
                    "downloads.preview.sandboxSortHint", "downloads.preview.sortHint",
                    "downloads.preview.otherExtensions"]
        XCTAssertEqual(keys.map { SiloWellLocalization.text($0, locale: Locale(identifier: "en")) }, [
            "Downloads · test sandbox", "Downloads",
            "Only files in DownloadsSandbox are organized. You can select files before moving them.",
            "Preview and select files before moving them.", "Other extensions"
        ])
        XCTAssertEqual(keys.map { SiloWellLocalization.text($0, locale: Locale(identifier: "ru")) }, [
            "Загрузки · тестовая песочница", "Загрузки",
            "Разбор выполняется только в папке DownloadsSandbox. Перед перемещением можно выбрать файлы.",
            "Перед перемещением можно просмотреть и выбрать файлы.", "Другие расширения"
        ])
    }

    func testCompactMenuAndAppearanceLabelsResolveForEnglishAndRussian() {
        let en = Locale(identifier: "en")
        let ru = Locale(identifier: "ru")
        let keys = [
            "compact.openApp", "compact.settings", "compact.openDownloads", "compact.quit",
            "compact.settingsTitle", "compact.settingsSubtitle", "compact.openFullSettings", "compact.back", "compact.backToMenu", "language.title",
            "appearance.title"
        ]
        let expectedEnglish = [
            "Open SiloWell", "Settings", "Open Downloads", "Quit SiloWell",
            "Settings", "Changes apply immediately", "Open full settings", "Back", "Back to menu", "Interface language",
            "Settings"
        ]
        let expectedRussian = [
            "Открыть SiloWell", "Настройки", "Открыть Загрузки", "Выйти из SiloWell",
            "Настройки", "Изменения применяются сразу", "Открыть все настройки", "Назад", "Назад в меню", "Язык интерфейса",
            "Настройки"
        ]
        XCTAssertEqual(keys.map { SiloWellLocalization.text($0, locale: en) }, expectedEnglish)
        XCTAssertEqual(keys.map { SiloWellLocalization.text($0, locale: ru) }, expectedRussian)
    }

    func testUnknownFileClassificationReasonIsLocalizedInBothLanguages() {
        let english = SiloWellLocalization.text("history.unknownTypeReason", locale: Locale(identifier: "en"))
        let russian = SiloWellLocalization.text("history.unknownTypeReason", locale: Locale(identifier: "ru"))
        XCTAssertEqual(english, "File type is unknown. It was moved to the Other category.")
        XCTAssertEqual(russian, "Тип файла не определён. Он перемещён в категорию «Остальное».")
    }

    func testAppsInventoryLabelsResolveInEnglishAndRussian() {
        let en = Locale(identifier: "en")
        let ru = Locale(identifier: "ru")
        XCTAssertEqual(SiloWellLocalization.text("apps.title", locale: en), "Apps")
        XCTAssertEqual(SiloWellLocalization.text("apps.title", locale: ru), "Приложения")
        XCTAssertEqual(SiloWellLocalization.text("apps.search", locale: en), "Search installed software")
        XCTAssertEqual(SiloWellLocalization.text("apps.search", locale: ru), "Поиск программ")
        XCTAssertEqual(SiloWellLocalization.text("apps.section.formula", locale: en), "Homebrew Formula")
        XCTAssertEqual(SiloWellLocalization.text("apps.section.formula", locale: ru), "Формулы Homebrew")
        XCTAssertEqual(SiloWellLocalization.text("apps.section.cask", locale: ru), "Homebrew Cask")
        XCTAssertEqual(SiloWellLocalization.text("apps.section.cask", locale: en), "Homebrew Cask")
        XCTAssertEqual(SiloWellLocalization.text("apps.backup.error.invalidArchive", locale: en), "The ZIP archive is damaged or has an invalid structure.")
        XCTAssertEqual(SiloWellLocalization.text("apps.backup.error.invalidArchive", locale: ru), "ZIP-архив повреждён или содержит недопустимую структуру.")
        XCTAssertEqual(SiloWellLocalization.text("apps.source.unavailable", locale: ru), "Не удалось проверить")
        XCTAssertEqual(String(format: SiloWellLocalization.text("apps.count", locale: en), 4), "4 inventory entries")
        XCTAssertEqual(String(format: SiloWellLocalization.text("apps.count", locale: ru), 4), "Всего записей: 4")
        XCTAssertEqual(String(format: SiloWellLocalization.text("apps.count.shown", locale: en), 2, 4), "Showing 2 of 4")
        XCTAssertEqual(String(format: SiloWellLocalization.text("apps.count.shown", locale: ru), 2, 4), "Показано 2 из 4")
        XCTAssertEqual(String(format: SiloWellLocalization.text("apps.row.number", locale: en), 3), "No. 3")
        XCTAssertEqual(String(format: SiloWellLocalization.text("apps.row.number", locale: ru), 3), "№ 3")
        XCTAssertEqual(String(format: SiloWellLocalization.text("apps.version", locale: en), "1.2"), "v1.2")
        XCTAssertEqual(String(format: SiloWellLocalization.text("apps.version", locale: ru), "1.2"), "версия 1.2")
    }

    func testHomebrewStatusCardLabelsResolveInEnglishAndRussian() {
        let en = Locale(identifier: "en")
        let ru = Locale(identifier: "ru")
        XCTAssertEqual(SiloWellLocalization.text("apps.homebrew.description", locale: ru), "Нужен для установки и восстановления программ.")
        XCTAssertEqual(SiloWellLocalization.text("apps.homebrew.description", locale: en), "Needed to install and restore apps.")
        XCTAssertEqual(SiloWellLocalization.text("apps.homebrew.status.ready", locale: ru), "Установлен и готов")
        XCTAssertEqual(SiloWellLocalization.text("apps.homebrew.status.ready", locale: en), "Installed and ready")
        XCTAssertEqual(SiloWellLocalization.text("apps.homebrew.status.missing", locale: ru), "Не установлен")
        XCTAssertEqual(SiloWellLocalization.text("apps.homebrew.status.missing", locale: en), "Not installed")
        XCTAssertEqual(SiloWellLocalization.text("apps.homebrew.status.broken", locale: ru), "Ошибка Homebrew")
        XCTAssertEqual(SiloWellLocalization.text("apps.homebrew.status.broken", locale: en), "Homebrew error")
        XCTAssertEqual(SiloWellLocalization.text("apps.homebrew.status.attention", locale: ru), "Homebrew требует внимания")
        XCTAssertEqual(SiloWellLocalization.text("apps.homebrew.status.attention", locale: en), "Homebrew requires attention")
        XCTAssertEqual(SiloWellLocalization.text("apps.homebrew.install.automatic", locale: ru), "Установить автоматически")
        XCTAssertEqual(SiloWellLocalization.text("apps.homebrew.install.automatic", locale: en), "Install automatically")
        XCTAssertEqual(SiloWellLocalization.text("apps.homebrew.copy.done", locale: ru), "Скопировано")
        XCTAssertEqual(SiloWellLocalization.text("apps.homebrew.copy.done", locale: en), "Copied")
        XCTAssertTrue(SiloWellLocalization.text("apps.homebrew.install.confirmMessage.test", locale: ru).contains("симуляци"))
        XCTAssertTrue(SiloWellLocalization.text("apps.homebrew.install.confirmMessage.test", locale: en).contains("safe simulation"))
        XCTAssertTrue(SiloWellLocalization.text("apps.homebrew.install.confirmMessage.test", locale: ru).contains("никогда не запрашивает"))
        XCTAssertTrue(SiloWellLocalization.text("apps.homebrew.install.confirmMessage.test", locale: en).contains("never asks for or accepts"))
        XCTAssertTrue(SiloWellLocalization.text("apps.homebrew.install.confirmMessage.test", locale: ru).contains("Command Line Tools"))
        XCTAssertTrue(SiloWellLocalization.text("apps.homebrew.install.confirmMessage.test", locale: en).contains("Command Line Tools"))
        XCTAssertTrue(SiloWellLocalization.text("apps.homebrew.install.confirmMessage.test", locale: ru).contains("администратора"))
        XCTAssertTrue(SiloWellLocalization.text("apps.homebrew.install.confirmMessage.test", locale: en).contains("administrator privileges"))
        XCTAssertTrue(SiloWellLocalization.text("apps.homebrew.install.confirmMessage.production", locale: ru).contains("пока недоступна"))
        XCTAssertTrue(SiloWellLocalization.text("apps.homebrew.install.confirmMessage.production", locale: en).contains("not available yet"))
        XCTAssertEqual(SiloWellLocalization.text("apps.homebrew.install", locale: ru), "Установить Homebrew")
        XCTAssertEqual(SiloWellLocalization.text("apps.homebrew.install", locale: en), "Install Homebrew")
        XCTAssertEqual(SiloWellLocalization.text("apps.homebrew.cancel", locale: ru), "Отменить")
        XCTAssertEqual(SiloWellLocalization.text("apps.homebrew.cancel", locale: en), "Cancel")
        XCTAssertTrue(SiloWellLocalization.text("apps.homebrew.install.unavailable", locale: ru).contains("находится в разработке"))
        XCTAssertTrue(SiloWellLocalization.text("apps.homebrew.install.unavailable", locale: en).contains("does not run the installer"))
        XCTAssertEqual(SiloWellLocalization.text("apps.homebrew.install.error.network", locale: ru), "Симуляция: сеть недоступна. Можно безопасно повторить попытку.")
        XCTAssertEqual(SiloWellLocalization.text("apps.homebrew.install.error.network", locale: en), "Simulation: network unavailable. You can safely retry.")
    }

    func testLibraryFiltersAndComparisonSheetHaveEnglishAndRussianLabels() {
        let en = Locale(identifier: "en")
        let ru = Locale(identifier: "ru")
        XCTAssertEqual(SiloWellLocalization.text("apps.filter.all", locale: en), "All")
        XCTAssertEqual(SiloWellLocalization.text("apps.filter.applications", locale: ru), "Приложения")
        XCTAssertEqual(SiloWellLocalization.text("apps.filter.homebrew", locale: en), "Homebrew")
        XCTAssertEqual(SiloWellLocalization.text("apps.view.grid", locale: ru), "Сетка")
        XCTAssertEqual(SiloWellLocalization.text("apps.view.list", locale: en), "List")
        XCTAssertEqual(SiloWellLocalization.text("apps.sort.source", locale: ru), "По источнику")
        XCTAssertEqual(SiloWellLocalization.text("apps.cask.filter.linked", locale: en), "Linked apps")
        XCTAssertEqual(SiloWellLocalization.text("apps.cask.filter.standalone", locale: ru), "Отдельные пакеты")
        XCTAssertEqual(SiloWellLocalization.text("apps.details.source", locale: en), "Installation source")
        XCTAssertEqual(SiloWellLocalization.text("apps.details.sourceUnknown", locale: en), "Not confirmed")
        XCTAssertEqual(SiloWellLocalization.text("apps.details.sourceUnknown", locale: ru), "Не подтверждён")
        XCTAssertEqual(SiloWellLocalization.text("apps.details.close", locale: en), "Close")
        XCTAssertEqual(SiloWellLocalization.text("apps.details.close", locale: ru), "Закрыть")
        XCTAssertEqual(SiloWellLocalization.text("apps.details.bundleID", locale: ru), "Bundle ID")
        XCTAssertEqual(SiloWellLocalization.text("apps.backup.closeComparison", locale: en), "Close comparison")
        XCTAssertEqual(SiloWellLocalization.text("apps.backup.closeComparison", locale: ru), "Закрыть сравнение")
        XCTAssertEqual(SiloWellLocalization.text("apps.backup.title", locale: en), "App comparison")
        XCTAssertEqual(SiloWellLocalization.text("apps.backup.title", locale: ru), "Сравнение приложений")
        XCTAssertEqual(SiloWellLocalization.text("apps.backup.readOnlyHint", locale: en), "Read-only comparison. Nothing will be installed.")
        XCTAssertEqual(SiloWellLocalization.text("apps.backup.readOnlyHint", locale: ru), "Только чтение и сравнение. Установка не выполняется.")
    }

    func testHistorySortControlsHaveCompactEnglishAndRussianLabels() {
        let en = Locale(identifier: "en")
        let ru = Locale(identifier: "ru")
        XCTAssertEqual(SiloWellLocalization.text("history.sortLabel", locale: ru), "Сортировка")
        XCTAssertEqual(SiloWellLocalization.text("history.newest", locale: ru), "Сначала новые")
        XCTAssertEqual(SiloWellLocalization.text("history.oldest", locale: ru), "Сначала старые")
        XCTAssertEqual(SiloWellLocalization.text("history.fileType", locale: ru), "Тип файла (А—Я)")
        XCTAssertEqual(SiloWellLocalization.text("history.sortLabel", locale: en), "Sort order")
        XCTAssertEqual(SiloWellLocalization.text("history.newest", locale: en), "Newest first")
        XCTAssertEqual(SiloWellLocalization.text("history.oldest", locale: en), "Oldest first")
        XCTAssertEqual(SiloWellLocalization.text("history.fileType", locale: en), "File type (A–Z)")
    }

    @MainActor
    func testCompactSettingsNavigationKeepsFullAppearanceSettingsAccessible() {
        let appState = DownloadsApplicationState(context: nil)
        appState.showMenuSettings()
        XCTAssertEqual(appState.menuScreen, .settings)
        appState.showMenuAppearanceSettings()
        XCTAssertEqual(appState.menuScreen, .appearance)
        appState.showMenuSettings()
        appState.showMenuHome()
        XCTAssertEqual(appState.menuScreen, .home)
    }

    func testManagedCategoryNamesRemainPhysicalFolderNames() {
        XCTAssertEqual(DownloadsCategory.managed.map(\.name), [
            "Документы", "Изображения", "Видео", "Аудио", "Архивы",
            "Программы", "Торренты", "Код", "Остальное"
        ])
        XCTAssertEqual(SiloWellLocalization.categoryName(for: "Документы", locale: Locale(identifier: "en")), "Documents")
        XCTAssertEqual(SiloWellLocalization.categoryName(for: "Документы", locale: Locale(identifier: "ru")), "Документы")
    }

    func testRussianAndEnglishFilePluralFormsAndDecimalUnits() {
        let ru = Locale(identifier: "ru")
        let en = Locale(identifier: "en")
        XCTAssertEqual(SiloWellLocalization.fileCount(1, locale: ru), "1 файл")
        XCTAssertEqual(SiloWellLocalization.fileCount(2, locale: ru), "2 файла")
        XCTAssertEqual(SiloWellLocalization.fileCount(5, locale: ru), "5 файлов")
        XCTAssertEqual(SiloWellLocalization.fileCount(21, locale: ru), "21 файл")
        XCTAssertEqual(SiloWellLocalization.fileCount(1, locale: en), "1 file")
        XCTAssertEqual(SiloWellLocalization.fileCount(2, locale: en), "2 files")
        XCTAssertTrue(SiloWellLocalization.bytes(1_500, locale: en).contains("KB"))
        XCTAssertTrue(SiloWellLocalization.bytes(1_500, locale: ru).contains("КБ"))
    }

    func testEnglishAndRussianCatalogsHaveTheSameCompleteKeySet() throws {
        func catalog(_ language: String) throws -> [String: String] {
            let directory = try XCTUnwrap(Bundle.module.path(forResource: language, ofType: "lproj"))
            let file = URL(fileURLWithPath: directory).appendingPathComponent("Localizable.strings")
            return try XCTUnwrap(NSDictionary(contentsOf: file) as? [String: String])
        }
        let english = try catalog("en")
        let russian = try catalog("ru")
        XCTAssertEqual(Set(english.keys), Set(russian.keys))
        XCTAssertTrue(english.values.allSatisfy { !$0.isEmpty })
        XCTAssertTrue(russian.values.allSatisfy { !$0.isEmpty })
    }

    func testLoginItemUiStatusIsLocalizedWithoutRegisteringService() {
        let model = LoginItemSettingsModel(
            isTestMode: true,
            bundleURL: URL(fileURLWithPath: "/tmp/SiloWell.app"),
            bundleIdentifier: "com.silowell.app"
        )
        XCTAssertEqual(model.localizedStatusMessage(locale: Locale(identifier: "en")), "Available only in the installed app")
        XCTAssertEqual(model.localizedStatusMessage(locale: Locale(identifier: "ru")), "Доступно только в установленной версии")
    }

    func testHistoryDateFormattingUsesTheSelectedLocale() throws {
        let json = Data(#"{"id":"fixture","old_name":"old.txt","new_name":"new.txt","category":"Документы","timestamp":"2026-10-27T12:15:00.000Z","event":"applied","undoable":false}"#.utf8)
        let item = try JSONDecoder().decode(SortHistoryItem.self, from: json)
        XCTAssertNotEqual(item.formattedDate(locale: Locale(identifier: "ru")), item.formattedDate(locale: Locale(identifier: "en")))
    }
}
