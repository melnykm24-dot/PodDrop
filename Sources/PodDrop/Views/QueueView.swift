import SwiftUI

struct QueueView: View {
    @EnvironmentObject var state: AppState
    @State private var selection = Set<UUID>()
    @State private var confirmDelete: [UUID] = []
    @State private var bulkEdit: [UUID] = []

    func targets(_ id: UUID) -> [UUID] { selection.contains(id) ? Array(selection) : [id] }
    var selectedQueued: [UUID] { selection.filter { state.record($0)?.location == .queued } }
    var selectedMac: [UUID] { selection.filter { state.record($0)?.location == .onlyMac } }

    var body: some View {
        VStack(alignment: .leading, spacing: 0) {
            HStack {
                VStack(alignment: .leading, spacing: 2) {
                    Text("Черга на iPod").font(.title2.bold())
                    Text(state.iPodConnected
                         ? "iPod підключено. Черга закидається сама, або натисни кнопку."
                         : "Готуй треки, коли iPod не підключений. Щойно підключиш, усе закинеться саме в потрібні плейлисти і збірки.")
                        .font(.callout).foregroundStyle(.secondary)
                }
                Spacer()
                Button {
                    Task { await state.syncQueue() }
                } label: { Label(state.canEditIPod || !state.iPodConnected ? "Закинути зараз" : "Підготувати для iPod", systemImage: "arrow.down.to.line") }
                .buttonStyle(.borderedProminent)
                .disabled(!state.iPodConnected || state.queued.isEmpty || state.isSyncing)
            }
            .padding(16)

            if state.transferPending {
                VStack(alignment: .leading, spacing: 8) {
                    Label("Залишився один крок у «Музиці»", systemImage: "hand.point.right.fill").font(.headline)
                    Text("1. У «Музиці» відкрито плейлист «\(AppState.transferPlaylist)».\n2. Натисни в ньому ⌘A, щоб вибрати всі треки.\n3. Перетягни їх на iPod у бічній панелі «Музики».\nКоли копіювання закінчиться, PodDrop сам побачить треки на iPod, позначить їх і прибере з Мака.")
                        .font(.callout)
                    HStack {
                        Button("Відкрити «Музику»") { Task { await state.prepareManualTransfer() } }
                        Button("Перевірити, що закинулось") { Task { await state.verifyManualTransfer() } }
                            .buttonStyle(.borderedProminent)
                        Button("Скасувати") { state.transferPending = false }
                    }
                }
                .padding(12)
                .background(RoundedRectangle(cornerRadius: 8).fill(Color.accentColor.opacity(0.1)))
                .padding(.horizontal, 16).padding(.bottom, 10)
            }

            SpaceMeter(adding: state.queuedSize).padding(.horizontal, 16).padding(.bottom, 10)

            // Дії з вибраними треками (вибір: ⌘-клік, ⇧-клік, ⌘A).
            HStack(spacing: 8) {
                Text(selection.isEmpty ? "Вибери треки (⌘ або ⇧ + клік, ⌘A — усі)" : "Вибрано: \(selection.count)")
                    .font(.callout).foregroundStyle(.secondary)
                Spacer()
                Button("Вибрати всі") { selection = Set(state.queued.map(\.id) + state.onlyMac.map(\.id)) }
                    .disabled(state.queued.isEmpty && state.onlyMac.isEmpty)
                Button { state.moveToMacOnly(selectedQueued); selection.subtract(selectedQueued) } label: { Label("Прибрати з черги", systemImage: "tray.and.arrow.up") }
                    .disabled(selectedQueued.isEmpty).help("Лишити тільки на Маку, на iPod не закидати")
                Button { state.enqueue(selectedMac) } label: { Label("У чергу", systemImage: "tray.and.arrow.down") }
                    .disabled(selectedMac.isEmpty)
                Button { bulkEdit = Array(selection) } label: { Label("Змінити теги…", systemImage: "pencil") }
                    .disabled(selection.isEmpty)
                Button(role: .destructive) { confirmDelete = Array(selection) } label: { Label("Видалити зовсім", systemImage: "trash") }
                    .disabled(selection.isEmpty)
            }
            .controlSize(.small)
            .padding(.horizontal, 16).padding(.bottom, 8)

            List(selection: $selection) {
                Section("У черзі (\(state.queued.count))") {
                    ForEach(state.queued) { rec in
                        TrackLine(rec: rec)
                            .tag(rec.id)
                            .contextMenu {
                                Button("Прибрати з черги (лишити тільки на Маку)") { state.moveToMacOnly(targets(rec.id)) }
                                Button("Змінити теги…") { bulkEdit = targets(rec.id) }
                                Button("Змінити обкладинку альбому…") { state.chooseAlbumCover(for: targets(rec.id)) }
                                Divider()
                                Button("Видалити зовсім…", role: .destructive) { confirmDelete = targets(rec.id) }
                            }
                    }
                }
                if !state.onlyMac.isEmpty {
                    Section("Тільки на Маку (\(state.onlyMac.count))") {
                        ForEach(state.onlyMac) { rec in
                            TrackLine(rec: rec)
                                .tag(rec.id)
                                .contextMenu {
                                    Button("Поставити в чергу на iPod") { state.enqueue(targets(rec.id)) }
                                    Button("Змінити теги…") { bulkEdit = targets(rec.id) }
                                    Button("Змінити обкладинку альбому…") { state.chooseAlbumCover(for: targets(rec.id)) }
                                    Divider()
                                    Button("Видалити зовсім…", role: .destructive) { confirmDelete = targets(rec.id) }
                                }
                        }
                    }
                }
            }
            .listStyle(.inset(alternatesRowBackgrounds: true))
            .onDeleteCommand { if !selection.isEmpty { confirmDelete = Array(selection) } }
            .confirmationDialog("Видалити зовсім \(confirmDelete.count) трек(ів)?", isPresented: Binding(get: { !confirmDelete.isEmpty }, set: { if !$0 { confirmDelete = [] } })) {
                Button("Видалити", role: .destructive) {
                    let ids = confirmDelete
                    confirmDelete = []
                    selection.subtract(ids)
                    Task { await state.deleteFromMac(ids) }
                }
            } message: {
                Text("Треки зникнуть з черги і з бібліотеки «Музики», а готові файли підуть у Кошик, звідки їх можна повернути. Файли, які ти кидав у програму, лишаться на місці.")
            }
            .overlay {
                if state.queued.isEmpty && state.onlyMac.isEmpty {
                    Text("Черга порожня").foregroundStyle(.secondary)
                }
            }
        }
        .sheet(isPresented: Binding(get: { !bulkEdit.isEmpty }, set: { if !$0 { bulkEdit = [] } })) {
            BulkTagEditor(ids: bulkEdit)
        }
    }
}

