import SwiftUI

struct SettingsView: View {
    var body: some View {
        TabView {
            GeneralSettings().tabItem { Label("Загальне", systemImage: "gearshape") }
            RecognitionSettings().tabItem { Label("Розпізнавання", systemImage: "waveform") }
            CompilationSettings().tabItem { Label("Збірки", systemImage: "square.stack") }
            HotkeysSettings().tabItem { Label("Клавіші", systemImage: "keyboard") }
        }
        .frame(width: 600, height: 560)
    }
}

struct GeneralSettings: View {
    @AppStorage(Pref.autoSyncOnConnect) var autoSync = true
    @AppStorage(Pref.autoDeleteAfterVerify) var autoDelete = true
    @AppStorage(Pref.trashOriginals) var trashOriginals = true
    @AppStorage(Pref.removeFromMusicLibrary) var removeFromMusic = true
    @AppStorage(Pref.askPlaylistForLoose) var askPlaylist = true
    @AppStorage(Pref.showMenuBarIcon) var menuBar = true
    @AppStorage(Pref.theme) var theme = "dark"
    @AppStorage(Pref.orangeAccent) var orange = true

    var body: some View {
        Form {
            Section("iPod") {
                Toggle("Закидати чергу одразу, коли підключаю iPod", isOn: $autoSync)
                Toggle("Прибирати файли з Мака, коли перевірено, що трек на iPod", isOn: $autoDelete)
                if autoDelete {
                    Toggle("Разом з файлами, які я кидав у програму", isOn: $trashOriginals).padding(.leading, 18)
                    Toggle("І прибирати трек з бібліотеки «Музики»", isOn: $removeFromMusic).padding(.leading, 18)
                    Text("Файли йдуть у Кошик, тож їх можна повернути, поки Кошик не очищено. Після очищення iPod стає єдиною копією.")
                        .font(.caption).foregroundStyle(.secondary)
                }
            }
            Section("Імпорт") {
                Toggle("Питати, чи робити плейлист з окремих треків", isOn: $askPlaylist)
                Toggle("Нотка в рядку меню (на неї можна кидати файли)", isOn: $menuBar)
                Text("Нотка з'явиться чи зникне після перезапуску програми.").font(.caption).foregroundStyle(.secondary)
            }
            Section("Вигляд") {
                Picker("Тема", selection: $theme) {
                    Text("Темна").tag("dark"); Text("Світла").tag("light"); Text("Як у системі").tag("system")
                }
                Toggle("Помаранчевий акцент", isOn: $orange)
            }
            Section("Про програму") {
                LabeledContent("PodDrop") { Text(AppState.versionString) }
            }
            Section("Папки") {
                LabeledContent("Готові файли") { Text(Paths.processed.path).font(.caption).textSelection(.enabled) }
                Button("Показати у Finder") { NSWorkspace.shared.open(Paths.processed) }
            }
        }
        .formStyle(.grouped)
    }
}

struct RecognitionSettings: View {
    @AppStorage(Pref.acoustIDKey) var key = ""
    @AppStorage(Pref.fetchCovers) var covers = true
    @AppStorage(Pref.minCoverSize) var minCover = 500
    @AppStorage(Pref.coverMaxSize) var maxCover = 1000
    @AppStorage(Pref.fetchLyrics) var lyrics = true
    @AppStorage(Pref.discogsToken) var discogs = ""
    @State private var checking = false
    @State private var checkResult: String?

    /// Перевіряє модуль fpcalc і ключ AcoustID.
    func check() async {
        checking = true
        defer { checking = false }
        var lines = ["Модуль: " + (await Fingerprinter.selfTest())]
        let k = key.trimmed
        if k.isEmpty {
            lines.append("Ключ: не вказано.")
        } else {
            do {
                _ = try await AcoustID.lookup(fingerprint: "AQAAAA", duration: 30, key: k)
                lines.append("Ключ: прийнято.")
            } catch let e as AcoustID.APIError {
                lines.append(e.isKeyProblem ? "Ключ: " + (e.errorDescription ?? "") : "Ключ: прийнято (пробний запит дав очікувану помилку «\(e.message)»).")
            } catch {
                lines.append("Ключ: не вдалося перевірити, немає зв'язку з acoustid.org (\(error.localizedDescription)).")
            }
        }
        checkResult = lines.joined(separator: "\n")
    }

