import AppKit
import SwiftUI

private typealias PostViewState<Value> = SwiftUI.State<Value>

@MainActor
struct LatestPostDetailView: View {
    @EnvironmentObject private var store: AppStore
    let account: SocialAccount

    private var state: LatestPostState { store.latestPostState(for: account.id) }

    var body: some View {
        ZStack {
            GlassBackground()
            VStack(spacing: 18) {
                header
                if let issue = store.storageIssue { StorageNotice(text: issue) }
                ScrollView {
                    VStack(alignment: .leading, spacing: 18) {
                        AccountMetricsCard(account: account)
                        if let error = state.error?.description(for: account.platform) {
                            Label(error, systemImage: "exclamationmark.triangle")
                                .font(.system(size: 11)).foregroundStyle(.secondary).fixedSize(horizontal: false, vertical: true)
                        }
                        postContent
                    }.padding(.bottom, 2)
                }.scrollIndicators(.hidden)
            }.padding(26)
        }
        .onAppear { store.detailDidBecomeVisible() }
    }

    private var header: some View {
        HStack(spacing: 11) {
            Button { store.closeAccountDetail() } label: {
                Image(systemName: "chevron.left").frame(width: 24, height: 28)
            }.buttonStyle(.plain).accessibilityLabel(L10n.text("Zurück zur Übersicht"))
            PlatformMark(platform: account.platform, size: 32)
            VStack(alignment: .leading, spacing: 3) {
                Text(account.displayName).font(.system(size: 16, weight: .semibold)).lineLimit(1)
                Text(account.platform.name).font(.system(size: 11)).foregroundStyle(.secondary)
            }
            Spacer(minLength: 8)
            Button { store.refreshVisibleContent() } label: {
                Group {
                    if state.isLoading || state.isQueued { ProgressView().controlSize(.small) }
                    else { Image(systemName: "arrow.clockwise") }
                }.frame(width: 28, height: 28)
            }
            .accessibilityLabel(L10n.text(account.platform == .youtube ? "Video aktualisieren" : "Post aktualisieren"))
            .help(L10n.text(account.platform == .youtube ? "Video aktualisieren" : "Post aktualisieren"))
            .disabled(state.isLoading || state.isQueued || !account.platform.supportsLatestPost)
            .keyboardShortcut("r", modifiers: .command)
        }
    }

    @ViewBuilder private var postContent: some View {
        if !account.platform.supportsLatestPost {
            postNotice(L10n.text("Diese Plattform unterstützt noch keine Post-Ansicht."), symbol: "doc.text")
        } else if let post = state.post {
            LatestPostCard(post: post, account: account, checkedAt: state.checkedAt,
                           isRefreshing: state.isLoading || state.isQueued).id(post.platform.rawValue + ":" + post.id)
        } else if state.isLoading || state.isQueued {
            PostSkeleton(isQueued: state.isQueued, platform: account.platform)
        } else if state.error != nil {
            VStack(spacing: 12) {
                postNotice(L10n.text(account.platform == .youtube ? "Video nicht verfügbar"
                    : account.platform == .tiktok ? "Keine TikTok-Posts verfügbar" : "Post nicht verfügbar"), symbol: "exclamationmark.triangle")
                if account.platform == .tiktok { profileAction }
            }
        } else {
            VStack(spacing: 12) {
                postNotice(L10n.text(account.platform == .youtube ? "Kein Video gefunden"
                    : account.platform == .tiktok ? "Keine TikTok-Posts verfügbar" : "Kein öffentlicher Post gefunden"), symbol: "doc.text.magnifyingglass")
                if account.platform == .tiktok {
                    profileAction
                }
                if let checked = state.checkedAt {
                    Text(L10n.text("Zuletzt erfolgreich abgerufen: %1$@", DisplayFormat.timestamp(checked)))
                        .font(.system(size: 10)).foregroundStyle(.secondary)
                }
            }
        }
    }

