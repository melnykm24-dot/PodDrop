import SwiftUI

/// Вікно «Джерела тегів»: варіанти видань з MusicBrainz, iTunes і Discogs, вибір, попередній перегляд, застосування.
struct TagSourcesView: View {
    let targets: [TagTarget]
    /// Нові теги для кожного треку і обкладинка (якщо знайшлась).
    let onApply: ([String: TrackTags], Data?) -> Void
    /// Зараз стоїть картинка, яку користувач закинув сам: обкладинку видання за замовчуванням не беремо.
    var keepOwnCover = false
    @Environment(\.dismiss) private var dismiss

    @State private var artist = ""
    @State private var album = ""
    @State private var title = ""
    @State private var searching = false
    @State private var candidates: [ReleaseCandidate] = []
    @State private var selected: ReleaseCandidate.ID?
    @State private var tracks: [CandidateTrack] = []
    @State private var loadingTracks = false
    @State private var error: String?
    @State private var applyCover = true
    @State private var applying = false

    var current: ReleaseCandidate? { candidates.first { $0.id == selected } }
    var matches: [String: CandidateTrack] { TagSources.match(targets, to: tracks) }

    var body: some View {
        VStack(alignment: .leading, spacing: 10) {
            Text("Джерела тегів").font(.title2.bold())
            Text("Вибери видання, яким заповнити теги \(targets.count == 1 ? "треку" : "\(targets.count) треків"). Найкраще (оригінальний студійний альбом) стоїть першим.")
                .font(.callout).foregroundStyle(.secondary)
            HStack {
                TextField("Виконавець", text: $artist)
                TextField("Альбом", text: $album)
                TextField("Пісня (якщо альбом невідомий)", text: $title)
                Button(searching ? "Шукаю…" : "Шукати") { Task { await search() } }
                    .keyboardShortcut(.defaultAction).disabled(searching)
            }
            .textFieldStyle(.roundedBorder)
            if TagSources.discogsToken.isEmpty {
                Text("Discogs вимкнено: для нього потрібен особистий токен з discogs.com (Налаштування → Розпізнавання).")
                    .font(.caption).foregroundStyle(.secondary)
            }
            HSplitView {
                List(selection: $selected) {
                    ForEach(candidates) { c in
                        HStack(spacing: 10) {
                            AsyncImage(url: c.coverURL) { img in img.resizable().aspectRatio(contentMode: .fill) } placeholder: {
                                Color.secondary.opacity(0.15).overlay(Image(systemName: "music.note").foregroundStyle(.secondary))
                            }
                            .frame(width: 48, height: 48).clipShape(RoundedRectangle(cornerRadius: 4))
                            VStack(alignment: .leading, spacing: 2) {
                                Text(c.album).fontWeight(.medium).lineLimit(1)
                                Text([c.artist, c.year, c.trackCount > 0 ? "\(c.trackCount) тр." : ""].filter { !$0.isEmpty }.joined(separator: " · "))
                                    .font(.caption).foregroundStyle(.secondary).lineLimit(1)
                                Text(c.type).font(.caption2).foregroundStyle(.secondary).lineLimit(1)
                            }
                            Spacer()
                            Text(c.source.rawValue).font(.caption2.bold()).padding(.horizontal, 6).padding(.vertical, 2)
                                .background(Capsule().fill(Color.accentColor.opacity(0.15)))
                        }
                        .tag(c.id)
                    }
                }
                .frame(minWidth: 360)
                .overlay { if candidates.isEmpty && !searching { Text(error ?? "Натисни «Шукати»").foregroundStyle(.secondary) } }

                VStack(alignment: .leading, spacing: 8) {
                    if let c = current {
                        HStack(alignment: .top, spacing: 12) {
                            AsyncImage(url: c.bigCoverURL ?? c.coverURL) { img in img.resizable().aspectRatio(contentMode: .fit) } placeholder: { ProgressView() }
                                .frame(width: 120, height: 120)
                            VStack(alignment: .leading, spacing: 3) {
                                Text(c.album).font(.headline)
                                Text(c.artist)
                                Text([c.year, c.genre].filter { !$0.isEmpty }.joined(separator: " · ")).foregroundStyle(.secondary)
                                Toggle("Взяти обкладинку з цього видання", isOn: $applyCover).toggleStyle(.checkbox).font(.caption)
                                    .onAppear { if keepOwnCover { applyCover = false } }
                                if keepOwnCover && !applyCover {
                                    Text("Лишається твоя картинка з папки.").font(.caption2).foregroundStyle(.secondary)
                                }
                            }
                        }
                        if loadingTracks { ProgressView("Завантажую треки…") }
                        List {
                            ForEach(targets) { t in
                                HStack {
                                    Text(t.tags.title.isEmpty ? "Без назви" : t.tags.title).lineLimit(1).frame(maxWidth: .infinity, alignment: .leading)
                                    Image(systemName: "arrow.right").foregroundStyle(.secondary)
                                    if let m = matches[t.id] {
                                        Text("\(m.disc > 1 ? "\(m.disc)-" : "")\(m.number). \(m.title)").lineLimit(1).frame(maxWidth: .infinity, alignment: .leading)
                                    } else {
                                        Text("не знайдено, лишиться як є").foregroundStyle(.orange).frame(maxWidth: .infinity, alignment: .leading)
                                    }
                                }
                                .font(.callout)
                            }
                        }
                    } else {
                        Spacer()
                        Text("Вибери видання зліва").foregroundStyle(.secondary).frame(maxWidth: .infinity)
                        Spacer()
                    }
                }
                .frame(minWidth: 380)
                .padding(.leading, 8)
            }
            HStack {
                Spacer()
                Button("Скасувати") { dismiss() }
                Button(applying ? "Застосовую…" : "Застосувати") { Task { await apply() } }
                    .buttonStyle(.borderedProminent)
                    .disabled(current == nil || tracks.isEmpty || matches.isEmpty || applying)
            }
        }
        .padding(20)
        .frame(minWidth: 900, minHeight: 600)
        .onAppear {
            let first = targets.first?.tags
            artist = first.map { $0.albumArtist.isEmpty ? $0.artist : $0.albumArtist } ?? ""
            let a = first?.album ?? ""
            album = a.hasSuffix(" - Single") ? "" : a
            title = targets.count == 1 ? (first?.title ?? "") : ""
            Task { await search() }
        }
        .onChange(of: selected) { _ in Task { await loadTracks() } }
    }

    func search() async {
        searching = true
        defer { searching = false }
        error = nil
        candidates = await TagSources.search(artist: artist, album: album, title: title)
        if candidates.isEmpty { error = "Нічого не знайдено. Спробуй змінити виконавця чи назву." }
        selected = candidates.first?.id
    }

    func loadTracks() async {
        guard let c = current else { tracks = []; return }
        loadingTracks = true
        defer { loadingTracks = false }
        do { tracks = try await TagSources.tracks(for: c) } catch { tracks = []; self.error = error.localizedDescription }
    }

    func apply() async {
        guard let c = current else { return }
        applying = true
        defer { applying = false }
        var out: [String: TrackTags] = [:]
        let m = matches
        for t in targets {
            if let track = m[t.id] { out[t.id] = TagSources.apply(c, track: track, all: tracks, to: t.tags) }
        }
        var cover: Data?
        if applyCover, let u = c.bigCoverURL ?? c.coverURL, let d = try? await HTTP.shared.data(u), ImageUtil.pixelSize(d) != nil {
            cover = ImageUtil.normalizedCover(d, maxSide: Pref.d.integer(forKey: Pref.coverMaxSize)) ?? d
        }
        onApply(out, cover)
        dismiss()
    }
}
