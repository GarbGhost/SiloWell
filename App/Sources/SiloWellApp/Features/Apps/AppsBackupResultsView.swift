import SwiftUI
import AppKit

/// Availability is independent of any automatic-installation backend.
enum AppsRestoreHomebrewReadiness: Equatable {
    case checking, ready(version: String, path: String), missing, unknown

    static func forPlan(_ rows: [AppsRestorePlanRow], state: HomebrewWorkflowState) -> Self? {
        guard rows.contains(where: { $0.package != nil }) else { return nil }
        switch state {
        case let .installed(version, path): return .ready(version: version, path: path)
        case .missing: return .missing
        case .checking, .installing: return .checking
        case .broken, .installFailed: return .unknown
        }
    }

    var localizationKey: String {
        switch self {
        case .checking: "apps.restore.homebrew.checking"
        case .ready: "apps.restore.homebrew.ready"
        case .missing: "apps.restore.homebrew.missing"
        case .unknown: "apps.restore.homebrew.unknown"
        }
    }

    var symbol: String {
        switch self {
        case .checking: "clock"
        case .ready: "checkmark.circle"
        case .missing: "info.circle"
        case .unknown: "questionmark.circle"
        }
    }
}

private enum BackupMainTab: String, CaseIterable, Identifiable {
    case applications
    case homebrew
    var id: String { rawValue }
}

private enum BackupHomebrewSubTab: String, CaseIterable, Identifiable {
    case casks
    case formulae
    var id: String { rawValue }
}

struct AppsBackupResultsView: View {
    @Environment(\.locale) private var locale
    @Environment(\.accessibilityReduceMotion) private var reduceMotion

    @State private var selectedMainTab: BackupMainTab = .applications
    @State private var selectedHomebrewSubTab: BackupHomebrewSubTab = .casks
    @State private var installedAppsExpanded = false
    @State private var installedHomebrewExpanded = false
    @State private var reviewAppsExpanded = true
    @State private var dependenciesExpanded = false
    @State private var showBrewfilePreview = false
    @State private var showInfoPopover = false
    @State private var selectedRestoreIDs: Set<Int> = []
    @State private var copiedFeedbackKey: String? = nil

    let document: AppsBackupDocument
    let fileName: String
    let items: [AppsInventoryItem]
    var issues: [AppsInventoryIssue] = []
    @ObservedObject var homebrewCoordinator: HomebrewInstallationCoordinator
    let onClose: () -> Void

    private var isRussian: Bool {
        locale.language.languageCode?.identifier == "ru"
    }

