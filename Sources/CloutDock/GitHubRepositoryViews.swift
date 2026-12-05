import AppKit
import SwiftUI

private typealias RepositoryViewState<Value> = SwiftUI.State<Value>

@MainActor
struct GitHubRepositoryDetailView: View {
    @EnvironmentObject private var store: AppStore
    let account: SocialAccount

    var body: some View {
        Group {
            if store.repositoryDiscovery?.accountID == account.id {
                RepositoryDiscoveryView(account: account)
            } else {
                detail
            }
        }
    }

    private var detail: some View {
        ZStack {
            GlassBackground()
            VStack(spacing: 18) {
                header
                if let issue = store.storageIssue { StorageNotice(text: issue) }
                summary
                HStack {
                    Text(L10n.text("Repositories")).font(.system(size: 13, weight: .semibold))
                    Spacer()
                    Picker(L10n.text("Sortierung"), selection: Binding(
                        get: { store.repositorySort }, set: { store.setRepositorySort($0) }
                    )) {
                        ForEach(RepositorySort.allCases, id: \.self) { sort in
                            Text(sort.label).tag(sort)
                        }
                    }.labelsHidden().frame(width: 155)
                }
                ScrollView {
                    let repositories = store.repositories(for: account.id)
                    if repositories.isEmpty {
                        RepositoryEmptyState(
                            title: L10n.text("GitHub-Repositories tracken"),
                            explanation: L10n.text("Behalte deine GitHub-Stars im Blick und sieh, wie deine Projekte wachsen."),
                            symbol: "star"
                        ) {
                            Button(L10n.text("Repositories entdecken")) { store.beginRepositoryDiscovery(account) }
                                .buttonStyle(.borderedProminent)
                                .disabled(store.isBusy || !store.canManageRepositories)
                        }.frame(minHeight: 150)
                    } else {
                        LazyVStack(spacing: 0) {
                            ForEach(repositories) { repository in
                                RepositoryRow(repository: repository, parentEnabled: account.enabled)
                                if repository.id != repositories.last?.id { Divider().padding(.leading, 52) }
                            }
                        }.glassCard(radius: 16)
                    }
                }.scrollIndicators(.hidden)
                HStack {
                    Text(L10n.text("Stars bleiben getrennt von deinen Followern."))
                        .font(.system(size: 10)).foregroundStyle(.secondary)
                    Spacer(minLength: 10)
                    Button { store.requestRefresh(account: account) } label: {
                        Label(L10n.text("Jetzt aktualisieren"), systemImage: "arrow.clockwise")
                    }
                    .controlSize(.small)
                    .disabled(store.isBusy || !account.enabled || !store.canManageRepositories)
                    .keyboardShortcut("r", modifiers: .command)
                }
            }.padding(26)
        }
    }

    private var header: some View {
        HStack(spacing: 11) {
            Button { store.closeAccountDetail() } label: {
                Image(systemName: "chevron.left").frame(width: 24, height: 28)
            }
            .buttonStyle(.plain).help(L10n.text("Zurück"))
            .accessibilityLabel(L10n.text("Zurück zur Übersicht"))
            PlatformMark(platform: .github, size: 32)
            VStack(alignment: .leading, spacing: 3) {
                Text(account.displayName).font(.system(size: 16, weight: .semibold)).lineLimit(1)
                Text(L10n.text("GitHub-Repositories")).font(.system(size: 11)).foregroundStyle(.secondary)
            }
            Spacer(minLength: 8)
            Button { store.beginRepositoryDiscovery(account) } label: {
                Image(systemName: "slider.horizontal.3").frame(width: 28, height: 28)
            }
            .help(L10n.text("Repositories verwalten")).accessibilityLabel(L10n.text("Repositories verwalten"))
            .disabled(store.isBusy || !store.canManageRepositories)
        }
    }

