import AppKit
import SwiftUI

// Select the macOS 14 property wrapper explicitly. Newer SDKs also export a
// State macro whose plugin is unavailable in the standalone Command Line Tools.
private typealias ViewState<Value> = SwiftUI.State<Value>

let glassAccent = Color(nsColor: NSColor(name: nil) { appearance in
    appearance.bestMatch(from: [.darkAqua, .aqua]) == .darkAqua
        ? NSColor(red: 0.76, green: 0.68, blue: 0.98, alpha: 1)
        : NSColor(red: 0.41, green: 0.27, blue: 0.70, alpha: 1)
})
let glassTeal = Color(nsColor: NSColor(name: nil) { appearance in
    appearance.bestMatch(from: [.darkAqua, .aqua]) == .darkAqua
        ? NSColor(red: 0.46, green: 0.81, blue: 0.73, alpha: 1)
        : NSColor(red: 0.15, green: 0.46, blue: 0.38, alpha: 1)
})

struct NativeGlass: NSViewRepresentable {
    func makeNSView(context: Context) -> NSVisualEffectView {
        let view = NSVisualEffectView()
        // Adaptive material follows the effective macOS light/dark appearance.
        view.material = .underWindowBackground
        view.blendingMode = .behindWindow
        view.state = .active
        return view
    }
    func updateNSView(_ view: NSVisualEffectView, context: Context) {}
}

struct GlassBackground: View {
    @Environment(\.accessibilityReduceTransparency) private var reduceTransparency
    @Environment(\.colorScheme) private var colorScheme
    var body: some View {
        ZStack {
            if reduceTransparency {
                Color(nsColor: .windowBackgroundColor)
            } else {
                NativeGlass()
                LinearGradient(
                    colors: [glassAccent.opacity(colorScheme == .dark ? 0.14 : 0.05), .clear, glassTeal.opacity(0.06)],
                    startPoint: .topLeading, endPoint: .bottomTrailing
                )
            }
        }.ignoresSafeArea()
    }
}

private struct GlassCard: ViewModifier {
    @Environment(\.accessibilityReduceTransparency) private var reduceTransparency
    @Environment(\.colorScheme) private var colorScheme
    @Environment(\.colorSchemeContrast) private var contrast
    var radius: CGFloat = 20
    func body(content: Content) -> some View {
        content
            .background {
                RoundedRectangle(cornerRadius: radius, style: .continuous)
                    .fill(reduceTransparency ? Color(nsColor: .controlBackgroundColor) :
                          Color.primary.opacity(colorScheme == .dark ? 0.045 : 0.035))
            }
            .overlay {
                RoundedRectangle(cornerRadius: radius, style: .continuous)
                    .strokeBorder(Color.primary.opacity(contrast == .increased ? 0.35 : 0.09), lineWidth: 1)
            }
    }
}

extension View {
    func glassCard(radius: CGFloat = 20) -> some View { modifier(GlassCard(radius: radius)) }
}

private struct BrandMark: View {
    var size: CGFloat = 34
    var body: some View {
        ZStack {
            RoundedRectangle(cornerRadius: size * 0.30)
                .fill(LinearGradient(colors: [glassAccent.opacity(0.28), glassTeal.opacity(0.12)], startPoint: .topLeading, endPoint: .bottomTrailing))
            Circle().trim(from: 0.10, to: 0.88)
                .stroke(glassAccent, style: StrokeStyle(lineWidth: 2.4, lineCap: .round))
                .frame(width: size * 0.53, height: size * 0.53)
                .rotationEffect(.degrees(-24))
            Circle().fill(glassTeal).frame(width: 4, height: 4).offset(x: size * 0.17, y: -size * 0.16)
        }.frame(width: size, height: size).accessibilityHidden(true)
    }
}

struct PlatformMark: View {
    @Environment(\.colorScheme) private var colorScheme
    let platform: SocialPlatform
    var size: CGFloat = 40
    var body: some View {
        Group {
            if platform == .manual {
                Image(systemName: "number")
                    .font(.system(size: size * 0.46, weight: .medium))
                    .foregroundStyle(glassAccent)
            } else {
                Image(nsImage: platform.brandImage)
                    .resizable()
                    .renderingMode(platform.hasMonochromeBrand ? .template : .original)
                    .scaledToFit()
                    .foregroundStyle(colorScheme == .dark ? Color.white : Color.black)
                    .frame(width: size * platform.brandImageScale, height: size * platform.brandImageScale)
            }
        }
            .frame(width: size, height: size)
            .background(platform.brandTileColor, in: RoundedRectangle(cornerRadius: size * 0.29))
            .clipShape(RoundedRectangle(cornerRadius: size * 0.29))
            .overlay(RoundedRectangle(cornerRadius: size * 0.29).strokeBorder(platform.brandColor.opacity(0.18)))
            .accessibilityHidden(true)
    }
}