    var body: some View {
        Form {
            Section("Розпізнавання за звуком") {
                TextField("Ключ AcoustID", text: $key)
                HStack {
                    Button(checking ? "Перевіряю…" : "Перевірити розпізнавання") { Task { await check() } }
                        .disabled(checking)
                    Spacer()
                }
                if let r = checkResult { Text(r).font(.caption).textSelection(.enabled) }
                Text("Безкоштовний ключ береться на acoustid.org: увійди, натисни «Register an application», назви її PodDrop і скопіюй ключ сюди. Без ключа програма впізнає треки за наявними тегами й назвами файлів.")
                    .font(.caption).foregroundStyle(.secondary)
                Link("Відкрити acoustid.org", destination: URL(string: "https://acoustid.org/new-application")!)
                TextField("Токен Discogs (необов'язково)", text: $discogs)
                Text("Discogs — ще одне джерело тегів. Токен береться на discogs.com → Settings → Developers → Generate new token.")
                    .font(.caption).foregroundStyle(.secondary)
                LabeledContent("Модуль відбитків (fpcalc)") {
                    Text(Fingerprinter.isAvailable ? "на місці" : "не знайдено").foregroundStyle(Fingerprinter.isAvailable ? .green : .red)
                }

            }
            Section("Обкладинки й тексти") {
                Toggle("Шукати обкладинку, якщо її немає або вона дрібна", isOn: $covers)
                Stepper("Замінювати, якщо менша за \(minCover) px", value: $minCover, in: 200...1200, step: 100)
                Stepper("Зберігати обкладинки до \(maxCover) px", value: $maxCover, in: 300...1600, step: 100)
                Toggle("Шукати й вшивати тексти пісень", isOn: $lyrics)
                Text("Текст на iPod видно, якщо під час треку кілька разів натиснути центральну кнопку.")
                    .font(.caption).foregroundStyle(.secondary)
            }
        }
        .formStyle(.grouped)
    }
}

struct CompilationSettings: View {
    @AppStorage(Pref.compilationAlbumArtist) var albumArtist = "Різні виконавці"
    @AppStorage(Pref.gaplessAll) var gapless = true

    var body: some View {
        Form {
            Section("Мої збірки") {
                TextField("Виконавець альбому для збірок", text: $albumArtist)
                Text("Однакове ім'я для всіх треків збірки тримає її одним альбомом у Cover Flow. Пункт «Compilations» на iPod вмикається в Settings → Music Menu.")
                    .font(.caption).foregroundStyle(.secondary)
            }
            Section("Відтворення") {
                Toggle("Ставити «без пауз» усім альбомам", isOn: $gapless)
                Text("Сусідні треки з одного альбому гратимуть впритул, як на CD. Іншим трекам це не заважає.")
                    .font(.caption).foregroundStyle(.secondary)
            }
        }
        .formStyle(.grouped)
    }
}

struct HotkeysSettings: View {
    struct Key: Identifiable { var keys: String; var action: String; var id: String { keys } }
    let keys: [Key] = [
        Key(keys: "⌘O", action: "Додати файли"),
        Key(keys: "⌘↩", action: "Обробити й закинути"),
        Key(keys: "⇧⌘U", action: "Закинути чергу на iPod"),
        Key(keys: "⌘R", action: "Оновити вміст iPod"),
        Key(keys: "⌘N", action: "Нова збірка"),
        Key(keys: "⌘1 … ⌘6", action: "Розділи: Закинути, Редактор, Черга, Збірки, iPod, Історія"),
        Key(keys: "⌘S", action: "Зберегти теги в редакторі"),
        Key(keys: "⌫", action: "Видалити вибрані треки з iPod (у вікні iPod)"),
        Key(keys: "⌘,", action: "Налаштування")
    ]
    var body: some View {
        Form {
            Section("Гарячі клавіші") {
                ForEach(keys) { k in
                    LabeledContent(k.action) { Text(k.keys).font(.body.monospaced()) }
                }
            }
        }
        .formStyle(.grouped)
    }
}