    private var summary: some View {
        let value = store.repositorySummary(for: account.id)
        return HStack(spacing: 20) {
            VStack(alignment: .leading, spacing: 5) {
                Label(value.measuredCount < value.activeCount
                      ? L10n.text("Stars insgesamt · %1$lld/%2$lld gemessen", Int64(value.measuredCount), Int64(value.activeCount))
                      : L10n.text("Stars insgesamt"), systemImage: "star")
                    .font(.system(size: 10)).foregroundStyle(.secondary)
                HStack(alignment: .firstTextBaseline, spacing: 9) {
                    Text(value.total.map { (value.uncertainPrecision ? "≈ " : "") + DisplayFormat.count($0) } ?? "—")
                        .font(.system(size: 28, weight: .medium, design: .rounded)).monospacedDigit()
                        .minimumScaleFactor(0.65).lineLimit(1)
                    RepositoryDeltaBadge(change: value.preciseChange)
                }
            }.frame(maxWidth: .infinity, alignment: .leading)
            Divider().frame(height: 40)
            VStack(alignment: .trailing, spacing: 5) {
                Text(L10n.text("Getrackte Repositories")).font(.system(size: 10)).foregroundStyle(.secondary)
                Text(DisplayFormat.count(value.activeCount))
                    .font(.system(size: 28, weight: .medium, design: .rounded)).monospacedDigit()
            }
        }.padding(18).frame(height: 94).glassCard(radius: 18)
            .help(L10n.text("%1$lld von %2$lld Repositories gemessen", Int64(value.measuredCount), Int64(value.activeCount)))
    }
}

@MainActor
private struct RepositoryRow: View {
    @EnvironmentObject private var store: AppStore
    @RepositoryViewState private var hovering = false
    let repository: GitHubRepository
    let parentEnabled: Bool

    var body: some View {
        HStack(spacing: 10) {
            Image(systemName: "book.closed").font(.system(size: 17)).foregroundStyle(glassAccent)
                .frame(width: 28).accessibilityHidden(true)
            VStack(alignment: .leading, spacing: 5) {
                Button(repository.name, action: open).buttonStyle(.plain)
                    .font(.system(size: 12, weight: .medium)).lineLimit(1)
                    .help(L10n.text("Auf GitHub öffnen"))
                HStack(spacing: 4) {
                    if store.refreshingRepositoryID == repository.id {
                        ProgressView().controlSize(.mini)
                        Text(L10n.text("Wird aktualisiert …"))
                    } else if let latest = repository.latest {
                        if repository.isStale(interval: store.refreshInterval) {
                            Image(systemName: "clock.badge.exclamationmark").foregroundStyle(.orange)
                                .accessibilityLabel(L10n.text("Messwert veraltet"))
                        }
                        Text(L10n.text("Letzter Abruf %1$@", DisplayFormat.relative(latest.date)))
                    } else {
                        Text(L10n.text("Erste Messung steht noch aus"))
                    }
                }.font(.system(size: 9)).foregroundStyle(.secondary).lineLimit(1)
                if let status = repository.lastStatus, !repository.lastAttemptProducedCount {
                    Text(status.label).font(.system(size: 9)).foregroundStyle(.secondary).lineLimit(1)
                        .help(L10n.text("Die Star-Zahl konnte nicht geladen oder gelesen werden."))
                }
            }.frame(maxWidth: .infinity, alignment: .leading)
            VStack(alignment: .trailing, spacing: 5) {
                Text(repository.latest.map { ($0.approximate != false ? "≈ " : "") + DisplayFormat.count($0.count) } ?? "—")
                    .font(.system(size: 18, weight: .medium, design: .rounded)).monospacedDigit()
                    .lineLimit(1).minimumScaleFactor(0.65)
                RepositoryDeltaBadge(change: repository.isStale(interval: store.refreshInterval) ? nil : repository.preciseChange)
            }.frame(minWidth: 75, alignment: .trailing)
        }
        .padding(13).frame(minHeight: 66)
        .background(Color.primary.opacity(hovering ? 0.035 : 0))
        .onHover { hovering = $0 }
        .contextMenu {
            Button(L10n.text("Auf GitHub öffnen"), action: open)
            Button(L10n.text("Jetzt aktualisieren")) { store.requestRefresh(repository: repository) }
                .disabled(store.isBusy || !parentEnabled || !store.canManageRepositories)
            Button(L10n.text("Repository-URL kopieren")) {
                NSPasteboard.general.clearContents()
                NSPasteboard.general.setString(repository.url, forType: .string)
            }
            Divider()
            Button(L10n.text("Tracking beenden"), role: .destructive) { store.deactivateRepository(repository) }
                .disabled(store.isBusy || !store.canManageRepositories)
        }
    }