private struct AudienceOrbit: View {
    var body: some View {
        ZStack {
            ForEach([104.0, 81.0, 58.0], id: \.self) { diameter in
                Circle().strokeBorder(glassAccent.opacity(diameter == 58 ? 0.28 : 0.13), lineWidth: 1)
                    .frame(width: diameter, height: diameter)
            }
            Image(systemName: "person.2")
                .font(.system(size: 22, weight: .light)).foregroundStyle(glassAccent)
            Circle().fill(glassAccent).frame(width: 6, height: 6).offset(x: 43, y: -28)
            Circle().fill(glassTeal).frame(width: 4, height: 4).offset(x: -24, y: 32)
        }
        .frame(width: 108, height: 108)
        .accessibilityHidden(true)
    }
}

private struct TotalTrendIndicator: View {
    let trend: TotalTrend

    private var color: Color {
        switch trend {
        case .up: return glassTeal
        case .down: return .red
        case .unchanged: return .secondary
        }
    }

    var body: some View {
        Text(trend.symbol)
            .font(.system(size: 24, weight: .semibold, design: .rounded))
            .foregroundStyle(color)
            .frame(width: 26)
            .fixedSize()
            .accessibilityElement(children: .ignore)
            .accessibilityLabel(trend.localizedDescription)
            .accessibilityHint(trend.help)
            .help(trend.localizedDescription + "\n" + trend.help)
    }
}

@MainActor
struct DashboardView: View {
    @EnvironmentObject private var store: AppStore
    @ViewState<AccountDraft?> private var editingAccount: AccountDraft? = nil
    var onClose: () -> Void = {}
    var onQuit: () -> Void = { NSApp.terminate(nil) }

    var body: some View {
        Group {
            if store.showingSettings {
                SettingsView(onClose: { store.showingSettings = false })
            } else if let id = store.accountDetailID,
                      let account = store.accounts.first(where: { $0.id == id }) {
                accountDetail(account)
            } else {
                overview
            }
        }
        .frame(minWidth: 540, minHeight: 500)
        .tint(glassAccent)
        .environment(\.locale, L10n.locale)
        .sheet(item: $editingAccount) { value in
            AccountEditor(initial: value).environmentObject(store)
        }
        .alert(L10n.text("Hinweis"), isPresented: Binding(get: { store.message != nil && !store.showingSettings }, set: { if !$0 { store.message = nil } })) {
            Button(L10n.text("OK")) { store.message = nil }
        } message: { Text(store.message ?? "") }
    }

    /// Platform details share this popover and leave other account rows alone.
    @ViewBuilder private func accountDetail(_ account: SocialAccount) -> some View {
        switch account.platform {
        case .github: GitHubRepositoryDetailView(account: account)
        default:
            if account.platform.supportsLatestPost { LatestPostDetailView(account: account) }
            else { overview }
        }
    }

    private var overview: some View {
        ZStack {
            GlassBackground()
            VStack(spacing: 20) {
                header
                if let issue = store.storageIssue { StorageNotice(text: issue) }
                ScrollView {
                    VStack(spacing: 22) {
                        totalCard
                        if store.accounts.isEmpty { emptyState }
                        else { accountsSection }
                    }.padding(.bottom, 2)
                }
                .scrollIndicators(.hidden)
                footer
            }
            .padding(.horizontal, 26)
            .padding(.bottom, 22)
            .padding(.top, 30)
            .disabled(store.loginFlow != nil)
            .accessibilityHidden(store.loginFlow != nil)

            if let flow = store.loginFlow, !store.showingSettings { LoginOverlay(flow: flow) }
        }
    }

    private var header: some View {
        HStack(spacing: 11) {
            BrandMark()
            VStack(alignment: .leading, spacing: 3) {
                Text("CloutDock").font(.system(size: 17, weight: .semibold))
                Text(L10n.text("Deine Accounts. Ein Blick.")).font(.system(size: 11)).foregroundStyle(.secondary)
            }
            Spacer()
            Button { store.showingSettings = true } label: {
                Image(systemName: "slider.horizontal.3").font(.system(size: 16)).frame(width: 34, height: 34)
            }
            .buttonStyle(.plain)
            .foregroundStyle(.secondary)
            .glassCard(radius: 11)
            .accessibilityLabel(L10n.text("Einstellungen öffnen"))
            .help(L10n.text("Accounts und Einstellungen (⌘,)"))
            .keyboardShortcut(",", modifiers: .command)
            Button(action: onClose) {
                Image(systemName: "chevron.up").font(.system(size: 13)).frame(width: 28, height: 34)
            }
            .buttonStyle(.plain).foregroundStyle(.secondary)
            .accessibilityLabel(L10n.text("Übersicht schließen"))
            .help(L10n.text("Übersicht schließen (⌘W)"))
        }
    }

