import SwiftUI
import UniformTypeIdentifiers

// MARK: - Таблиця треків (пісні, фільми, серіали, подкасти, книги, плейлисти)

struct ItemRow: Identifiable {
    let id: String
    let title, artist, album, genre, year, codec: String
    let duration: Double
    let track, disc: Int
    let state: ItemState
    let cover: String?
    let sortKey: String

    init(_ i: LibItem) {
        id = i.id
        title = i.displayTitle
        artist = i.tags.artist
        album = i.kind == .tvShow && !i.tags.tvShow.isEmpty ? i.tags.tvShow : i.tags.album
        genre = i.tags.genre
        year = i.tags.year
        codec = i.codecLabel
        duration = i.duration
        track = i.kind == .tvShow ? i.tags.episode : i.tags.trackNumber
        disc = i.kind == .tvShow ? i.tags.season : i.tags.discNumber
        state = i.state
        cover = i.coverFile
        sortKey = String(format: "%@|%@|%03d|%03d|%@", i.albumArtistOrArtist.lowercased(), i.tags.album.lowercased(), i.tags.discNumber, i.tags.trackNumber, i.displayTitle.lowercased())
    }
}

/// Значок стану: нове, змінене (чекає синхронізації).
struct StateBadge: View {
    var state: ItemState
    var body: some View {
        switch state {
        case .added: Image(systemName: "plus.circle.fill").foregroundStyle(.green).help("Нове, піде на iPod при синхронізації")
        case .modified: Image(systemName: "pencil.circle.fill").foregroundStyle(.orange).help("Змінено, оновиться на iPod при синхронізації")
        case .deleted: Image(systemName: "minus.circle.fill").foregroundStyle(.red)
        case .synced: EmptyView()
        }
    }
}

struct ItemsTable: View {
    @EnvironmentObject var state: AppState
    let items: [LibItem]
    var search: String = ""
    var kind: MediaKind = .music
    var playlistID: UUID? = nil
    var keepOrder = false
    @State private var selection = Set<String>()
    @State private var sortOrder = [KeyPathComparator(\ItemRow.sortKey)]
    @State private var infoFor: [String] = []
    @State private var sourcesFor: [TagTarget] = []
    @State private var compilationFor: [String] = []

    var rows: [ItemRow] {
        let k = search.normalizedKey
        let list = items.filter { i in
            k.isEmpty || (i.tags.title + i.tags.artist + i.tags.album + i.tags.albumArtist + i.tags.tvShow).normalizedKey.contains(k)
        }.map(ItemRow.init)
        return keepOrder ? list : list.sorted(using: sortOrder)
    }

    var body: some View {
        VStack(spacing: 0) {
            Table(rows, selection: $selection, sortOrder: $sortOrder) {
                TableColumn("Назва", value: \.title) { r in
                    HStack(spacing: 8) {
                        CoverView(path: r.cover, size: 26, corner: 3)
                        Text(r.title).lineLimit(1)
                        StateBadge(state: r.state)
                    }
                    .draggable(dragPayload(r.id))
                }
                .width(min: 180, ideal: 280)
                TableColumn(kind.isVideo ? "Автор" : "Виконавець", value: \.artist)
                TableColumn(kind == .tvShow ? "Серіал" : kind == .podcast ? "Подкаст" : kind == .audiobook ? "Книга" : "Альбом", value: \.album)
                TableColumn(kind == .tvShow ? "Сезон" : "Диск", value: \.disc) { r in Text(r.disc > 0 ? "\(r.disc)" : "") }.width(48)
                TableColumn(kind == .tvShow ? "Серія" : "№", value: \.track) { r in Text(r.track > 0 ? "\(r.track)" : "") }.width(40)
                TableColumn("Рік", value: \.year).width(50)
                TableColumn("Час", value: \.duration) { r in Text(Fmt.duration(r.duration)).monospacedDigit() }.width(56)
                TableColumn("Жанр", value: \.genre).width(min: 60, ideal: 100)
                TableColumn("Формат", value: \.codec).width(60)
            }
            .contextMenu(forSelectionType: String.self) { ids in
                menu(ids.isEmpty ? Array(selection) : Array(ids))
            } primaryAction: { ids in
                infoFor = Array(ids)
            }
            .onDeleteCommand {
                if let pid = playlistID { state.removeFromPlaylist(pid, selection) } else { state.deleteItems(Array(selection)) }
                selection = []
            }
            .overlay {
                if items.isEmpty {
                    VStack(spacing: 6) {
                        Image(systemName: kind.icon).font(.system(size: 34, weight: .light)).foregroundStyle(.tertiary)
                        Text(playlistID == nil ? "Тут поки порожньо" : "Перетягни сюди пісні з бібліотеки").foregroundStyle(.secondary)
                    }
                }
            }
            Divider()
            HStack {
                let total = rows.reduce(0) { $0 + $1.duration }
                Text("\(rows.count) об'єкт(ів), \(Fmt.duration(total))\(selection.isEmpty ? "" : " · вибрано \(selection.count)")")
                    .font(.caption).foregroundStyle(.secondary)
                Spacer()
            }
            .padding(.horizontal, 12).padding(.vertical, 5)
        }
        .sheet(isPresented: Binding(get: { !infoFor.isEmpty }, set: { if !$0 { infoFor = [] } })) {
            InfoSheet(ids: infoFor)
        }
        .sheet(isPresented: Binding(get: { !sourcesFor.isEmpty }, set: { if !$0 { sourcesFor = [] } })) {
            TagSourcesView(targets: sourcesFor) { result, cover in state.applyTagSource(result, cover: cover) }
        }
        .sheet(isPresented: Binding(get: { !compilationFor.isEmpty }, set: { if !$0 { compilationFor = [] } })) {
            NameSheet(title: "Нова збірка", prompt: "Назва збірки", initial: "Моя збірка") { name in
                state.makeCompilation(compilationFor, name: name)
            }
        }
    }