    private var profileAction: some View {
        VStack(spacing: 8) {
            Text(L10n.text("Öffne dein TikTok-Profil, um die Beiträge direkt anzusehen."))
                .font(.system(size: 11)).foregroundStyle(.secondary)
            Button(L10n.text("Profil öffnen")) {
                if let url = URL(string: account.url) { NSWorkspace.shared.open(url) }
            }.controlSize(.small)
        }
    }

    private func postNotice(_ title: String, symbol: String) -> some View {
        VStack(spacing: 12) {
            Image(systemName: symbol).font(.system(size: 28, weight: .light)).foregroundStyle(glassAccent).accessibilityHidden(true)
            Text(title).font(.system(size: 13, weight: .medium)).multilineTextAlignment(.center)
            Text(L10n.text(account.platform == .youtube ? "Es können nur die von der Plattform bereitgestellten Videos angezeigt werden." : "Es können nur die von der Plattform bereitgestellten Posts angezeigt werden."))
                .font(.system(size: 11)).foregroundStyle(.secondary).multilineTextAlignment(.center)
        }.padding(22).frame(maxWidth: .infinity, minHeight: 180).glassCard(radius: 18)
    }
}

@MainActor
private struct AccountMetricsCard: View {
    @EnvironmentObject private var store: AppStore
    let account: SocialAccount
    var body: some View {
        HStack {
            VStack(alignment: .leading, spacing: 5) {
                Text(account.platform.metric.label).font(.system(size: 10)).foregroundStyle(.secondary)
                Text(account.latest.map { ($0.approximate != false ? "≈ " : "") + DisplayFormat.count($0.count) } ?? "—")
                    .font(.system(size: 28, weight: .medium, design: .rounded)).monospacedDigit()
                    .minimumScaleFactor(0.65).lineLimit(1)
            }
            Spacer()
            VStack(alignment: .trailing, spacing: 5) {
                MeasurementDeltaBadge(change: account.isStale(interval: store.refreshInterval) ? nil : account.preciseChange)
                Text(account.latest.map { L10n.text("Letzter Abruf %1$@", DisplayFormat.relative($0.date)) } ?? L10n.text("Noch keine Messung"))
                    .font(.system(size: 10)).foregroundStyle(.secondary)
            }
        }.padding(18).frame(height: 94).glassCard(radius: 18)
    }
}

private struct CaptionTextHeights: Equatable {
    var collapsed: CGFloat?
    var full: CGFloat?

    var isTruncated: Bool {
        guard let collapsed, let full else { return false }
        return full > collapsed + 0.5
    }
}

private struct CaptionTextHeightKey: PreferenceKey {
    static let defaultValue = CaptionTextHeights()
    static func reduce(value: inout CaptionTextHeights, nextValue: () -> CaptionTextHeights) {
        let next = nextValue()
        if let collapsed = next.collapsed { value.collapsed = collapsed }
        if let full = next.full { value.full = full }
    }
}

/// Compare the actual limited and unlimited SwiftUI text layouts at the same
/// available width. Both measurements remain present when expanded, so the
/// collapse action stays reachable and width changes update the decision.
struct PostCaptionText: View {
    let text: String
    let expanded: Bool
    let onTruncationChange: (Bool) -> Void

    private var caption: some View {
        Text(verbatim: text).font(.system(size: 12)).lineSpacing(3)
    }