    private var totalCard: some View {
        VStack(alignment: .leading, spacing: 10) {
            HStack {
                Text(L10n.text("FOLLOWER & ABONNENTEN"))
                    .font(.system(size: 10, weight: .semibold)).tracking(1.5).foregroundStyle(.secondary)
                Spacer()
                if store.isRefreshing {
                    ProgressView().controlSize(.mini).accessibilityLabel(L10n.text("Aktualisierung läuft"))
                } else if store.hasRecordedCounts && store.staleCount == 0 && store.measuredCount == store.enabledAccounts.count {
                    Label(L10n.text("Aktuell"), systemImage: "checkmark.circle.fill")
                        .font(.system(size: 10, weight: .medium)).foregroundStyle(glassTeal)
                }
            }
            HStack(spacing: 14) {
                HStack(alignment: .firstTextBaseline, spacing: 10) {
                    Text(store.totalText)
                        .font(.system(size: 64, weight: .medium, design: .rounded))
                        .monospacedDigit().minimumScaleFactor(0.42).lineLimit(1)
                        .accessibilityLabel(store.total == nil ? L10n.text("Noch keine Followerzahlen verfügbar") : L10n.text("Insgesamt %1$@ Follower und Abonnenten", store.totalText))
                        .textSelection(.enabled)
                    if !store.isRefreshing, let trend = store.totalTrend {
                        TotalTrendIndicator(trend: trend)
                    }
                }
                .frame(maxWidth: .infinity, alignment: .leading)
                AudienceOrbit()
            }
        }
        .padding(24)
        .frame(maxWidth: .infinity, alignment: .leading)
        .glassCard(radius: 23)
    }

    private var emptyState: some View {
        VStack(spacing: 12) {
            Image(systemName: "person.crop.circle.badge.plus")
                .font(.system(size: 29, weight: .light)).foregroundStyle(glassAccent)
                .accessibilityHidden(true)
            Text(L10n.text("Deine Übersicht beginnt hier.")).font(.system(size: 17, weight: .medium))
            Text(L10n.text("Wähle deine Plattform und gib deinen Benutzernamen ein.\nFetchary lädt die verfügbaren Zahlen für dich."))
                .font(.system(size: 12)).foregroundStyle(.secondary).multilineTextAlignment(.center).lineSpacing(3)
            Button(L10n.text("Account hinzufügen")) { store.showingSettings = true }
                .buttonStyle(.borderedProminent).controlSize(.large).padding(.top, 4)
                .disabled(store.storageIssue != nil)
        }.frame(maxWidth: .infinity).padding(.vertical, 24)
    }

    private var accountsSection: some View {
        VStack(alignment: .leading, spacing: 12) {
            HStack {
                Text(L10n.text("Deine Accounts")).font(.system(size: 13, weight: .semibold))
                Spacer()
                Text(L10n.text("%1$lld aktiv", Int64(store.enabledAccounts.count)))
                    .font(.system(size: 10)).foregroundStyle(.secondary)
            }.padding(.horizontal, 2)
            VStack(spacing: 0) {
                ForEach(Array(store.accounts.enumerated()), id: \.element.id) { index, account in
                    AccountRow(account: account, onEdit: { editingAccount = AccountDraft(account: account) })
                    if index < store.accounts.count - 1 { Divider().padding(.leading, 68) }
                }
            }.glassCard(radius: 18)
        }
    }

    private var footer: some View {
        HStack {
            VStack(alignment: .leading, spacing: 4) {
                if store.isRefreshing {
                    Text(L10n.text("Accounts werden aktualisiert …")).font(.system(size: 11))
                } else if let last = store.lastRefreshFinishedAt {
                    Text(L10n.text("Letzter Abruf %1$@", DisplayFormat.relative(last))).font(.system(size: 11))
                } else if store.accounts.contains(where: \.isStatic) {
                    Text(L10n.text("Feste Werte bleiben lokal gespeichert.")).font(.system(size: 11))
                } else {
                    Text(L10n.text("Bereit für deinen ersten Account")).font(.system(size: 11))
                }
                if let next = store.nextRefreshAt, store.enabledAccounts.contains(where: { !$0.isStatic }) {
                    Text(L10n.text("Nächster Abruf: %1$@", DisplayFormat.timestamp(next))).font(.system(size: 10)).foregroundStyle(.secondary)
                } else {
                    Text(L10n.text("Lokal auf deinem Mac · Powered by Fetchary")).font(.system(size: 10)).foregroundStyle(.secondary)
                }
            }.foregroundStyle(.secondary)
            Spacer(minLength: 16)
            Button { store.refreshVisibleContent() } label: {
                Label(store.isRefreshing ? L10n.text("Aktualisiert …") : L10n.text("Aktualisieren"), systemImage: "arrow.clockwise")
                    .font(.system(size: 11, weight: .medium))
                    .padding(.horizontal, 4).padding(.vertical, 3)
            }
            .buttonStyle(.bordered)
            .disabled(store.isBusy || store.enabledAccounts.allSatisfy(\.isStatic) || store.storageIssue != nil)
            .help(L10n.text("Jetzt aktualisieren (⌘R)"))
            .keyboardShortcut("r", modifiers: .command)
            Button(action: onQuit) {
                Image(systemName: "power").frame(width: 26, height: 28)
            }
            .buttonStyle(.plain).foregroundStyle(.secondary)
            .accessibilityLabel(L10n.text("CloutDock beenden"))
            .help(L10n.text("CloutDock beenden (⌘Q)"))
            .keyboardShortcut("q", modifiers: .command)
        }
    }
}

struct AccountRowAccessibility {
    let account: SocialAccount
    let detail: String
    let interval: TimeInterval
    var now: Date = DisplayClock.now

