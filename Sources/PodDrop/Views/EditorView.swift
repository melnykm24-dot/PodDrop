import SwiftUI

/// Редактор тегів у дусі Mp3tag: таблиця всіх треків, панель тегів зліва, правка кількох треків разом,
/// джерела тегів, дії й перейменування.
struct EditorView: View {
    @EnvironmentObject var state: AppState
    @State private var selection = Set<UUID>()
    @State private var sortOrder = [KeyPathComparator(\Row.sortKey)]
    @State private var search = ""
    @State private var showSources = false
    @State private var replaceSheet = false
    @State private var filenameSheet = false
    @State private var renameSheet = false
    @State private var confirmDelete = false

    struct Row: Identifiable {
        let id: UUID
        let title, artist, album, albumArtist, year, genre, file, location: String
        let track, disc: Int
        let sortKey: String
    }

    var rows: [Row] {
        let k = search.normalizedKey
        let list = state.db.tracks.filter { r in
            k.isEmpty || (r.tags.title + r.tags.artist + r.tags.album + r.tags.albumArtist).normalizedKey.contains(k)
        }.map { r in
            Row(id: r.id, title: r.displayTitle, artist: r.tags.artist, album: r.tags.album, albumArtist: r.tags.albumArtist,
                year: r.tags.year, genre: r.tags.genre,
                file: (r.processedPath ?? r.sourcePath).map { URL(fileURLWithPath: $0).lastPathComponent } ?? "—",
                location: LocationBadge(location: r.location).info.text, track: r.tags.trackNumber, disc: r.tags.discNumber,
                sortKey: String(format: "%@|%@|%03d|%03d", r.tags.albumArtist.isEmpty ? r.tags.artist : r.tags.albumArtist, r.tags.album, r.tags.discNumber, r.tags.trackNumber))
        }
        return list.sorted(using: sortOrder)
    }

    var selectedIDs: [UUID] { rows.map(\.id).filter { selection.contains($0) } }

    var body: some View {
        HSplitView {
            TagPanel(ids: selectedIDs)
                .frame(minWidth: 260, idealWidth: 290, maxWidth: 360)
            VStack(spacing: 0) {
                toolbar
                Divider()
                Table(rows, selection: $selection, sortOrder: $sortOrder) {
                    TableColumn("Назва", value: \.title)
                    TableColumn("Виконавець", value: \.artist)
                    TableColumn("Альбом", value: \.album)
                    TableColumn("Вик. альбому", value: \.albumArtist)
                    TableColumn("Рік", value: \.year).width(50)
                    TableColumn("Трек", value: \.track) { r in Text(r.track > 0 ? "\(r.track)" : "") }.width(45)
                    TableColumn("Диск", value: \.disc) { r in Text(r.disc > 0 ? "\(r.disc)" : "") }.width(45)
                    TableColumn("Жанр", value: \.genre)
                    TableColumn("Де", value: \.location).width(110)
                    TableColumn("Файл", value: \.file)
                }
                .contextMenu(forSelectionType: UUID.self) { ids in
                    let t = ids.isEmpty ? selectedIDs : Array(ids)
                    Button("Джерела тегів…") { selection = Set(t); showSources = true }
                    Button("Змінити обкладинку…") { state.chooseAlbumCover(for: t) }
                    Button("Поставити в чергу на iPod") { state.enqueue(t) }
                    Divider()
                    Button("Видалити з Мака…", role: .destructive) { selection = Set(t); confirmDelete = true }
                }
                .overlay { if state.db.tracks.isEmpty { Text("Тут з'являться всі оброблені треки").foregroundStyle(.secondary) } }
                Divider()
                HStack {
                    Text("Треків: \(rows.count)\(selection.isEmpty ? "" : ", вибрано: \(selection.count)")").font(.caption).foregroundStyle(.secondary)
                    Spacer()
                }
                .padding(.horizontal, 10).padding(.vertical, 5)
            }
        }
        .sheet(isPresented: $showSources) {
            TagSourcesView(targets: selectedIDs.compactMap { id in state.record(id).map { TagTarget(id: id, tags: $0.tags, duration: $0.duration) } }) { result, cover in
                state.applyTagSource(result, cover: cover)
            }
        }
        .sheet(isPresented: $replaceSheet) { ReplaceSheet(ids: selectedIDs) }
        .sheet(isPresented: $filenameSheet) { FilenameToTagSheet(ids: selectedIDs) }
        .sheet(isPresented: $renameSheet) { RenameSheet(ids: selectedIDs) }
        .confirmationDialog("Видалити з Мака \(selection.count) трек(ів)?", isPresented: $confirmDelete) {
            Button("Видалити", role: .destructive) { let ids = selectedIDs; selection = []; Task { await state.deleteFromMac(ids) } }
        } message: {
            Text("Треки, що вже на iPod, лишаться на iPod. Готові файли підуть у Кошик.")
        }
    }

