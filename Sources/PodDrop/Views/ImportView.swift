import SwiftUI
import UniformTypeIdentifiers

struct ImportView: View {
    @EnvironmentObject var state: AppState
    @State private var editing: EditTarget?
    @AppStorage(Pref.acoustIDKey) private var acoustKey = ""
    @State private var sourcesFor: [TagTarget] = []

    struct EditTarget: Identifiable { var group: UUID; var item: UUID; var id: UUID { item } }

    var body: some View {
        VStack(spacing: 0) {
            DropZone().padding(.horizontal, 16).padding(.top, 16).padding(.bottom, acoustKey.trimmed.isEmpty ? 8 : 16)
            if acoustKey.trimmed.isEmpty || !Fingerprinter.isAvailable {
                HStack(spacing: 8) {
                    Image(systemName: "waveform.badge.exclamationmark").foregroundStyle(.orange)
                    Text(Fingerprinter.isAvailable
                         ? "Ключ AcoustID не вказано, тому треки впізнаються лише за назвою. Для розпізнавання за звуком встав безкоштовний ключ у Налаштуваннях."
                         : "Модуль розпізнавання за звуком не знайдено, треки впізнаються лише за назвою.")
                        .font(.callout)
                    Spacer()
                    if Fingerprinter.isAvailable { Button("Налаштування…") { openSettingsWindow() } }
                }
                .padding(10)
                .background(RoundedRectangle(cornerRadius: 8).fill(Color.orange.opacity(0.1)))
                .padding(.horizontal, 16).padding(.bottom, 12)
            }
            if state.groups.isEmpty {
                Spacer()
                VStack(spacing: 6) {
                    Text("Поки нічого не кинуто").foregroundStyle(.secondary)
                    if state.copy.hasPendingChanges {
                        Text("Чекають синхронізації з iPod: \(state.copy.pendingCount)").font(.caption).foregroundStyle(.secondary)
                    }
                }
                Spacer()
            } else {
                List {
                    ForEach($state.groups) { $group in
                        Section {
                            ForEach($group.items) { $item in
                                ImportRow(item: $item) { data in
                                    state.setImportCover(group: group.id, item: item.id, data: data)
                                }
                                    .onChange(of: item.kind) { _ in
                                        let g = group.id, i = item.id
                                        Task { await state.importKindChanged(group: g, item: i) }
                                    }
                                    .contentShape(Rectangle())
                                    .onTapGesture(count: 2) { editing = EditTarget(group: group.id, item: item.id) }
                                    .contextMenu {
                                        Button("Змінити теги…") { editing = EditTarget(group: group.id, item: item.id) }
                                        Button("Вибрати видання (джерела тегів)…") {
                                            sourcesFor = [TagTarget(id: item.id.uuidString, tags: item.tags, duration: item.info?.duration ?? 0)]
                                        }
                                        Button("Джерела тегів для всієї групи…") {
                                            sourcesFor = group.items.filter(\.include).map { TagTarget(id: $0.id.uuidString, tags: $0.tags, duration: $0.info?.duration ?? 0) }
                                        }
                                        Button("Перевірити за звуком") {
                                            let g = group.id, i = item.id
                                            Task { await state.verifyBySound(group: g, items: [i]) }
                                        }
                                        Button("Подробиці розпізнавання") {
                                            state.alert = item.diag.isEmpty ? "Подробиць немає." : item.diag.joined(separator: "\n")
                                        }
                                        Button("Вибрати обкладинку альбому…") {
                                            if let d = AppState.pickImage() { state.setImportCover(group: group.id, item: item.id, data: d) }
                                        }
                                        Button(item.include ? "Не додавати" : "Додавати") { item.include.toggle() }
                                    }
                            }
                        } header: {
                            GroupHeader(group: $group)
                        }
                    }
                }
                .listStyle(.inset(alternatesRowBackgrounds: true))
                Divider()
                footer
            }
        }
        .sheet(isPresented: Binding(get: { !sourcesFor.isEmpty }, set: { if !$0 { sourcesFor = [] } })) {
            TagSourcesView(targets: sourcesFor, onApply: { result, cover in state.applyTagSourceToImport(result, cover: cover) },
                           keepOwnCover: state.groups.contains { g in g.items.contains { it in it.ownCover && sourcesFor.contains { $0.id == it.id.uuidString } } })
        }
        .sheet(item: $editing) { target in
            if let gi = state.groups.firstIndex(where: { $0.id == target.group }),
               let ii = state.groups[gi].items.firstIndex(where: { $0.id == target.item }) {
                TagEditor(tags: $state.groups[gi].items[ii].tags, kind: $state.groups[gi].items[ii].kind,
                          cover: $state.groups[gi].items[ii].cover)
            }
        }
    }