    private func open() { if let url = URL(string: repository.url) { NSWorkspace.shared.open(url) } }
}

private struct RepositoryDeltaBadge: View {
    let change: Int?
    private var color: Color {
        guard let change else { return .secondary }
        return change > 0 ? glassTeal : change < 0 ? .red : .secondary
    }
    var body: some View {
        HStack(spacing: 3) {
            if let change, change != 0 {
                Image(systemName: change > 0 ? "arrow.up" : "arrow.down").accessibilityHidden(true)
            }
            Text(change.map { ($0 > 0 ? "+" : $0 < 0 ? "−" : "") + DisplayFormat.count(abs($0)) } ?? "—")
        }.font(.system(size: 10, weight: .medium)).monospacedDigit().foregroundStyle(color)
            .help(L10n.text("Veränderung seit der vorherigen vergleichbaren Messung. Nur bei genauen Werten."))
    }
}

@MainActor
private struct RepositoryDiscoveryView: View {
    @EnvironmentObject private var store: AppStore
    @RepositoryViewState private var query = ""
    @RepositoryViewState private var includeForks = false
    @RepositoryViewState private var includeArchived = false
    @RepositoryViewState private var selectedIDs = Set<String>()
    let account: SocialAccount

    private var discovery: RepositoryDiscoveryState? { store.repositoryDiscovery }
    private var visible: [DiscoveredRepository] {
        (discovery?.repositories ?? []).filter {
            (includeForks || !$0.fork) && (includeArchived || !$0.archived)
                && (query.isEmpty || ($0.owner + "/" + $0.name).localizedCaseInsensitiveContains(query))
        }.sorted { $0.name.localizedStandardCompare($1.name) == .orderedAscending }
    }

    var body: some View {
        ZStack {
            GlassBackground()
            VStack(spacing: 16) {
                HStack(spacing: 11) {
                    PlatformMark(platform: .github, size: 32)
                    VStack(alignment: .leading, spacing: 3) {
                        Text(L10n.text("Repositories entdecken")).font(.system(size: 17, weight: .semibold))
                        Text(account.displayName).font(.system(size: 11)).foregroundStyle(.secondary)
                    }
                    Spacer()
                }
                TextField(L10n.text("Repositories suchen"), text: $query).textFieldStyle(.roundedBorder)
                    .disabled(discovery?.isLoading != false || discovery?.errorCode != nil)
                HStack(spacing: 16) {
                    Toggle(L10n.text("Forks anzeigen"), isOn: $includeForks)
                    Toggle(L10n.text("Archivierte anzeigen"), isOn: $includeArchived)
                    Spacer(minLength: 0)
                }.toggleStyle(.checkbox).font(.system(size: 11))
                ScrollView {
                    content.frame(maxWidth: .infinity)
                }.scrollIndicators(.hidden)
                HStack(spacing: 12) {
                    Button(L10n.text("Alle auswählen")) { selectedIDs.formUnion(visible.map(\.id)) }
                    Button(L10n.text("Alle abwählen")) { selectedIDs.subtract(visible.map(\.id)) }
                    Spacer()
                    Text(L10n.text("%1$lld ausgewählt", Int64(selectedIDs.count)))
                        .font(.system(size: 10)).foregroundStyle(.secondary)
                }.buttonStyle(.link).font(.system(size: 10))
                    .help(L10n.text("Gilt für die sichtbaren Repositories."))
                    .disabled(discovery?.isLoading != false || discovery?.errorCode != nil)
                HStack {
                    Button(L10n.text("Abbrechen")) { store.cancelRepositoryDiscovery() }
                        .keyboardShortcut(.cancelAction)
                    Spacer()
                    Button(L10n.text("Auswahl speichern"), action: save)
                        .buttonStyle(.borderedProminent).keyboardShortcut(.defaultAction)
                        .disabled(store.isBusy || discovery?.isLoading != false || discovery?.errorCode != nil || !store.canManageRepositories)
                }
            }.padding(26)
        }
        .onAppear { selectedIDs = discovery?.initialSelectedIDs ?? [] }
        .onChange(of: discovery?.isLoading) { _, loading in
            if loading == false { selectedIDs = discovery?.initialSelectedIDs ?? [] }
        }
    }