    var showsSignIn: Bool {
        !account.isStatic && account.platform != .github && account.enabled && account.lastStatus == .loginRequired
    }

    var label: String {
        var parts = [account.platform.name, account.displayName]
        if let sample = account.latest {
            let count = (sample.approximate != false ? "≈ " : "") + DisplayFormat.count(sample.count)
            parts.append("\(count) \(sample.metric.label)")
            if let change = account.preciseChange, !account.isStale(interval: interval, now: now) {
                parts.append(L10n.text("%1$@ seit vorheriger Messung", (change > 0 ? "+" : "") + DisplayFormat.count(change)))
            }
            parts.append(L10n.text("Letzter Abruf %1$@", DisplayFormat.timestamp(sample.date)))
            if account.isStale(interval: interval, now: now) { parts.append(L10n.text("Messwert veraltet")) }
        } else { parts.append(L10n.text("Noch keine Messung")) }
        if !detail.isEmpty { parts.append(detail) }
        if account.useSession { parts.append(L10n.text("Eigene lokale Fetchary-Sitzung")) }
        return parts.joined(separator: ", ")
    }
}

@MainActor
private struct AccountRow: View {
    @EnvironmentObject private var store: AppStore
    @Environment(\.colorSchemeContrast) private var contrast
    let account: SocialAccount
    var onEdit: () -> Void
    private var accessibility: AccountRowAccessibility {
        AccountRowAccessibility(account: account, detail: store.accountDetail(account), interval: store.refreshInterval)
    }
    var body: some View {
        VStack(alignment: .leading, spacing: 0) {
            Group {
                if account.platform == .github {
                    Button { store.openAccountDetail(account) } label: { rowContent }
                        .buttonStyle(.plain)
                        .accessibilityHint(L10n.text("Repositories anzeigen"))
                } else if account.platform.supportsLatestPost {
                    Button { store.openAccountDetail(account) } label: { rowContent }
                        .buttonStyle(.plain)
                        .focusable()
                        .onKeyPress(.return) { store.openAccountDetail(account); return .handled }
                        .onKeyPress(.space) { store.openAccountDetail(account); return .handled }
                        .accessibilityLabel(accessibility.label)
                        .accessibilityHint(L10n.text(account.platform == .youtube ? "Video anzeigen" : "Post anzeigen"))
                } else {
                    rowContent
                }
            }
            if accessibility.showsSignIn {
                Button(L10n.text("Anmelden …")) { store.beginLogin(account) }
                    .buttonStyle(.link).font(.system(size: 10)).disabled(store.isBusy)
                    .padding(.leading, 68).padding(.bottom, 14)
            }
        }
        .accessibilityElement(children: .contain)
        .contextMenu {
            if account.platform == .github {
                Button(L10n.text("Repositories anzeigen")) { store.openAccountDetail(account) }
                Button(L10n.text("Repositories entdecken …")) { store.beginRepositoryDiscovery(account) }
                    .disabled(store.isBusy || !store.canManageRepositories)
                Button(L10n.text("Jetzt aktualisieren")) { store.requestRefresh(account: account) }
                    .disabled(store.isBusy || !account.enabled || !store.canManageRepositories)
                Divider()
                Button(L10n.text("Profil auf GitHub öffnen")) { if let url = URL(string: account.url) { NSWorkspace.shared.open(url) } }
                Button(L10n.text("Account bearbeiten"), action: onEdit).disabled(store.isBusy || store.storageIssue != nil)
            } else {
                if account.platform.supportsLatestPost {
                    Button(L10n.text(account.platform == .youtube ? "Video anzeigen" : "Post anzeigen")) { store.openAccountDetail(account) }
                }
                if !account.isStatic, let url = URL(string: account.url) {
                    Button(L10n.text("Profil öffnen")) { NSWorkspace.shared.open(url) }
                }
                Button(L10n.text("Einstellungen …")) { store.showingSettings = true }
            }
        }
    }

