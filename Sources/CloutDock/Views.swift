import AppKit
import SwiftUI

// Select the macOS 14 property wrapper explicitly. Newer SDKs also export a
// State macro whose plugin is unavailable in the standalone Command Line Tools.
private typealias ViewState<Value> = SwiftUI.State<Value>

private let glassAccent = Color(nsColor: NSColor(name: nil) { appearance in
    appearance.bestMatch(from: [.darkAqua, .aqua]) == .darkAqua
        ? NSColor(red: 0.76, green: 0.68, blue: 0.98, alpha: 1)
        : NSColor(red: 0.41, green: 0.27, blue: 0.70, alpha: 1)
})
private let glassTeal = Color(nsColor: NSColor(name: nil) { appearance in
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
    fileprivate func glassCard(radius: CGFloat = 20) -> some View { modifier(GlassCard(radius: radius)) }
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

private struct PlatformMark: View {
    let platform: SocialPlatform
    var size: CGFloat = 40
    var color: Color {
        switch platform {
        case .instagram: return Color(red: 0.83, green: 0.40, blue: 0.65)
        case .tiktok: return glassTeal
        case .linkedin: return Color(red: 0.32, green: 0.61, blue: 0.87)
        case .youtube: return Color(red: 0.87, green: 0.39, blue: 0.42)
        case .x: return .secondary
        case .threads: return Color(red: 0.74, green: 0.67, blue: 0.82)
        case .twitch: return glassAccent
        case .github: return Color(red: 0.64, green: 0.68, blue: 0.77)
        case .telegram: return Color(red: 0.34, green: 0.69, blue: 0.84)
        }
    }
    var body: some View {
        Text(platform.initials)
            .font(.system(size: size * 0.40, weight: .bold, design: .rounded))
            .foregroundStyle(color)
            .frame(width: size, height: size)
            .background(color.opacity(0.12), in: RoundedRectangle(cornerRadius: size * 0.29))
            .overlay(RoundedRectangle(cornerRadius: size * 0.29).strokeBorder(color.opacity(0.12)))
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

@MainActor
struct DashboardView: View {
    @EnvironmentObject private var store: AppStore

    var body: some View {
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
        .frame(minWidth: 540, minHeight: 500)
        .tint(glassAccent)
        .sheet(isPresented: $store.showingSettings) { SettingsView().environmentObject(store) }
        .alert("Hinweis", isPresented: Binding(get: { store.message != nil && !store.showingSettings }, set: { if !$0 { store.message = nil } })) {
            Button("OK") { store.message = nil }
        } message: { Text(store.message ?? "") }
    }

    private var header: some View {
        HStack(spacing: 11) {
            BrandMark()
            VStack(alignment: .leading, spacing: 3) {
                Text("CloutDock").font(.system(size: 17, weight: .semibold))
                Text("Deine Accounts. Ein Blick.").font(.system(size: 11)).foregroundStyle(.secondary)
            }
            Spacer()
            Button { store.showingSettings = true } label: {
                Image(systemName: "slider.horizontal.3").font(.system(size: 16)).frame(width: 34, height: 34)
            }
            .buttonStyle(.plain)
            .foregroundStyle(.secondary)
            .glassCard(radius: 11)
            .accessibilityLabel("Einstellungen öffnen")
            .help("Accounts und Einstellungen (⌘,)")
        }
    }

    private var totalCard: some View {
        VStack(alignment: .leading, spacing: 10) {
            HStack {
                Text("FOLLOWER & ABONNENTEN")
                    .font(.system(size: 10, weight: .semibold)).tracking(1.5).foregroundStyle(.secondary)
                Spacer()
                if store.isRefreshing {
                    ProgressView().controlSize(.mini).accessibilityLabel("Aktualisierung läuft")
                } else if store.hasRecordedCounts && store.staleCount == 0 && store.measuredCount == store.enabledAccounts.count {
                    Label("Aktuell", systemImage: "checkmark.circle.fill")
                        .font(.system(size: 10, weight: .medium)).foregroundStyle(glassTeal)
                }
            }
            HStack(spacing: 14) {
                Text(store.totalText)
                    .font(.system(size: 64, weight: .medium, design: .rounded))
                    .monospacedDigit().minimumScaleFactor(0.42).lineLimit(1)
                    .accessibilityLabel(store.total == nil ? "Noch keine Followerzahlen verfügbar" : "Insgesamt \(store.totalText) Follower und Abonnenten")
                    .textSelection(.enabled)
                    .frame(maxWidth: .infinity, alignment: .leading)
                AudienceOrbit()
            }
            Text("Summe über Accounts · keine eindeutigen Personen")
                .font(.system(size: 11)).foregroundStyle(.secondary)
            if !store.enabledAccounts.isEmpty {
                HStack(spacing: 6) {
                    Circle().fill(store.measuredCount > 0 ? glassTeal : Color.secondary).frame(width: 5, height: 5)
                    Text("\(store.measuredCount) von \(store.enabledAccounts.count) Accounts mit Messwert")
                    if store.staleCount > 0 { Text("· \(store.staleCount) veraltet").foregroundStyle(.orange) }
                }.font(.system(size: 10)).foregroundStyle(.secondary).padding(.top, 5)
            }
            if store.totalHasUncertainPrecision {
                Text("≈ Enthält gerundete Werte oder Werte mit unbekannter Genauigkeit.")
                    .font(.system(size: 10)).foregroundStyle(.secondary)
            }
            if store.measuredCount < store.enabledAccounts.count {
                Text("Unvollständige Summe: Für mindestens einen aktiven Account fehlt eine Messung.")
                    .font(.system(size: 10)).foregroundStyle(.secondary)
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
            Text("Deine Übersicht beginnt hier.").font(.system(size: 17, weight: .medium))
            Text("Füge deine Profil-URLs in den Einstellungen hinzu.\nFetchary lädt die verfügbaren Zahlen für dich.")
                .font(.system(size: 12)).foregroundStyle(.secondary).multilineTextAlignment(.center).lineSpacing(3)
            Button("Account hinzufügen") { store.showingSettings = true }
                .buttonStyle(.borderedProminent).controlSize(.large).padding(.top, 4)
                .disabled(store.storageIssue != nil)
        }.frame(maxWidth: .infinity).padding(.vertical, 24)
    }

    private var accountsSection: some View {
        VStack(alignment: .leading, spacing: 12) {
            HStack {
                Text("Deine Accounts").font(.system(size: 13, weight: .semibold))
                Spacer()
                Text("\(store.enabledAccounts.count) aktiv")
                    .font(.system(size: 10)).foregroundStyle(.secondary)
            }.padding(.horizontal, 2)
            VStack(spacing: 0) {
                ForEach(Array(store.accounts.enumerated()), id: \.element.id) { index, account in
                    AccountRow(account: account)
                    if index < store.accounts.count - 1 { Divider().padding(.leading, 68) }
                }
            }.glassCard(radius: 18)
        }
    }

    private var footer: some View {
        HStack {
            VStack(alignment: .leading, spacing: 4) {
                if store.isRefreshing {
                    Text("Accounts werden aktualisiert …").font(.system(size: 11))
                } else if let last = store.lastRefreshFinishedAt {
                    Text("Letzter Abruf \(DisplayFormat.relative(last))").font(.system(size: 11))
                } else {
                    Text("Bereit für deinen ersten Account").font(.system(size: 11))
                }
                if let next = store.nextRefreshAt, !store.enabledAccounts.isEmpty {
                    Text("Nächster Abruf: \(DisplayFormat.timestamp(next))").font(.system(size: 10)).foregroundStyle(.secondary)
                } else {
                    Text("Lokal auf deinem Mac · Powered by Fetchary").font(.system(size: 10)).foregroundStyle(.secondary)
                }
            }.foregroundStyle(.secondary)
            Spacer(minLength: 16)
            Button { store.requestRefresh() } label: {
                Label(store.isRefreshing ? "Aktualisiert …" : "Aktualisieren", systemImage: "arrow.clockwise")
                    .font(.system(size: 11, weight: .medium))
                    .padding(.horizontal, 4).padding(.vertical, 3)
            }
            .buttonStyle(.bordered)
            .disabled(store.isBusy || store.enabledAccounts.isEmpty || store.storageIssue != nil)
            .help("Jetzt aktualisieren (⌘R)")
        }
    }
}

@MainActor
private struct AccountRow: View {
    @EnvironmentObject private var store: AppStore
    @Environment(\.colorSchemeContrast) private var contrast
    let account: SocialAccount
    var body: some View {
        HStack(spacing: 13) {
            PlatformMark(platform: account.platform)
            VStack(alignment: .leading, spacing: 4) {
                HStack(spacing: 6) {
                    Text(account.platform.name).font(.system(size: 12, weight: .semibold))
                    if account.useSession { Image(systemName: "lock.fill").font(.system(size: 8)).foregroundStyle(.secondary).help("Eigene lokale Fetchary-Sitzung") }
                }
                Text(account.displayName).font(.system(size: 11)).foregroundStyle(.secondary).lineLimit(1)
                if account.lastStatus == .loginRequired && account.enabled {
                    Button("Anmelden …") { store.beginLogin(account) }
                        .buttonStyle(.link).font(.system(size: 10)).disabled(store.isBusy)
                }
            }
            Spacer(minLength: 12)
            VStack(alignment: .trailing, spacing: 5) {
                if let sample = account.latest {
                    Text((sample.approximate != false ? "≈ " : "") + DisplayFormat.count(sample.count))
                        .font(.system(size: 20, weight: .medium, design: .rounded)).monospacedDigit()
                        .minimumScaleFactor(0.65).lineLimit(1)
                    .help("\(sample.metric.label) · Stand \(DisplayFormat.timestamp(sample.date))\n" + precisionText(sample))
                    Text(sample.metric.label).font(.system(size: 9)).foregroundStyle(.secondary)
                    if let change = account.preciseChange, !account.isStale(interval: store.refreshInterval) {
                        Text((change > 0 ? "+" : "") + DisplayFormat.count(change) + " seit vorheriger Messung")
                            .font(.system(size: 9, weight: .medium)).monospacedDigit()
                            .foregroundStyle(change > 0 ? glassTeal : .secondary)
                            .help("Veränderung seit der vorherigen erfolgreichen Messung. Nur bei genau gemeldeten Werten.")
                    }
                    Text("Stand \(DisplayFormat.timestamp(sample.date))")
                        .font(.system(size: 9)).foregroundStyle(.secondary)
                } else {
                    Text("—").font(.system(size: 20, weight: .medium)).foregroundStyle(.secondary)
                }
                HStack(spacing: 4) {
                    if account.isStale(interval: store.refreshInterval) {
                        Image(systemName: "clock.badge.exclamationmark").foregroundStyle(.orange)
                    }
                    Text(store.accountDetail(account)).lineLimit(2).multilineTextAlignment(.trailing)
                }
                .font(.system(size: 9)).foregroundStyle(.secondary)
                .help(detailHelp)
            }
        }
        .padding(.horizontal, 16).padding(.vertical, 14)
        .opacity(account.enabled || contrast == .increased ? 1 : 0.72)
        .contextMenu {
            if let url = URL(string: account.url) {
                Button("Profil öffnen") { NSWorkspace.shared.open(url) }
            }
            Button("Einstellungen …") { store.showingSettings = true }
        }
    }
    private func precisionText(_ sample: AudienceSample) -> String {
        if sample.approximate == true { return "Die Plattform zeigt einen gerundeten Wert." }
        if sample.approximate == false { return "Genau wie von der Plattform gemeldet." }
        return "Die Genauigkeit des gemeldeten Wertes ist unbekannt."
    }
    private var detailHelp: String {
        var text = account.lastStatus?.label ?? "Noch keine Messung"
        if let attempt = account.lastAttemptAt { text += "\nLetzter Versuch: \(DisplayFormat.timestamp(attempt))" }
        if let reason = account.reasonDescription, !reason.isEmpty { text += "\n\(reason)" }
        return text
    }
}

@MainActor
private struct StorageNotice: View {
    @EnvironmentObject private var store: AppStore
    let text: String
    var body: some View {
        VStack(alignment: .leading, spacing: 6) {
            Label(text, systemImage: "exclamationmark.triangle")
                .font(.system(size: 11)).foregroundStyle(.orange)
                .textSelection(.enabled)
            Button("Datenordner öffnen") { store.openDataFolder() }.buttonStyle(.link).font(.system(size: 10))
        }.padding(12).frame(maxWidth: .infinity, alignment: .leading).glassCard(radius: 12)
    }
}

@MainActor
struct SettingsView: View {
    @EnvironmentObject private var store: AppStore
    @Environment(\.dismiss) private var dismiss
    @ViewState<AccountDraft?> private var draft: AccountDraft? = nil
    @ViewState<SocialAccount?> private var removingAccount: SocialAccount? = nil

    var body: some View {
        ZStack {
            GlassBackground()
            VStack(alignment: .leading, spacing: 20) {
                HStack {
                    VStack(alignment: .leading, spacing: 5) {
                        Text("Einstellungen").font(.system(size: 23, weight: .semibold))
                        Text("Deine Accounts, in deinem Rhythmus.").font(.system(size: 12)).foregroundStyle(.secondary)
                    }
                    Spacer()
                    Button("Fertig") { dismiss() }.keyboardShortcut(.defaultAction).disabled(store.loginFlow != nil)
                }
                if let issue = store.storageIssue { StorageNotice(text: issue) }
                ScrollView {
                    VStack(alignment: .leading, spacing: 22) {
                        accountsSection
                        automationSection
                        storageSection
                    }.padding(.bottom, 1)
                }.scrollIndicators(.hidden)
            }.padding(26)
                .disabled(store.loginFlow != nil)
                .accessibilityHidden(store.loginFlow != nil)
            if let flow = store.loginFlow { LoginOverlay(flow: flow) }
        }
        .frame(width: 610, height: 650)
        .tint(glassAccent)
        .sheet(item: $draft) { value in
            AccountEditor(initial: value).environmentObject(store)
        }
        .confirmationDialog("Account entfernen?", isPresented: Binding(get: { removingAccount != nil }, set: { if !$0 { removingAccount = nil } }), titleVisibility: .visible) {
            Button("Account und lokale Messwerte entfernen", role: .destructive) {
                if let account = removingAccount { store.remove(account) }
                removingAccount = nil
            }
            Button("Abbrechen", role: .cancel) { removingAccount = nil }
        } message: {
            Text("Die gespeicherten Messwerte und eine vorhandene Anmeldung dieses Accounts werden von diesem Mac entfernt.")
        }
        .alert("Hinweis", isPresented: Binding(get: { store.message != nil }, set: { if !$0 { store.message = nil } })) {
            Button("OK") { store.message = nil }
        } message: { Text(store.message ?? "") }
    }

    private var accountsSection: some View {
        VStack(alignment: .leading, spacing: 12) {
            HStack {
                Text("ACCOUNTS").font(.system(size: 10, weight: .semibold)).tracking(1.3).foregroundStyle(.secondary)
                Spacer()
                Button { draft = AccountDraft() } label: { Label("Hinzufügen", systemImage: "plus") }
                    .controlSize(.small).disabled(store.isBusy || store.accounts.count >= 20 || store.storageIssue != nil)
            }
            if store.accounts.isEmpty {
                VStack(alignment: .leading, spacing: 6) {
                    Text("Noch keine Accounts").font(.system(size: 13, weight: .medium))
                    Text("Wähle eine Plattform und füge die vollständige Profil-URL ein. Du kannst mehrere Accounts derselben Plattform hinzufügen.")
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
                                    Text(account.url).font(.system(size: 10)).foregroundStyle(.secondary).lineLimit(1)
                                }
                                Spacer(minLength: 8)
                                Toggle("Account aktiv", isOn: Binding(
                                    get: { store.accounts.first(where: { $0.id == account.id })?.enabled ?? false },
                                    set: { store.setEnabled(account.id, $0) }
                                )).labelsHidden().toggleStyle(.switch).controlSize(.small)
                                    .accessibilityLabel("\(account.displayName) aktiv")
                            }
                            HStack(spacing: 13) {
                                Button("Bearbeiten") { draft = AccountDraft(account: account) }
                                if account.useSession {
                                    Label("Angemeldet", systemImage: "lock.fill").foregroundStyle(glassTeal)
                                    Button("Abmelden") { store.forgetSession(account) }
                                } else {
                                    Button("Anmelden …") { store.beginLogin(account) }
                                }
                                Spacer()
                                Button(role: .destructive) { removingAccount = account } label: {
                                    Image(systemName: "trash").accessibilityLabel("\(account.displayName) entfernen")
                                }
                            }.buttonStyle(.link).font(.system(size: 10))
                        }.padding(14).disabled(store.isBusy || store.storageIssue != nil)
                        if index < store.accounts.count - 1 { Divider().padding(.horizontal, 14) }
                    }
                }.glassCard(radius: 14)
            }
            Text("Eine Anmeldung ist nur nötig, wenn die Plattform ihre Zahl nicht öffentlich zeigt. Sie wird in einem separaten Browserfenster durchgeführt.")
                .font(.system(size: 10)).foregroundStyle(.secondary).lineSpacing(2)
        }
    }

    private var automationSection: some View {
        VStack(alignment: .leading, spacing: 12) {
            Text("AKTUALISIERUNG & DOCK").font(.system(size: 10, weight: .semibold)).tracking(1.3).foregroundStyle(.secondary)
            VStack(spacing: 16) {
                HStack {
                    VStack(alignment: .leading, spacing: 4) {
                        Text("Automatisch aktualisieren").font(.system(size: 12, weight: .medium))
                        Text("Solange CloutDock läuft.").font(.system(size: 10)).foregroundStyle(.secondary)
                    }
                    Spacer()
                    Picker("Aktualisierungsintervall", selection: Binding(get: { store.refreshInterval }, set: { store.setInterval($0) })) {
                        ForEach(AppStore.intervals.indices, id: \.self) { index in
                            Text(AppStore.intervals[index].label).tag(AppStore.intervals[index].seconds)
                        }
                    }.labelsHidden().frame(width: 165)
                }
                Divider()
                Toggle(isOn: Binding(get: { store.showDockBadge }, set: { store.setDockBadge($0) })) {
                    VStack(alignment: .leading, spacing: 4) {
                        Text("Gesamtzahl im Dock").font(.system(size: 12, weight: .medium))
                        Text("≈ für ungenaue Summen · Punkt bei fehlenden oder veralteten Werten")
                            .font(.system(size: 10)).foregroundStyle(.secondary)
                    }
                }.toggleStyle(.switch).controlSize(.small)
                    .accessibilityLabel("Gesamtzahl im Dock anzeigen")
                    .accessibilityHint("Ungefähre Summen werden mit einem Ungefähr-Zeichen markiert; fehlende oder veraltete Werte mit einem Punkt.")
            }.padding(17).glassCard(radius: 14)
            .disabled(store.storageIssue != nil)
        }
    }

    private var storageSection: some View {
        VStack(alignment: .leading, spacing: 8) {
            Label("Auf deinem Mac gespeichert", systemImage: "internaldrive")
                .font(.system(size: 11, weight: .medium))
            Text("Profiladressen, Einstellungen und bis zu 365 Tage Messwerte bleiben lokal. Bei einer Anmeldung speichert Fetchary Sitzungscookies in einem geschützten lokalen Ordner. Diese Dateien sind nicht verschlüsselt.")
                .font(.system(size: 10)).foregroundStyle(.secondary).lineSpacing(3)
            Button("Datenordner öffnen") { store.openDataFolder() }.buttonStyle(.link).font(.system(size: 10))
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
    @FocusState private var urlFocused: Bool

    init(initial: AccountDraft) { _draft = ViewState(initialValue: initial) }

    var body: some View {
        VStack(alignment: .leading, spacing: 20) {
            Text(draft.editingID == nil ? "Account hinzufügen" : "Account bearbeiten")
                .font(.system(size: 21, weight: .semibold))
            VStack(alignment: .leading, spacing: 8) {
                Text("Plattform").font(.system(size: 12, weight: .medium))
                Picker("Plattform", selection: $draft.platform) {
                    ForEach(SocialPlatform.allCases) { platform in Text(platform.name).tag(platform) }
                }.labelsHidden()
            }
            VStack(alignment: .leading, spacing: 8) {
                Text("Profil-URL").font(.system(size: 12, weight: .medium))
                TextField(draft.platform.exampleURL, text: $draft.url)
                    .textFieldStyle(.roundedBorder)
                    .disableAutocorrection(true)
                    .focused($urlFocused)
                    .accessibilityLabel("Profil-URL")
                Text("Verwende die Adresse deines Profils oder Kanals.")
                    .font(.system(size: 10)).foregroundStyle(.secondary)
            }
            VStack(alignment: .leading, spacing: 8) {
                Text("Bezeichnung (optional)").font(.system(size: 12, weight: .medium))
                TextField("Zum Beispiel: Mein persönlicher Account", text: $draft.label).textFieldStyle(.roundedBorder)
                    .accessibilityLabel("Bezeichnung, optional")
            }
            if draft.editingID != nil {
                Text("Wenn du die Profiladresse änderst, beginnt eine neue Messreihe. Eine vorhandene Anmeldung des alten Profils wird entfernt.")
                    .font(.system(size: 10)).foregroundStyle(.secondary)
            }
            if let validation { Text(validation).font(.system(size: 11)).foregroundStyle(.red).fixedSize(horizontal: false, vertical: true).textSelection(.enabled) }
            HStack {
                Spacer()
                Button("Abbrechen") { dismiss() }.keyboardShortcut(.cancelAction).disabled(saving)
                Button(saving ? "Speichert …" : "Speichern") {
                    saving = true
                    Task {
                        do { try await store.save(draft); dismiss() }
                        catch { validation = error.localizedDescription }
                        saving = false
                    }
                }
                .keyboardShortcut(.defaultAction).buttonStyle(.borderedProminent)
                .disabled(saving || draft.url.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty)
            }
        }
        .padding(28).frame(width: 470).tint(glassAccent)
        .background(Color(nsColor: .windowBackgroundColor))
        .onAppear { urlFocused = true }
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
                Text("Anmelden: \(flow.accountName)").font(.system(size: 18, weight: .semibold))
                if !flow.ready {
                    ProgressView().controlSize(.small)
                    Text("Das Browserfenster wird geöffnet …").font(.system(size: 12)).foregroundStyle(.secondary)
                } else if flow.confirmed {
                    ProgressView().controlSize(.small)
                    Text("Sitzung wird lokal gespeichert …").font(.system(size: 12)).foregroundStyle(.secondary)
                } else {
                    Text("Melde dich im geöffneten Browser an. Bestätige erst hier, wenn dein Profil dort sichtbar ist.")
                        .font(.system(size: 12)).foregroundStyle(.secondary).multilineTextAlignment(.center).lineSpacing(3)
                    Text("Das Speichern einer Sitzung garantiert nicht, dass die Plattform ihre Followerzahl freigibt.")
                        .font(.system(size: 10)).foregroundStyle(.secondary).multilineTextAlignment(.center)
                }
                HStack(spacing: 12) {
                    Button("Abbrechen") { store.cancelLogin() }.keyboardShortcut(.cancelAction)
                    Button("Anmeldung abgeschlossen") { store.confirmLogin() }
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