    func dragPayload(_ id: String) -> String {
        let ids = selection.contains(id) ? rows.map(\.id).filter { selection.contains($0) } : [id]
        return "poddrop-items:" + ids.joined(separator: "\n")
    }

    @ViewBuilder func menu(_ ids: [String]) -> some View {
        let map = state.copy.byID
        let picked = ids.compactMap { map[$0] }
        Button("Інформація і теги…") { infoFor = ids }
        if picked.contains(where: { $0.kind == .music }) {
            Button("Знайти теги в інтернеті…") {
                sourcesFor = picked.map { TagTarget(id: $0.id, tags: $0.tags, duration: $0.duration) }
            }
            Button(picked.count == 1 ? "Знайти текст" : "Знайти тексти") {
                // Для однієї пісні шукаємо навіть якщо текст уже є (можна замінити неправильний).
                Task { await state.findLyrics(ids, force: picked.count == 1) }
            }
        }
        Button("Обкладинка…") { if let d = AppState.pickImage() { state.setCover(ids, data: d) } }
        if picked.contains(where: { $0.coverFile != nil }) {
            Button("Прибрати обкладинку") { state.removeCover(ids) }
        }
        Divider()
        Menu("Додати в плейлист") {
            Button("Новий плейлист з вибраного") { state.newPlaylist(with: ids) }
            let pls = state.copy.playlists.filter { !$0.deleted }
            if !pls.isEmpty { Divider() }
            ForEach(pls) { p in Button(p.name) { state.addToPlaylist(p.id, ids) } }
        }
        if let pid = playlistID {
            Button("Прибрати з плейлиста") { state.removeFromPlaylist(pid, Set(ids)) }
        }
        if picked.allSatisfy({ $0.kind == .music }) {
            Button("Зробити збірку…") { compilationFor = ids }
            if picked.contains(where: { $0.originalTags != nil }) {
                Button("Повернути в рідний альбом") { state.restoreOriginalAlbum(ids) }
            }
        }
        Menu("Тип") {
            let video = picked.first?.kind.isVideo ?? false
            ForEach(MediaKind.allCases.filter { $0.isVideo == video }) { k in
                Button(k.title) { state.setKind(ids, k) }
            }
        }
        Divider()
        Button("Видалити з iPod", role: .destructive) { state.deleteItems(ids); selection = [] }
    }
}

// MARK: - Альбоми

struct AlbumsView: View {
    @EnvironmentObject var state: AppState
    var artist: String? = nil
    var search: String = ""

    var albums: [LibAlbum] {
        let k = search.normalizedKey
        return state.copy.albums.filter { a in
            (artist == nil || (!a.isCompilation && a.artist.normalizedKey == artist!.normalizedKey)) &&
            (k.isEmpty || (a.title + a.artist).normalizedKey.contains(k))
        }
    }

    var body: some View {
        if let id = state.openedAlbum, let album = state.copy.albums.first(where: { $0.id == id }) {
            AlbumDetail(album: album, backTitle: artist ?? "Альбоми") { state.goBack() }
        } else {
            ScrollView {
                LazyVGrid(columns: [GridItem(.adaptive(minimum: 160, maximum: 200), spacing: 20)], spacing: 22) {
                    ForEach(albums) { a in
                        AlbumCell(album: a)
                            .onTapGesture { state.openedAlbum = a.id }
                    }
                }
                .padding(20)
            }
            .overlay {
                if albums.isEmpty {
                    VStack(spacing: 8) {
                        Image(systemName: "square.stack").font(.system(size: 40, weight: .light)).foregroundStyle(.tertiary)
                        Text(state.copy.readAt == nil ? "Підключи iPod — тут з'явиться все, що на ньому є." : "Альбомів немає").foregroundStyle(.secondary)
                    }
                }
            }

        }
    }
}

struct AlbumCell: View {
    @EnvironmentObject var state: AppState
    let album: LibAlbum
    @State private var targeted = false
    @State private var sources: [TagTarget] = []
    @State private var info: [String] = []