    var footer: some View {
        HStack(alignment: .center, spacing: 16) {
            SpaceMeter(adding: state.pendingImportSize + state.copy.bytesToAdd - state.copy.bytesToFree).frame(maxWidth: 420)
            Spacer()
            let undecided = state.groups.flatMap(\.items).filter { $0.include && $0.needsDecision }.count
            if undecided > 0 {
                Label("\(undecided) стиснуті файли чекають рішення", systemImage: "exclamationmark.triangle")
                    .font(.caption).foregroundStyle(.orange)
            }
            Button("Очистити") { state.groups.removeAll() }
                .disabled(state.isProcessing)
            Button {
                Task { await state.processAll() }
            } label: {
                Label(state.iPodConnected && Pref.d.bool(forKey: Pref.autoSyncOnConnect) ? "Обробити й закинути на iPod" : "Обробити", systemImage: "arrow.down.to.line")
            }
            .keyboardShortcut(.return, modifiers: .command)
            .buttonStyle(.borderedProminent)
            .disabled(state.isAnalyzing || state.isProcessing || !state.groups.flatMap(\.items).contains { $0.status == .ready && $0.include && !$0.needsDecision })
        }
        .padding(14)
    }
}

struct GroupHeader: View {
    @EnvironmentObject var state: AppState
    @Binding var group: ImportGroup

    var body: some View {
        VStack(alignment: .leading, spacing: 6) {
            HStack {
                Text(group.title).font(.headline)
                Spacer()
                Picker("", selection: destinationKind) {
                    Text(group.isSingleAlbum ? "Альбомом у бібліотеку" : "Просто в бібліотеку").tag(0)
                    Text("Плейлист").tag(1)
                    Text("Моя збірка").tag(2)
                }
                .labelsHidden()
                .frame(width: 230)
                if destinationKind.wrappedValue != 0 {
                    TextField("Назва", text: $group.newName)
                        .frame(width: 180)
                        .onSubmit { applyName() }
                        .onChange(of: group.newName) { _ in applyName() }
                }
                Button { let g = group.id; Task { await state.verifyBySound(group: g) } } label: {
                    Label("Перевірити за звуком", systemImage: "ear")
                }
                .help("Розпізнати треки за звуком (повільніше). Зазвичай не треба: досить вибрати видання в «Джерелах тегів».")
                .disabled(state.isAnalyzing || state.isProcessing || !group.items.contains { $0.kind == .music })
                Menu {
                    let video = group.items.contains { $0.kind.isVideo }
                    ForEach(MediaKind.allCases.filter { $0.isVideo == video }) { k in
                        Button(k.title) { let g = group.id; Task { await state.setGroupKind(g, k) } }
                    }
                } label: { Label("Тип для всіх", systemImage: "square.stack") }
                .menuStyle(.borderlessButton).fixedSize()
                .help("Один тип для всіх файлів групи: музика, подкаст, аудіокнига, фільм, серіал…")
                Button {
                    if let d = AppState.pickImage() { state.setImportCover(group: group.id, item: nil, data: d, allInGroup: true) }
                } label: { Label("Обкладинка для всіх…", systemImage: "photo") }
                .help("Одна обкладинка на всі треки цієї групи")
                Button { state.removeGroup(group.id) } label: { Image(systemName: "xmark.circle.fill") }
                    .buttonStyle(.borderless).foregroundStyle(.secondary)
            }
            if group.offerPlaylist {
                HStack {
                    Image(systemName: "questionmark.circle").foregroundStyle(Color.accentColor)
                    Text("Ці треки з різних альбомів. Зробити з них плейлист?")
                    TextField("Назва плейлиста", text: $group.newName).frame(width: 180)
                    Button("Так, плейлист") { group.destination = .playlist(group.newName); group.offerPlaylist = false }
                    Button("Ні, просто в бібліотеку") { group.destination = .library; group.offerPlaylist = false }
                }
                .font(.callout)
                .padding(8)
                .background(RoundedRectangle(cornerRadius: 8).fill(Color.accentColor.opacity(0.08)))
            }
        }
        .padding(.vertical, 4)
        .textCase(nil)
    }

    var destinationKind: Binding<Int> {
        Binding(get: {
            switch group.destination { case .library: return 0; case .playlist: return 1; case .compilation: return 2 }
        }, set: { v in
            let name = group.newName.trimmed.isEmpty ? "Нова збірка" : group.newName
            switch v {
            case 1: group.destination = .playlist(name)
            case 2: group.destination = .compilation(name)
            default: group.destination = .library
            }
            group.offerPlaylist = false
        })
    }

    func applyName() {
        let n = group.newName.trimmed
        guard !n.isEmpty else { return }
        switch group.destination {
        case .playlist: group.destination = .playlist(n)
        case .compilation: group.destination = .compilation(n)
        case .library: break
        }
    }
}