    var toolbar: some View {
        HStack(spacing: 8) {
            Button { showSources = true } label: { Label("Джерела тегів…", systemImage: "magnifyingglass.circle") }
                .disabled(selection.isEmpty)
            Menu {
                Menu("Регістр") {
                    ForEach(CaseMode.allCases) { m in
                        Button(m.rawValue) { state.changeCase(selectedIDs, fields: [.title, .artist, .album, .albumArtist], mode: m) }
                    }
                }
                Button("Замінити текст…") { replaceSheet = true }
                Button("Пронумерувати треки (у порядку таблиці)") { state.autoNumber(selectedIDs) }
                Divider()
                Button("Теги з назви файлу…") { filenameSheet = true }
                Button("Перейменувати файли за тегами…") { renameSheet = true }
                Divider()
                Menu("Очистити поле") {
                    ForEach(TagField.allCases) { f in Button(f.label) { state.clearField(selectedIDs, field: f) } }
                }
                Button("Прибрати обкладинку") { state.removeCover(selectedIDs) }
                Button("Зберегти обкладинку у файл…") { if let id = selectedIDs.first { state.exportCover(id) } }
            } label: { Label("Дії", systemImage: "wand.and.stars") }
            .disabled(selection.isEmpty)
            .fixedSize()
            Spacer()
            Button("Вибрати всі") { selection = Set(rows.map(\.id)) }
            TextField("Фільтр", text: $search).textFieldStyle(.roundedBorder).frame(width: 200)
        }
        .padding(8)
    }
}

/// Панель тегів зліва (як у Mp3tag). Для кількох треків показує «‹різні›», порожнє поле не змінює нічого.
struct TagPanel: View {
    @EnvironmentObject var state: AppState
    let ids: [UUID]
    @State private var values: [TagField: String] = [:]
    @State private var original: [TagField: String] = [:]
    @State private var compilation: Bool?
    @State private var originalCompilation: Bool?

    let mixed = "‹різні›"
    var records: [TrackRecord] { ids.compactMap { state.record($0) } }
    var dirty: Bool { values != original || compilation != originalCompilation }

    var body: some View {
        ScrollView {
            VStack(alignment: .leading, spacing: 10) {
                if records.isEmpty {
                    Text("Вибери треки в таблиці, щоб правити теги. ⌘ або ⇧ з кліком — кілька, ⌘A — усі.")
                        .font(.callout).foregroundStyle(.secondary).padding(.top, 20)
                } else {
                    coverBox
                    ForEach(TagField.allCases.filter { $0 != .lyrics }) { f in
                        VStack(alignment: .leading, spacing: 2) {
                            Text(f.label).font(.caption).foregroundStyle(.secondary)
                            TextField(original[f] == nil ? mixed : "", text: Binding(get: { values[f] ?? "" }, set: { values[f] = $0 }))
                                .textFieldStyle(.roundedBorder)
                        }
                    }
                    Toggle("Збірка різних виконавців", isOn: Binding(get: { compilation ?? false }, set: { compilation = $0 }))
                        .toggleStyle(.checkbox)
                    if records.count == 1 {
                        Text(TagField.lyrics.label).font(.caption).foregroundStyle(.secondary)
                        TextEditor(text: Binding(get: { values[.lyrics] ?? "" }, set: { values[.lyrics] = $0 }))
                            .font(.caption).frame(height: 110).overlay(RoundedRectangle(cornerRadius: 4).stroke(.separator))
                    }
                    HStack {
                        Button("Скасувати") { load() }.disabled(!dirty)
                        Spacer()
                        Button("Зберегти") { save() }.keyboardShortcut("s", modifiers: .command).buttonStyle(.borderedProminent).disabled(!dirty)
                    }
                }
            }
            .padding(12)
        }
        .onAppear { load() }
        .onChange(of: ids) { _ in load() }
    }

    var coverBox: some View {
        let covers = Set(records.map { $0.coverFile ?? "" })
        let path = covers.count == 1 ? records.first?.coverFile : nil
        return HStack(alignment: .top, spacing: 10) {
            CoverView(path: path, size: 110, corner: 6)
                .overlay { if covers.count > 1 { Text(mixed).font(.caption).padding(4).background(.ultraThinMaterial, in: Capsule()) } }
                .onTapGesture { state.chooseAlbumCover(for: ids) }
                .onDrop(of: ImageDrop.types, isTargeted: nil) { p in ImageDrop.load(p) { state.setAlbumCover(for: ids, data: $0) }; return true }
            VStack(alignment: .leading, spacing: 6) {
                Text(records.count == 1 ? "1 трек" : "\(records.count) треків").font(.headline)
                Button("Обкладинка…") { state.chooseAlbumCover(for: ids) }
                Button("Прибрати") { state.removeCover(ids) }.disabled(path == nil && covers.count == 1)
                Text("Або перетягни картинку").font(.caption2).foregroundStyle(.secondary)
            }
        }
    }