    var body: some View {
        VStack(alignment: .leading, spacing: 4) {
            CoverView(path: album.coverFile, size: 160, corner: 8)
                .shadow(color: .black.opacity(0.15), radius: 4, y: 2)
                .overlay(alignment: .topTrailing) {
                    if album.hasPending { Image(systemName: "arrow.triangle.2.circlepath.circle.fill").foregroundStyle(.white, .orange).padding(6) }
                }
                .overlay(RoundedRectangle(cornerRadius: 8).stroke(Color.accentColor, lineWidth: targeted ? 3 : 0))
                .onDrop(of: ImageDrop.types, isTargeted: $targeted) { providers in
                    ImageDrop.load(providers) { state.setCover(album.itemIDs, data: $0) }
                    return true
                }
            Text(album.title).font(.callout.weight(.medium)).lineLimit(1)
            Text(album.artist).font(.caption).foregroundStyle(.secondary).lineLimit(1)
        }
        .frame(width: 160)
        .contentShape(Rectangle())
        .contextMenu {
            Button("Редагувати альбом…") { info = album.itemIDs }
            Button("Обкладинка…") { if let d = AppState.pickImage() { state.setCover(album.itemIDs, data: d) } }
            Button("Знайти теги в інтернеті…") {
                sources = album.itemIDs.compactMap { state.copy.item($0) }.map { TagTarget(id: $0.id, tags: $0.tags, duration: $0.duration) }
            }
            Button("Знайти тексти") { Task { await state.findLyrics(album.itemIDs) } }
            Button("Зберегти в архів") { Task { await state.exportToArchive(album.itemIDs) } }
            Menu("Додати в плейлист") {
                Button("Новий плейлист з альбому") { state.newPlaylist(name: album.title, with: album.itemIDs) }
                ForEach(state.copy.playlists.filter { !$0.deleted }) { p in Button(p.name) { state.addToPlaylist(p.id, album.itemIDs) } }
            }
            Divider()
            Button("Видалити альбом з iPod", role: .destructive) { state.deleteItems(album.itemIDs) }
        }
        .sheet(isPresented: Binding(get: { !sources.isEmpty }, set: { if !$0 { sources = [] } })) {
            TagSourcesView(targets: sources) { result, cover in state.applyTagSource(result, cover: cover) }
        }
        .sheet(isPresented: Binding(get: { !info.isEmpty }, set: { if !$0 { info = [] } })) {
            InfoSheet(ids: info)
        }
    }
}

struct AlbumDetail: View {
    @EnvironmentObject var state: AppState
    let album: LibAlbum
    var backTitle = "Альбоми"
    var back: () -> Void
    @State private var targeted = false
    @State private var infoFor: [String] = []
    @State private var sources: [TagTarget] = []

    var body: some View {
        VStack(alignment: .leading, spacing: 0) {
            Button { back() } label: { Label(backTitle, systemImage: "chevron.left").labelStyle(.titleAndIcon) }
                .buttonStyle(.borderless).foregroundStyle(Color.accentColor)
                .keyboardShortcut(.escape, modifiers: [])
                .padding(.horizontal, 20).padding(.top, 12)
                .help("Назад (⌘[ або Esc)")
            HStack(alignment: .bottom, spacing: 18) {
                CoverView(path: album.coverFile, size: 150, corner: 10)
                    .shadow(color: .black.opacity(0.2), radius: 6, y: 3)
                    .overlay(RoundedRectangle(cornerRadius: 10).stroke(Color.accentColor, lineWidth: targeted ? 3 : 0))
                    .onDrop(of: ImageDrop.types, isTargeted: $targeted) { providers in
                        ImageDrop.load(providers) { state.setCover(album.itemIDs, data: $0) }
                        return true
                    }
                    .onTapGesture { if let d = AppState.pickImage() { state.setCover(album.itemIDs, data: d) } }
                    .help("Клацни або перетягни картинку, щоб змінити обкладинку всього альбому")
                VStack(alignment: .leading, spacing: 4) {
                    Text(album.isCompilation ? "ЗБІРКА" : "АЛЬБОМ").font(.caption2.weight(.semibold)).foregroundStyle(.secondary)
                    Text(album.title).font(.largeTitle.bold()).lineLimit(2)
                    Text(album.artist).font(.title3).foregroundStyle(Color.accentColor)
                    Text([album.year, "\(album.itemIDs.count) пісень"].filter { !$0.isEmpty }.joined(separator: " · "))
                        .font(.callout).foregroundStyle(.secondary)
                }
                Spacer()
                VStack(alignment: .trailing, spacing: 8) {
                    Button { infoFor = album.itemIDs } label: { Label("Редагувати альбом…", systemImage: "pencil") }
                    Button { sources = album.itemIDs.compactMap { state.copy.item($0) }.map { TagTarget(id: $0.id, tags: $0.tags, duration: $0.duration) } } label: {
                        Label("Знайти теги в інтернеті…", systemImage: "magnifyingglass")
                    }
                    Button { Task { await state.findLyrics(album.itemIDs) } } label: {
                        Label("Знайти тексти", systemImage: "text.quote")
                    }
                    .disabled(state.busy != nil)
                    Button { Task { await state.exportToArchive(album.itemIDs) } } label: {
                        Label("Зберегти в архів", systemImage: "externaldrive")
                    }
                    .disabled(state.busy != nil)
                    .help("Скопіювати файли альбому з тегами в папку «Копія iPod», щоб записати на диск")
                }
            }
            .padding(.horizontal, 20).padding(.top, 8).padding(.bottom, 20)
            Divider()
            let map = state.copy.byID
            ItemsTable(items: album.itemIDs.compactMap { map[$0] }, kind: .music, keepOrder: true)
        }
        .sheet(isPresented: Binding(get: { !infoFor.isEmpty }, set: { if !$0 { infoFor = [] } })) {
            InfoSheet(ids: infoFor)
        }
        .sheet(isPresented: Binding(get: { !sources.isEmpty }, set: { if !$0 { sources = [] } })) {
            TagSourcesView(targets: sources) { result, cover in state.applyTagSource(result, cover: cover) }
        }
    }
}

// MARK: - Виконавці

struct ArtistsView: View {
    @EnvironmentObject var state: AppState
    var search: String = ""

    var artists: [String] {
        let k = search.normalizedKey
        return state.copy.artists.filter { k.isEmpty || $0.normalizedKey.contains(k) }
    }

