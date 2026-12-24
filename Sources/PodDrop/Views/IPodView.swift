import SwiftUI

/// Вікно iPod: плейлисти, збірки й треки на плеєрі. Без iPod показується список з останнього підключення.
struct IPodView: View {
    @EnvironmentObject var state: AppState
    @State private var scope: Scope = .all
    @State private var selection = Set<String>()
    @State private var search = ""
    @State private var newPlaylist = ""
    @State private var askingPlaylist = false
    @State private var confirmDelete: [String] = []
    @State private var macDelete: [UUID] = []
    @State private var macSelection = Set<UUID>()
    @State private var checking = false

    var notConnectedReason: String {
        let vol = IPodMonitor.iPodVolume()
        if let err = state.musicError {
            if err.contains("дозволу") || err.contains("-1743") { return "iPod підключено, але PodDrop не має дозволу керувати «Музикою»." }
            return "«Музика» не відповідає PodDrop: \(err)"
        }
        if let v = vol { return "iPod «\(v.lastPathComponent)» підключено як диск, але «Музика» не передає його програмі. Натисни «Перевірити ще раз»." }
        return "iPod не видно. Підключи його кабелем і зачекай, поки він з'явиться в «Музиці»."
    }
    @State private var renaming: String?
    @State private var renameText = ""

    enum Scope: Hashable {
        case all, onlyMac, playlist(String), compilation(String)
    }

    var snap: IPodSnapshot? { state.db.lastSnapshot }
    var currentPlaylist: String? { if case .playlist(let p) = scope { return p }; return nil }
    var canEdit: Bool { state.canEditIPod && !state.isSyncing }

    var body: some View {
        HSplitView {
            sidebar.frame(minWidth: 200, idealWidth: 230, maxWidth: 300)
            VStack(spacing: 0) {
                header
                Divider()
                content
            }
            .frame(minWidth: 480)
        }
        .alert("Новий плейлист на iPod", isPresented: $askingPlaylist) {
            TextField("Назва", text: $newPlaylist)
            Button("Створити") { let n = newPlaylist; newPlaylist = ""; Task { await state.createIPodPlaylist(n) } }
            Button("Скасувати", role: .cancel) { newPlaylist = "" }
        }
        .alert("Перейменувати плейлист", isPresented: Binding(get: { renaming != nil }, set: { if !$0 { renaming = nil } })) {
            TextField("Назва", text: $renameText)
            Button("Готово") { if let old = renaming { let n = renameText; Task { await state.renameIPodPlaylist(old, to: n) } }; renaming = nil }
            Button("Скасувати", role: .cancel) { renaming = nil }
        }
        .confirmationDialog("Видалити з Мака \(macDelete.count) трек(ів)?", isPresented: Binding(get: { !macDelete.isEmpty }, set: { if !$0 { macDelete = [] } })) {
            Button("Видалити", role: .destructive) { let ids = macDelete; macDelete = []; macSelection.subtract(ids); Task { await state.deleteFromMac(ids) } }
        } message: {
            Text("Трек зникне з бібліотеки «Музики», а готовий файл піде в Кошик, звідки його можна повернути.")
        }
        .confirmationDialog("Видалити з iPod \(confirmDelete.count) трек(ів)?", isPresented: Binding(get: { !confirmDelete.isEmpty }, set: { if !$0 { confirmDelete = [] } })) {
            Button("Видалити з iPod", role: .destructive) {
                let ids = confirmDelete
                confirmDelete = []
                Task { await state.deleteFromIPod(ids) }
            }
            Button("Видалити зовсім (і з Мака)", role: .destructive) {
                let ids = confirmDelete
                confirmDelete = []
                Task { await state.deleteEverywhere(ids) }
            }
        } message: {
            Text("Якщо файлів уже немає на Маку, ці треки зникнуть назовсім.")
        }
    }

    // MARK: - Бічна панель

    var sidebar: some View {
        List(selection: Binding<Scope?>(get: { scope }, set: { if let s = $0 { scope = s; selection = [] } })) {
            Section("iPod") {
                Label("Усі треки (\(snap?.tracks.count ?? 0))", systemImage: "music.note").tag(Scope.all)
                Label("Тільки на Маку (\(state.onlyMac.count))", systemImage: "laptopcomputer").tag(Scope.onlyMac)
            }
            Section("Плейлисти") {
                ForEach(snap?.playlists ?? []) { pl in
                    Label(pl.name, systemImage: "music.note.list")
                        .tag(Scope.playlist(pl.name))
                        .dropDestination(for: String.self) { ids, _ in
                            guard canEdit else { return false }
                            let from = currentPlaylist
                            Task { for id in ids { await state.moveTrack(id, from: from == pl.name ? nil : from, to: pl.name) } }
                            return true
                        }
                        .contextMenu {
                            Button("Перейменувати…") { renameText = pl.name; renaming = pl.name }.disabled(!canEdit)
                            Button("Видалити плейлист (треки лишаться)", role: .destructive) { Task { await state.deleteIPodPlaylist(pl.name) } }.disabled(!canEdit)
                        }
                }
                Button { askingPlaylist = true } label: { Label("Новий плейлист", systemImage: "plus") }
                    .buttonStyle(.borderless).disabled(!canEdit)
            }
            Section("Збірки") {
                ForEach(compilationNames, id: \.self) { name in
                    Label(name, systemImage: "square.stack")
                        .tag(Scope.compilation(name))
                        .dropDestination(for: String.self) { ids, _ in
                            addToCompilation(ids, name: name)
                            return true
                        }
                }
            }
        }
        .listStyle(.sidebar)
    }