    var body: some View {
        let rows = AppsBackupMatcher.compare(document, with: items, issues: issues)
        let planRows = AppsRestorePlanner.rows(from: rows)

        let appRows = rows.filter { ($0.entry.kind ?? .macOSApplication) == .macOSApplication }
        let appMissing = appRows.filter { $0.status == .missing }
        let appReview = appRows.filter { $0.status == .review }
        let appInstalled = appRows.filter { $0.status == .installed || $0.status == .differentVersion }

        let caskPlanMissing = planRows.filter { $0.comparison.status == .missing && $0.comparison.entry.kind == .homebrewCask }
        let caskInstalled = rows.filter { $0.entry.kind == .homebrewCask && ($0.status == .installed || $0.status == .differentVersion) }

        let formulaPlanMissing = planRows.filter { $0.comparison.status == .missing && $0.comparison.entry.kind == .homebrewFormula }
        let formulaTopMissing = formulaPlanMissing.filter { $0.comparison.entry.isDependency != true }
        let formulaDepsMissing = formulaPlanMissing.filter { $0.comparison.entry.isDependency == true }
        let formulaInstalled = rows.filter { $0.entry.kind == .homebrewFormula && ($0.status == .installed || $0.status == .differentVersion) }

        let missingHomebrewTotal = caskPlanMissing.count + formulaTopMissing.count
        let readiness = AppsRestoreHomebrewReadiness.forPlan(planRows, state: homebrewCoordinator.state)

        VStack(alignment: .leading, spacing: 14) {
            headerView(readiness: readiness)

            HStack(spacing: 8) {
                mainTabButton(
                    tab: .applications,
                    title: isRussian ? "Приложения" : "Applications",
                    symbol: "app.dashed",
                    badge: appMissing.count
                )
                mainTabButton(
                    tab: .homebrew,
                    title: "Homebrew",
                    symbol: "shippingbox",
                    badge: missingHomebrewTotal
                )
                Spacer()
                if selectedMainTab == .homebrew {
                    brewfileToggleButton
                }
            }

            if selectedMainTab == .applications {
                applicationsTabContent(
                    missing: appMissing,
                    review: appReview,
                    installed: appInstalled,
                    planRows: planRows
                )
            } else {
                homebrewTabContent(
                    caskMissing: caskPlanMissing,
                    caskInstalled: caskInstalled,
                    formulaTopMissing: formulaTopMissing,
                    formulaDepsMissing: formulaDepsMissing,
                    formulaInstalled: formulaInstalled,
                    allPlanRows: planRows,
                    readiness: readiness
                )
            }
        }
        .padding(20)
        .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .topLeading)
        .background(
            ZStack {
                SiloWellGlassWindowBackdrop(material: .hudWindow)
                Color.black.opacity(0.18)
            }
        )
        .onAppear {
            resetRestoreSelection(planRows)
            if appMissing.isEmpty && missingHomebrewTotal > 0 {
                selectedMainTab = .homebrew
                selectedHomebrewSubTab = caskPlanMissing.isEmpty ? .formulae : .casks
            }
            if planRows.contains(where: { $0.package != nil }) { homebrewCoordinator.refresh() }
        }
        .onChange(of: fileName) { _ in
            resetRestoreSelection(planRows)
            showBrewfilePreview = false
            dependenciesExpanded = false
        }
    }

    // MARK: - Header

    private func headerView(readiness: AppsRestoreHomebrewReadiness?) -> some View {
        HStack(alignment: .center, spacing: 12) {
            VStack(alignment: .leading, spacing: 3) {
                HStack(spacing: 8) {
                    Text(isRussian ? "Сравнение копии" : "Backup comparison")
                        .font(.system(size: 19, weight: .bold))
                        .foregroundStyle(DownloadsEditorialPalette.ink)

                    Button {
                        showInfoPopover.toggle()
                    } label: {
                        Image(systemName: "info.circle")
                            .font(.system(size: 13.5, weight: .medium))
                            .foregroundStyle(showInfoPopover ? Color.white : DownloadsEditorialPalette.muted)
                            .frame(width: 24, height: 24)
                            .contentShape(Circle())
                    }
                    .buttonStyle(EditorialTactileButtonStyle(hoverScale: 1.08, pressScale: 0.92, hoverOffsetY: 0, tiltDegrees: 0, focusCornerRadius: 12))
                    .accessibilityLabel(isRussian ? "О режиме сравнения" : "About comparison mode")
                    .popover(isPresented: $showInfoPopover, arrowEdge: .bottom) {
                        infoPopoverContent
                    }
                }

                HStack(spacing: 6) {
                    Text(fileName)
                        .lineLimit(1)
                        .truncationMode(.middle)
                    Text("·")
                    Text(document.createdAt, style: .date)
                    if document.applications.contains(where: { $0.kind == .npmGlobal }) {
                        Text("·")
                        Text(String(format: SiloWellLocalization.text("apps.backup.skippedLegacyNPM", locale: locale),
                                    document.applications.filter { $0.kind == .npmGlobal }.count))
                    }
                }
                .font(.system(size: 11.5, weight: .medium))
                .foregroundStyle(DownloadsEditorialPalette.muted)
            }

            Spacer(minLength: 8)

            if let readiness {
                homebrewReadinessPill(readiness)
            }

            ComparisonCloseButton(
                helpText: SiloWellLocalization.text("apps.backup.closeComparison", locale: locale),
                action: onClose
            )
            .keyboardShortcut(.cancelAction)
            .accessibilityIdentifier("apps.backup.closeComparison")
        }
    }

    private var infoPopoverContent: some View {
        VStack(alignment: .leading, spacing: 10) {
            Text(isRussian ? "Как работает восстановление" : "How restore works")
                .font(.system(size: 13, weight: .bold))
                .foregroundStyle(DownloadsEditorialPalette.ink)

            infoRow(
                symbol: "eye",
                tint: .accentColor,
                title: isRussian ? "Только сравнение" : "Read-only comparison",
                detail: isRussian
                    ? "SiloWell ничего не устанавливает сам — вы открываете ссылки или копируете команды для Terminal."
                    : "SiloWell never installs anything automatically — open download links or copy commands for Terminal."
            )
            infoRow(
                symbol: "shippingbox",
                tint: .green,
                title: isRussian ? "Зависимости Homebrew" : "Homebrew dependencies",
                detail: isRussian
                    ? "При установке основного пакета Homebrew сам скачает все нужные библиотеки под новую macOS."
                    : "When installing a top-level package, Homebrew resolves and installs required libraries automatically."
            )
            infoRow(
                symbol: "magnifyingglass",
                tint: .orange,
                title: isRussian ? "Поиск в Mac App Store" : "Mac App Store search",
                detail: isRussian
                    ? "По нажатию название отправляется в iTunes Search API Apple (витрина US)."
                    : "On click, the app name is queried via Apple's iTunes Search API (US storefront)."
            )
        }
        .padding(14)
        .frame(width: 310)
    }

    private func infoRow(symbol: String, tint: Color, title: String, detail: String) -> some View {
        HStack(alignment: .top, spacing: 9) {
            Image(systemName: symbol)
                .font(.system(size: 12, weight: .semibold))
                .foregroundStyle(tint)
                .frame(width: 18, height: 18)
                .padding(.top, 1)
            VStack(alignment: .leading, spacing: 2) {
                Text(title)
                    .font(.system(size: 12, weight: .semibold))
                    .foregroundStyle(DownloadsEditorialPalette.ink)
                Text(detail)
                    .font(.system(size: 11))
                    .foregroundStyle(DownloadsEditorialPalette.muted)
                    .fixedSize(horizontal: false, vertical: true)
            }
        }
    }

    private func homebrewReadinessPill(_ readiness: AppsRestoreHomebrewReadiness) -> some View {
        let dotColor: Color = {
            switch readiness {
            case .ready: return Color.green
            case .missing: return Color.orange
            case .checking: return Color.yellow
            case .unknown: return Color.gray
            }
        }()
        let label: String = {
            switch readiness {
            case let .ready(version, _): return "Homebrew \(version)"
            case .missing: return isRussian ? "Homebrew не найден" : "Homebrew missing"
            case .checking: return isRussian ? "Проверка…" : "Checking…"
            case .unknown: return isRussian ? "Статус неизвестен" : "Status unknown"
            }
        }()
        return HStack(spacing: 6) {
            Circle()
                .fill(dotColor)
                .frame(width: 7, height: 7)
            Text(label)
                .font(.system(size: 11.5, weight: .semibold))
                .foregroundStyle(DownloadsEditorialPalette.ink.opacity(0.92))
        }
        .padding(.horizontal, 11)
        .frame(height: 28)
        .background(Color.white.opacity(0.08), in: Capsule())
        .overlay(Capsule().strokeBorder(Color.white.opacity(0.16), lineWidth: 0.75))
        .accessibilityIdentifier("apps.restore.homebrew.readiness")
    }

    // MARK: - Tabs

    private func mainTabButton(tab: BackupMainTab, title: String, symbol: String, badge: Int) -> some View {
        let isActive = selectedMainTab == tab
        return Button {
            withAnimation(reduceMotion ? nil : .easeOut(duration: 0.14)) {
                selectedMainTab = tab
            }
        } label: {
            HStack(spacing: 7) {
                Image(systemName: symbol)
                    .font(.system(size: 12, weight: .semibold))
                Text(title)
                    .font(.system(size: 12.5, weight: .semibold))
                if badge > 0 {
                    neutralCountBubble(badge)
                }
            }
            .foregroundStyle(isActive ? Color.white : DownloadsEditorialPalette.ink.opacity(0.86))
            .padding(.horizontal, 13)
            .frame(height: 32)
            .background(
                isActive ? Color.accentColor.opacity(0.88) : Color.white.opacity(0.08),
                in: Capsule()
            )
            .overlay(
                Capsule()
                    .strokeBorder(Color.white.opacity(isActive ? 0.28 : 0.16), lineWidth: 0.8)
            )
            .contentShape(Capsule())
        }
        .buttonStyle(EditorialTactileButtonStyle(hoverScale: 1.02, pressScale: 0.96, hoverOffsetY: 0, tiltDegrees: 0, focusCornerRadius: 16))
    }

    private func homebrewSubTabButton(tab: BackupHomebrewSubTab, title: String, badge: Int) -> some View {
        let isActive = selectedHomebrewSubTab == tab
        return Button {
            withAnimation(reduceMotion ? nil : .easeOut(duration: 0.14)) {
                selectedHomebrewSubTab = tab
            }
        } label: {
            HStack(spacing: 6) {
                Text(title)
                    .font(.system(size: 12, weight: .semibold))
                if badge > 0 {
                    neutralCountBubble(badge)
                }
            }
            .foregroundStyle(isActive ? Color.white : DownloadsEditorialPalette.ink.opacity(0.82))
            .padding(.horizontal, 12)
            .frame(height: 28)
            .background(
                isActive ? Color.white.opacity(0.20) : Color.white.opacity(0.06),
                in: Capsule()
            )
            .overlay(
                Capsule()
                    .strokeBorder(Color.white.opacity(isActive ? 0.32 : 0.14), lineWidth: 0.75)
            )
            .contentShape(Capsule())
        }
        .buttonStyle(EditorialTactileButtonStyle(hoverScale: 1.02, pressScale: 0.96, hoverOffsetY: 0, tiltDegrees: 0, focusCornerRadius: 14))
    }

    private var brewfileToggleButton: some View {
        Button {
            withAnimation(reduceMotion ? nil : .easeOut(duration: 0.15)) {
                showBrewfilePreview.toggle()
            }
        } label: {
            HStack(spacing: 5) {
                Image(systemName: "doc.text")
                    .font(.system(size: 11.5, weight: .semibold))
                Text("Brewfile")
                    .font(.system(size: 12, weight: .semibold))
            }
            .foregroundStyle(showBrewfilePreview ? Color.white : DownloadsEditorialPalette.ink.opacity(0.88))
            .padding(.horizontal, 11)
            .frame(height: 30)
            .background(Color.white.opacity(showBrewfilePreview ? 0.20 : 0.08), in: RoundedRectangle(cornerRadius: 8, style: .continuous))
            .overlay(RoundedRectangle(cornerRadius: 8, style: .continuous).strokeBorder(Color.white.opacity(showBrewfilePreview ? 0.32 : 0.16), lineWidth: 0.75))
            .contentShape(RoundedRectangle(cornerRadius: 8, style: .continuous))
        }
        .buttonStyle(EditorialTactileButtonStyle(hoverScale: 1.02, pressScale: 0.96, hoverOffsetY: 0, tiltDegrees: 0, focusCornerRadius: 8))
        .accessibilityIdentifier("apps.restore.brewfilePreview")
    }

    private func neutralCountBubble(_ count: Int) -> some View {
        Text("\(count)")
            .font(.system(size: 11, weight: .semibold))
            .monospacedDigit()
            .foregroundStyle(DownloadsEditorialPalette.ink.opacity(0.92))
            .padding(.horizontal, 7)
            .padding(.vertical, 1.5)
            .background(Color.white.opacity(0.14), in: Capsule())
            .overlay(Capsule().strokeBorder(Color.white.opacity(0.22), lineWidth: 0.6))
    }

    // MARK: - Applications Tab

    private func applicationsTabContent(
        missing: [AppsBackupComparison],
        review: [AppsBackupComparison],
        installed: [AppsBackupComparison],
        planRows: [AppsRestorePlanRow]
    ) -> some View {
        GeometryReader { geometry in
            SiloWellThinScrollView(dynamicTrailingGutter: 18) {
                VStack(alignment: .leading, spacing: 14) {
                    if missing.isEmpty && review.isEmpty && installed.isEmpty {
                        emptyStateCard(
                            symbol: "checkmark.circle.fill",
                            tint: .green,
                            title: isRussian ? "Приложений в копии нет" : "No applications in backup",
                            subtitle: isRussian ? "Проверьте вкладку Homebrew для пакетов." : "Check the Homebrew tab for packages."
                        )
                    } else if missing.isEmpty {
                        emptyStateCard(
                            symbol: "checkmark.circle.fill",
                            tint: .green,
                            title: isRussian ? "Все приложения уже установлены" : "All applications are installed",
                            subtitle: isRussian ? "Ничего дополнительно скачивать не нужно." : "Nothing else needs to be downloaded."
                        )
                    } else {
                        VStack(alignment: .leading, spacing: 8) {
                            sectionHeader(
                                title: isRussian ? "Не установлено" : "Not installed",
                                count: missing.count
                            )
                            ForEach(missing) { row in
                                missingAppCard(row)
                            }
                        }
                    }

                    if !review.isEmpty {
                        VStack(alignment: .leading, spacing: 0) {
                            collapsibleSectionHeader(
                                title: isRussian ? "Требует проверки" : "Needs review",
                                count: review.count,
                                isExpanded: reviewAppsExpanded
                            ) {
                                withAnimation(reduceMotion ? nil : .easeOut(duration: 0.14)) {
                                    reviewAppsExpanded.toggle()
                                }
                            }
                            if reviewAppsExpanded {
                                VStack(spacing: 6) {
                                    ForEach(Array(review.enumerated()), id: \.element.id) { index, row in
                                        installedComparisonRow(row, ordinal: index + 1)
                                    }
                                }
                                .padding(.top, 8)
                            }
                        }
                    }

                    if !installed.isEmpty {
                        VStack(alignment: .leading, spacing: 0) {
                            collapsibleSectionHeader(
                                title: isRussian ? "Уже установлено" : "Already installed",
                                count: installed.count,
                                isExpanded: installedAppsExpanded
                            ) {
                                withAnimation(reduceMotion ? nil : .easeOut(duration: 0.14)) {
                                    installedAppsExpanded.toggle()
                                }
                            }
                            if installedAppsExpanded {
                                LazyVGrid(columns: AppsAdaptiveGridPolicy.columns(forContentWidth: geometry.size.width), alignment: .leading, spacing: 8) {
                                    ForEach(Array(installed.enumerated()), id: \.element.id) { index, row in
                                        installedComparisonRow(row, ordinal: index + 1)
                                    }
                                }
                                .padding(.top, 8)
                            }
                        }
                        .accessibilityIdentifier("apps.backup.installedGroup")
                    }
                }
                .padding(.bottom, 18)
            }
        }
    }

    private func missingAppCard(_ row: AppsBackupComparison) -> some View {
        MissingAppRowCard(
            row: row,
            isRussian: isRussian,
            locale: locale,
            iconSymbol: symbol(for: row.entry)
        )
    }

    private func sourceLinkChip(title: String, symbol: String, url: URL) -> some View {
        Link(destination: url) {
            HStack(spacing: 5) {
                Image(systemName: symbol)
                    .font(.system(size: 10.5, weight: .semibold))
                Text(title)
                    .font(.system(size: 11.5, weight: .semibold))
                    .lineLimit(1)
            }
            .foregroundStyle(Color.white)
            .padding(.horizontal, 11)
            .frame(height: 28)
            .background(Color.accentColor.opacity(0.84), in: RoundedRectangle(cornerRadius: 7, style: .continuous))
            .overlay(RoundedRectangle(cornerRadius: 7, style: .continuous).strokeBorder(Color.white.opacity(0.24), lineWidth: 0.75))
        }
        .help(url.absoluteString)
    }

    // MARK: - Homebrew Tab

    private func homebrewTabContent(
        caskMissing: [AppsRestorePlanRow],
        caskInstalled: [AppsBackupComparison],
        formulaTopMissing: [AppsRestorePlanRow],
        formulaDepsMissing: [AppsRestorePlanRow],
        formulaInstalled: [AppsBackupComparison],
        allPlanRows: [AppsRestorePlanRow],
        readiness: AppsRestoreHomebrewReadiness?
    ) -> some View {
        let activeMissingSelectable = selectedHomebrewSubTab == .casks
            ? caskMissing
            : formulaTopMissing + (dependenciesExpanded ? formulaDepsMissing : [])
        let activeSelectedRows = (selectedHomebrewSubTab == .casks ? caskMissing : formulaTopMissing + formulaDepsMissing)
            .filter { selectedRestoreIDs.contains($0.id) }
        let allActiveSelected = !activeMissingSelectable.isEmpty && activeMissingSelectable.allSatisfy { selectedRestoreIDs.contains($0.id) }

        return VStack(alignment: .leading, spacing: 12) {
            // Pinned Homebrew sub-tabs + unified command bar
            HStack(spacing: 8) {
                homebrewSubTabButton(
                    tab: .casks,
                    title: "Cask",
                    badge: caskMissing.count
                )
                homebrewSubTabButton(
                    tab: .formulae,
                    title: isRussian ? "Пакеты" : "Formulae",
                    badge: formulaTopMissing.count
                )

                Spacer(minLength: 8)

                if !activeMissingSelectable.isEmpty {
                    Button {
                        if allActiveSelected {
                            for row in activeMissingSelectable { selectedRestoreIDs.remove(row.id) }
                        } else {
                            for row in activeMissingSelectable { selectedRestoreIDs.insert(row.id) }
                        }
                    } label: {
                        HStack(spacing: 5) {
                            Image(systemName: allActiveSelected ? "checkmark.square.fill" : "square")
                                .font(.system(size: 11.5))
                            Text(allActiveSelected
                                 ? (isRussian ? "Снять выбор" : "Deselect all")
                                 : (isRussian ? "Выбрать все" : "Select all"))
                                .font(.system(size: 12, weight: .semibold))
                        }
                        .foregroundStyle(DownloadsEditorialPalette.ink)
                        .padding(.horizontal, 11)
                        .frame(height: 30)
                        .background(Color.white.opacity(0.08), in: Capsule())
                        .overlay(Capsule().strokeBorder(Color.white.opacity(0.18), lineWidth: 0.75))
                        .contentShape(Capsule())
                    }
                    .buttonStyle(EditorialTactileButtonStyle(hoverScale: 1.02, pressScale: 0.96, hoverOffsetY: 0, tiltDegrees: 0, focusCornerRadius: 15))
                }

                Button {
                    copyCombinedCommand(for: activeSelectedRows, feedbackKey: "combined")
                } label: {
                    HStack(spacing: 6) {
                        Image(systemName: copiedFeedbackKey == "combined" ? "checkmark" : "doc.on.doc")
                            .font(.system(size: 11.5, weight: .semibold))
                        Text(copiedFeedbackKey == "combined"
                             ? (isRussian ? "Скопировано" : "Copied")
                             : (isRussian
                                ? "Скопировать команду (\(activeSelectedRows.count))"
                                : "Copy command (\(activeSelectedRows.count))"))
                            .font(.system(size: 12, weight: .semibold))
                            .monospacedDigit()
                    }
                    .foregroundStyle(Color.white)
                    .padding(.horizontal, 13)
                    .frame(height: 30)
                    .background(
                        activeSelectedRows.isEmpty ? Color.white.opacity(0.12) : DownloadsEditorialPalette.cobalt,
                        in: RoundedRectangle(cornerRadius: 8, style: .continuous)
                    )
                    .overlay(
                        RoundedRectangle(cornerRadius: 8, style: .continuous)
                            .strokeBorder(Color.white.opacity(activeSelectedRows.isEmpty ? 0.12 : 0.26), lineWidth: 0.75)
                    )
                    .contentShape(RoundedRectangle(cornerRadius: 8, style: .continuous))
                }
                .buttonStyle(EditorialTactileButtonStyle(hoverScale: 1.02, pressScale: 0.96, hoverOffsetY: 0, tiltDegrees: 0, focusCornerRadius: 8))
                .disabled(activeSelectedRows.isEmpty)
                .accessibilityIdentifier("apps.restore.copySelected")
            }

            if showBrewfilePreview,
               let brewfile = brewfilePreviewText(caskMissing: caskMissing, formulaTopMissing: formulaTopMissing, formulaDepsMissing: formulaDepsMissing) {
                VStack(alignment: .leading, spacing: 8) {
                    HStack {
                        Text(isRussian ? "Brewfile (для команды brew bundle)" : "Brewfile (for brew bundle)")
                            .font(.system(size: 12, weight: .semibold))
                            .foregroundStyle(DownloadsEditorialPalette.ink)
                        Spacer()
                        Button {
                            saveBrewfileToDisk(brewfile)
                        } label: {
                            HStack(spacing: 4) {
                                Image(systemName: copiedFeedbackKey == "brewfile" ? "checkmark" : "square.and.arrow.down")
                                    .font(.system(size: 10.5, weight: .semibold))
                                Text(copiedFeedbackKey == "brewfile"
                                     ? (isRussian ? "Сохранено" : "Saved")
                                     : (isRussian ? "Сохранить Brewfile…" : "Save Brewfile…"))
                                    .font(.system(size: 11, weight: .semibold))
                            }
                            .foregroundStyle(DownloadsEditorialPalette.ink)
                            .padding(.horizontal, 10)
                            .frame(height: 24)
                            .background(Color.white.opacity(0.10), in: RoundedRectangle(cornerRadius: 6, style: .continuous))
                            .overlay(RoundedRectangle(cornerRadius: 6, style: .continuous).strokeBorder(Color.white.opacity(0.18), lineWidth: 0.7))
                        }
                        .buttonStyle(EditorialTactileButtonStyle(hoverScale: 1.03, pressScale: 0.95, hoverOffsetY: 0, tiltDegrees: 0, focusCornerRadius: 6))
                    }
                    ScrollView {
                        Text(brewfile)
                            .font(.system(size: 11, design: .monospaced))
                            .foregroundStyle(DownloadsEditorialPalette.ink.opacity(0.92))
                            .textSelection(.enabled)
                            .frame(maxWidth: .infinity, alignment: .leading)
                    }
                    .frame(maxHeight: 110)

                    Rectangle()
                        .fill(Color.white.opacity(0.12))
                        .frame(height: 0.75)

                    HStack(alignment: .center, spacing: 10) {
                        VStack(alignment: .leading, spacing: 2) {
                            Text(isRussian
                                 ? "Нажмите «Сохранить Brewfile…», затем выполните в Terminal:"
                                 : "Click “Save Brewfile…”, then run in Terminal:")
                                .font(.system(size: 10.5))
                                .foregroundStyle(DownloadsEditorialPalette.muted)
                            Text("brew bundle --file=Brewfile")
                                .font(.system(size: 11, weight: .semibold, design: .monospaced))
                                .foregroundStyle(DownloadsEditorialPalette.ink.opacity(0.92))
                                .textSelection(.enabled)
                        }
                        Spacer(minLength: 6)
                        Button {
                            NSPasteboard.general.clearContents()
                            NSPasteboard.general.setString("brew bundle --file=Brewfile", forType: .string)
                            triggerCopiedFeedback("brewfile-cmd")
                        } label: {
                            HStack(spacing: 4) {
                                Image(systemName: copiedFeedbackKey == "brewfile-cmd" ? "checkmark" : "terminal")
                                    .font(.system(size: 10, weight: .semibold))
                                Text(copiedFeedbackKey == "brewfile-cmd"
                                     ? (isRussian ? "Скопировано" : "Copied")
                                     : (isRussian ? "Команду" : "Command"))
                                    .font(.system(size: 10.5, weight: .semibold))
                            }
                            .foregroundStyle(DownloadsEditorialPalette.ink)
                            .padding(.horizontal, 9)
                            .frame(height: 24)
                            .background(Color.white.opacity(0.08), in: RoundedRectangle(cornerRadius: 6, style: .continuous))
                            .overlay(RoundedRectangle(cornerRadius: 6, style: .continuous).strokeBorder(Color.white.opacity(0.16), lineWidth: 0.7))
                        }
                        .buttonStyle(EditorialTactileButtonStyle(hoverScale: 1.03, pressScale: 0.95, hoverOffsetY: 0, tiltDegrees: 0, focusCornerRadius: 6))
                    }
                }
                .padding(12)
                .background(Color.white.opacity(0.08), in: RoundedRectangle(cornerRadius: 10, style: .continuous))
                .overlay(RoundedRectangle(cornerRadius: 10, style: .continuous).strokeBorder(Color.white.opacity(0.16), lineWidth: 0.75))
            }

            if selectedHomebrewSubTab == .casks {
                homebrewListScroll(
                    primaryRows: caskMissing,
                    dependencyRows: [],
                    installedRows: caskInstalled,
                    readiness: readiness,
                    emptyTitle: isRussian ? "Все Cask-пакеты уже установлены" : "All Casks are already installed"
                )
            } else {
                homebrewListScroll(
                    primaryRows: formulaTopMissing,
                    dependencyRows: formulaDepsMissing,
                    installedRows: formulaInstalled,
                    readiness: readiness,
                    emptyTitle: isRussian ? "Все основные пакеты уже установлены" : "All top-level formulae are installed"
                )
            }
        }
    }

    private func homebrewListScroll(
        primaryRows: [AppsRestorePlanRow],
        dependencyRows: [AppsRestorePlanRow],
        installedRows: [AppsBackupComparison],
        readiness: AppsRestoreHomebrewReadiness?,
        emptyTitle: String
    ) -> some View {
        GeometryReader { geometry in
            SiloWellThinScrollView(dynamicTrailingGutter: 18) {
                VStack(alignment: .leading, spacing: 10) {
                    if case .missing = readiness, primaryRows.isEmpty && dependencyRows.isEmpty {
                        homebrewMissingCard
                    } else if primaryRows.isEmpty && dependencyRows.isEmpty {
                        emptyStateCard(
                            symbol: "checkmark.circle.fill",
                            tint: .green,
                            title: emptyTitle,
                            subtitle: isRussian ? "Дополнительная установка не требуется." : "No additional installation is required."
                        )
                    } else {
                        if !primaryRows.isEmpty {
                            VStack(spacing: 6) {
                                ForEach(primaryRows) { row in
                                    homebrewPackageRow(row, isDependency: false)
                                }
                            }
                        }

                        if !dependencyRows.isEmpty {
                            VStack(alignment: .leading, spacing: 0) {
                                Button {
                                    withAnimation(reduceMotion ? nil : .easeOut(duration: 0.14)) {
                                        dependenciesExpanded.toggle()
                                    }
                                } label: {
                                    HStack(spacing: 8) {
                                        Image(systemName: "chevron.right")
                                            .font(.system(size: 10, weight: .bold))
                                            .foregroundStyle(DownloadsEditorialPalette.muted)
                                            .rotationEffect(.degrees(dependenciesExpanded ? 90 : 0))
                                            .frame(width: 12)
                                        Image(systemName: "link")
                                            .font(.system(size: 11.5, weight: .semibold))
                                            .foregroundStyle(DownloadsEditorialPalette.muted)
                                        Text(isRussian ? "Зависимости" : "Dependencies")
                                            .font(.system(size: 13, weight: .semibold))
                                            .foregroundStyle(DownloadsEditorialPalette.ink)
                                        neutralCountBubble(dependencyRows.count)
                                        Text(isRussian
                                             ? "· Homebrew установит их автоматически"
                                             : "· Homebrew installs them automatically")
                                            .font(.system(size: 11.5))
                                            .foregroundStyle(DownloadsEditorialPalette.muted)
                                            .lineLimit(1)
                                        Spacer()
                                    }
                                    .contentShape(Rectangle())
                                }
                                .buttonStyle(.plain)

                                if dependenciesExpanded {
                                    VStack(spacing: 6) {
                                        ForEach(dependencyRows) { row in
                                            homebrewPackageRow(row, isDependency: true)
                                        }
                                    }
                                    .padding(.top, 10)
                                }
                            }
                            .padding(.horizontal, 12)
                            .padding(.vertical, 10)
                            .background(Color.white.opacity(0.055), in: RoundedRectangle(cornerRadius: 10, style: .continuous))
                            .overlay(RoundedRectangle(cornerRadius: 10, style: .continuous).strokeBorder(Color.white.opacity(0.13), lineWidth: 0.7))
                        }
                    }

                    if !installedRows.isEmpty {
                        VStack(alignment: .leading, spacing: 0) {
                            collapsibleSectionHeader(
                                title: isRussian ? "Уже установлено" : "Already installed",
                                count: installedRows.count,
                                isExpanded: installedHomebrewExpanded
                            ) {
                                withAnimation(reduceMotion ? nil : .easeOut(duration: 0.14)) {
                                    installedHomebrewExpanded.toggle()
                                }
                            }
                            if installedHomebrewExpanded {
                                LazyVGrid(columns: AppsAdaptiveGridPolicy.columns(forContentWidth: geometry.size.width), alignment: .leading, spacing: 8) {
                                    ForEach(Array(installedRows.enumerated()), id: \.element.id) { index, row in
                                        installedComparisonRow(row, ordinal: index + 1)
                                    }
                                }
                                .padding(.top, 8)
                            }
                        }
                    }
                }
                .padding(.bottom, 18)
            }
        }
    }

    private func homebrewPackageRow(_ row: AppsRestorePlanRow, isDependency: Bool) -> some View {
        let isSelected = selectedRestoreIDs.contains(row.id)
        let feedbackID = "row-\(row.id)"
        let isCask = row.comparison.entry.kind == .homebrewCask

        return HStack(alignment: .center, spacing: 10) {
            Button {
                if isSelected { selectedRestoreIDs.remove(row.id) } else { selectedRestoreIDs.insert(row.id) }
            } label: {
                Image(systemName: isSelected ? "checkmark.square.fill" : "square")
                    .font(.system(size: 15, weight: .medium))
                    .foregroundStyle(isSelected ? Color.accentColor : DownloadsEditorialPalette.muted)
                    .frame(width: 22, height: 22)
                    .contentShape(Rectangle())
            }
            .buttonStyle(.plain)
            .accessibilityLabel(SiloWellLocalization.text("apps.restore.select", locale: locale))

            VStack(alignment: .leading, spacing: 1.5) {
                HStack(spacing: 6) {
                    Text(row.comparison.entry.name)
                        .font(.system(size: 13, weight: .semibold))
                        .foregroundStyle(DownloadsEditorialPalette.ink.opacity(isDependency ? 0.85 : 1.0))
                        .lineLimit(1)
                    Text(isCask ? "Cask" : (isDependency ? (isRussian ? "Зависимость" : "Dependency") : "Formula"))
                        .font(.system(size: 9.5, weight: .semibold))
                        .foregroundStyle(isCask ? Color.cyan : DownloadsEditorialPalette.muted)
                        .padding(.horizontal, 6)
                        .padding(.vertical, 1.5)
                        .background(Color.white.opacity(0.08), in: Capsule())
                }
                Text("v\(row.comparison.entry.version)")
                    .font(.system(size: 10.5, design: .monospaced))
                    .foregroundStyle(DownloadsEditorialPalette.muted)
            }
            .frame(maxWidth: .infinity, alignment: .leading)

            if let command = row.command {
                Button {
                    NSPasteboard.general.clearContents()
                    NSPasteboard.general.setString(command, forType: .string)
                    triggerCopiedFeedback(feedbackID)
                } label: {
                    Image(systemName: copiedFeedbackKey == feedbackID ? "checkmark" : "doc.on.doc")
                        .font(.system(size: 11.5, weight: .semibold))
                        .foregroundStyle(copiedFeedbackKey == feedbackID ? Color.green : DownloadsEditorialPalette.ink.opacity(0.85))
                        .frame(width: 28, height: 28)
                        .background(Color.white.opacity(0.08), in: RoundedRectangle(cornerRadius: 7, style: .continuous))
                        .overlay(RoundedRectangle(cornerRadius: 7, style: .continuous).strokeBorder(Color.white.opacity(0.16), lineWidth: 0.7))
                        .contentShape(RoundedRectangle(cornerRadius: 7, style: .continuous))
                }
                .buttonStyle(EditorialTactileButtonStyle(hoverScale: 1.05, pressScale: 0.93, hoverOffsetY: 0, tiltDegrees: 0, focusCornerRadius: 7))
                .help(command)
                .accessibilityLabel(command)
            }
        }
        .padding(.horizontal, 12)
        .padding(.vertical, 8)
        .background(Color.white.opacity(isDependency ? 0.045 : 0.08), in: RoundedRectangle(cornerRadius: 10, style: .continuous))
        .overlay(RoundedRectangle(cornerRadius: 10, style: .continuous).strokeBorder(Color.white.opacity(isSelected ? 0.28 : 0.14), lineWidth: 0.75))
    }

    // MARK: - Helpers

    private func sectionHeader(title: String, count: Int) -> some View {
        HStack(spacing: 8) {
            Text(title)
                .font(.system(size: 14, weight: .semibold))
                .foregroundStyle(DownloadsEditorialPalette.ink)
            neutralCountBubble(count)
        }
    }

    private func collapsibleSectionHeader(title: String, count: Int, isExpanded: Bool, action: @escaping () -> Void) -> some View {
        Button(action: action) {
            HStack(spacing: 8) {
                Image(systemName: "chevron.right")
                    .font(.system(size: 10, weight: .bold))
                    .foregroundStyle(DownloadsEditorialPalette.muted)
                    .rotationEffect(.degrees(isExpanded ? 90 : 0))
                    .frame(width: 12)
                Text(title)
                    .font(.system(size: 14, weight: .semibold))
                    .foregroundStyle(DownloadsEditorialPalette.ink)
                neutralCountBubble(count)
                Spacer()
            }
            .padding(.vertical, 4)
            .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
    }

    private var homebrewMissingCard: some View {
        let installCmd = HomebrewInstallationChecker.installCommand
        let isCopied = copiedFeedbackKey == "homebrew-install"
        return VStack(alignment: .leading, spacing: 10) {
            HStack(alignment: .top, spacing: 10) {
                Image(systemName: "exclamationmark.triangle.fill")
                    .font(.system(size: 18))
                    .foregroundStyle(Color.orange)
                    .padding(.top, 1)
                VStack(alignment: .leading, spacing: 3) {
                    Text(isRussian ? "Homebrew не установлен на этом Mac" : "Homebrew is not installed on this Mac")
                        .font(.system(size: 13.5, weight: .semibold))
                        .foregroundStyle(DownloadsEditorialPalette.ink)
                    Text(isRussian
                         ? "Без Homebrew невозможно проверить, какие Cask и формулы из копии уже установлены. Установите Homebrew командой ниже в Терминале:"
                         : "Without Homebrew, SiloWell cannot check which Casks and formulae from the backup are already installed. Install it using the command below in Terminal:")
                        .font(.system(size: 11.5))
                        .foregroundStyle(DownloadsEditorialPalette.muted)
                        .fixedSize(horizontal: false, vertical: true)
                }
            }

            HStack(spacing: 8) {
                Text(installCmd)
                    .font(.system(size: 11, design: .monospaced))
                    .foregroundStyle(DownloadsEditorialPalette.ink.opacity(0.92))
                    .lineLimit(1)
                    .truncationMode(.middle)
                    .padding(.horizontal, 10)
                    .frame(maxWidth: .infinity, minHeight: 30, alignment: .leading)
                    .background(Color.black.opacity(0.24), in: RoundedRectangle(cornerRadius: 7, style: .continuous))
                    .overlay(RoundedRectangle(cornerRadius: 7, style: .continuous).strokeBorder(Color.white.opacity(0.10), lineWidth: 0.7))

                Button {
                    NSPasteboard.general.clearContents()
                    NSPasteboard.general.setString(installCmd, forType: .string)
                    triggerCopiedFeedback("homebrew-install")
                } label: {
                    HStack(spacing: 5) {
                        Image(systemName: isCopied ? "checkmark" : "doc.on.doc")
                            .font(.system(size: 11, weight: .semibold))
                        Text(isCopied ? (isRussian ? "Скопировано" : "Copied") : (isRussian ? "Копировать" : "Copy"))
                            .font(.system(size: 11.5, weight: .semibold))
                    }
                    .foregroundStyle(Color.white)
                    .padding(.horizontal, 11)
                    .frame(height: 30)
                    .background(isCopied ? Color.green.opacity(0.85) : DownloadsEditorialPalette.cobalt, in: RoundedRectangle(cornerRadius: 7, style: .continuous))
                }
                .buttonStyle(EditorialTactileButtonStyle(hoverScale: 1.03, pressScale: 0.95, hoverOffsetY: 0, tiltDegrees: 0, focusCornerRadius: 7))
            }
        }
        .padding(14)
        .frame(maxWidth: .infinity, alignment: .leading)
        .background(Color.orange.opacity(0.08), in: RoundedRectangle(cornerRadius: 12, style: .continuous))
        .overlay(RoundedRectangle(cornerRadius: 12, style: .continuous).strokeBorder(Color.orange.opacity(0.28), lineWidth: 0.85))
    }

    private func emptyStateCard(symbol: String, tint: Color, title: String, subtitle: String) -> some View {
        HStack(spacing: 12) {
            Image(systemName: symbol)
                .font(.system(size: 20, weight: .semibold))
                .foregroundStyle(tint)
            VStack(alignment: .leading, spacing: 2) {
                Text(title)
                    .font(.system(size: 13.5, weight: .semibold))
                    .foregroundStyle(DownloadsEditorialPalette.ink)
                Text(subtitle)
                    .font(.system(size: 11.5))
                    .foregroundStyle(DownloadsEditorialPalette.muted)
            }
        }
        .padding(14)
        .frame(maxWidth: .infinity, alignment: .leading)
        .background(Color.white.opacity(0.07), in: RoundedRectangle(cornerRadius: 11, style: .continuous))
        .overlay(RoundedRectangle(cornerRadius: 11, style: .continuous).strokeBorder(Color.white.opacity(0.15), lineWidth: 0.75))
    }

    private func installedComparisonRow(_ row: AppsBackupComparison, ordinal: Int) -> some View {
        HStack(spacing: 8) {
            Text("\(ordinal)")
                .font(.system(size: 10.5, design: .monospaced))
                .foregroundStyle(DownloadsEditorialPalette.muted.opacity(0.7))
                .frame(width: 24, alignment: .trailing)
            if let copyPath = row.installedCopies.first?.path,
               copyPath.hasSuffix(".app"),
               FileManager.default.fileExists(atPath: copyPath) {
                Image(nsImage: NSWorkspace.shared.icon(forFile: copyPath))
                    .resizable()
                    .aspectRatio(contentMode: .fit)
                    .frame(width: 22, height: 22)
            } else {
                Image(systemName: symbol(for: row.entry))
                    .font(.system(size: 13, weight: .medium))
                    .foregroundStyle(DownloadsEditorialPalette.muted)
                    .frame(width: 22, height: 22)
            }
            VStack(alignment: .leading, spacing: 1) {
                Text(row.entry.name)
                    .font(.system(size: 12, weight: .medium))
                    .foregroundStyle(DownloadsEditorialPalette.ink.opacity(0.92))
                    .lineLimit(1)
                if row.status == .differentVersion,
                   let installedVer = row.installedVersions.first,
                   !installedVer.isEmpty,
                   installedVer != row.entry.version {
                    Text("v\(row.entry.version) → v\(installedVer)")
                        .font(.system(size: 10, design: .monospaced))
                        .foregroundStyle(Color.orange.opacity(0.92))
                        .lineLimit(1)
                } else if row.status == .review {
                    Text("v\(row.entry.version) · \(reviewReason(for: row))")
                        .font(.system(size: 10.5))
                        .foregroundStyle(Color.orange.opacity(0.88))
                        .lineLimit(1)
                } else {
                    Text("v\(row.entry.version)")
                        .font(.system(size: 10, design: .monospaced))
                        .foregroundStyle(DownloadsEditorialPalette.muted)
                        .lineLimit(1)
                }
            }
            Spacer(minLength: 4)
            Image(systemName: symbol(row.status))
                .font(.system(size: 11.5))
                .foregroundStyle(row.status == .installed ? Color.green.opacity(0.85) : Color.orange.opacity(0.85))
                .help(row.status == .differentVersion
                      ? (isRussian ? "Установлена другая версия" : "Different version installed")
                      : (row.status == .installed
                         ? (isRussian ? "Установлено" : "Installed")
                         : (isRussian ? "Требует проверки" : "Needs review")))
        }
        .padding(.horizontal, 10)
        .padding(.vertical, 7)
        .background(Color.white.opacity(0.055), in: RoundedRectangle(cornerRadius: 8, style: .continuous))
        .overlay(RoundedRectangle(cornerRadius: 8, style: .continuous).strokeBorder(Color.white.opacity(0.11), lineWidth: 0.65))
        .help(row.status == .review ? reviewTooltip(for: row) : identifierDescription(row.entry))
    }

    private func reviewReason(for row: AppsBackupComparison) -> String {
        if row.installedCopies.count > 1 {
            return isRussian
                ? "Найдено копий: \(row.installedCopies.count)"
                : "Found \(row.installedCopies.count) copies"
        }
        if row.entry.version == "—" || row.installedVersions.contains("—") {
            return isRussian ? "Не удалось узнать версию" : "Version unavailable"
        }
        if row.installedCopies.isEmpty {
            return isRussian ? "Не всё удалось проверить" : "Scan was incomplete"
        }
        return isRussian ? "Совпадает ID с другой программой" : "Shares ID with another app"
    }

    private func reviewTooltip(for row: AppsBackupComparison) -> String {
        let base = identifierDescription(row.entry)
        let paths = row.installedCopies.map(\.path)
        guard !paths.isEmpty else { return "\(reviewReason(for: row))\n\(base)" }
        return "\(reviewReason(for: row))\n\(paths.joined(separator: "\n"))"
    }

    private func resetRestoreSelection(_ rows: [AppsRestorePlanRow]) {
        selectedRestoreIDs = Set(rows.filter {
            $0.comparison.status == .missing
                && $0.selectableByDefault
                && $0.comparison.entry.isDependency != true
        }.map(\.id))
    }

    private func copyCombinedCommand(for selectedRows: [AppsRestorePlanRow], feedbackKey: String) {
        let formulae = selectedRows.compactMap { row -> String? in
            guard let pkg = row.package, pkg.kind == .homebrewFormula else { return nil }
            return pkg.identifier
        }
        let casks = selectedRows.compactMap { row -> String? in
            guard let pkg = row.package, pkg.kind == .homebrewCask else { return nil }
            return pkg.identifier
        }
        var lines: [String] = []
        let neededTaps = Set((formulae + casks).compactMap { token -> String? in
            let parts = token.split(separator: "/")
            guard parts.count == 3 else { return nil }
            return "\(parts[0])/\(parts[1])"
        }).sorted()
        for tap in neededTaps {
            lines.append("brew tap \(tap)")
        }
        if !formulae.isEmpty {
            lines.append("brew install \(formulae.sorted().joined(separator: " "))")
        }
        if !casks.isEmpty {
            lines.append("brew install --cask \(casks.sorted().joined(separator: " "))")
        }
        guard !lines.isEmpty else { return }
        NSPasteboard.general.clearContents()
        NSPasteboard.general.setString(lines.joined(separator: "\n"), forType: .string)
        triggerCopiedFeedback(feedbackKey)
    }

    private func brewfilePreviewText(
        caskMissing: [AppsRestorePlanRow],
        formulaTopMissing: [AppsRestorePlanRow],
        formulaDepsMissing: [AppsRestorePlanRow]
    ) -> String? {
        let selectedDeps = formulaDepsMissing.filter { selectedRestoreIDs.contains($0.id) }
        let rows = caskMissing + formulaTopMissing + selectedDeps
        return AppsRestorePlanner.brewfilePreview(forPlan: rows, taps: document.taps ?? [])
    }

    private func saveBrewfileToDisk(_ content: String) {
        let panel = NSSavePanel()
        panel.nameFieldStringValue = "Brewfile"
        panel.canCreateDirectories = true
        let completion: (NSApplication.ModalResponse) -> Void = { response in
            guard response == .OK, let url = panel.url else { return }
            do {
                try Data(content.utf8).write(to: url, options: .atomic)
                triggerCopiedFeedback("brewfile")
            } catch {
                // Keep UI quiet; user sees unsaved state.
            }
        }
        if let window = NSApp.keyWindow ?? NSApp.mainWindow {
            panel.beginSheetModal(for: window, completionHandler: completion)
        } else {
            panel.begin(completionHandler: completion)
        }
    }

    private func triggerCopiedFeedback(_ key: String) {
        copiedFeedbackKey = key
        DispatchQueue.main.asyncAfter(deadline: .now() + 1.5) {
            if copiedFeedbackKey == key {
                copiedFeedbackKey = nil
            }
        }
    }

    private func symbol(_ status: AppsBackupStatus) -> String {
        switch status {
        case .installed: "checkmark.circle.fill"
        case .missing: "arrow.down.circle"
        case .review: "questionmark.circle"
        case .differentVersion: "arrow.triangle.2.circlepath"
        }
    }

    private func symbol(for entry: AppsBackupEntry) -> String {
        switch entry.installationManager ?? entry.kind {
        case .macOSApplication:
            if entry.detectedSourceKind == "github" { return "arrow.triangle.branch" }
            if entry.detectedSourceKind == "appStore" { return "bag.fill" }
            if entry.detectedSourceURL != nil || entry.userProvidedSourceURL != nil { return "globe" }
            return "app.dashed"
        case .homebrewFormula: return "shippingbox.fill"
        case .homebrewCask: return "cup.and.saucer.fill"
        case .npmGlobal: return "shippingbox.fill"
        case nil: return "square.grid.2x2"
        }
    }

    private func identifierDescription(_ entry: AppsBackupEntry) -> String {
        let manager = entry.installationManager ?? entry.kind
        if let bundleIdentifier = entry.bundleIdentifier {
            guard let manager, let managerIdentifier = entry.managerIdentifier else { return bundleIdentifier }
            let source = SiloWellLocalization.text(manager.managerTitleKey, locale: locale)
            return "\(bundleIdentifier) · \(String(format: SiloWellLocalization.text("apps.backup.installationSource", locale: locale), source)) (\(managerIdentifier))"
        }
        if let manager, let managerIdentifier = entry.managerIdentifier {
            return String(format: SiloWellLocalization.text("apps.backup.packageIdentifier", locale: locale),
                          SiloWellLocalization.text(manager.managerTitleKey, locale: locale), managerIdentifier)
        }
        return SiloWellLocalization.text("apps.backup.noID", locale: locale)
    }
}