    var body: some View {
        // Як на iPod: список виконавців → виконавець (альбоми й пісні) → альбом. «Назад» повертає крок за кроком.
        if let a = state.openedArtist {
            ArtistDetail(artist: a)
        } else {
            List(artists, id: \.self) { a in
                HStack(spacing: 10) {
                    Image(systemName: "music.mic").foregroundStyle(.secondary).frame(width: 20)
                    Text(a).lineLimit(1)
                    Spacer()
                    let n = state.copy.items(of: .music).filter { $0.albumArtistOrArtist.normalizedKey == a.normalizedKey || $0.tags.artist.normalizedKey == a.normalizedKey }.count
                    Text("\(n)").font(.caption).foregroundStyle(.secondary).monospacedDigit()
                    Image(systemName: "chevron.right").font(.caption).foregroundStyle(.tertiary)
                }
                .padding(.vertical, 3)
                .contentShape(Rectangle())
                .onTapGesture { state.openedAlbum = nil; state.openedArtist = a }
            }
            .listStyle(.inset(alternatesRowBackgrounds: true))
            .overlay {
                if artists.isEmpty { Text("Виконавців немає").foregroundStyle(.secondary) }
            }
        }
    }
}

/// Сторінка виконавця: його альбоми, а нижче всі його пісні.
struct ArtistDetail: View {
    @EnvironmentObject var state: AppState
    let artist: String

    var songs: [LibItem] {
        state.copy.items(of: .music).filter { $0.albumArtistOrArtist.normalizedKey == artist.normalizedKey || $0.tags.artist.normalizedKey == artist.normalizedKey }
    }

    var body: some View {
        if state.openedAlbum != nil {
            AlbumsView(artist: artist)
        } else {
            VStack(alignment: .leading, spacing: 0) {
                Button { state.goBack() } label: { Label("Виконавці", systemImage: "chevron.left").labelStyle(.titleAndIcon) }
                    .buttonStyle(.borderless).foregroundStyle(Color.accentColor)
                    .keyboardShortcut(.escape, modifiers: [])
                    .padding(.horizontal, 20).padding(.top, 12)
                Text(artist).font(.largeTitle.bold()).lineLimit(1).padding(.horizontal, 20).padding(.top, 4)
                let albums = state.copy.albums.filter { !$0.isCompilation && $0.artist.normalizedKey == artist.normalizedKey }
                if !albums.isEmpty {
                    ScrollView(.horizontal, showsIndicators: false) {
                        HStack(spacing: 18) {
                            ForEach(albums) { a in
                                AlbumCell(album: a).onTapGesture { state.openedAlbum = a.id }
                            }
                        }
                        .padding(.horizontal, 20).padding(.vertical, 12)
                    }
                    .frame(height: 230)
                }
                Divider()
                ItemsTable(items: songs, kind: .music)
            }
        }
    }
}

// MARK: - Плейлист

struct PlaylistView: View {
    @EnvironmentObject var state: AppState
    let id: UUID
    @State private var name = ""
    @State private var selection = Set<String>()
    @State private var infoFor: [String] = []
    @FocusState private var nameFocused: Bool

    var playlist: LibPlaylist? { state.copy.playlists.first { $0.id == id } }

    var body: some View {
        if let p = playlist {
            let map = state.copy.byID
            VStack(alignment: .leading, spacing: 0) {
                HStack(alignment: .center, spacing: 14) {
                    ZStack {
                        RoundedRectangle(cornerRadius: 10).fill(LinearGradient(colors: [Color.accentColor.opacity(0.8), Color.accentColor.opacity(0.4)], startPoint: .topLeading, endPoint: .bottomTrailing))
                        Image(systemName: "music.note.list").font(.system(size: 40)).foregroundStyle(.white)
                    }
                    .frame(width: 110, height: 110)
                    VStack(alignment: .leading, spacing: 4) {
                        Text("ПЛЕЙЛИСТ").font(.caption2.weight(.semibold)).foregroundStyle(.secondary)
                        TextField("Назва плейлиста", text: $name)
                            .font(.largeTitle.bold()).textFieldStyle(.plain)
                            .focused($nameFocused)
                            .onSubmit { state.renamePlaylist(id, to: name) }
                            .onChange(of: nameFocused) { f in if !f { state.renamePlaylist(id, to: name) } }
                        let total = p.items.compactMap { map[$0] }.reduce(0) { $0 + $1.duration }
                        Text("\(p.items.count) пісень · \(Fmt.duration(total))").font(.callout).foregroundStyle(.secondary)
                    }
                    Spacer()
                    Button(role: .destructive) { state.deletePlaylist(id) } label: { Label("Видалити плейлист", systemImage: "trash") }
                }
                .padding(20)
                Divider()
                List(selection: $selection) {
                    ForEach(p.items, id: \.self) { iid in
                        if let it = map[iid] {
                            HStack(spacing: 10) {
                                CoverView(path: it.coverFile, size: 32, corner: 4)
                                VStack(alignment: .leading, spacing: 1) {
                                    HStack(spacing: 4) { Text(it.displayTitle).lineLimit(1); StateBadge(state: it.state) }
                                    Text("\(it.displayArtist) — \(it.tags.album)").font(.caption).foregroundStyle(.secondary).lineLimit(1)
                                }
                                Spacer()
                                Text(Fmt.duration(it.duration)).font(.callout.monospacedDigit()).foregroundStyle(.secondary)
                            }
                            .tag(iid)
                            .contextMenu {
                                Button("Інформація і теги…") { infoFor = selection.contains(iid) ? Array(selection) : [iid] }
                                Button("Прибрати з плейлиста") { state.removeFromPlaylist(id, selection.contains(iid) ? selection : [iid]) }
                            }
                        }
                    }
                    .onMove { from, to in state.movePlaylistItems(id, from: from, to: to) }
                    .onDelete { offsets in state.removeFromPlaylist(id, Set(offsets.map { p.items[$0] })) }
                }
                .listStyle(.inset(alternatesRowBackgrounds: true))
                .onDeleteCommand { state.removeFromPlaylist(id, selection); selection = [] }
                .dropDestination(for: String.self) { values, _ in
                    let ids = values.flatMap(AppState.itemIDs(fromDrag:))
                    state.addToPlaylist(id, ids)
                    return !ids.isEmpty
                }
                .overlay {
                    if p.items.isEmpty {
                        Text("Перетягни сюди пісні з бібліотеки\nабо вибери «Додати в плейлист» у меню пісні").multilineTextAlignment(.center).foregroundStyle(.secondary)
                    }
                }
            }
            .onAppear { name = p.name }
            .onChange(of: id) { _ in name = playlist?.name ?? "" }
            .sheet(isPresented: Binding(get: { !infoFor.isEmpty }, set: { if !$0 { infoFor = [] } })) { InfoSheet(ids: infoFor) }
        } else {
            Text("Плейлист не знайдено").foregroundStyle(.secondary).frame(maxWidth: .infinity, maxHeight: .infinity)
        }
    }
}