    var compilationNames: [String] {
        let fromApp = state.db.compilations.map(\.name)
        let fromIPod = snap.map { Array($0.compilations.keys) } ?? []
        return Array(Set(fromApp + fromIPod)).sorted { $0.localizedStandardCompare($1) == .orderedAscending }
    }

    // MARK: - Шапка

    var header: some View {
        VStack(alignment: .leading, spacing: 8) {
            HStack {
                Image(systemName: "ipod").font(.system(size: 30))
                VStack(alignment: .leading, spacing: 2) {
                    Text(snap?.name ?? state.iPodName ?? state.iPodDisk?.lastPathComponent ?? "iPod").font(.title2.bold())
                    Text(state.canEditIPod ? "Підключено. Перетягуй треки на плейлисти й збірки зліва." : state.iPodConnected ? "Підключено як диск: вміст видно, зміни — через «Музику»." :
                            (snap == nil ? "Ще жодного разу не підключався." : "Не підключено. Видно список з останнього підключення, змінювати можна, коли iPod підключений."))
                        .font(.callout).foregroundStyle(.secondary)
                }
                Spacer()
                TextField("Пошук", text: $search).textFieldStyle(.roundedBorder).frame(width: 180)
                Button { Task { await state.refreshIPod() } } label: { Image(systemName: "arrow.clockwise") }
                    .help("Оновити (⌘R)").disabled(!state.iPodConnected)
            }
            SpaceMeter(adding: state.queuedSize)
            if state.iPodConnected && !state.canEditIPod {
                HStack(alignment: .top, spacing: 8) {
                    Image(systemName: "info.circle.fill").foregroundStyle(Color.accentColor)
                    Text("iPod підключено як диск. Його вміст програма читає прямо з iPod. Змінювати iPod на сучасній macOS може лише «Музика», тому закидаєш треки перетягуванням: у «Черзі» натисни «Підготувати для iPod», далі все перевіряється й прибирається з Мака само. Видаляти й переносити треки на самому iPod — у «Музиці», вибравши iPod у бічній панелі.")
                        .font(.callout)
                }
                .padding(10)
                .background(RoundedRectangle(cornerRadius: 8).fill(Color.accentColor.opacity(0.08)))
            }
            if !state.iPodConnected {
                VStack(alignment: .leading, spacing: 6) {
                    HStack(spacing: 8) {
                        Image(systemName: "exclamationmark.triangle.fill").foregroundStyle(.orange)
                        Text(notConnectedReason).font(.callout)
                        Spacer()
                    }
                    HStack {
                        Button(checking ? "Перевіряю…" : "Перевірити ще раз") {
                            checking = true
                            Task { await state.diagnoseIPod(); checking = false }
                        }
                        .disabled(checking)
                        Button("Дозволи «Автоматизація»…") { state.openAutomationSettings() }
                        Spacer()
                    }
                    if let d = state.iPodDiagnostics {
                        Text(d).font(.caption).foregroundStyle(.secondary).textSelection(.enabled)
                    }
                }
                .padding(10)
                .background(RoundedRectangle(cornerRadius: 8).fill(Color.orange.opacity(0.08)))
            }
        }
        .padding(14)
    }

    // MARK: - Список треків

    var tracks: [IPodTrack] {
        guard let snap else { return [] }
        var list: [IPodTrack]
        switch scope {
        case .all, .onlyMac: list = snap.tracks
        case .playlist(let name):
            let byID = Dictionary(snap.tracks.map { ($0.persistentID, $0) }, uniquingKeysWith: { a, _ in a })
            list = (snap.playlists.first { $0.name == name }?.trackIDs ?? []).compactMap { byID[$0] }
        case .compilation(let name):
            list = snap.tracks.filter { $0.album == name }
        }
        if !search.trimmed.isEmpty {
            let k = search.normalizedKey
            list = list.filter { ($0.name + $0.artist + $0.album).normalizedKey.contains(k) }
        }
        return list
    }