/// Card for a missing macOS application. App Store search outcome is displayed
/// underneath the main row so long messages never squeeze the app title.
private struct MissingAppRowCard: View {
    let row: AppsBackupComparison
    let isRussian: Bool
    let locale: Locale
    let iconSymbol: String

    @State private var searching = false
    @State private var outcome: AppsAppStoreSearch.Outcome?
    @State private var searchTask: Task<Void, Never>?
    @State private var liveCaskMatch: AppsCaskCatalogLookup.Entry?

    private var effectiveManualURL: URL? {
        AppsSavedRecoveryLink.url(for: row)
    }

    @State private var copiedCaskCommand = false

    private var effectiveDetectedURL: URL? {
        if let raw = row.entry.detectedSourceURL, let url = URL(string: raw) {
            return url
        }
        if let match = liveCaskMatch, let url = URL(string: match.homepage) {
            return url
        }
        return nil
    }

    private var effectiveDetectedKind: String? {
        if let kind = row.entry.detectedSourceKind { return kind }
        if let match = liveCaskMatch,
           let host = URLComponents(string: match.homepage)?.host?.lowercased() {
            return (host == "github.com" || host == "www.github.com") ? "github" : "website"
        }
        return nil
    }

    private var effectiveCaskToken: String? {
        if let manager = row.entry.managerIdentifier, manager.hasPrefix("homebrew:cask:") {
            return String(manager.dropFirst("homebrew:cask:".count))
        }
        return liveCaskMatch?.token
    }