// MARK: - Інформація і теги (один або кілька)

enum TagField: String, CaseIterable, Identifiable {
    case title, artist, album, albumArtist, genre, year, track, trackCount, disc, discCount, tvShow, season, episode, summary, releaseDate, narrator
    var id: String { rawValue }
    var label: String {
        switch self {
        case .title: return "Назва"
        case .artist: return "Виконавець"
        case .album: return "Альбом"
        case .albumArtist: return "Виконавець альбому"
        case .genre: return "Жанр"
        case .year: return "Рік"
        case .track: return "Трек №"
        case .trackCount: return "з"
        case .disc: return "Диск №"
        case .discCount: return "з"
        case .tvShow: return "Серіал"
        case .season: return "Сезон"
        case .episode: return "Серія"
        case .summary: return "Опис"
        case .releaseDate: return "Дата випуску"
        case .narrator: return "Читець"
        }
    }
    func get(_ t: TrackTags) -> String {
        switch self {
        case .title: return t.title
        case .artist: return t.artist
        case .album: return t.album
        case .albumArtist: return t.albumArtist
        case .genre: return t.genre
        case .year: return t.year
        case .track: return t.trackNumber > 0 ? String(t.trackNumber) : ""
        case .trackCount: return t.trackCount > 0 ? String(t.trackCount) : ""
        case .disc: return t.discNumber > 0 ? String(t.discNumber) : ""
        case .discCount: return t.discCount > 0 ? String(t.discCount) : ""
        case .tvShow: return t.tvShow
        case .season: return t.season > 0 ? String(t.season) : ""
        case .episode: return t.episode > 0 ? String(t.episode) : ""
        case .summary: return t.summary
        case .releaseDate: return t.releaseDate
        case .narrator: return t.narrator
        }
    }
    func set(_ t: inout TrackTags, _ v: String) {
        let n = Int(v.trimmed) ?? 0
        switch self {
        case .title: t.title = v
        case .artist: t.artist = v
        case .album: t.album = v
        case .albumArtist: t.albumArtist = v
        case .genre: t.genre = v
        case .year: t.year = v
        case .track: t.trackNumber = n
        case .trackCount: t.trackCount = n
        case .disc: t.discNumber = n
        case .discCount: t.discCount = n
        case .tvShow: t.tvShow = v
        case .season: t.season = n
        case .episode: t.episode = n
        case .summary: t.summary = v
        case .releaseDate:
            t.releaseDate = v.trimmed
            if v.trimmed.count >= 4 { t.year = String(v.trimmed.prefix(4)) }
        case .narrator: t.narrator = v
        }
    }
}

struct InfoSheet: View {
    @EnvironmentObject var state: AppState
    let ids: [String]
    @Environment(\.dismiss) private var dismiss
    @State private var values: [TagField: String] = [:]
    @State private var original: [TagField: String] = [:]
    @State private var compilation: Bool?
    @State private var originalCompilation: Bool?
    @State private var newCover: Data?
    @State private var kind: MediaKind = .music
    @State private var lyrics = ""
    @State private var originalLyrics = ""
    @State private var searchingLyrics = false

    let mixed = "‹різні›"
    var items: [LibItem] { ids.compactMap { state.copy.item($0) } }
    var isTV: Bool { kind == .tvShow }
    var isMovie: Bool { kind == .video }
    var isVideo: Bool { kind.isVideo }

