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
                    allPlanRows: planRows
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

            Button(action: onClose) {
                HStack(spacing: 5) {
                    Image(systemName: "xmark")
                        .font(.system(size: 10.5, weight: .bold))
                    Text(SiloWellLocalization.text("apps.backup.closeComparison", locale: locale))
                        .font(.system(size: 12, weight: .semibold))
                }
                .foregroundStyle(DownloadsEditorialPalette.ink)
                .padding(.horizontal, 12)
                .frame(height: 30)
                .background(Color.white.opacity(0.10), in: Capsule())
                .overlay(Capsule().strokeBorder(Color.white.opacity(0.20), lineWidth: 0.8))
                .contentShape(Capsule())
            }
            .buttonStyle(EditorialTactileButtonStyle(hoverScale: 1.03, pressScale: 0.95, hoverOffsetY: 0, tiltDegrees: 0, focusCornerRadius: 15))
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
        allPlanRows: [AppsRestorePlanRow]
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
                            NSPasteboard.general.clearContents()
                            NSPasteboard.general.setString(brewfile, forType: .string)
                            triggerCopiedFeedback("brewfile")
                        } label: {
                            HStack(spacing: 4) {
                                Image(systemName: copiedFeedbackKey == "brewfile" ? "checkmark" : "doc.on.doc")
                                    .font(.system(size: 10.5, weight: .semibold))
                                Text(copiedFeedbackKey == "brewfile"
                                     ? (isRussian ? "Скопировано" : "Copied")
                                     : (isRussian ? "Копировать" : "Copy"))
                                    .font(.system(size: 11, weight: .semibold))
                            }
                            .foregroundStyle(DownloadsEditorialPalette.ink)
                            .padding(.horizontal, 9)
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
                    emptyTitle: isRussian ? "Все Cask-пакеты уже установлены" : "All Casks are already installed"
                )
            } else {
                homebrewListScroll(
                    primaryRows: formulaTopMissing,
                    dependencyRows: formulaDepsMissing,
                    installedRows: formulaInstalled,
                    emptyTitle: isRussian ? "Все основные пакеты уже установлены" : "All top-level formulae are installed"
                )
            }
        }
    }

    private func homebrewListScroll(
        primaryRows: [AppsRestorePlanRow],
        dependencyRows: [AppsRestorePlanRow],
        installedRows: [AppsBackupComparison],
        emptyTitle: String
    ) -> some View {
        GeometryReader { geometry in
            SiloWellThinScrollView(dynamicTrailingGutter: 18) {
                VStack(alignment: .leading, spacing: 10) {
                    if primaryRows.isEmpty && dependencyRows.isEmpty {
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
            Image(systemName: symbol(for: row.entry))
                .font(.system(size: 12.5))
                .foregroundStyle(DownloadsEditorialPalette.muted)
                .frame(width: 16)
            VStack(alignment: .leading, spacing: 1) {
                Text(row.entry.name)
                    .font(.system(size: 12, weight: .medium))
                    .foregroundStyle(DownloadsEditorialPalette.ink.opacity(0.92))
                    .lineLimit(1)
                Text("v\(row.entry.version)")
                    .font(.system(size: 10, design: .monospaced))
                    .foregroundStyle(DownloadsEditorialPalette.muted)
            }
            Spacer(minLength: 4)
            Image(systemName: symbol(row.status))
                .font(.system(size: 11.5))
                .foregroundStyle(row.status == .installed ? Color.green.opacity(0.85) : Color.orange.opacity(0.85))
        }
        .padding(.horizontal, 10)
        .padding(.vertical, 7)
        .background(Color.white.opacity(0.055), in: RoundedRectangle(cornerRadius: 8, style: .continuous))
        .overlay(RoundedRectangle(cornerRadius: 8, style: .continuous).strokeBorder(Color.white.opacity(0.11), lineWidth: 0.65))
        .help(identifierDescription(row.entry))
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
        case .macOSApplication: "app.fill"
        case .homebrewFormula: "shippingbox.fill"
        case .homebrewCask: "cup.and.saucer.fill"
        case .npmGlobal: "shippingbox.fill"
        case nil: "square.grid.2x2"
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

    var body: some View {
        VStack(alignment: .leading, spacing: 8) {
            HStack(alignment: .center, spacing: 12) {
                Image(systemName: iconSymbol)
                    .font(.system(size: 16, weight: .semibold))
                    .foregroundStyle(Color.white.opacity(0.92))
                    .frame(width: 34, height: 34)
                    .background(Color.accentColor.opacity(0.28), in: RoundedRectangle(cornerRadius: 9, style: .continuous))
                    .overlay(RoundedRectangle(cornerRadius: 9, style: .continuous).strokeBorder(Color.white.opacity(0.18), lineWidth: 0.7))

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
                        } else if row.entry.detectedSourceKind == "appStore" {
                            Text("· Mac App Store")
                                .font(.system(size: 11, weight: .medium))
                                .foregroundStyle(Color.accentColor.opacity(0.9))
                        } else if row.entry.detectedSourceURL != nil {
                            Text("· \(row.entry.detectedSourceKind == "github" ? "GitHub" : (isRussian ? "Сайт" : "Website"))")
                                .font(.system(size: 11, weight: .medium))
                                .foregroundStyle(DownloadsEditorialPalette.muted)
                        } else if AppsSavedRecoveryLink.url(for: row) == nil {
                            Text("· \(isRussian ? "Источник не указан" : "Source unknown")")
                                .font(.system(size: 11))
                                .foregroundStyle(DownloadsEditorialPalette.muted.opacity(0.85))
                        }
                    }
                }
                .frame(maxWidth: .infinity, alignment: .leading)

                HStack(spacing: 6) {
                    if let url = AppsSavedRecoveryLink.url(for: row) {
                        linkChip(title: isRussian ? "Сохранённая ссылка" : "Saved link", symbol: "link", url: url)
                    } else if let detectedRaw = row.entry.detectedSourceURL,
                              let detectedURL = URL(string: detectedRaw) {
                        let isGitHub = row.entry.detectedSourceKind == "github"
                        linkChip(
                            title: isGitHub ? "GitHub Releases" : (detectedURL.host ?? (isRussian ? "Сайт" : "Website")),
                            symbol: isGitHub ? "arrow.triangle.branch" : "globe",
                            url: detectedURL
                        )
                    }
                    if let record = AppsRestoreSources.builtIn.resolve(row) {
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