struct ImportRow: View {
    @Binding var item: ImportItem
    var onCover: (Data) -> Void = { _ in }
    @State private var coverTargeted = false

    var body: some View {
        HStack(spacing: 10) {
            Toggle("", isOn: $item.include).labelsHidden().toggleStyle(.checkbox)
            CoverView(data: item.cover, size: 44)
                .overlay {
                    if item.cover == nil || coverTargeted {
                        Image(systemName: "plus.circle.fill").font(.system(size: 14)).foregroundStyle(.white, Color.accentColor)
                            .offset(x: 16, y: 16)
                    }
                }
                .overlay(RoundedRectangle(cornerRadius: 4).stroke(coverTargeted ? Color.accentColor : .clear, lineWidth: 2))
                .onTapGesture { if let d = AppState.pickImage() { onCover(d) } }
                .onDrop(of: ImageDrop.types, isTargeted: $coverTargeted) { providers in
                    ImageDrop.load(providers) { onCover($0) }
                    return true
                }
                .help("Клацни, щоб вибрати обкладинку, або перетягни сюди картинку. Вона стане обкладинкою всього альбому.")
            VStack(alignment: .leading, spacing: 2) {
                HStack(spacing: 6) {
                    if item.tags.trackNumber > 0 { Text("\(item.tags.trackNumber).").foregroundStyle(.secondary) }
                    Text(item.tags.title.isEmpty ? item.url.lastPathComponent : item.tags.title).fontWeight(.medium).lineLimit(1)
                    if item.tags.compilation { tag("Збірка") }
                    if !item.tags.lyrics.isEmpty { tag("текст") }
                }
                Text([item.tags.artist, item.tags.album, item.tags.year].filter { !$0.isEmpty }.joined(separator: " · "))
                    .font(.caption).foregroundStyle(.secondary).lineLimit(1)
                if item.kind == .music, item.status != .waiting, item.status != .analyzing {
                    if let by = item.recognizedBy {
                        Label("Впізнано \(by)\(item.tags.album.isEmpty ? "" : ": \(item.tags.album)")\(item.tags.year.isEmpty ? "" : ", \(item.tags.year)")", systemImage: "checkmark.seal.fill")
                            .font(.caption).foregroundStyle(.green).lineLimit(1)
                    } else {
                        Label(item.recognitionNote ?? "Не впізнано.", systemImage: "questionmark.circle.fill")
                            .font(.caption).foregroundStyle(.orange).lineLimit(2)
                    }
                }
                if let w = item.qualityWarning {
                    HStack(spacing: 6) {
                        Image(systemName: "exclamationmark.triangle.fill").foregroundStyle(.orange)
                        Text(w).font(.caption).foregroundStyle(.orange).lineLimit(2)
                        Toggle("Все одно додати", isOn: $item.keepLossy).toggleStyle(.checkbox).font(.caption)
                    }
                }
                if case .problem(let p) = item.status { Text(p).font(.caption).foregroundStyle(.red) }
                if case .failed(let p) = item.status { Text(p).font(.caption).foregroundStyle(.red) }
            }
            Spacer()
            VStack(alignment: .trailing, spacing: 3) {
                if let info = item.info, info.isSupported {
                    Text(info.isLossless ? "\(info.codecName) → ALAC 16/44,1" : info.codecName)
                        .font(.caption2).foregroundStyle(.secondary)
                    Text(Fmt.duration(info.duration)).font(.caption2.monospacedDigit()).foregroundStyle(.secondary)
                }

            }
            Picker("", selection: $item.kind) {
                ForEach(MediaKind.allCases.filter { $0.isVideo == item.kind.isVideo }) { Text($0.title).tag($0) }
            }
            .labelsHidden().frame(width: 130)
            statusIcon.frame(width: 20)
        }
        .opacity(item.include ? 1 : 0.5)
        .padding(.vertical, 2)
    }

    func tag(_ s: String) -> some View {
        Text(s).font(.caption2).padding(.horizontal, 5).padding(.vertical, 1)
            .background(Capsule().fill(Color.secondary.opacity(0.15)))
    }

    @ViewBuilder var statusIcon: some View {
        switch item.status {
        case .waiting: Image(systemName: "circle.dotted").foregroundStyle(.secondary)
        case .analyzing, .processing: ProgressView().controlSize(.small)
        case .ready: Image(systemName: "checkmark.circle").foregroundStyle(.secondary)
        case .problem: Image(systemName: "xmark.octagon").foregroundStyle(.red)
        case .done: Image(systemName: "checkmark.circle.fill").foregroundStyle(.green)
        case .failed: Image(systemName: "exclamationmark.triangle.fill").foregroundStyle(.red)
        }
    }
}

/// Ручна правка тегів перед закиданням.
struct TagEditor: View {
    @Binding var tags: TrackTags
    @Binding var kind: MediaKind
    @Binding var cover: Data?
    @Environment(\.dismiss) private var dismiss