    var body: some View {
        VStack(alignment: .leading, spacing: 14) {
            HStack(alignment: .top, spacing: 18) {
                VStack(spacing: 8) {
                    Group {
                        if isVideo && kind != .musicVideo {
                            // Постер фільму чи серіалу — вертикальний, 2:3, як в iTunes.
                            CoverView(path: items.first?.coverFile, data: newCover, size: 180, corner: 6)
                                .frame(width: 120, height: 180).clipped()
                        } else {
                            CoverView(path: items.first?.coverFile, data: newCover, size: 150, corner: 8)
                        }
                    }
                        .onTapGesture { if let d = AppState.pickImage() { newCover = d } }
                        .onDrop(of: ImageDrop.types, isTargeted: nil) { providers in
                            ImageDrop.load(providers) { newCover = $0 }
                            return true
                        }
                        .help("Клацни або перетягни картинку, щоб змінити обкладинку")
                    Button(isVideo && kind != .musicVideo ? "Змінити постер…" : "Змінити обкладинку…") { if let d = AppState.pickImage() { newCover = d } }.buttonStyle(.link)
                }
                VStack(alignment: .leading, spacing: 8) {
                    Text(items.count == 1 ? items[0].displayTitle : (isVideo ? "\(items.count) відео разом" : "\(items.count) пісень разом")).font(.title2.bold()).lineLimit(1)
                    if items.count > 1 {
                        Text("Те, що змінюєш, запишеться в кожну вибрану пісню. Поля «різні» лишаються як є.")
                            .font(.caption).foregroundStyle(.secondary)
                    }
                    if items.count == 1, let i = items.first {
                        Text([i.codecLabel, Fmt.duration(i.duration), Fmt.bytes(i.size), i.state == .added ? "ще не на iPod" : nil]
                                .compactMap { $0 }.joined(separator: " · "))
                            .font(.caption).foregroundStyle(.secondary)
                    }
                    Grid(alignment: .leading, horizontalSpacing: 10, verticalSpacing: 8) {
                        if kind == .podcast {
                            row(.album, label: "Подкаст")
                            if items.count == 1 { row(.title, label: "Назва випуску") }
                            row(.artist, label: "Автор")
                            row(.genre)
                            GridRow {
                                Text("Дата випуску").foregroundStyle(.secondary).gridColumnAlignment(.trailing)
                                field(.releaseDate, width: 120)
                            }
                            summaryRow
                        } else if kind == .audiobook {
                            if items.count == 1 { row(.title, label: "Назва книги") } else { row(.album, label: "Назва книги") }
                            row(.artist, label: "Автор")
                            row(.narrator)
                            row(.genre)
                            GridRow {
                                Text("Рік").foregroundStyle(.secondary).gridColumnAlignment(.trailing)
                                field(.year, width: 70)
                            }
                            summaryRow
                        } else {
                        if isTV {
                            row(.tvShow)
                            if items.count == 1 { row(.title, label: "Назва серії") }
                        } else if items.count == 1 { row(.title) }
                        if isMovie { row(.artist, label: "Режисер") }
                        else if !isTV {
                            row(.artist)
                            if kind != .musicVideo { row(.album); row(.albumArtist) }
                        }
                        row(.genre)
                        if !isVideo || isTV || kind == .musicVideo { trackRow }
                        GridRow {
                            Text("Рік").foregroundStyle(.secondary).gridColumnAlignment(.trailing)
                            field(.year, width: 70)
                        }
                        if isVideo { summaryRow }
                        }
                        typeRows
                    }
                }
            }
            if items.count == 1, kind == .music {
                VStack(alignment: .leading, spacing: 6) {
                    HStack {
                        Text("Текст пісні").foregroundStyle(.secondary)
                        Spacer()
                        Button(searchingLyrics ? "Шукаю…" : "Знайти текст") {
                            guard let i = items.first else { return }
                            searchingLyrics = true
                            Task {
                                let plain = i.tags.title.replacingOccurrences(of: #"\s*\((feat|ft)\.?[^)]*\)"#, with: "", options: [.regularExpression, .caseInsensitive])
                                if let t = await Lyrics.find(artist: i.tags.artist, title: plain, album: i.tags.album, duration: i.duration) { lyrics = t }
                                else { state.lyricsNote = "Тексту для «\(i.displayTitle)» не знайдено." }
                                searchingLyrics = false
                            }
                        }
                        .buttonStyle(.link).disabled(searchingLyrics)
                    }
                    TextEditor(text: $lyrics).font(.callout).frame(height: 110)
                        .overlay(RoundedRectangle(cornerRadius: 6).stroke(Color.secondary.opacity(0.25)))
                }
            }
            Text("Знаки, фіти й однакове написання перевіряються автоматично після збереження.")
                .font(.caption).foregroundStyle(.secondary)
            HStack {
                Spacer()
                Button("Скасувати") { dismiss() }.keyboardShortcut(.cancelAction)
                Button("Зберегти") { save(); dismiss() }.keyboardShortcut(.defaultAction).buttonStyle(.borderedProminent)
            }
        }
        .padding(22)
        .frame(width: 640)
        .onAppear(perform: load)
    }

    @ViewBuilder var trackRow: some View {
        GridRow {
            Text(isTV ? "Сезон / серія" : "Трек / диск").foregroundStyle(.secondary).gridColumnAlignment(.trailing)
            HStack {
                if isTV { field(.season, width: 60); field(.episode, width: 60) }
                else {
                    if items.count == 1 { field(.track, width: 50); Text("з").foregroundStyle(.secondary) } else { Text("треків").foregroundStyle(.secondary) }
                    field(.trackCount, width: 50)
                    Text("   диск").foregroundStyle(.secondary); field(.disc, width: 40); Text("з").foregroundStyle(.secondary); field(.discCount, width: 40)
                }
            }
        }
    }

    @ViewBuilder var summaryRow: some View {
        GridRow(alignment: .top) {
            Text("Опис").foregroundStyle(.secondary).gridColumnAlignment(.trailing)
            TextField(original[.summary] == mixed ? "різні" : "", text: Binding(get: { values[.summary] == mixed ? "" : values[.summary] ?? "" }, set: { new in
                let shown = values[.summary] == mixed ? "" : values[.summary] ?? ""
                if new != shown { values[.summary] = new }
            }), axis: .vertical)
            .lineLimit(3...6)
            .textFieldStyle(.roundedBorder)
        }
    }

    @ViewBuilder var typeRows: some View {
        GridRow {
            Text("Тип").foregroundStyle(.secondary).gridColumnAlignment(.trailing)
            Picker("", selection: $kind) {
                ForEach(MediaKind.allCases.filter { $0.isVideo == (items.first?.kind.isVideo ?? false) }) { Text($0.title).tag($0) }
            }
            .labelsHidden().frame(width: 180)
        }
        if kind == .music {
            GridRow {
                Text("").gridColumnAlignment(.trailing)
                Toggle("Збірка різних виконавців", isOn: Binding(get: { compilation ?? false }, set: { compilation = $0 }))
            }
        }
    }

    func row(_ f: TagField, label: String? = nil) -> some View {
        GridRow {
            Text(label ?? f.label).foregroundStyle(.secondary).gridColumnAlignment(.trailing)
            field(f, width: nil)
        }
    }

    func field(_ f: TagField, width: CGFloat?) -> some View {
        TextField(original[f] == mixed ? "різні" : "", text: Binding(get: { values[f] == mixed ? "" : values[f] ?? "" }, set: { new in
            // Поле «різні» лишається «різні», доки в ньому справді щось не написали.
            let shown = values[f] == mixed ? "" : values[f] ?? ""
            if new != shown { values[f] = new }
        }))
            .textFieldStyle(.roundedBorder)
            .frame(width: width)
    }

    func load() {
        let list = items
        kind = list.first?.kind ?? .music
        for f in TagField.allCases {
            let vs = Set(list.map { f.get($0.tags) })
            let v = vs.count == 1 ? vs.first! : mixed
            values[f] = v
            original[f] = v
        }
        let cs = Set(list.map(\.tags.compilation))
        compilation = cs.count == 1 ? cs.first : nil
        originalCompilation = compilation
        if list.count == 1, let i = list.first {
            lyrics = i.tags.lyrics
            originalLyrics = lyrics
            // Текст лежить у самому файлі на iPod: дочитуємо його, щоб показати.
            if lyrics.isEmpty, i.hasLyrics == true, let p = i.ipodPath, let m = state.iPodMount {
                Task {
                    let t = await TagReader.read(LyricsWriter.fileOnIPod(p, mount: m)).tags.lyrics
                    if lyrics.isEmpty { lyrics = t; originalLyrics = t }
                }
            }
        }
    }

    func save() {
        let changed = TagField.allCases.filter { f in
            guard values[f] != original[f], values[f] != mixed else { return false }
            // Порожнє значення в полі, де в пісень різні значення, — це «не чіпати», а не «стерти всім».
            if original[f] == mixed, (values[f] ?? "").trimmed.isEmpty { return false }
            return true
        }
        let comp = compilation != originalCompilation ? compilation : nil
        if !changed.isEmpty || comp != nil {
            state.editTags(ids, label: "Зміна тегів") { t in
                for f in changed { f.set(&t, values[f] ?? "") }
                if let c = comp { t.compilation = c }
            }
        }
        if let k = items.first?.kind, kind != k { state.setKind(ids, kind) }
        if let d = newCover { state.setCover(ids, data: d, wholeAlbum: items.count == 1) }
        if items.count == 1, lyrics != originalLyrics, let id = ids.first { state.setLyrics(id, lyrics) }
    }
}

/// Маленьке вікно з одним полем (назва збірки, плейлиста).
struct NameSheet: View {
    let title: String
    let prompt: String
    var initial: String = ""
    var onDone: (String) -> Void
    @Environment(\.dismiss) private var dismiss
    @State private var name = ""

