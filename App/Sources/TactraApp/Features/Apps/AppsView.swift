import AppKit
import SwiftUI
import UniformTypeIdentifiers

struct AppsView: View {
    @Environment(\.locale) private var locale
    @ObservedObject private var inventory: AppsInventoryModel
    @State private var searchText = ""
    @State private var navigation = AppsLibraryNavigationState()
    @State private var displayMode = AppsLibraryDisplayMode.grid
    @State private var sortOrder = AppsLibrarySortOrder.name
    @State private var caskFilter = AppsCaskFilter.all
    @State private var selectedApplication: AppsInventoryItem?
    @State private var comparisonState = AppsBackupComparisonState(imported: nil)
    @State private var backupError: String?
    @State private var backupResultKey: String?
    @State private var issuesPresented = false
    private let backupStore: AppsBackupFileStore

    init(inventory: AppsInventoryModel, isTestMode: Bool, sandboxRoot: URL?) {
        backupStore = AppsBackupFileStore(isTestMode: isTestMode, sandboxRoot: sandboxRoot)
        _inventory = ObservedObject(wrappedValue: inventory)
    }

    private var visibleApplications: [AppsInventoryItem] {
        AppsLibraryPresentation.applications(in: inventory.items, query: searchText,
                                             filter: navigation.filter, sort: sortOrder)
    }

    private var visibleFormulae: [AppsInventoryItem] {
        AppsLibraryPresentation.formulae(in: inventory.items, query: searchText, sort: sortOrder)
    }

    private var visibleCasks: [AppsInventoryItem] {
        AppsLibraryPresentation.casks(in: inventory.items, query: searchText,
                                      filter: caskFilter, sort: sortOrder)
    }

    private var applicationCount: Int { inventory.items.filter { $0.kind == .macOSApplication }.count }
    private var formulaCount: Int { inventory.items.filter { $0.kind == .homebrewFormula }.count }
    private var caskCounts: AppsCaskInventoryCounts { AppsCaskInventoryCounts.count(inventory.items) }