    var body: some View {
        caption.lineLimit(expanded ? nil : 5).textSelection(.enabled)
            .fixedSize(horizontal: false, vertical: true)
            .background {
                GeometryReader { area in
                    if area.size.width > 0 {
                        VStack(alignment: .leading, spacing: 0) {
                            caption.lineLimit(5).fixedSize(horizontal: false, vertical: true)
                                .background {
                                    GeometryReader { size in
                                        Color.clear.preference(key: CaptionTextHeightKey.self,
                                            value: CaptionTextHeights(collapsed: size.size.height))
                                    }
                                }
                            caption.lineLimit(nil).fixedSize(horizontal: false, vertical: true)
                                .background {
                                    GeometryReader { size in
                                        Color.clear.preference(key: CaptionTextHeightKey.self,
                                            value: CaptionTextHeights(full: size.size.height))
                                    }
                                }
                        }
                        .frame(width: area.size.width, alignment: .leading)
                        .fixedSize(horizontal: false, vertical: true)
                        .hidden().accessibilityHidden(true).allowsHitTesting(false)
                    }
                }
            }
            .onPreferenceChange(CaptionTextHeightKey.self) { onTruncationChange($0.isTruncated) }
    }
}

@MainActor
private struct LatestPostCard: View {
    @PostViewState private var expanded = false
    @PostViewState private var captionIsTruncated = false
    let post: LatestPost
    let account: SocialAccount
    let checkedAt: Date?
    let isRefreshing: Bool

    private var previewURL: URL? {
        let value = post.media.first(where: { $0.type == .image })?.url
            ?? post.media.first(where: { $0.type == .video })?.previewURL
        return value.flatMap(URL.init(string:))
    }
    private var hasVideo: Bool { post.platform == .youtube || post.media.contains(where: { $0.type == .video }) }
    private var originalLabel: String { L10n.text(post.platform == .youtube ? "Video öffnen" : "Originalpost öffnen") }

    var body: some View {
        VStack(alignment: .leading, spacing: 14) {
            HStack {
                Text(L10n.text(post.platform == .youtube
                    ? "Gefundenes Video"
                    : (post.publishedAt == nil ? "Gefundener Post" : "Letzter verfügbarer Post")))
                    .font(.system(size: 13, weight: .semibold))
                Spacer()
                if isRefreshing { ProgressView().controlSize(.mini).accessibilityLabel(L10n.text(account.platform == .youtube ? "Video wird geladen …" : "Post wird geladen …")) }
            }.frame(minHeight: 18)
            VStack(alignment: .leading, spacing: 4) {
                Text(verbatim: post.authorName ?? post.authorHandle ?? account.displayName)
                    .font(.system(size: 12, weight: .medium)).lineLimit(1)
                Text(post.publishedAt.map(DisplayFormat.timestamp) ?? L10n.text("Veröffentlichungsdatum unbekannt"))
                    .font(.system(size: 10)).foregroundStyle(.secondary)
            }
            if let title = post.title, !title.isEmpty {
                Text(verbatim: title).font(.system(size: 14, weight: .semibold))
                    .fixedSize(horizontal: false, vertical: true).textSelection(.enabled)
            }
            if previewURL != nil || hasVideo {
                Button(action: openOriginal) {
                    PostMediaPreview(url: previewURL, platform: account.platform, hasVideo: hasVideo,
                                     additionalCount: max(0, post.media.count - 1))
                }.buttonStyle(.plain).accessibilityLabel(originalLabel)
            }
            if let text = post.text, !text.isEmpty {
                PostCaptionText(text: text, expanded: expanded) { captionIsTruncated = $0 }
                if captionIsTruncated {
                    Button(expanded ? L10n.text("Weniger anzeigen") : L10n.text("Mehr anzeigen")) { expanded.toggle() }
                        .buttonStyle(.link).font(.system(size: 11))
                }
                if expanded && post.textTruncated {
                    Text(L10n.text("Den vollständigen Text findest du im Originalpost."))
                        .font(.system(size: 10)).foregroundStyle(.secondary)
                }
            } else {
                Text(L10n.text(post.platform == .youtube ? "Beschreibung nicht verfügbar" : "Text nicht verfügbar"))
                    .font(.system(size: 11)).foregroundStyle(.secondary)
            }
            Button(originalLabel, action: openOriginal).controlSize(.small)
            if let checkedAt {
                Text(L10n.text("Zuletzt erfolgreich abgerufen: %1$@", DisplayFormat.timestamp(checkedAt)))
                    .font(.system(size: 10)).foregroundStyle(.secondary)
            }
            Text(L10n.text(post.platform == .youtube ? "Die Auswahl basiert auf den gefundenen Videos und kann unvollständig sein." : "Die Auswahl basiert auf den gefundenen Posts und kann unvollständig sein."))
                .font(.system(size: 9)).foregroundStyle(.secondary)
        }.padding(18).frame(maxWidth: .infinity, alignment: .leading).glassCard(radius: 18)
    }