    var body: some View {
        VStack(alignment: .leading, spacing: 8) {
            HStack(alignment: .center, spacing: 12) {
                let badgeVisual: (symbol: String, tint: Color) = {
                    if effectiveDetectedKind == "github" {
                        return ("arrow.triangle.branch", Color.indigo)
                    } else if effectiveDetectedKind == "appStore" {
                        return ("bag.fill", Color.accentColor)
                    } else if effectiveDetectedURL != nil || effectiveManualURL != nil {
                        return ("globe", Color.teal)
                    } else if effectiveCaskToken != nil {
                        return ("cup.and.saucer.fill", Color.orange)
                    }
                    return ("app.dashed", Color.white.opacity(0.55))
                }()
                Image(systemName: badgeVisual.symbol)
                    .font(.system(size: 15, weight: .semibold))
                    .foregroundStyle(Color.white.opacity(0.95))
                    .frame(width: 34, height: 34)
                    .background(badgeVisual.tint.opacity(0.32), in: RoundedRectangle(cornerRadius: 9, style: .continuous))
                    .overlay(RoundedRectangle(cornerRadius: 9, style: .continuous).strokeBorder(badgeVisual.tint.opacity(0.45), lineWidth: 0.75))

                VStack(alignment: .leading, spacing: 2) {
                    Text(row.entry.name)
                        .font(.system(size: 13.5, weight: .semibold))
                        .foregroundStyle(DownloadsEditorialPalette.ink)
                        .lineLimit(1)
                    HStack(spacing: 6) {
                        Text("v\(row.entry.version)")
                            .font(.system(size: 11, design: .monospaced))
                            .foregroundStyle(DownloadsEditorialPalette.muted)
                        if let record = AppsRestoreSources.builtIn.resolve(row) {
                            Text("· \(record.developer)")
                                .font(.system(size: 11))
                                .foregroundStyle(DownloadsEditorialPalette.muted)
                                .lineLimit(1)
                        } else if effectiveManualURL != nil {
                            Text("· \(isRussian ? "Сохранённая ссылка" : "Saved link")")
                                .font(.system(size: 11, weight: .medium))
                                .foregroundStyle(DownloadsEditorialPalette.muted)
                        } else if effectiveDetectedKind == "appStore" {
                            Text("· Mac App Store")
                                .font(.system(size: 11, weight: .medium))
                                .foregroundStyle(Color.accentColor.opacity(0.9))
                        } else if effectiveDetectedURL != nil {
                            Text("· \(effectiveDetectedKind == "github" ? "GitHub" : (isRussian ? "Сайт" : "Website"))")
                                .font(.system(size: 11, weight: .medium))
                                .foregroundStyle(DownloadsEditorialPalette.muted)
                        } else {
                            Text("· \(isRussian ? "Источник не указан" : "Source unknown")")
                                .font(.system(size: 11))
                                .foregroundStyle(DownloadsEditorialPalette.muted.opacity(0.85))
                        }
                    }
                }
                .frame(maxWidth: .infinity, alignment: .leading)

                HStack(spacing: 6) {
                    if let url = effectiveManualURL {
                        linkChip(title: isRussian ? "Сохранённая ссылка" : "Saved link", symbol: "link", url: url)
                    } else if let detectedURL = effectiveDetectedURL {
                        let isGitHub = effectiveDetectedKind == "github"
                        linkChip(
                            title: isGitHub ? "GitHub Releases" : (detectedURL.host ?? (isRussian ? "Сайт" : "Website")),
                            symbol: isGitHub ? "arrow.triangle.branch" : "globe",
                            url: detectedURL
                        )
                    } else if let record = AppsRestoreSources.builtIn.resolve(row) {
                        ForEach(Array(record.sources.enumerated()), id: \.offset) { _, source in
                            linkChip(
                                title: SiloWellLocalization.text(source.target.localizationKey, locale: locale),
                                symbol: "arrow.up.right",
                                url: source.url
                            )
                        }
                    } else if AppsAppStoreSearch.eligible(row) {
                        if case let .found(url) = outcome {
                            linkChip(
                                title: SiloWellLocalization.text("apps.restore.source.appStore", locale: locale),
                                symbol: "arrow.up.right",
                                url: url
                            )
                        } else {
                            Button {
                                guard let bundleID = row.entry.bundleIdentifier else { return }
                                searching = true
                                outcome = nil
                                searchTask = Task { @MainActor in
                                    let result = await AppsAppStoreSearch().search(bundleID: bundleID, name: row.entry.name)
                                    guard !Task.isCancelled else { return }
                                    outcome = result
                                    searching = false
                                }
                            } label: {
                                HStack(spacing: 5) {
                                    if searching {
                                        ProgressView().controlSize(.mini)
                                    } else {
                                        Image(systemName: "magnifyingglass")
                                            .font(.system(size: 10.5, weight: .semibold))
                                    }
                                    Text(SiloWellLocalization.text(searching ? "apps.store.searching" : "apps.store.search", locale: locale))
                                        .font(.system(size: 11.5, weight: .semibold))
                                        .lineLimit(1)
                                }
                                .foregroundStyle(DownloadsEditorialPalette.ink)
                                .padding(.horizontal, 11)
                                .frame(height: 28)
                                .background(Color.white.opacity(0.10), in: RoundedRectangle(cornerRadius: 7, style: .continuous))
                                .overlay(RoundedRectangle(cornerRadius: 7, style: .continuous).strokeBorder(Color.white.opacity(0.20), lineWidth: 0.75))
                                .contentShape(RoundedRectangle(cornerRadius: 7, style: .continuous))
                            }
                            .buttonStyle(EditorialTactileButtonStyle(hoverScale: 1.03, pressScale: 0.95, hoverOffsetY: 0, tiltDegrees: 0, focusCornerRadius: 7))
                            .disabled(searching)
                        }
                    }

                    if let token = effectiveCaskToken {
                        let cmd = "brew install --cask \(token)"
                        Button {
                            NSPasteboard.general.clearContents()
                            NSPasteboard.general.setString(cmd, forType: .string)
                            copiedCaskCommand = true
                            Task { @MainActor in
                                try? await Task.sleep(nanoseconds: 1_500_000_000)
                                copiedCaskCommand = false
                            }
                        } label: {
                            Image(systemName: copiedCaskCommand ? "checkmark" : "doc.on.doc")
                                .font(.system(size: 11, weight: .semibold))
                                .foregroundStyle(copiedCaskCommand ? Color.green : DownloadsEditorialPalette.ink.opacity(0.88))
                                .frame(width: 28, height: 28)
                                .background(Color.white.opacity(0.08), in: RoundedRectangle(cornerRadius: 7, style: .continuous))
                                .overlay(RoundedRectangle(cornerRadius: 7, style: .continuous).strokeBorder(copiedCaskCommand ? Color.green.opacity(0.45) : Color.white.opacity(0.18), lineWidth: 0.75))
                                .contentShape(RoundedRectangle(cornerRadius: 7, style: .continuous))
                        }
                        .buttonStyle(EditorialTactileButtonStyle(hoverScale: 1.03, pressScale: 0.95, hoverOffsetY: 0, tiltDegrees: 0, focusCornerRadius: 7))
                        .help(copiedCaskCommand ? (isRussian ? "Скопировано" : "Copied") : cmd)
                        .accessibilityLabel(cmd)
                    }
                }
                .layoutPriority(1)
            }

            if let outcome, case .found = outcome {
                EmptyView()
            } else if let outcome {
                HStack(spacing: 6) {
                    Image(systemName: "info.circle")
                        .font(.system(size: 11))
                        .foregroundStyle(DownloadsEditorialPalette.muted.opacity(0.85))
                    Text(SiloWellLocalization.text(outcome.localizationKey, locale: locale))
                        .font(.system(size: 11))
                        .foregroundStyle(DownloadsEditorialPalette.muted)
                        .fixedSize(horizontal: false, vertical: true)
                }
                .padding(.leading, 46)
            }
        }
        .padding(.horizontal, 12)
        .padding(.vertical, 10)
        .background(Color.white.opacity(0.08), in: RoundedRectangle(cornerRadius: 11, style: .continuous))
        .overlay(RoundedRectangle(cornerRadius: 11, style: .continuous).strokeBorder(Color.white.opacity(0.16), lineWidth: 0.75))
        .task(id: row.entry.name) {
            guard effectiveManualURL == nil, row.entry.detectedSourceURL == nil,
                  AppsRestoreSources.builtIn.resolve(row) == nil else { return }
            let dummy = AppsInventoryItem(
                path: "/Applications/\(row.entry.relativePath ?? "\(row.entry.name).app")",
                bundleIdentifier: row.entry.bundleIdentifier ?? "",
                displayName: row.entry.name,
                version: row.entry.version,
                sourcePath: "/Applications",
                kind: .macOSApplication,
                managerIdentifier: row.entry.managerIdentifier,
                installationManager: row.entry.installationManager
            )
            if let enriched = await AppsCaskCatalogLookup.shared.enrich([dummy]),
               let first = enriched.first,
               let url = first.detectedSourceURL,
               let token = first.detectedCaskToken {
                liveCaskMatch = AppsCaskCatalogLookup.Entry(
                    token: token,
                    homepage: url,
                    appNames: [],
                    names: []
                )
            }
        }
        .onDisappear { searchTask?.cancel(); searching = false }
    }