    var body: some View {
        VStack(alignment: .leading, spacing: 10) {
            pageHeader
            if !inventory.issues.isEmpty { issuesIndicator }
            GeometryReader { geometry in
                ZStack(alignment: .topLeading) {
                    libraryScroll(filter: .all, width: geometry.size.width)
                        .opacity(navigation.filter == .all ? 1 : 0)
                        .allowsHitTesting(navigation.filter == .all)
                        .accessibilityHidden(navigation.filter != .all)
                    libraryScroll(filter: .applications, width: geometry.size.width)
                        .opacity(navigation.filter == .applications ? 1 : 0)
                        .allowsHitTesting(navigation.filter == .applications)
                        .accessibilityHidden(navigation.filter != .applications)
                    libraryScroll(filter: .homebrew, width: geometry.size.width)
                        .opacity(navigation.filter == .homebrew ? 1 : 0)
                        .allowsHitTesting(navigation.filter == .homebrew)
                        .accessibilityHidden(navigation.filter != .homebrew)
                }
                .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .topLeading)
                .clipped()
            }
        }
        .padding(14)
        .navigationTitle("")
        .toolbar {
            ToolbarItem(placement: .principal) {
                HStack(spacing: 8) {
                    Image(systemName: "magnifyingglass").foregroundStyle(.secondary)
                    TextField(SiloWellLocalization.text("apps.search", locale: locale), text: $searchText)
                        .textFieldStyle(.plain)
                        .frame(minWidth: 150, idealWidth: 300, maxWidth: 420)
                        .accessibilityLabel(SiloWellLocalization.text("apps.search", locale: locale))
                        .accessibilityIdentifier("apps.search")
                        .keyboardShortcut("f", modifiers: [.command])
                }
                .padding(.horizontal, 10)
                .padding(.vertical, 6)
                .background(.quaternary, in: RoundedRectangle(cornerRadius: 8, style: .continuous))
                .accessibilityIdentifier("apps.toolbar.search")
            }
            ToolbarItemGroup(placement: .primaryAction) {
                if navigation.filter != .homebrew {
                    Picker(SiloWellLocalization.text("apps.viewMode", locale: locale), selection: $displayMode) {
                        Image(systemName: "square.grid.2x2").tag(AppsLibraryDisplayMode.grid)
                        Image(systemName: "list.bullet").tag(AppsLibraryDisplayMode.list)
                    }
                    .pickerStyle(.segmented)
                    .frame(width: 88)
                    .accessibilityLabel(SiloWellLocalization.text("apps.viewMode", locale: locale))
                    .accessibilityIdentifier("apps.viewMode")
                }
                Picker(SiloWellLocalization.text("apps.sort", locale: locale), selection: $sortOrder) {
                    Text(SiloWellLocalization.text("apps.sort.name", locale: locale)).tag(AppsLibrarySortOrder.name)
                    Text(SiloWellLocalization.text("apps.sort.source", locale: locale)).tag(AppsLibrarySortOrder.source)
                }
                .frame(width: 150)
                .accessibilityLabel(SiloWellLocalization.text("apps.sort", locale: locale))
                .accessibilityIdentifier("apps.sort")
                Button { inventory.refresh(locale: locale) } label: {
                    Label(SiloWellLocalization.text("apps.refresh", locale: locale), systemImage: "arrow.clockwise")
                }
                .help(SiloWellLocalization.text("apps.refresh", locale: locale))
                .accessibilityLabel(SiloWellLocalization.text("apps.refresh", locale: locale))
                .disabled(inventory.isLoading)
            }
        }
        .sheet(item: $comparisonState.imported) { imported in
            AppsBackupResultsView(
                document: imported.document,
                fileName: imported.fileName,
                items: inventory.items,
                issues: inventory.issues,
                onClose: { comparisonState.close() }
            )
            .frame(minWidth: 660, minHeight: 500)
        }
        .alert(SiloWellLocalization.text("apps.backup.error.title", locale: locale), isPresented: Binding(
            get: { backupError != nil }, set: { if !$0 { backupError = nil } }
        )) {
            Button(SiloWellLocalization.text("apps.backup.ok", locale: locale)) { backupError = nil }
        } message: { Text(SiloWellLocalization.text(backupError ?? "apps.backup.error.io", locale: locale)) }
        .onAppear { inventory.refresh(locale: locale) }
        .onChange(of: locale.identifier) { _ in inventory.refresh(locale: locale) }
        .onDisappear { inventory.cancelRefresh() }
    }

    private var pageHeader: some View {
        VStack(alignment: .leading, spacing: 14) {
            ViewThatFits(in: .horizontal) {
                HStack(alignment: .center, spacing: 18) {
                    titleBlock
                    Spacer(minLength: 8)
                    backupButtons
                }
                VStack(alignment: .leading, spacing: 10) {
                    titleBlock
                    backupButtons
                }
            }

            ViewThatFits(in: .horizontal) {
                HStack(alignment: .center, spacing: 14) {
                    filterPicker
                    Spacer(minLength: 0)
                    inventorySummary
                }
                VStack(alignment: .leading, spacing: 10) {
                    filterPicker
                    inventorySummary
                }
            }

            if let backupResultKey {
                Text(SiloWellLocalization.text(backupResultKey, locale: locale))
                    .font(.caption).foregroundStyle(.secondary)
            }
        }
        .fixedSize(horizontal: false, vertical: true)
    }

    private var titleBlock: some View {
        VStack(alignment: .leading, spacing: 3) {
            Text(SiloWellLocalization.text("apps.title", locale: locale))
                .font(.largeTitle.weight(.semibold))
                .accessibilityAddTraits(.isHeader)
            Text(SiloWellLocalization.text("apps.subtitle", locale: locale))
                .font(.subheadline)
                .foregroundStyle(.secondary)
                .lineLimit(2)
        }
        .frame(maxWidth: .infinity, alignment: .leading)
        .accessibilityIdentifier("apps.pageHeading")
    }

    private var filterPicker: some View {
        Picker(SiloWellLocalization.text("apps.sections", locale: locale), selection: Binding(
                get: { navigation.filter }, set: { navigation.select($0) }
            )) {
                Text(SiloWellLocalization.text("apps.filter.all", locale: locale)).tag(AppsLibraryNavigationState.Filter.all)
                Text(SiloWellLocalization.text("apps.filter.applications", locale: locale)).tag(AppsLibraryNavigationState.Filter.applications)
                Text(SiloWellLocalization.text("apps.filter.homebrew", locale: locale)).tag(AppsLibraryNavigationState.Filter.homebrew)
            }
            .pickerStyle(.segmented)
            .frame(maxWidth: 340)
            .accessibilityLabel(SiloWellLocalization.text("apps.sections", locale: locale))
            .accessibilityIdentifier("apps.sections")
    }

    private var inventorySummary: some View {
        HStack(spacing: 8) {
            summaryCard(titleKey: "apps.metric.applications", count: applicationCount, symbol: "app.badge", tint: .blue)
            summaryCard(titleKey: "apps.metric.formula", count: formulaCount, symbol: "shippingbox", tint: .green)
            summaryCard(titleKey: "apps.metric.cask", count: caskCounts.installed, symbol: "shippingbox.fill", tint: .orange)
        }
        .accessibilityIdentifier("apps.inventorySummary")
    }

    private func summaryCard(titleKey: String, count: Int, symbol: String, tint: Color) -> some View {
        VStack(alignment: .leading, spacing: 3) {
            Image(systemName: symbol).font(.callout.weight(.semibold)).foregroundStyle(tint)
            Text(count, format: .number).font(.title3.weight(.semibold).monospacedDigit())
            Text(SiloWellLocalization.text(titleKey, locale: locale))
                .font(.caption2).foregroundStyle(.secondary).lineLimit(1).minimumScaleFactor(0.8)
        }
        .frame(minWidth: 72, maxWidth: 94, minHeight: 66, alignment: .leading)
        .padding(.horizontal, 9)
        .padding(.vertical, 7)
        .background(.thinMaterial, in: RoundedRectangle(cornerRadius: 11, style: .continuous))
        .accessibilityElement(children: .combine)
        .accessibilityLabel("\(count), \(SiloWellLocalization.text(titleKey, locale: locale))")
    }

    @ViewBuilder private var backupButtons: some View {
        Button { exportBackup() } label: {
            Label(SiloWellLocalization.text("apps.backup.exportCompact", locale: locale), systemImage: "archivebox")
        }
        .help(SiloWellLocalization.text("apps.backup.export", locale: locale))
            .disabled(!inventory.hasLoaded || inventory.isLoading)
        Button { importBackup() } label: {
            Label(SiloWellLocalization.text("apps.backup.importCompact", locale: locale), systemImage: "square.and.arrow.down")
        }
        .help(SiloWellLocalization.text("apps.backup.import", locale: locale))
            .disabled(!inventory.hasLoaded || inventory.isLoading)
    }

    private func libraryScroll(filter: AppsLibraryNavigationState.Filter, width: CGFloat) -> some View {
        ScrollView {
            VStack(alignment: .leading, spacing: 20) {
                if filter != .homebrew {
                    applicationSection(width: width, filter: filter)
                }
                if filter != .applications {
                    formulaSection(width: width)
                    caskSection(width: width, presentingFilter: filter)
                }
            }
            .frame(maxWidth: .infinity, alignment: .topLeading)
            .padding(.bottom, 12)
        }
        .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .topLeading)
        .accessibilityIdentifier("apps.libraryScroll.\(filter.rawValue)")
    }

    private func applicationSection(width: CGFloat, filter: AppsLibraryNavigationState.Filter) -> some View {
        VStack(alignment: .leading, spacing: 10) {
            sectionHeading("apps.section.macos", count: visibleApplications.count,
                           total: applicationCount, package: false)
            if inventory.isLoading && inventory.items.isEmpty {
                ProgressView(SiloWellLocalization.text("apps.loading", locale: locale))
            } else if visibleApplications.isEmpty {
                emptyState
            } else if displayMode == .grid {
                LazyVGrid(columns: AppsApplicationGridPolicy.columns(forContentWidth: width),
                          alignment: .leading, spacing: 14) {
                    ForEach(Array(visibleApplications.enumerated()), id: \.element.id) { index, item in
                        applicationTile(item, ordinal: index + 1, filter: filter)
                    }
                }
            } else {
                LazyVStack(alignment: .leading, spacing: 5) {
                    ForEach(Array(visibleApplications.enumerated()), id: \.element.id) { index, item in
                        applicationListRow(item, ordinal: index + 1, filter: filter)
                    }
                }
            }
        }
        .frame(maxWidth: .infinity, alignment: .leading)
    }

    private func formulaSection(width: CGFloat) -> some View {
        VStack(alignment: .leading, spacing: 8) {
            sectionHeading("apps.section.formula", count: visibleFormulae.count,
                           total: formulaCount, package: true)
            if let issue = inventory.issues.first(where: { $0.kind == .homebrewFormula }) {
                Label(loadErrorDescription(issue), systemImage: "exclamationmark.triangle")
                    .font(.caption).foregroundStyle(.orange).fixedSize(horizontal: false, vertical: true)
            }
            if visibleFormulae.isEmpty {
                Text(emptyPackageKey(for: .homebrewFormula))
                    .font(.caption).foregroundStyle(.secondary)
            } else {
                LazyVGrid(columns: AppsFormulaGridPolicy.columns(forContentWidth: width),
                          alignment: .leading, spacing: 10) {
                    ForEach(Array(visibleFormulae.enumerated()), id: \.element.id) { index, item in
                        formulaTile(item, ordinal: index + 1)
                    }
                }
            }
        }
        .padding(.vertical, 4)
        .accessibilityIdentifier("apps.packageGroup.homebrewFormula")
    }

    private func caskSection(width: CGFloat, presentingFilter: AppsLibraryNavigationState.Filter) -> some View {
        VStack(alignment: .leading, spacing: 8) {
            HStack(alignment: .firstTextBaseline) {
                Text(SiloWellLocalization.text("apps.section.cask", locale: locale))
                    .font(.headline)
                    .lineLimit(1)
                    .minimumScaleFactor(0.8)
                Spacer(minLength: 6)
                Text(countText(count: visibleCasks.count, total: caskCounts.installed, package: true))
                    .font(.caption.monospacedDigit()).foregroundStyle(.secondary)
                    .lineLimit(1)
                    .accessibilityIdentifier("apps.cask.foundCount")
            }
            Text(String(format: SiloWellLocalization.text("apps.source.caskCount", locale: locale),
                        caskCounts.installed, caskCounts.linkedToApplications, caskCounts.listedSeparately))
                .font(.caption.monospacedDigit()).foregroundStyle(.secondary)
                .fixedSize(horizontal: false, vertical: true)
                .accessibilityIdentifier("apps.cask.counts")
            Picker(SiloWellLocalization.text("apps.cask.filter", locale: locale), selection: $caskFilter) {
                Text(String(format: SiloWellLocalization.text("apps.cask.filter.allCount", locale: locale), caskCounts.installed))
                    .tag(AppsCaskFilter.all)
                Text(String(format: SiloWellLocalization.text("apps.cask.filter.linkedCount", locale: locale), caskCounts.linkedToApplications))
                    .tag(AppsCaskFilter.linked)
                Text(String(format: SiloWellLocalization.text("apps.cask.filter.standaloneCount", locale: locale), caskCounts.listedSeparately))
                    .tag(AppsCaskFilter.standalone)
            }
            .pickerStyle(.segmented)
            .frame(maxWidth: 460)
            .accessibilityLabel(SiloWellLocalization.text("apps.cask.filter", locale: locale))
            .accessibilityIdentifier("apps.cask.filter")

            if let issue = inventory.issues.first(where: { $0.kind == .homebrewCask }) {
                Label(loadErrorDescription(issue), systemImage: "exclamationmark.triangle")
                    .font(.caption).foregroundStyle(.orange).fixedSize(horizontal: false, vertical: true)
            }

            if visibleCasks.isEmpty {
                Text(emptyPackageKey(for: .homebrewCask))
                    .font(.caption).foregroundStyle(.secondary)
            } else {
                LazyVGrid(columns: AppsCaskGridPolicy.columns(forContentWidth: width),
                          alignment: .leading, spacing: 10) {
                    ForEach(Array(visibleCasks.enumerated()), id: \.element.id) { index, item in
                        caskTile(item, ordinal: index + 1, presentingFilter: presentingFilter)
                    }
                }
            }
        }
        .padding(.vertical, 4)
        .accessibilityIdentifier("apps.packageGroup.homebrewCask")
    }

    private func sectionHeading(_ key: String, count: Int, total: Int, package: Bool) -> some View {
        HStack(alignment: .firstTextBaseline) {
            Text(SiloWellLocalization.text(key, locale: locale)).font(.headline)
            Spacer()
            Text(countText(count: count, total: total, package: package))
                .font(.caption.monospacedDigit()).foregroundStyle(.secondary)
        }
    }

    private func countText(count: Int, total: Int, package: Bool) -> String {
        if !searchText.isEmpty, count != total {
            return String(format: SiloWellLocalization.text("apps.count.filtered", locale: locale), count, total)
        }
        return String(format: SiloWellLocalization.text(package ? "apps.count.foundPackages" : "apps.count.foundApplications", locale: locale), count)
    }

    private func applicationTile(_ item: AppsInventoryItem, ordinal: Int, filter: AppsLibraryNavigationState.Filter) -> some View {
        Button { selectedApplication = item } label: {
            VStack(spacing: 3) {
                Image(nsImage: AppsIconCache.shared.icon(at: item.path))
                    .resizable().interpolation(.high).scaledToFit()
                    .frame(width: 54, height: 54)
                    .accessibilityHidden(true)
                Text(item.displayName)
                    .font(.callout.weight(.medium))
                    .lineLimit(2)
                    .multilineTextAlignment(.center)
                    .frame(maxWidth: .infinity, minHeight: 30, maxHeight: 30, alignment: .top)
                Text("v\(item.version)")
                    .font(.caption2.monospacedDigit()).foregroundStyle(.secondary).lineLimit(1)
            }
            .frame(maxWidth: 150, minHeight: 128, maxHeight: 128, alignment: .center)
            .background(.thinMaterial, in: RoundedRectangle(cornerRadius: 12, style: .continuous))
            .contentShape(RoundedRectangle(cornerRadius: 12, style: .continuous))
        }
        .buttonStyle(.plain)
        .help("\(item.displayName) · \(item.bundleIdentifier) · \(item.path)")
        .accessibilityLabel("\(item.displayName), \(item.version), \(item.bundleIdentifier)")
        .accessibilityHint(SiloWellLocalization.text("apps.details.openHint", locale: locale))
        .accessibilityIdentifier("apps.application.\(ordinal)")
        .popover(isPresented: detailsPresented(for: item, in: filter), arrowEdge: .trailing) {
            applicationDetails(item)
        }
    }

    private func applicationListRow(_ item: AppsInventoryItem, ordinal: Int, filter: AppsLibraryNavigationState.Filter) -> some View {
        Button { selectedApplication = item } label: {
            HStack(spacing: 10) {
                Text("\(ordinal)").font(.caption.monospacedDigit()).foregroundStyle(.tertiary).frame(width: 28, alignment: .trailing)
                Image(nsImage: AppsIconCache.shared.icon(at: item.path)).resizable().interpolation(.high)
                    .frame(width: 38, height: 38).accessibilityHidden(true)
                VStack(alignment: .leading, spacing: 3) {
                    Text(item.displayName).font(.body.weight(.medium)).lineLimit(1)
                    Text("v\(item.version) · \(sourceDescription(item))")
                        .font(.caption).foregroundStyle(.secondary).lineLimit(1).truncationMode(.middle)
                }
                Spacer(minLength: 0)
                Image(systemName: "chevron.right").font(.caption).foregroundStyle(.tertiary)
            }
            .padding(.horizontal, 8).padding(.vertical, 5)
            .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
        .accessibilityLabel("\(item.displayName), v\(item.version), \(item.bundleIdentifier), \(item.path)")
        .accessibilityIdentifier("apps.application.\(ordinal)")
        .popover(isPresented: detailsPresented(for: item, in: filter), arrowEdge: .trailing) {
            applicationDetails(item)
        }
    }

    private func formulaTile(_ item: AppsInventoryItem, ordinal: Int) -> some View {
        HStack(alignment: .firstTextBaseline, spacing: 8) {
            Text("\(ordinal)").font(.caption2.monospacedDigit()).foregroundStyle(.tertiary)
            VStack(alignment: .leading, spacing: 4) {
                Text(item.displayName).font(.callout.weight(.medium)).lineLimit(1).help(item.displayName)
                Text("v\(item.version)").font(.caption.monospacedDigit()).foregroundStyle(.secondary).lineLimit(1)
            }
            Spacer(minLength: 0)
        }
        .padding(10)
        .frame(maxWidth: .infinity, minHeight: 54, alignment: .leading)
        .background(.thinMaterial, in: RoundedRectangle(cornerRadius: 10, style: .continuous))
        .accessibilityElement(children: .combine)
        .accessibilityLabel("\(item.displayName), v\(item.version)")
    }

    private func caskTile(_ item: AppsInventoryItem, ordinal: Int, presentingFilter: AppsLibraryNavigationState.Filter) -> some View {
        let linkedApplication = AppsLibraryPresentation.linkedApplication(for: item, in: inventory.items)
        return HStack(alignment: .center, spacing: 8) {
            VStack(alignment: .leading, spacing: 5) {
                Text(item.displayName).font(.callout.weight(.medium)).lineLimit(1).help(item.displayName)
                Text("v\(item.version)").font(.caption.monospacedDigit()).foregroundStyle(.secondary).lineLimit(1)
                Label(SiloWellLocalization.text(linkedApplication == nil ? "apps.cask.standalone" : "apps.cask.linked", locale: locale),
                      systemImage: linkedApplication == nil ? "shippingbox" : "app.badge.checkmark")
                    .font(.caption2).foregroundStyle(.secondary).lineLimit(1).minimumScaleFactor(0.85)
            }
            Spacer(minLength: 0)
            if let linkedApplication {
                Button { selectedApplication = linkedApplication } label: {
                    Image(systemName: "info.circle")
                }
                .buttonStyle(.plain)
                .help("\(linkedApplication.displayName) · \(linkedApplication.bundleIdentifier)")
                .accessibilityLabel(SiloWellLocalization.text("apps.cask.showApplication", locale: locale))
                .accessibilityHint(SiloWellLocalization.text("apps.details.openHint", locale: locale))
                .popover(isPresented: detailsPresented(for: linkedApplication, in: presentingFilter), arrowEdge: .trailing) {
                    applicationDetails(linkedApplication)
                }
            }
        }
        .padding(10)
        .frame(maxWidth: .infinity, minHeight: 88, alignment: .leading)
        .background(.thinMaterial, in: RoundedRectangle(cornerRadius: 10, style: .continuous))
        .accessibilityElement(children: .contain)
        .accessibilityIdentifier("apps.cask.\(ordinal)")
    }

    private func applicationDetails(_ item: AppsInventoryItem) -> some View {
        VStack(alignment: .leading, spacing: 12) {
            HStack(spacing: 10) {
                Image(nsImage: AppsIconCache.shared.icon(at: item.path)).resizable().interpolation(.high)
                    .frame(width: 44, height: 44).accessibilityHidden(true)
                VStack(alignment: .leading, spacing: 3) {
                    Text(item.displayName).font(.title3.weight(.semibold))
                    Text("v\(item.version)").font(.subheadline).foregroundStyle(.secondary)
                }
                Spacer()
                Button { selectedApplication = nil } label: { Image(systemName: "xmark.circle.fill") }
                    .buttonStyle(.plain)
                    .help(SiloWellLocalization.text("apps.details.close", locale: locale))
                    .accessibilityLabel(SiloWellLocalization.text("apps.details.close", locale: locale))
                    .keyboardShortcut(.cancelAction)
                    .accessibilityIdentifier("apps.applicationDetails.close")
            }
            Divider()
            detailLine("apps.details.bundleID", value: item.bundleIdentifier)
            detailLine("apps.details.location", value: item.path)
            detailLine("apps.details.source", value: confirmedSourceDescription(item))
            if let manager = item.managerIdentifier {
                detailLine("apps.details.managerID", value: manager)
            }
        }
        .padding(16)
        .frame(width: 360, alignment: .topLeading)
        .accessibilityIdentifier("apps.applicationDetails")
    }

    private func detailsPresented(for item: AppsInventoryItem, in filter: AppsLibraryNavigationState.Filter) -> Binding<Bool> {
        Binding(
            get: { navigation.filter == filter && selectedApplication?.id == item.id },
            set: { isPresented in
                if !isPresented, navigation.filter == filter, selectedApplication?.id == item.id {
                    selectedApplication = nil
                }
            }
        )
    }

    private func detailLine(_ key: String, value: String) -> some View {
        VStack(alignment: .leading, spacing: 3) {
            Text(SiloWellLocalization.text(key, locale: locale)).font(.caption).foregroundStyle(.secondary)
            Text(value).textSelection(.enabled).fixedSize(horizontal: false, vertical: true)
        }
    }

    private var emptyState: some View {
        VStack(spacing: 8) {
            Image(systemName: searchText.isEmpty ? "square.grid.2x2" : "magnifyingglass")
                .font(.largeTitle).foregroundStyle(.secondary)
            Text(searchText.isEmpty ? SiloWellLocalization.text("apps.empty", locale: locale)
                                    : SiloWellLocalization.text("apps.noMatches", locale: locale))
                .font(.headline)
            Text(SiloWellLocalization.text("apps.sourcesHint", locale: locale)).font(.subheadline).foregroundStyle(.secondary)
                .multilineTextAlignment(.center)
        }
        .frame(maxWidth: .infinity, minHeight: 180)
    }

    private func emptyPackageKey(for kind: AppsInventoryKind) -> String {
        if inventory.issues.contains(where: { $0.kind == kind }) {
            return SiloWellLocalization.text("apps.source.unavailable", locale: locale)
        }
        return searchText.isEmpty ? SiloWellLocalization.text("apps.package.none", locale: locale)
                                  : SiloWellLocalization.text("apps.noMatches", locale: locale)
    }

    private var issuesIndicator: some View {
        Button { issuesPresented = true } label: {
            Label(String(format: SiloWellLocalization.text("apps.issues.summary", locale: locale), inventory.issues.count),
                  systemImage: "exclamationmark.triangle")
                .font(.caption).foregroundStyle(.orange)
                .frame(maxWidth: .infinity, alignment: .leading)
                .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
        .accessibilityLabel(String(format: SiloWellLocalization.text("apps.issues.summary", locale: locale), inventory.issues.count))
        .accessibilityHint(SiloWellLocalization.text("apps.issues.openDetails", locale: locale))
        .accessibilityIdentifier("apps.issues.openDetails")
        .popover(isPresented: $issuesPresented, arrowEdge: .top) {
            ScrollView {
                LazyVStack(alignment: .leading, spacing: 8) {
                    ForEach(Array(inventory.issues.enumerated()), id: \.offset) { _, issue in
                        Label(loadErrorDescription(issue), systemImage: "exclamationmark.triangle")
                            .fixedSize(horizontal: false, vertical: true)
                    }
                }
                .frame(maxWidth: .infinity, alignment: .leading)
            }
            .padding(14)
            .frame(minWidth: 280, idealWidth: 340, maxWidth: 440, minHeight: 80, maxHeight: 340)
        }
    }

    private func confirmedSourceDescription(_ item: AppsInventoryItem) -> String {
        if item.installationManager == .homebrewCask {
            let name = item.installationManagerName ?? "Homebrew Cask"
            let version = item.installationManagerVersion.map { " · v\($0)" } ?? ""
            let verification = receiptDescription(item.caskReceiptVerification)
            return "\(name)\(version)\(verification)"
        }
        return SiloWellLocalization.text("apps.details.sourceUnknown", locale: locale)
    }

    private func sourceDescription(_ item: AppsInventoryItem) -> String {
        confirmedSourceDescription(item)
    }

    private func receiptDescription(_ verification: AppsCaskReceiptVerification?) -> String {
        let key: String
        switch verification {
        case .verified: key = "apps.cask.receipt.verified"
        case .unverified: key = "apps.cask.receipt.unverified"
        case .stale: key = "apps.cask.receipt.stale"
        case .none: return ""
        }
        return " · \(SiloWellLocalization.text(key, locale: locale))"
    }

    private func loadErrorDescription(_ issue: AppsInventoryIssue) -> String {
        let message = SiloWellLocalization.text(issue.message, locale: locale)
        if let kind = issue.kind {
            return String(format: message, locale: locale, SiloWellLocalization.text(kind.managerTitleKey, locale: locale))
        }
        guard !issue.path.isEmpty else { return message }
        return String(format: message, locale: locale, issue.path)
    }

    private func exportBackup() {
        let panel = NSSavePanel()
        panel.allowedContentTypes = [.zip]
        panel.nameFieldStringValue = "SiloWell-Backup.zip"
        panel.directoryURL = backupStore.isTestMode ? backupStore.sandboxRoot : nil
        let completion: (NSApplication.ModalResponse) -> Void = { response in
            guard response == .OK, let url = panel.url else { return }
            do {
                try backupStore.writeArchive(items: inventory.items, to: url)
                backupResultKey = inventory.issues.isEmpty ? "apps.backup.saved" : "apps.backup.savedPartial"
            }
            catch { showBackupError(error) }
        }
        if let window = NSApp.keyWindow ?? NSApp.mainWindow {
            panel.beginSheetModal(for: window, completionHandler: completion)
        } else {
            panel.begin(completionHandler: completion)
        }
    }

    private func importBackup() {
        let panel = NSOpenPanel()
        panel.allowedContentTypes = [.zip, .json]
        panel.allowsMultipleSelection = false
        panel.canChooseDirectories = false
        panel.directoryURL = backupStore.isTestMode ? backupStore.sandboxRoot : nil
        let completion: (NSApplication.ModalResponse) -> Void = { response in
            guard response == .OK, let url = panel.url else { return }
            do {
                let document = try backupStore.readBackup(from: url)
                comparisonState.present(document: document, fileName: url.lastPathComponent)
                backupResultKey = nil
            }
            catch { showBackupError(error) }
        }
        if let window = NSApp.keyWindow ?? NSApp.mainWindow {
            panel.beginSheetModal(for: window, completionHandler: completion)
        } else {
            panel.begin(completionHandler: completion)
        }
    }

    private func showBackupError(_ error: Error) {
        backupResultKey = nil
        backupError = (error as? AppsBackupError ?? .io).localizationKey
    }
}

enum AppsApplicationGridPolicy {
    static let minimumCellWidth: CGFloat = 140
    static let spacing: CGFloat = 12
    static let maximumColumns = 8

    static func columnCount(forContentWidth width: CGFloat) -> Int {
        guard width > 0 else { return 1 }
        let fit = Int((width + spacing) / (minimumCellWidth + spacing))
        return min(maximumColumns, max(1, fit))
    }

    static func columns(forContentWidth width: CGFloat) -> [GridItem] {
        Array(repeating: GridItem(.flexible(minimum: minimumCellWidth, maximum: 160), spacing: spacing),
              count: columnCount(forContentWidth: width))
    }
}

enum AppsFormulaGridPolicy {
    static func columnCount(forContentWidth width: CGFloat) -> Int {
        if width >= 900 { return 3 }
        if width >= 560 { return 2 }
        return 1
    }

    static func columns(forContentWidth width: CGFloat) -> [GridItem] {
        Array(repeating: GridItem(.flexible(minimum: 0), spacing: 10), count: columnCount(forContentWidth: width))
    }
}

enum AppsCaskGridPolicy {
    static func columnCount(forContentWidth width: CGFloat) -> Int {
        if width >= 900 { return 3 }
        if width >= 560 { return 2 }
        return 1
    }

    static func columns(forContentWidth width: CGFloat) -> [GridItem] {
        Array(repeating: GridItem(.flexible(minimum: 0), spacing: 10), count: columnCount(forContentWidth: width))
    }
}

/// Kept for the existing comparison sheet; the new denser catalog grid uses
/// AppsApplicationGridPolicy so the backup comparison layout does not change.
enum AppsAdaptiveGridPolicy {
    static func columns(forContentWidth width: CGFloat) -> [GridItem] {
        if width >= 580 {
            return [GridItem(.flexible(minimum: 250)), GridItem(.flexible(minimum: 250))]
        }
        return [GridItem(.flexible(minimum: 0))]
    }
}