    @ViewBuilder private var content: some View {
        if discovery?.isLoading != false {
            RepositoryEmptyState(title: L10n.text("Repositories werden geladen …"), explanation: "", symbol: "") {
                ProgressView().controlSize(.small)
            }.frame(minHeight: 180)
        } else if let error = discovery?.errorDescription {
            RepositoryEmptyState(title: error, explanation: "", symbol: "exclamationmark.triangle") {
                Button(L10n.text("Erneut versuchen")) { store.beginRepositoryDiscovery(account) }
                    .disabled(store.isBusy || !store.canManageRepositories)
            }.frame(minHeight: 180)
        } else if discovery?.repositories.isEmpty != false {
            RepositoryEmptyState(title: L10n.text("Keine öffentlichen Repositories gefunden"), explanation: "", symbol: "book.closed") { EmptyView() }
                .frame(minHeight: 180)
        } else if visible.isEmpty {
            RepositoryEmptyState(title: query.isEmpty ? L10n.text("Keine Repositories für diese Filter") : L10n.text("Keine Ergebnisse für diese Suche"),
                                 explanation: "", symbol: "magnifyingglass") { EmptyView() }.frame(minHeight: 180)
        } else {
            LazyVStack(spacing: 0) {
                ForEach(visible) { repository in
                    HStack(spacing: 10) {
                        Toggle(isOn: Binding(get: { selectedIDs.contains(repository.id) }, set: { selected in
                            if selected { selectedIDs.insert(repository.id) } else { selectedIDs.remove(repository.id) }
                        })) {
                            VStack(alignment: .leading, spacing: 3) {
                                Text(repository.name).font(.system(size: 12, weight: .medium)).lineLimit(1)
                                Text(repository.owner).font(.system(size: 10)).foregroundStyle(.secondary).lineLimit(1)
                            }
                        }.toggleStyle(.checkbox)
                        Spacer(minLength: 8)
                        if let stars = repository.stars {
                            Label(DisplayFormat.count(stars), systemImage: "star")
                                .font(.system(size: 11)).foregroundStyle(.secondary).monospacedDigit()
                        }
                    }.padding(12)
                    if repository.id != visible.last?.id { Divider().padding(.horizontal, 12) }
                }
            }.glassCard(radius: 14)
        }
    }

    private func save() {
        do { try store.saveRepositorySelection(accountID: account.id, selectedIDs: selectedIDs) }
        catch { store.message = AppFailure.description(for: error) }
    }
}

private struct RepositoryEmptyState<Actions: View>: View {
    let title: String
    let explanation: String
    let symbol: String
    @ViewBuilder var actions: () -> Actions

    var body: some View {
        VStack(spacing: 12) {
            if !symbol.isEmpty {
                Image(systemName: symbol).font(.system(size: 28, weight: .light)).foregroundStyle(glassAccent)
                    .frame(height: 36).accessibilityHidden(true)
            }
            Text(title).font(.system(size: 14, weight: .medium)).multilineTextAlignment(.center)
            if !explanation.isEmpty {
                Text(explanation).font(.system(size: 11)).foregroundStyle(.secondary).multilineTextAlignment(.center).lineSpacing(3)
            }
            actions()
        }.padding(18).frame(maxWidth: .infinity)
    }
}