    private var rowContent: some View {
        HStack(spacing: 13) {
            PlatformMark(platform: account.platform)
            VStack(alignment: .leading, spacing: 4) {
                HStack(spacing: 6) {
                    Text(account.isStatic ? account.displayName : account.platform.name).font(.system(size: 12, weight: .semibold))
                    if account.useSession { Image(systemName: "lock.fill").font(.system(size: 8)).foregroundStyle(.secondary).help(L10n.text("Eigene lokale Fetchary-Sitzung")).accessibilityLabel(L10n.text("Eigene lokale Fetchary-Sitzung")) }
                }
                Text(account.isStatic ? account.platform.name : account.displayName).font(.system(size: 11)).foregroundStyle(.secondary).lineLimit(1)
                if account.platform == .github, store.repositoryCount(for: account.id) > 0 {
                    Text(L10n.text("%1$lld Repositories getrackt", Int64(store.repositoryCount(for: account.id))))
                        .font(.system(size: 9)).foregroundStyle(.secondary).lineLimit(1)
                }
            }
            Spacer(minLength: 12)
            VStack(alignment: .trailing, spacing: 5) {
                if let sample = account.latest {
                    Text((sample.approximate != false ? "≈ " : "") + DisplayFormat.count(sample.count))
                        .font(.system(size: 20, weight: .medium, design: .rounded)).monospacedDigit()
                        .minimumScaleFactor(0.65).lineLimit(1)
                    .help(account.isStatic ? L10n.text("Manuell hinterlegter fester Wert.") : L10n.text("%1$@ · Stand %2$@\n%3$@", sample.metric.label, DisplayFormat.timestamp(sample.date), precisionText(sample)))
                    if let change = account.preciseChange, !account.isStale(interval: store.refreshInterval) {
                        Text(L10n.text("%1$@ seit vorheriger Messung", (change > 0 ? "+" : "") + DisplayFormat.count(change)))
                            .font(.system(size: 9, weight: .medium)).monospacedDigit()
                            .foregroundStyle(change > 0 ? glassTeal : .secondary)
                            .help(L10n.text("Veränderung seit der vorherigen erfolgreichen Messung. Nur bei genau gemeldeten Werten."))
                    }
                } else {
                    Text("—").font(.system(size: 20, weight: .medium)).foregroundStyle(.secondary)
                }
                HStack(spacing: 4) {
                    if account.isStale(interval: store.refreshInterval) {
                        Image(systemName: "clock.badge.exclamationmark").foregroundStyle(.orange)
                            .accessibilityLabel(L10n.text("Messwert veraltet"))
                    }
                    Text(store.accountDetail(account)).lineLimit(2).multilineTextAlignment(.trailing)
                }
                .font(.system(size: 9)).foregroundStyle(.secondary)
                .help(detailHelp)
            }
        }
        .padding(.horizontal, 16).padding(.vertical, 14)
        .opacity(account.enabled || contrast == .increased ? 1 : 0.72)
        .contentShape(Rectangle())
        .overlay(alignment: .trailing) {
            if account.platform.supportsAccountDetail {
                Image(systemName: "chevron.right").font(.system(size: 8, weight: .semibold))
                    .foregroundStyle(.secondary).frame(width: 8).padding(.trailing, 4).accessibilityHidden(true)
            }
        }
    }
    private func precisionText(_ sample: AudienceSample) -> String {
        if sample.approximate == true { return L10n.text("Die Plattform zeigt einen gerundeten Wert.") }
        if sample.approximate == false { return L10n.text("Genau wie von der Plattform gemeldet.") }
        return L10n.text("Die Genauigkeit des gemeldeten Wertes ist unbekannt.")
    }
    private var detailHelp: String {
        if account.isStatic { return L10n.text("Manuell hinterlegter fester Wert.") }
        var text = account.lastStatus?.label ?? L10n.text("Noch keine Messung")
        if let attempt = account.lastAttemptAt { text += "\n" + L10n.text("Letzter Versuch: %1$@", DisplayFormat.timestamp(attempt)) }
        if let reason = account.reasonDescription, !reason.isEmpty { text += "\n\(reason)" }
        return text
    }
}

@MainActor
struct StorageNotice: View {
    @EnvironmentObject private var store: AppStore
    let text: String
    var body: some View {
        VStack(alignment: .leading, spacing: 6) {
            Label(text, systemImage: "exclamationmark.triangle")
                .font(.system(size: 11)).foregroundStyle(.orange)
                .textSelection(.enabled)
            Button(L10n.text("Datenordner öffnen")) { store.openDataFolder() }.buttonStyle(.link).font(.system(size: 10))
        }.padding(12).frame(maxWidth: .infinity, alignment: .leading).glassCard(radius: 12)
    }
}

@MainActor
struct SettingsView: View {
    @EnvironmentObject private var store: AppStore
    var onClose: () -> Void
    @ViewState<AccountDraft?> private var draft: AccountDraft? = nil
    @ViewState<SocialAccount?> private var removingAccount: SocialAccount? = nil

    private var appVersion: String {
        Bundle.main.object(forInfoDictionaryKey: "CFBundleShortVersionString") as? String ?? "—"
    }

