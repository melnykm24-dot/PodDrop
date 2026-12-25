import SwiftUI
import UniformTypeIdentifiers

struct ContentView: View {
    @EnvironmentObject var state: AppState
    @Environment(\.openWindow) private var openWindow
    @State private var search = ""
    @State private var showPolish = false
    @State private var renaming: UUID?
    @State private var renameText = ""

    var body: some View {
        NavigationSplitView {
            sidebar
                .navigationSplitViewColumnWidth(min: 200, ideal: 230)
        } detail: {
            VStack(spacing: 0) {
                banners
                detail
                    .frame(maxWidth: .infinity, maxHeight: .infinity)
                if let busy = state.busy {
                    Divider()
                    HStack(spacing: 10) {
                        if let p = state.progress { ProgressView(value: p).frame(width: 140) } else { ProgressView().controlSize(.small) }
                        Text(busy).font(.callout).lineLimit(1).truncationMode(.middle)
                        Spacer()
                    }
                    .padding(.horizontal, 14).padding(.vertical, 8)
                    .background(.bar)
                }
            }
            .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .top)
            .navigationTitle(title)
            .toolbar { toolbar }
            .searchable(text: $search, placement: .toolbar, prompt: "Пошук")
        }
        .onDrop(of: [.fileURL], isTargeted: nil) { providers in
            FileDrop.load(providers) { urls in state.importURLs(urls) }
            return true
        }
        .alert("PodDrop", isPresented: Binding(get: { state.alert != nil }, set: { if !$0 { state.alert = nil } })) {
            Button("Добре", role: .cancel) {}
        } message: {
            Text(state.alert ?? "")
        }
        .confirmationDialog("«Музика» відкрита", isPresented: $state.askQuitMusic) {
            Button("Закрити «Музику» і синхронізувати") { Task { await state.quitMusicAndSync() } }
            Button("Не зараз", role: .cancel) {}
        } message: {
            Text("Поки «Музика» відкрита, вона може перезаписати iPod своєю старою копією, і зміни PodDrop зникнуть.")
        }
        .sheet(isPresented: $showPolish) { PolishPreview() }
        .onAppear { state.openMainWindow = { openWindow(id: "library") } }
    }

    var title: String {
        switch state.section {
        case .playlist(let id): return state.copy.playlists.first { $0.id == id }?.name ?? "Плейлист"
        default: return state.section.title
        }
    }

    // MARK: - Бокова панель

    var sidebar: some View {
        List(selection: Binding<AppSection?>(get: { state.section }, set: { if let s = $0 { state.section = s } })) {
            Section {
                DeviceHeader()
            }
            Section("Музика") {
                row(.artists)
                row(.albums)
                row(.songs, count: state.copy.items(of: .music).count)
            }
            Section("Відео й інше") {
                ForEach([MediaKind.video, .tvShow, .musicVideo, .podcast, .audiobook]) { k in
                    row(.media(k), count: state.copy.items(of: k).count)
                }
            }
            Section {
                ForEach(state.copy.playlists.filter { !$0.deleted }) { p in
                    playlistRow(p)
                }
                Button { state.newPlaylist() } label: {
                    Label("Новий плейлист", systemImage: "plus")
                }
                .buttonStyle(.borderless)
                .foregroundStyle(.secondary)
            } header: {
                Text("Плейлисти")
            }
            Section {
                row(.add, count: state.groups.reduce(0) { $0 + $1.items.count })
                row(.history)
            } footer: {
                Text("PodDrop, \(AppState.versionString)").font(.caption2).foregroundStyle(.tertiary)
                    .padding(.top, 10)
            }
        }
        .listStyle(.sidebar)
    }

    func row(_ s: AppSection, count: Int = 0) -> some View {
        Label {
            HStack {
                Text(s.title)
                Spacer()
                if count > 0 { Text("\(count)").font(.caption).foregroundStyle(.secondary).monospacedDigit() }
            }
        } icon: {
            Image(systemName: s.icon)
        }
        .tag(s)
    }

    @ViewBuilder func playlistRow(_ p: LibPlaylist) -> some View {
        Group {
            if renaming == p.id {
                TextField("Назва", text: $renameText)
                    .onSubmit { state.renamePlaylist(p.id, to: renameText); renaming = nil }
                    .onExitCommand { renaming = nil }
            } else {
                Label {
                    HStack {
                        Text(p.name).lineLimit(1)
                        Spacer()
                        if p.changed || p.onIPodName == nil {
                            Image(systemName: "arrow.triangle.2.circlepath").font(.caption2).foregroundStyle(.orange)
                        }
                    }
                } icon: {
                    Image(systemName: "music.note.list")
                }
            }
        }
        .tag(AppSection.playlist(p.id))
        .contextMenu {
            Button("Перейменувати") { renameText = p.name; renaming = p.id }
            Button("Видалити плейлист", role: .destructive) { state.deletePlaylist(p.id) }
        }
        .dropDestination(for: String.self) { values, _ in
            let ids = values.flatMap(AppState.itemIDs(fromDrag:))
            state.addToPlaylist(p.id, ids)
            return !ids.isEmpty
        }
    }

    // MARK: - Вміст

    @ViewBuilder var detail: some View {
        switch state.section {
        case .add: ImportView()
        case .artists: ArtistsView(search: search)
        case .albums: AlbumsView(search: search)
        case .songs: ItemsTable(items: state.copy.items(of: .music), search: search, kind: .music)
        case .media(.tvShow): TVShowsView(search: search)
        case .media(let k): ItemsTable(items: state.copy.items(of: k), search: search, kind: k)
        case .playlist(let id): PlaylistView(id: id)
        case .history: HistoryView()
        }
    }

    // MARK: - Повідомлення вгорі

    @ViewBuilder var banners: some View {
        if let v = state.newerVersionInstalled {
            Banner(icon: "arrow.triangle.2.circlepath", tint: .accentColor,
                   text: "Встановлено нову версію PodDrop \(v), а працює ще стара. Перезапусти, щоб зміни запрацювали.") {
                Button("Перезапустити") { state.relaunch() }.buttonStyle(.borderedProminent)
            }
        }
        if let e = state.deviceError, state.iPodConnected {
            Banner(icon: "exclamationmark.triangle.fill", tint: .orange, text: e) {
                Button("Спробувати ще раз") { Task { await state.readIPod() } }
                if !state.backups.isEmpty {
                    Button("Повернути копію бази") { Task { await state.restoreLatestBackup() } }
                }
            }
        }
        if state.autoPolished > 0 && state.section != .add && state.section != .history {
            Banner(icon: "wand.and.stars", tint: .accentColor,
                   text: "Автоперевірка виправила теги в \(state.autoPolished) трек(ах): гості перенесені в назви, написання вирівняне.") {
                Button("Скасувати") { state.undo(); state.autoPolished = 0 }
                Button { state.autoPolished = 0 } label: { Image(systemName: "xmark") }.buttonStyle(.borderless)
            }
        }
        if let note = state.lyricsNote, state.section != .add && state.section != .history {
            Banner(icon: "text.quote", tint: .accentColor, text: note) {
                Button { state.lyricsNote = nil } label: { Image(systemName: "xmark") }.buttonStyle(.borderless)
            }
        }
    }

    // MARK: - Панель інструментів

    @ToolbarContentBuilder var toolbar: some ToolbarContent {
        ToolbarItemGroup(placement: .navigation) {
            Button { state.goBack() } label: { Label("Назад", systemImage: "chevron.left") }
                .help("Назад (⌘[)")
                .disabled(!state.canGoBack)
            Button { state.goForward() } label: { Label("Вперед", systemImage: "chevron.right") }
                .help("Вперед (⌘])")
                .disabled(!state.canGoForward)
        }
        ToolbarItemGroup(placement: .primaryAction) {
            Button { state.undo() } label: { Label("Скасувати", systemImage: "arrow.uturn.backward") }
                .help(state.lastUndoLabel.map { "Скасувати: \($0)" } ?? "Скасувати останню зміну")
                .disabled(state.undoStack.isEmpty)
            Button { Task { await state.sync() } } label: {
                Label(syncTitle, systemImage: "arrow.triangle.2.circlepath")
            }
            .help(state.iPodConnected ? "Зробити iPod таким, як копія на Маку" : "Підключи iPod — синхронізація почнеться сама")
            .disabled(!state.iPodConnected || !state.copy.hasPendingChanges || state.isSyncing)
            if state.iPodConnected {
                Button { Task { await state.eject() } } label: { Label("Вийняти", systemImage: "eject") }
                    .help("Синхронізувати (якщо треба) і безпечно вийняти iPod")
                    .disabled(state.isSyncing)
            }
        }
    }

    var syncTitle: String {
        let n = state.copy.pendingCount
        if state.isSyncing { return "Синхронізую…" }
        return n > 0 ? "Синхронізувати (\(n))" : "Синхронізовано"
    }
}

