import Foundation

enum SiloWellLocalization {
    private static func resourceBundle(locale: Locale) -> Bundle {
        let language = locale.language.languageCode?.identifier ?? "ru"
        if let path = Bundle.module.path(forResource: language, ofType: "lproj"),
           let localized = Bundle(path: path) {
            return localized
        }
        return Bundle.module
    }

    static func text(_ key: String, locale: Locale = .autoupdatingCurrent) -> String {
        resourceBundle(locale: locale).localizedString(forKey: key, value: key, table: "Localizable")
    }

    static func message(_ source: String, locale: Locale) -> String {
        let translated = resourceBundle(locale: locale).localizedString(forKey: source, value: source, table: "Localizable")
        if translated != source { return translated }
        if source.contains("\n") {
            return source.components(separatedBy: "\n").map { message($0, locale: locale) }.joined(separator: "\n")
        }
        if source.hasPrefix("Не удалось получить блокировку экземпляра SiloWell (") {
            let payload = source.dropFirst("Не удалось получить блокировку экземпляра SiloWell (".count)
            let pieces = payload.split(separator: ",", maxSplits: 1)
            if pieces.count == 2 {
                let operation = String(pieces[0])
                let code = String(pieces[1]).replacingOccurrences(of: ")", with: "").replacingOccurrences(of: "errno ", with: "").trimmingCharacters(in: .whitespaces)
                return String(format: text("instance.lockFailed", locale: locale), locale: locale, operation, code)
            }
        }
        let readinessCounts = source.split(separator: " ").compactMap { Int($0) }
        if source.hasPrefix("Проверяется: "), readinessCounts.count >= 2 {
            return String(format: text("watcher.readiness", locale: locale), locale: locale, readinessCounts[0], readinessCounts[1])
        }
        if source.hasPrefix("Операция остановлена: ") {
            let detail = String(source.dropFirst("Операция остановлена: ".count))
            return message(detail, locale: locale)
        }
        let dynamicPrefixes: [(String, String)] = [
            ("Целевой путь занят: ", "engine.destinationOccupied"),
            ("Сортировка файла «", "watcher.sortingFile"),
            ("Сортируется «", "downloads.automation.sorting"),
            ("В ", "action.to"),
            ("Переместить в ", "action.moveTo"),
            ("Файл перемещён в ", "action.fileMovedTo"),
            ("Ошибка запуска сортировки: ", "watcher.startFailed"),
            ("Ошибка запуска: ", "watcher.startFailed"),
            ("Не удалось открыть историю: ", "history.openFailed"),
            ("Не удалось прочитать историю. ", "history.readFailed"),
            ("Не удалось запустить sandbox-сервис: ", "history.serviceStartFailed"),
            ("Отменяю операцию с «", "preview.undoing"),
            ("Операция остановлена. Если перемещение успело завершиться, его можно отменить кнопкой «Отменить».\n", "preview.undoStopped"),
            ("Повторная сортировка пропущена: файл ранее возвращён вручную — ", "engine.manualReturn"),
            ("Пропущено: ", "engine.skipped"),
            ("Конфликт имени: ", "engine.nameConflict"),
            ("Переименовано: ", "engine.renamed"),
            ("Частичное переименование восстановлено: ", "engine.partialRenameRestored"),
            ("Отмена уже завершена: ", "engine.undoAlreadyCompleted"),
            ("Частичное перемещение восстановлено: ", "engine.partialMoveRestored"),
            ("Отмена завершена после прерывания: ", "engine.undoRecovered"),
            ("Отмена невозможна: ", "engine.undoUnavailable"),
            ("Перемещено: ", "engine.moved"),
            ("Не выполнено: ", "engine.notCompleted"),
            ("Отменено: ", "engine.undone"),
            ("Не удалось отменить сортировку: ", "engine.undoFailed"),
            ("Не удалось отменить переименование: ", "engine.renameUndoFailed"),
            ("Отказано: путь тестовой песочницы небезопасен: ", "sandbox.unsafePath"),
            ("Файл блокировки SiloWell небезопасен: ", "instance.unsafeLockPath"),
            ("Путь блокировки тестового режима небезопасен: ", "instance.unsafeTestLockPath"),
            ("Операция остановлена. ", "preview.stopped"),
            ("Операция остановлена.\n", "preview.stopped"),
            ("Операция завершилась с ошибкой:\n", "preview.failed"),
            ("Ошибка: ", "watcher.error")
        ]
        for (prefix, key) in dynamicPrefixes where source.hasPrefix(prefix) {
            let detail = String(source.dropFirst(prefix.count)).trimmingCharacters(in: CharacterSet(charactersIn: "»…"))
            let displayedDetail = key.hasPrefix("action.") ? categoryName(for: detail, locale: locale) : detail
            return String(format: text(key, locale: locale), locale: locale, displayedDetail)
        }
        return source
    }

    static func categoryName(for physicalName: String, locale: Locale = .autoupdatingCurrent) -> String {
        if physicalName == "Загрузки" { return text("downloads.folder", locale: locale) }
        let keys = [
            "Документы": "category.documents", "Изображения": "category.images",
            "Видео": "category.video", "Аудио": "category.audio", "Архивы": "category.archives",
            "Программы": "category.applications", "Торренты": "category.torrents",
            "Код": "category.code", "Остальное": "category.other"
        ]
        guard let key = keys[physicalName] else { return physicalName }
        return text(key, locale: locale)
    }

    static func fileCount(_ count: Int, locale: Locale) -> String {
        let number = count.formatted(.number.locale(locale))
        let language = locale.language.languageCode?.identifier ?? "en"
        if language == "ru" {
            let n100 = count % 100, n10 = count % 10
            let noun = (11...14).contains(n100) ? "files.genitive" : n10 == 1 ? "files.one" : (2...4).contains(n10) ? "files.few" : "files.genitive"
            return "\(number) \(text(noun, locale: locale))"
        }
        return "\(number) \(text(count == 1 ? "files.one" : "files.many", locale: locale))"
    }

    static func bytes(_ bytes: Int64, locale: Locale) -> String {
        let units = ["unit.bytes", "unit.kilobytes", "unit.megabytes", "unit.gigabytes", "unit.terabytes"]
        guard bytes > 0 else { return "0 \(text(units[0], locale: locale))" }
        var value = Double(bytes), index = 0
        while value >= 1_000, index < units.count - 1 { value /= 1_000; index += 1 }
        let number = value.formatted(.number.precision(.fractionLength(0...1)).locale(locale))
        return "\(number) \(text(units[index], locale: locale))"
    }
}