    var body: some View {
        ZStack {
            GlassBackground()
            VStack(alignment: .leading, spacing: 20) {
                HStack {
                    VStack(alignment: .leading, spacing: 5) {
                        Text(L10n.text("Einstellungen")).font(.system(size: 23, weight: .semibold))
                        Text(L10n.text("Deine Accounts, in deinem Rhythmus.")).font(.system(size: 12)).foregroundStyle(.secondary)
                    }
                    Spacer()
                    Button(L10n.text("Fertig"), action: onClose).keyboardShortcut(.defaultAction).disabled(store.loginFlow != nil)
                }
                if let issue = store.storageIssue { StorageNotice(text: issue) }
                ScrollView {
                    VStack(alignment: .leading, spacing: 22) {
                        languageSection
                        accountsSection
                        automationSection
                        storageSection
                    }.padding(.bottom, 1)
                }.scrollIndicators(.hidden)
                Text(L10n.text("CloutDock · Version %1$@", appVersion))
                    .font(.system(size: 10)).foregroundStyle(.secondary)
                    .textSelection(.enabled)
            }.padding(26)
                .disabled(store.loginFlow != nil)
                .accessibilityHidden(store.loginFlow != nil)
            if let flow = store.loginFlow { LoginOverlay(flow: flow) }
        }
        .frame(maxWidth: .infinity, maxHeight: .infinity)
        .tint(glassAccent)
        .environment(\.locale, L10n.locale)
        .sheet(item: $draft) { value in
            AccountEditor(initial: value).environmentObject(store)
        }
        .confirmationDialog(L10n.text("Account entfernen?"), isPresented: Binding(get: { removingAccount != nil }, set: { if !$0 { removingAccount = nil } }), titleVisibility: .visible) {
            Button(L10n.text("Account und lokale Messwerte entfernen"), role: .destructive) {
                if let account = removingAccount { store.remove(account) }
                removingAccount = nil
            }
            Button(L10n.text("Abbrechen"), role: .cancel) { removingAccount = nil }
        } message: {
            Text(removingAccount?.isStatic == true
                 ? L10n.text("Der statische Eintrag und seine gespeicherten Werte werden von diesem Mac entfernt.")
                 : L10n.text("Die gespeicherten Messwerte und eine vorhandene Anmeldung dieses Accounts werden von diesem Mac entfernt."))
        }
        .alert(L10n.text("Hinweis"), isPresented: Binding(get: { store.message != nil }, set: { if !$0 { store.message = nil } })) {
            Button(L10n.text("OK")) { store.message = nil }
        } message: { Text(store.message ?? "") }
    }

    private var accountsSection: some View {
        VStack(alignment: .leading, spacing: 12) {
            HStack {
                Text(L10n.text("ACCOUNTS")).font(.system(size: 10, weight: .semibold)).tracking(1.3).foregroundStyle(.secondary)
                Spacer()
                Button { draft = AccountDraft() } label: { Label(L10n.text("Hinzufügen"), systemImage: "plus") }
                    .controlSize(.small).disabled(store.isBusy || store.accounts.count >= 20 || store.storageIssue != nil)
            }
            if store.accounts.isEmpty {
                VStack(alignment: .leading, spacing: 6) {
                    Text(L10n.text("Noch keine Accounts")).font(.system(size: 13, weight: .medium))
                    Text(L10n.text("Wähle eine Plattform und gib deinen Benutzer- oder Kanalnamen ein. Du kannst mehrere Accounts derselben Plattform hinzufügen."))
                        .font(.system(size: 11)).foregroundStyle(.secondary).lineSpacing(3)
                }.padding(18).frame(maxWidth: .infinity, alignment: .leading).glassCard(radius: 14)
            } else {
                VStack(spacing: 0) {
                    ForEach(Array(store.accounts.enumerated()), id: \.element.id) { index, account in
                        VStack(alignment: .leading, spacing: 10) {
                            HStack(spacing: 10) {
                                PlatformMark(platform: account.platform, size: 32)
                                VStack(alignment: .leading, spacing: 3) {
                                    Text(account.platform.name + " · " + account.displayName)
                                        .font(.system(size: 12, weight: .medium)).lineLimit(1)
                                    Text(account.isStatic
                                         ? L10n.text("Fester Wert: %1$@", account.latest.map { DisplayFormat.count($0.count) } ?? "—")
                                         : account.url)
                                        .font(.system(size: 10)).monospacedDigit().foregroundStyle(.secondary).lineLimit(1)
                                }
                                Spacer(minLength: 8)
                                Toggle(L10n.text("Account aktiv"), isOn: Binding(
                                    get: { store.accounts.first(where: { $0.id == account.id })?.enabled ?? false },
                                    set: { store.setEnabled(account.id, $0) }
                                )).labelsHidden().toggleStyle(.switch).controlSize(.small)
                                    .accessibilityLabel(L10n.text("%1$@ aktiv", account.displayName))
                            }
                            HStack(spacing: 13) {
                                Button(L10n.text("Bearbeiten")) { draft = AccountDraft(account: account) }
                                if !account.isStatic, account.useSession {
                                    Label(L10n.text("Angemeldet"), systemImage: "lock.fill").foregroundStyle(glassTeal)
                                    Button(L10n.text("Abmelden")) { store.forgetSession(account) }
                                } else if !account.isStatic {
                                    Button(L10n.text("Anmelden …")) { store.beginLogin(account) }
                                }
                                Spacer()
                                Button(role: .destructive) { removingAccount = account } label: {
                                    Image(systemName: "trash").accessibilityLabel(L10n.text("%1$@ entfernen", account.displayName))
                                }
                            }.buttonStyle(.link).font(.system(size: 10))
                        }.padding(14).disabled(store.isBusy || store.storageIssue != nil)
                        if index < store.accounts.count - 1 { Divider().padding(.horizontal, 14) }
                    }
                }.glassCard(radius: 14)
            }
            Text(L10n.text("Eine Anmeldung ist nur nötig, wenn die Plattform ihre Zahl nicht öffentlich zeigt. Sie wird in einem separaten Browserfenster durchgeführt."))
                .font(.system(size: 10)).foregroundStyle(.secondary).lineSpacing(2)
        }
    }