    func load() {
        var v: [TagField: String] = [:]
        for f in TagField.allCases {
            let set = Set(records.map { f.get($0.tags) })
            if set.count == 1 { v[f] = set.first! }
        }
        original = v
        values = v
        let comps = Set(records.map(\.tags.compilation))
        originalCompilation = comps.count == 1 ? comps.first : nil
        compilation = originalCompilation
    }

    func save() {
        var changes: [TagField: String] = [:]
        for f in TagField.allCases {
            let new = values[f] ?? ""
            let old = original[f]
            if old == nil {
                if !new.isEmpty { changes[f] = new }   // для «різних» міняємо лише якщо щось вписали
            } else if new != old {
                changes[f] = new
            }
        }
        state.editTags(ids, changes: changes, compilation: compilation != originalCompilation ? compilation : nil)
        load()
    }
}

struct ReplaceSheet: View {
    @EnvironmentObject var state: AppState
    @Environment(\.dismiss) private var dismiss
    let ids: [UUID]
    @State private var field: TagField = .title
    @State private var find = ""
    @State private var replace = ""
    @State private var caseSensitive = false
    var body: some View {
        Form {
            Picker("Поле", selection: $field) { ForEach(TagField.allCases.filter(\.isText)) { Text($0.label).tag($0) } }
            TextField("Знайти", text: $find)
            TextField("Замінити на", text: $replace)
            Toggle("Враховувати регістр", isOn: $caseSensitive)
            HStack {
                Spacer()
                Button("Скасувати") { dismiss() }
                Button("Замінити в \(ids.count) трек(ах)") { state.replaceText(ids, field: field, find: find, with: replace, caseSensitive: caseSensitive); dismiss() }
                    .keyboardShortcut(.defaultAction).disabled(find.isEmpty)
            }
        }
        .padding(20).frame(width: 460)
    }
}

struct FilenameToTagSheet: View {
    @EnvironmentObject var state: AppState
    @Environment(\.dismiss) private var dismiss
    let ids: [UUID]
    @AppStorage(Pref.filenamePattern) private var pattern = "%artist% - %title%"
    var example: String {
        guard let r = ids.first.flatMap({ state.record($0) }), let p = r.sourcePath ?? r.processedPath else { return "" }
        let name = URL(fileURLWithPath: p).deletingPathExtension().lastPathComponent
        guard let v = AppState.parseFilename(name, pattern: pattern) else { return "«\(name)» — не підходить під шаблон" }
        return "«\(name)» → " + v.sorted { $0.key.rawValue < $1.key.rawValue }.map { "\($0.key.label): \($0.value)" }.joined(separator: ", ")
    }
    var body: some View {
        VStack(alignment: .leading, spacing: 10) {
            Text("Теги з назви файлу").font(.headline)
            TextField("Шаблон", text: $pattern).textFieldStyle(.roundedBorder)
            Text("Поля: %artist% %title% %album% %albumartist% %track% %disc% %year% %genre%, а %dummy% пропускає частину.")
                .font(.caption).foregroundStyle(.secondary)
            Text(example).font(.callout)
            HStack {
                Spacer()
                Button("Скасувати") { dismiss() }
                Button("Застосувати") { _ = state.filenameToTags(ids, pattern: pattern); dismiss() }.keyboardShortcut(.defaultAction)
            }
        }
        .padding(20).frame(width: 560)
    }
}

struct RenameSheet: View {
    @EnvironmentObject var state: AppState
    @Environment(\.dismiss) private var dismiss
    let ids: [UUID]
    @AppStorage(Pref.renamePattern) private var pattern = "%track% %title%"
    @State private var working = false
    var example: String {
        guard let r = ids.first.flatMap({ state.record($0) }) else { return "" }
        return AppState.formatName(r.tags, pattern: pattern) + "." + ((r.processedPath as NSString?)?.pathExtension ?? "m4a")
    }
    var body: some View {
        VStack(alignment: .leading, spacing: 10) {
            Text("Перейменувати файли за тегами").font(.headline)
            TextField("Шаблон", text: $pattern).textFieldStyle(.roundedBorder)
            Text("Приклад: \(example)").font(.callout)
            Text("Перейменовуються лише файли, що ще лежать на Маку. На iPod назви файлів не видно, там важливі теги.")
                .font(.caption).foregroundStyle(.secondary)
            HStack {
                Spacer()
                Button("Скасувати") { dismiss() }
                Button(working ? "Перейменовую…" : "Перейменувати") {
                    working = true
                    Task { _ = await state.renameFiles(ids, pattern: pattern); working = false; dismiss() }
                }
                .keyboardShortcut(.defaultAction).disabled(working)
            }
        }
        .padding(20).frame(width: 520)
    }
}