/// Пристрій угорі бічної панелі: назва, модель, місце.
struct DeviceHeader: View {
    @EnvironmentObject var state: AppState

    var body: some View {
        HStack(spacing: 10) {
            Image(systemName: "ipod")
                .font(.system(size: 26, weight: .light))
                .foregroundStyle(state.iPodConnected ? Color.accentColor : .secondary)
                .frame(width: 30)
            VStack(alignment: .leading, spacing: 3) {
                Text(state.copy.readAt == nil ? "iPod" : state.copy.name).font(.headline).lineLimit(1)
                Text(state.iPodConnected ? (state.copy.device.map { "\($0.model), \($0.capacityGB) ГБ" } ?? "підключено")
                     : (state.copy.readAt.map { "не підключено · копія від \(Fmt.date.string(from: $0))" } ?? "не підключено"))
                    .font(.caption2).foregroundStyle(.secondary).lineLimit(2)
                if state.copy.capacity > 0 {
                    let used = Double(state.copy.capacity - state.copy.free) / Double(state.copy.capacity)
                    ProgressView(value: min(max(used, 0), 1)).controlSize(.small)
                    Text("Вільно \(Fmt.bytes(state.copy.free))").font(.caption2).foregroundStyle(.secondary)
                }
            }
        }
        .padding(.vertical, 4)
    }
}

/// Смужка повідомлення над вмістом.
struct Banner<Actions: View>: View {
    var icon: String
    var tint: Color
    var text: String
    @ViewBuilder var actions: () -> Actions

    var body: some View {
        HStack(spacing: 10) {
            Image(systemName: icon).foregroundStyle(tint)
            // Без fixedSize: інакше при вимірюванні вузької ширини текст ставав «стовпчиком» на тисячі точок,
            // вікно не вміщало вміст, і SwiftUI зсував обидва списки вгору під панель (баг 1.3 після підключення iPod).
            if CommandLine.arguments.contains("--old-banner") {
                Text(text).font(.callout).fixedSize(horizontal: false, vertical: true)
            } else {
                Text(text).font(.callout).lineLimit(2).truncationMode(.tail)
                    .frame(minWidth: 120, maxWidth: .infinity, alignment: .leading)
                    .help(text)
            }
            Spacer()
            actions()
        }
        .padding(10)
        .background(tint.opacity(0.1))
        .overlay(alignment: .bottom) { Divider() }
    }
}