    private var languageSection: some View {
        HStack {
            Label(L10n.text("Sprache"), systemImage: "globe")
                .font(.system(size: 12, weight: .medium))
            Spacer()
            Picker(L10n.text("Sprache"), selection: Binding(
                get: { store.language }, set: { store.setLanguage($0) }
            )) {
                ForEach(AppLanguage.allCases) { language in
                    Text(language.displayName).tag(language)
                }
            }.labelsHidden().frame(width: 165)
        }.padding(17).glassCard(radius: 14)
            .disabled(store.storageIssue != nil)
    }

    private var automationSection: some View {
        VStack(alignment: .leading, spacing: 12) {
            Text(L10n.text("AKTUALISIERUNG")).font(.system(size: 10, weight: .semibold)).tracking(1.3).foregroundStyle(.secondary)
            VStack(spacing: 16) {
                HStack {
                    VStack(alignment: .leading, spacing: 4) {
                        Text(L10n.text("Automatisch aktualisieren")).font(.system(size: 12, weight: .medium))
                        Text(L10n.text("Solange CloutDock läuft.")).font(.system(size: 10)).foregroundStyle(.secondary)
                    }
                    Spacer()
                    Picker(L10n.text("Aktualisierungsintervall"), selection: Binding(get: { store.refreshInterval }, set: { store.setInterval($0) })) {
                        ForEach(AppStore.intervals.indices, id: \.self) { index in
                            Text(AppStore.intervals[index].label).tag(AppStore.intervals[index].seconds)
                        }
                    }.labelsHidden().frame(width: 165)
                }
            }.padding(17).glassCard(radius: 14)
            .disabled(store.storageIssue != nil)
        }
    }

    private var storageSection: some View {
        VStack(alignment: .leading, spacing: 8) {
            Label(L10n.text("Auf deinem Mac gespeichert"), systemImage: "internaldrive")
                .font(.system(size: 11, weight: .medium))
            Text(L10n.text("Accounts, Einstellungen und gespeicherte Werte bleiben lokal. Bei einer Anmeldung speichert Fetchary Sitzungscookies in einem geschützten lokalen Ordner. Diese Dateien sind nicht verschlüsselt."))
                .font(.system(size: 10)).foregroundStyle(.secondary).lineSpacing(3)
            Button(L10n.text("Datenordner öffnen")) { store.openDataFolder() }.buttonStyle(.link).font(.system(size: 10))
        }.padding(.horizontal, 2)
    }
}

@MainActor
struct AccountEditor: View {
    @EnvironmentObject private var store: AppStore
    @Environment(\.dismiss) private var dismiss
    @ViewState<AccountDraft> private var draft: AccountDraft
    @ViewState<String?> private var validation: String? = nil
    @ViewState<Bool> private var saving = false
    @FocusState private var nameFocused: Bool

    init(initial: AccountDraft) { _draft = ViewState(initialValue: initial) }

    var body: some View {
        VStack(alignment: .leading, spacing: 20) {
            Text(draft.editingID == nil ? L10n.text("Account hinzufügen") : L10n.text("Account bearbeiten"))
                .font(.system(size: 21, weight: .semibold))
            VStack(alignment: .leading, spacing: 8) {
                Text(L10n.text("Plattform")).font(.system(size: 12, weight: .medium))
                Picker(L10n.text("Plattform"), selection: $draft.platform) {
                    ForEach(SocialPlatform.allCases) { platform in Text(platform.name).tag(platform) }
                }.labelsHidden()
                    .onChange(of: draft.platform) { _, platform in
                        draft.profileKind = platform.defaultProfileKind
                        validation = nil
                    }
            }
            if draft.platform == .manual {
                VStack(alignment: .leading, spacing: 8) {
                    Text(L10n.text("Name")).font(.system(size: 12, weight: .medium))
                    TextField(L10n.text("Zum Beispiel: Newsletter"), text: $draft.label)
                        .textFieldStyle(.roundedBorder)
                        .focused($nameFocused)
                        .accessibilityLabel(L10n.text("Name"))
                        .onChange(of: draft.label) { _, _ in validation = nil }
                }
                VStack(alignment: .leading, spacing: 8) {
                    Text(L10n.text("Fester Wert")).font(.system(size: 12, weight: .medium))
                    TextField(L10n.text("Zum Beispiel: 1250"), text: $draft.staticCount)
                        .textFieldStyle(.roundedBorder).monospacedDigit()
                        .disableAutocorrection(true)
                        .accessibilityLabel(L10n.text("Fester Wert"))
                        .onChange(of: draft.staticCount) { _, _ in validation = nil }
                    Text(L10n.text("Dieser Wert bleibt unverändert und wird nicht automatisch abgerufen."))
                        .font(.system(size: 10)).foregroundStyle(.secondary)
                        .fixedSize(horizontal: false, vertical: true)
                }
            } else {
                profileFields
            }
            if draft.editingID != nil && draft.platform != .manual {
                Text(L10n.text("Wenn du den Account wechselst, beginnt eine neue Messreihe. Eine vorhandene Anmeldung des alten Accounts wird entfernt."))
                    .font(.system(size: 10)).foregroundStyle(.secondary)
            }
            if let validation { Text(validation).font(.system(size: 11)).foregroundStyle(.red).fixedSize(horizontal: false, vertical: true).textSelection(.enabled) }
            HStack {
                Spacer()
                Button(L10n.text("Abbrechen")) { dismiss() }.keyboardShortcut(.cancelAction).disabled(saving)
                Button(saving ? L10n.text("Speichert …") : L10n.text("Speichern")) {
                    saving = true
                    Task {
                        do { try await store.save(draft); dismiss() }
                        catch { validation = error.localizedDescription }
                        saving = false
                    }
                }
                .keyboardShortcut(.defaultAction).buttonStyle(.borderedProminent)
                .disabled(saving || (draft.platform == .manual
                    ? draft.label.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty || draft.staticCount.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty
                    : draft.profileName.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty))
            }
        }
        .padding(28).frame(width: 470).tint(glassAccent)
        .background(Color(nsColor: .windowBackgroundColor))
        .environment(\.locale, L10n.locale)
        .onAppear { nameFocused = true }
    }