struct TrackLine: View {
    var rec: TrackRecord
    var body: some View {
        HStack(spacing: 10) {
            CoverView(path: rec.coverFile, size: 36)
            VStack(alignment: .leading, spacing: 2) {
                Text(rec.displayTitle).lineLimit(1)
                Text([rec.tags.artist, rec.tags.album].filter { !$0.isEmpty }.joined(separator: " · "))
                    .font(.caption).foregroundStyle(.secondary).lineLimit(1)
                if let e = rec.lastError { Text(e).font(.caption2).foregroundStyle(.red).lineLimit(2) }
            }
            Spacer()
            if !rec.playlists.isEmpty {
                Label(rec.playlists.joined(separator: ", "), systemImage: "music.note.list").font(.caption2).foregroundStyle(.secondary)
            }
            if rec.kind != .music { Text(rec.kind.title).font(.caption2).foregroundStyle(.secondary) }
            Text(Fmt.bytes(rec.fileSize)).font(.caption2.monospacedDigit()).foregroundStyle(.secondary)
            LocationBadge(location: rec.location)
        }
    }
}

/// Зміна тегів одразу для кількох треків. Поля, які лишаєш порожніми, не змінюються.
struct BulkTagEditor: View {
    @EnvironmentObject var state: AppState
    @Environment(\.dismiss) private var dismiss
    let ids: [UUID]
    @State private var title = ""
    @State private var artist = ""
    @State private var album = ""
    @State private var albumArtist = ""
    @State private var year = ""
    @State private var genre = ""
    @State private var cover: Data?

    var single: TrackRecord? { ids.count == 1 ? state.record(ids[0]) : nil }

    var body: some View {
        VStack(alignment: .leading, spacing: 12) {
            Text(ids.count == 1 ? "Теги треку" : "Теги для \(ids.count) треків").font(.headline)
            if ids.count > 1 {
                Text("Заповни тільки те, що треба змінити. Порожні поля лишаться як є.").font(.caption).foregroundStyle(.secondary)
            }
            HStack(alignment: .top, spacing: 16) {
                VStack(spacing: 6) {
                    CoverView(path: single?.coverFile, data: cover, size: 120, corner: 6)
                        .onTapGesture { if let d = AppState.pickImage() { cover = d } }
                        .onDrop(of: ImageDrop.types, isTargeted: nil) { p in ImageDrop.load(p) { cover = $0 }; return true }
                    Button("Обкладинка…") { if let d = AppState.pickImage() { cover = d } }
                }
                Form {
                    if ids.count == 1 { TextField("Назва", text: $title) }
                    TextField("Виконавець", text: $artist)
                    TextField("Альбом", text: $album)
                    TextField("Виконавець альбому", text: $albumArtist)
                    TextField("Рік", text: $year)
                    TextField("Жанр", text: $genre)
                }
            }
            Text("Зміни запишуться у файли, у «Музику» і на iPod (якщо iPod не підключений — при наступному підключенні).")
                .font(.caption).foregroundStyle(.secondary)
            HStack {
                Spacer()
                Button("Скасувати") { dismiss() }
                Button("Зберегти") {
                    state.bulkEditTags(ids, title: title, artist: artist, album: album, albumArtist: albumArtist, year: year, genre: genre, cover: cover)
                    dismiss()
                }
                .keyboardShortcut(.defaultAction)
            }
        }
        .padding(20)
        .frame(width: 560)
        .onAppear {
            if let r = single {
                title = r.tags.title; artist = r.tags.artist; album = r.tags.album
                albumArtist = r.tags.albumArtist; year = r.tags.year; genre = r.tags.genre
            }
        }
    }
}