    func setCover(_ d: Data) {
        cover = ImageUtil.normalizedCover(d, maxSide: Pref.d.integer(forKey: Pref.coverMaxSize)) ?? d
    }

    var body: some View {
        VStack(alignment: .leading, spacing: 14) {
            HStack(alignment: .top, spacing: 16) {
                VStack(spacing: 6) {
                    CoverView(data: cover, size: 140, corner: 8)
                        .onTapGesture { if let d = AppState.pickImage() { setCover(d) } }
                        .onDrop(of: ImageDrop.types, isTargeted: nil) { providers in
                            ImageDrop.load(providers) { setCover($0) }
                            return true
                        }
                        .help("Клацни або перетягни сюди картинку, щоб замінити обкладинку")
                    Button("Вибрати обкладинку…") { if let d = AppState.pickImage() { setCover(d) } }
                    if cover != nil { Button("Прибрати", role: .destructive) { cover = nil }.buttonStyle(.link) }
                }
                Form {
                    switch kind {
                    case .podcast:
                        TextField("Подкаст", text: $tags.album)
                        TextField("Назва випуску", text: $tags.title)
                        TextField("Автор", text: $tags.artist)
                        TextField("Дата випуску (рррр-мм-дд)", text: Binding(get: { tags.releaseDate }, set: {
                            tags.releaseDate = $0.trimmed
                            if $0.trimmed.count >= 4 { tags.year = String($0.trimmed.prefix(4)) }
                        }))
                        TextField("Жанр", text: $tags.genre)
                        TextField("Опис", text: $tags.summary, axis: .vertical).lineLimit(3...6)
                    case .audiobook:
                        TextField("Назва книги", text: $tags.album)
                        TextField("Назва глави / файлу", text: $tags.title)
                        TextField("Автор", text: $tags.artist)
                        TextField("Читець", text: $tags.narrator)
                        HStack {
                            TextField("Рік", text: $tags.year)
                            TextField("Жанр", text: $tags.genre)
                        }
                        TextField("Опис", text: $tags.summary, axis: .vertical).lineLimit(3...6)
                    case .video:
                        TextField("Назва", text: $tags.title)
                        TextField("Режисер", text: $tags.artist)
                        HStack {
                            TextField("Рік", text: $tags.year)
                            TextField("Жанр", text: $tags.genre)
                        }
                        TextField("Опис", text: $tags.summary, axis: .vertical).lineLimit(3...6)
                    case .tvShow:
                        TextField("Серіал", text: $tags.tvShow)
                        TextField("Назва серії", text: $tags.title)
                        HStack {
                            TextField("Сезон", value: $tags.season, format: .number)
                            TextField("Серія", value: $tags.episode, format: .number)
                        }
                        HStack {
                            TextField("Рік", text: $tags.year)
                            TextField("Жанр", text: $tags.genre)
                        }
                        TextField("Опис", text: $tags.summary, axis: .vertical).lineLimit(3...6)
                    default:
                    TextField("Назва", text: $tags.title)
                    TextField("Виконавець", text: $tags.artist)
                    TextField("Альбом", text: $tags.album)
                    TextField("Виконавець альбому", text: $tags.albumArtist)
                    HStack {
                        TextField("Трек №", value: $tags.trackNumber, format: .number)
                        TextField("з", value: $tags.trackCount, format: .number)
                        TextField("Диск №", value: $tags.discNumber, format: .number)
                        TextField("з", value: $tags.discCount, format: .number)
                    }
                    HStack {
                        TextField("Рік", text: $tags.year)
                        TextField("Жанр", text: $tags.genre)
                    }
                    Toggle("Збірка різних виконавців", isOn: $tags.compilation)
                    Toggle("Грати без пауз між треками", isOn: $tags.gapless)
                    }
                    Picker("Тип", selection: $kind) { ForEach(MediaKind.allCases.filter { $0.isVideo == kind.isVideo }) { Text($0.title).tag($0) } }
                }
            }
            if kind == .music || kind == .musicVideo {
                Text("Текст пісні").font(.caption).foregroundStyle(.secondary)
                TextEditor(text: $tags.lyrics).font(.callout).frame(height: 140)
                    .overlay(RoundedRectangle(cornerRadius: 4).stroke(.separator))
            }
            HStack {
                Spacer()
                Button("Готово") { dismiss() }.keyboardShortcut(.defaultAction)
            }
        }
        .padding(20)
        .frame(width: 640)
    }
}

@MainActor func openSettingsWindow() {
    NSApp.activate(ignoringOtherApps: true)
    if #available(macOS 14, *) {
        NSApp.sendAction(Selector(("showSettingsWindow:")), to: nil, from: nil)
    } else {
        NSApp.sendAction(Selector(("showPreferencesWindow:")), to: nil, from: nil)
    }
}