    private var profileFields: some View {
        VStack(alignment: .leading, spacing: 20) {
            if draft.platform.profileKinds.count > 1 {
                VStack(alignment: .leading, spacing: 8) {
                    Text(L10n.text("Profiltyp")).font(.system(size: 12, weight: .medium))
                    Picker(L10n.text("Profiltyp"), selection: $draft.profileKind) {
                        ForEach(draft.platform.profileKinds) { kind in
                            Text(kind.displayName).tag(kind)
                        }
                    }.labelsHidden()
                        .onChange(of: draft.profileKind) { _, _ in validation = nil }
                }
            }
            VStack(alignment: .leading, spacing: 8) {
                Text(profileNameLabel).font(.system(size: 12, weight: .medium))
                TextField(draft.platform.exampleProfileName(for: draft.profileKind), text: $draft.profileName)
                    .textFieldStyle(.roundedBorder)
                    .disableAutocorrection(true)
                    .focused($nameFocused)
                    .accessibilityLabel(profileNameLabel)
                    .onChange(of: draft.profileName) { _, _ in validation = nil }
            }
            VStack(alignment: .leading, spacing: 8) {
                Text(L10n.text("Bezeichnung (optional)")).font(.system(size: 12, weight: .medium))
                TextField(L10n.text("Zum Beispiel: Mein persönlicher Account"), text: $draft.label).textFieldStyle(.roundedBorder)
                    .accessibilityLabel(L10n.text("Bezeichnung, optional"))
            }
        }
    }

    private var profileNameLabel: String {
        draft.platform == .youtube && draft.profileKind == .channel ? L10n.text("Kanal-ID") : L10n.text("Benutzer- oder Kanalname")
    }
}

@MainActor
private struct LoginOverlay: View {
    @EnvironmentObject private var store: AppStore
    let flow: LoginFlow
    var body: some View {
        ZStack {
            Color.black.opacity(0.38).ignoresSafeArea()
            VStack(spacing: 17) {
                Image(systemName: "person.crop.circle.badge.checkmark")
                    .font(.system(size: 32, weight: .light)).foregroundStyle(glassAccent)
                    .accessibilityHidden(true)
                Text(L10n.text("Anmelden: %1$@", flow.accountName)).font(.system(size: 18, weight: .semibold))
                if !flow.ready {
                    ProgressView().controlSize(.small)
                        .accessibilityLabel(L10n.text("Das Browserfenster wird geöffnet …"))
                    Text(L10n.text("Das Browserfenster wird geöffnet …")).font(.system(size: 12)).foregroundStyle(.secondary)
                } else if flow.confirmed {
                    ProgressView().controlSize(.small)
                        .accessibilityLabel(L10n.text("Sitzung wird lokal gespeichert …"))
                    Text(L10n.text("Sitzung wird lokal gespeichert …")).font(.system(size: 12)).foregroundStyle(.secondary)
                } else {
                    Text(L10n.text("Melde dich im geöffneten Browser an. Bestätige erst hier, wenn dein Profil dort sichtbar ist."))
                        .font(.system(size: 12)).foregroundStyle(.secondary).multilineTextAlignment(.center).lineSpacing(3)
                    Text(L10n.text("Das Speichern einer Sitzung garantiert nicht, dass die Plattform ihre Followerzahl freigibt."))
                        .font(.system(size: 10)).foregroundStyle(.secondary).multilineTextAlignment(.center)
                }
                HStack(spacing: 12) {
                    Button(L10n.text("Abbrechen")) { store.cancelLogin() }.keyboardShortcut(.cancelAction)
                    Button(L10n.text("Anmeldung abgeschlossen")) { store.confirmLogin() }
                        .buttonStyle(.borderedProminent).disabled(!flow.ready || flow.confirmed)
                        .keyboardShortcut(.defaultAction)
                }.padding(.top, 4)
            }
            .padding(30).frame(width: 430)
            .background(Color(nsColor: .windowBackgroundColor), in: RoundedRectangle(cornerRadius: 22))
            .overlay(RoundedRectangle(cornerRadius: 22).strokeBorder(glassAccent.opacity(0.20)))
            .shadow(color: .black.opacity(0.2), radius: 24, y: 12)
        }
    }
}