    private func linkChip(title: String, symbol: String, url: URL) -> some View {
        Link(destination: url) {
            HStack(spacing: 5) {
                Image(systemName: symbol)
                    .font(.system(size: 10.5, weight: .semibold))
                Text(title)
                    .font(.system(size: 11.5, weight: .semibold))
                    .lineLimit(1)
            }
            .foregroundStyle(Color.white)
            .padding(.horizontal, 11)
            .frame(height: 28)
            .background(Color.accentColor.opacity(0.84), in: RoundedRectangle(cornerRadius: 7, style: .continuous))
            .overlay(RoundedRectangle(cornerRadius: 7, style: .continuous).strokeBorder(Color.white.opacity(0.24), lineWidth: 0.75))
        }
        .help(url.absoluteString)
    }
}

/// Unified circular close button matching the main window and app details popover (red on hover).
private struct ComparisonCloseButton: View {
    let helpText: String
    let action: () -> Void
    @State private var isHovered = false

    var body: some View {
        Button(action: action) {
            Image(systemName: "xmark")
                .font(.system(size: 10.5, weight: .bold))
                .foregroundStyle(isHovered ? Color.white : DownloadsEditorialPalette.muted)
                .frame(width: 26, height: 26)
                .background(
                    isHovered ? Color(red: 0.92, green: 0.28, blue: 0.28) : Color.white.opacity(0.10),
                    in: Circle()
                )
                .overlay(
                    Circle()
                        .strokeBorder(
                            isHovered ? Color.white.opacity(0.32) : Color.white.opacity(0.20),
                            lineWidth: 0.75
                        )
                )
                .contentShape(Circle())
        }
        .buttonStyle(EditorialTactileButtonStyle(hoverScale: 1.06, pressScale: 0.92, hoverOffsetY: 0, tiltDegrees: 0, focusCornerRadius: 13))
        .onHover { isHovered = $0 }
        .help(helpText)
        .accessibilityLabel(helpText)
    }
}