    var body: some View {
        VStack(alignment: .leading, spacing: 12) {
            Text(title).font(.headline)
            TextField(prompt, text: $name).textFieldStyle(.roundedBorder).frame(width: 320)
            HStack {
                Spacer()
                Button("Скасувати") { dismiss() }.keyboardShortcut(.cancelAction)
                Button("Готово") { onDone(name); dismiss() }.keyboardShortcut(.defaultAction).disabled(name.trimmed.isEmpty)
            }
        }
        .padding(20)
        .onAppear { name = initial }
    }
}

/// Перелік змін автоперевірки.
struct PolishPreview: View {
    @EnvironmentObject var state: AppState
    @Environment(\.dismiss) private var dismiss

    var changes: [TagPolisher.Change] {
        var old: [String: TrackTags] = [:]
        for id in state.polishSuggestions.keys { if let i = state.copy.item(id) { old[id] = i.tags } }
        return TagPolisher.changes(from: old, to: state.polishSuggestions)
    }

    var body: some View {
        VStack(alignment: .leading, spacing: 10) {
            Text("Автоперевірка тегів").font(.title2.bold())
            Text("Ось що буде виправлено. Після виправлення все можна скасувати однією кнопкою.").foregroundStyle(.secondary)
            Table(changes) {
                TableColumn("Поле", value: \.field).width(120)
                TableColumn("Було", value: \.old)
                TableColumn("Стане", value: \.new)
            }
            .frame(minHeight: 320)
            HStack {
                Spacer()
                Button("Закрити") { dismiss() }.keyboardShortcut(.cancelAction)
                Button("Виправити все") { state.applySuggestions(); dismiss() }.keyboardShortcut(.defaultAction).buttonStyle(.borderedProminent)
            }
        }
        .padding(20)
        .frame(width: 760, height: 500)
    }
}

extension AppState {
    /// Перетягування треків усередині програми: «poddrop-items:id1\nid2».
    nonisolated static func itemIDs(fromDrag s: String) -> [String] {
        guard s.hasPrefix("poddrop-items:") else { return [] }
        return s.dropFirst("poddrop-items:".count).split(separator: "\n").map(String.init)
    }