    @ViewBuilder var content: some View {
        if scope == .onlyMac {
            List(selection: $macSelection) {
                ForEach(state.onlyMac) { rec in
                    TrackLine(rec: rec).tag(rec.id).contextMenu {
                        let ids = macSelection.contains(rec.id) ? Array(macSelection) : [rec.id]
                        Button("Закинути на iPod") { state.enqueue(ids) }
                        Button("Видалити зовсім…", role: .destructive) { macDelete = ids }
                    }
                }
            }
            .onDeleteCommand { if !macSelection.isEmpty { macDelete = Array(macSelection) } }
            .overlay { if state.onlyMac.isEmpty { Text("Усе, що є на Маку, вже на iPod").foregroundStyle(.secondary) } }
            HStack {
                Spacer()
                if !macSelection.isEmpty {
                    Button("Закинути вибрані (\(macSelection.count))") { state.enqueue(Array(macSelection)) }
                    Button("Видалити вибрані…", role: .destructive) { macDelete = Array(macSelection) }
                }
                Button("Закинути все на iPod") { state.enqueue(state.onlyMac.map(\.id)) }
                    .disabled(state.onlyMac.isEmpty)
            }
            .padding(10)
        } else {
            List(selection: $selection) {
                ForEach(tracks) { t in
                    IPodTrackRow(track: t, record: t.matchedRecordID.flatMap { state.record($0) })
                        .tag(t.persistentID)
                        .draggable(t.persistentID)
                        .contextMenu { menu(for: t) }
                }
            }
            .listStyle(.inset(alternatesRowBackgrounds: true))
            .overlay { if tracks.isEmpty { Text(snap == nil ? "Підключи iPod" : "Тут порожньо").foregroundStyle(.secondary) } }
            .onDeleteCommand { if canEdit && !selection.isEmpty { confirmDelete = Array(selection) } }
        }
    }

    @ViewBuilder func menu(for t: IPodTrack) -> some View {
        let ids = selection.contains(t.persistentID) ? Array(selection) : [t.persistentID]
        Menu("Додати в плейлист") {
            ForEach(snap?.playlists ?? []) { pl in
                Button(pl.name) { Task { for id in ids { await state.moveTrack(id, from: nil, to: pl.name) } } }
            }
        }
        .disabled(!canEdit)
        if let name = currentPlaylist {
            Button("Прибрати з плейлиста «\(name)»") { Task { for id in ids { await state.removeFromPlaylist(id, playlist: name) } } }
                .disabled(!canEdit)
        }
        Menu("Перенести в збірку") {
            ForEach(state.db.compilations) { c in
                Button(c.name) { addToCompilation(ids, name: c.name) }
            }
            Divider()
            Button("Нова збірка з вибраних…") {
                let cid = state.createCompilation("Нова збірка")
                state.addTracks(ids.compactMap { id in snap?.tracks.first { $0.persistentID == id }.map { state.ensureRecord(for: $0) } }, to: cid)
                state.section = .compilations
            }
        }
        Button("Змінити обкладинку альбому…") {
            let recIDs = ids.compactMap { id in snap?.tracks.first { $0.persistentID == id }.map { state.ensureRecord(for: $0) } }
            state.chooseAlbumCover(for: recIDs)
        }
        .disabled(!canEdit)
        Divider()
        Button("Прибрати з iPod, лишити на Маку") { Task { await state.removeFromIPodKeepMac(ids) } }
            .disabled(!canEdit)
        Button("Видалити з iPod…", role: .destructive) { confirmDelete = ids }
            .disabled(!canEdit)
    }

    func addToCompilation(_ ids: [String], name: String) {
        guard let snap else { return }
        let cid = state.db.compilations.first { $0.name == name }?.id ?? state.createCompilation(name)
        let recIDs = ids.compactMap { id in snap.tracks.first { $0.persistentID == id }.map { state.ensureRecord(for: $0) } }
        state.addTracks(recIDs, to: cid)
    }
}

struct IPodTrackRow: View {
    var track: IPodTrack
    var record: TrackRecord?

    var body: some View {
        HStack(spacing: 10) {
            CoverView(path: record?.coverFile, size: 32)
            VStack(alignment: .leading, spacing: 1) {
                HStack(spacing: 5) {
                    Text(track.name).lineLimit(1)
                    if track.compilation { Image(systemName: "square.stack").font(.caption2).foregroundStyle(.secondary) }
                }
                Text([track.artist, track.album].filter { !$0.isEmpty }.joined(separator: " · "))
                    .font(.caption).foregroundStyle(.secondary).lineLimit(1)
            }
            Spacer()
            if record?.needsTagSync == true {
                Image(systemName: "arrow.triangle.2.circlepath").foregroundStyle(.orange).help("Нові теги запишуться при підключенні")
            }
            if let r = record, r.processedPath != nil {
                Label("є і на Маку", systemImage: "laptopcomputer").font(.caption2).foregroundStyle(.blue)
            } else {
                Label("тільки на iPod", systemImage: "ipod").font(.caption2).foregroundStyle(.secondary)
            }
            Text(Fmt.duration(track.duration / 1)).font(.caption.monospacedDigit()).foregroundStyle(.secondary).frame(width: 50, alignment: .trailing)
        }
    }
}