    private func openOriginal() {
        if let url = URL(string: post.url) { NSWorkspace.shared.open(url) }
    }
}

private struct PostSkeleton: View {
    let isQueued: Bool
    let platform: SocialPlatform
    var body: some View {
        VStack(alignment: .leading, spacing: 14) {
            HStack {
                ProgressView().controlSize(.small)
                Text(isQueued
                    ? L10n.text(platform == .youtube ? "Video-Abruf wartet auf den laufenden Vorgang …" : "Post-Abruf wartet auf den laufenden Vorgang …")
                    : L10n.text(platform == .youtube ? "Video wird geladen …" : "Post wird geladen …"))
                    .font(.system(size: 11)).foregroundStyle(.secondary)
            }
            RoundedRectangle(cornerRadius: 12).fill(Color.primary.opacity(0.055)).frame(height: 160)
            ForEach(0..<3) { index in
                RoundedRectangle(cornerRadius: 4).fill(Color.primary.opacity(0.055))
                    .frame(maxWidth: index == 2 ? 230 : .infinity).frame(height: 10)
            }
        }.padding(18).frame(maxWidth: .infinity, alignment: .leading).glassCard(radius: 18)
            .accessibilityElement(children: .combine)
    }
}

@MainActor
private struct PostMediaPreview: View {
    @PostViewState private var image: NSImage?
    @PostViewState private var loading = false
    @PostViewState private var unavailable = false
    let url: URL?
    let platform: SocialPlatform
    let hasVideo: Bool
    let additionalCount: Int

    var body: some View {
        ZStack {
            RoundedRectangle(cornerRadius: 12).fill(Color.primary.opacity(0.045))
            if let image {
                Image(nsImage: image).resizable().scaledToFit()
            } else if loading {
                ProgressView().controlSize(.small)
            } else {
                VStack(spacing: 7) {
                    Image(systemName: hasVideo ? "play.circle" : "photo").font(.system(size: 28)).foregroundStyle(glassAccent)
                    Text(hasVideo && !unavailable ? L10n.text(platform == .youtube ? "Video auf YouTube ansehen" : "Video im Originalpost ansehen") : L10n.text("Medien nicht verfügbar"))
                        .font(.system(size: 11)).foregroundStyle(.secondary)
                }
            }
            if hasVideo && image != nil {
                Image(systemName: "play.circle.fill").font(.system(size: 40))
                    .symbolRenderingMode(.palette).foregroundStyle(.white, .black.opacity(0.5))
            }
            if additionalCount > 0 {
                VStack {
                    HStack {
                        Spacer()
                        Text(L10n.text("+%1$lld Medien", Int64(additionalCount)))
                            .font(.system(size: 10, weight: .medium)).padding(6)
                            .background(.regularMaterial, in: Capsule())
                    }
                    Spacer()
                }.padding(10)
            }
        }.frame(height: 180).frame(maxWidth: .infinity).clipShape(RoundedRectangle(cornerRadius: 12))
            .task(id: url) {
                image = nil; unavailable = false
                guard let url else { loading = false; return }
                loading = true
                defer { if !Task.isCancelled { loading = false } }
                do {
                    let data = try await PostImageLoader.shared.load(url: url, platform: platform)
                    try Task.checkCancellation()
                    image = NSImage(data: data)
                    unavailable = image == nil
                } catch is CancellationError {
                    return
                } catch { if !Task.isCancelled { unavailable = true } }
            }
    }
}