    /// Теги з джерела (MusicBrainz, iTunes, Discogs) для треків у копії iPod.
    func applyTagSource(_ result: [String: TrackTags], cover: Data?) {
        guard !result.isEmpty else { return }
        pushUndo("Теги з інтернету")
        let known = knownArtists
        for (id, tags) in result {
            guard let i = copy.index(id) else { continue }
            let polished = TagPolisher.polish(tags, kind: copy.items[i].kind, known: known)
            if polished != copy.items[i].tags {
                copy.items[i].tags = polished
                if copy.items[i].state == .synced { copy.items[i].state = .modified }
            }
        }
        saveCopy()
        if let cover { setCover(Array(result.keys), data: cover) }
        if let first = result.keys.first { keepOpenedAlbum(containing: first) }
    }
}

// MARK: - ТВ-шоу: шоу → сезон → серії, як на iPod

struct TVShowsView: View {
    @EnvironmentObject var state: AppState
    var search: String = ""

    var episodes: [LibItem] { state.copy.items(of: .tvShow) }

    static func showName(_ i: LibItem) -> String {
        let s = i.tags.tvShow.trimmed
        return s.isEmpty ? "Без назви серіалу" : s
    }

    var shows: [(name: String, items: [LibItem])] {
        let k = search.normalizedKey
        let groups = Dictionary(grouping: episodes, by: Self.showName)
        return groups.map { ($0.key, $0.value) }
            .filter { k.isEmpty || $0.name.normalizedKey.contains(k) || $0.items.contains { $0.tags.title.normalizedKey.contains(k) } }
            .sorted { $0.name.localizedStandardCompare($1.name) == .orderedAscending }
    }

    var body: some View {
        if let name = state.openedAlbum {
            TVShowDetail(name: name, items: episodes.filter { Self.showName($0) == name })
        } else {
            List(shows, id: \.name) { show in
                HStack(spacing: 12) {
                    CoverView(path: show.items.first(where: { $0.coverFile != nil })?.coverFile, size: 60, corner: 4)
                        .frame(width: 40, height: 60).clipped()
                    VStack(alignment: .leading, spacing: 2) {
                        Text(show.name).font(.headline).lineLimit(1)
                        let seasons = Set(show.items.map(\.tags.season)).count
                        Text("\(seasons) \(Self.seasonWord(seasons)) · \(show.items.count) \(Self.episodeWord(show.items.count))")
                            .font(.caption).foregroundStyle(.secondary)
                    }
                    Spacer()
                    Image(systemName: "chevron.right").font(.caption).foregroundStyle(.tertiary)
                }
                .padding(.vertical, 3)
                .contentShape(Rectangle())
                .onTapGesture { state.openedAlbum = show.name }
            }
            .listStyle(.inset(alternatesRowBackgrounds: true))
            .overlay {
                if shows.isEmpty {
                    Text("Серіалів немає. Закинь серії у вкладці «Додати», вкажи серіал, сезон і серію.")
                        .foregroundStyle(.secondary).multilineTextAlignment(.center).padding()
                }
            }
        }
    }

    static func seasonWord(_ n: Int) -> String { Fmt.plural(n, "сезон", "сезони", "сезонів") }
    static func episodeWord(_ n: Int) -> String { Fmt.plural(n, "серія", "серії", "серій") }
}

struct TVShowDetail: View {
    @EnvironmentObject var state: AppState
    let name: String
    let items: [LibItem]
    @State private var season: Int? = nil
    @State private var infoFor: [String] = []

    var seasons: [Int] { Array(Set(items.map(\.tags.season))).sorted() }
    var shown: [LibItem] {
        items.filter { season == nil || $0.tags.season == season }
            .sorted { ($0.tags.season, $0.tags.episode, $0.tags.title) < ($1.tags.season, $1.tags.episode, $1.tags.title) }
    }

    var body: some View {
        VStack(alignment: .leading, spacing: 0) {
            Button { state.openedAlbum = nil } label: { Label("Усі серіали", systemImage: "chevron.left").labelStyle(.titleAndIcon) }
                .buttonStyle(.borderless).keyboardShortcut(.cancelAction)
                .padding(.horizontal, 20).padding(.top, 10)
            HStack(alignment: .top, spacing: 18) {
                CoverView(path: items.first(where: { $0.coverFile != nil })?.coverFile, size: 150, corner: 6)
                    .frame(width: 100, height: 150).clipped()
                VStack(alignment: .leading, spacing: 6) {
                    Text(name).font(.largeTitle.bold()).lineLimit(2)
                    Text("\(seasons.count) \(TVShowsView.seasonWord(seasons.count)) · \(items.count) \(TVShowsView.episodeWord(items.count))")
                        .font(.callout).foregroundStyle(.secondary)
                    if seasons.count > 1 {
                        Picker("", selection: $season) {
                            Text("Усі сезони").tag(Int?.none)
                            ForEach(seasons, id: \.self) { s in Text(s > 0 ? "Сезон \(s)" : "Без сезону").tag(Int?.some(s)) }
                        }
                        .pickerStyle(.segmented).labelsHidden().frame(maxWidth: 420)
                    }
                }
                Spacer()
                Button { infoFor = items.map(\.id) } label: { Label("Редагувати серіал…", systemImage: "pencil") }
            }
            .padding(.horizontal, 20).padding(.top, 8).padding(.bottom, 16)
            Divider()
            ItemsTable(items: shown, kind: .tvShow, keepOrder: true)
        }
        .sheet(isPresented: Binding(get: { !infoFor.isEmpty }, set: { if !$0 { infoFor = [] } })) {
            InfoSheet(ids: infoFor)
        }
    }
}
