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
    @EnvironmentObject var state: AppState
    @AppStorage(Pref.autoSyncOnConnect) var autoSync = true
    @AppStorage(Pref.autoDeleteAfterVerify) var autoDelete = true
    @AppStorage(Pref.alsoAddToMusic) var alsoMusic = false
    @AppStorage(Pref.askPlaylistForLoose) var askPlaylist = true
    @AppStorage(Pref.showMenuBarIcon) var menuBar = true
    @AppStorage(Pref.theme) var theme = "system"
    @AppStorage(Pref.orangeAccent) var orange = false
    @AppStorage(Pref.iPodModel) var model = "C293"
    @AppStorage(Pref.archiveCopy) var archiveCopy = true
    @AppStorage(Pref.archiveOriginals) var archiveOriginals = true
    @AppStorage(Pref.archiveCopyDir) var archiveCopyDir = ""
    @AppStorage(Pref.archiveOriginalsDir) var archiveOriginalsDir = ""

    func pickFolder() -> String? {
        let p = NSOpenPanel()
        p.canChooseDirectories = true
        p.canChooseFiles = false
        p.canCreateDirectories = true
        p.prompt = "Вибрати"
        return p.runModal() == .OK ? p.url?.path : nil
    }

    static let models: [(String, String)] = [
        ("C293", "iPod classic 160 ГБ (2009, сріблястий)"), ("C297", "iPod classic 160 ГБ (2009, чорний)"),
        ("B562", "iPod classic 120 ГБ (2008, сріблястий)"), ("B565", "iPod classic 120 ГБ (2008, чорний)"),
        ("B029", "iPod classic 80 ГБ (2007, сріблястий)"), ("B147", "iPod classic 80 ГБ (2007, чорний)"),
        ("B145", "iPod classic 160 ГБ (2007, сріблястий)"), ("B150", "iPod classic 160 ГБ (2007, чорний)")
    ]

    var body: some View {
        Form {
            Section("iPod") {
                Toggle("Синхронізувати одразу, коли підключаю iPod або закидаю нове", isOn: $autoSync)
                Toggle("Прибирати готові файли з Мака, коли вони вже на iPod", isOn: $autoDelete)
                Text("Файли йдуть у Кошик, тож їх можна повернути, поки Кошик не очищено.")
                    .font(.caption).foregroundStyle(.secondary)
                Picker("Модель", selection: $model) {
                    ForEach(Self.models, id: \.0) { Text($0.1).tag($0.0) }
                }
                Text("Потрібна лише тоді, коли iPod сам не повідомляє модель. Від неї залежать розміри обкладинок і підпис бази.")
                    .font(.caption).foregroundStyle(.secondary)
                HStack {
                    Button("Повернути копію бази iPod") { Task { await state.restoreLatestBackup() } }
                        .disabled(!state.iPodConnected || state.backups.isEmpty)
                    Button("Прибрати зайві файли з iPod") { Task { await state.cleanOrphans() } }
                        .disabled(!state.iPodConnected)
                }
                Text("Перед кожним записом PodDrop зберігає копію бази iPod (п'ять останніх). «Зайві файли» — це музика, що лишилась на iPod без запису в базі, наприклад після висмикнутого кабелю.")
                    .font(.caption).foregroundStyle(.secondary)
            }
            Section("Імпорт") {
                Toggle("Питати, чи робити плейлист з окремих треків", isOn: $askPlaylist)
                Toggle("Також додавати оброблені файли в «Музику»", isOn: $alsoMusic)
                Toggle("Нотка в рядку меню (на неї можна кидати файли)", isOn: $menuBar)
                Text("Нотка з'явиться чи зникне після перезапуску програми.").font(.caption).foregroundStyle(.secondary)
            }
            Section("Вигляд") {
                Picker("Тема", selection: $theme) {
                    Text("Як у системі").tag("system"); Text("Світла").tag("light"); Text("Темна").tag("dark")
                }
                Toggle("Помаранчевий акцент замість системного", isOn: $orange)
            }
            Section("Про програму") {
                LabeledContent("PodDrop") { Text(AppState.versionString) }
                LabeledContent("Запис на iPod") { Text(PodSync.isAvailable ? "працює" : "помічник не знайдено").foregroundStyle(PodSync.isAvailable ? .green : .red) }
            }
            Section("Папки") {
                LabeledContent("Готові файли") { Text(Paths.processed.path).font(.caption).textSelection(.enabled) }
                Button("Показати у Finder") { NSWorkspace.shared.open(Paths.processed) }
            }
            Section("Архів для диска") {
                Toggle("Зберігати «Копію iPod»: ті самі файли й теги, що на iPod", isOn: $archiveCopy)
                LabeledContent("Папка") {
                    HStack {
                        Text(Archive.copyDir.path).font(.caption).textSelection(.enabled).lineLimit(1).truncationMode(.middle)
                        Button("Змінити…") { if let p = pickFolder() { archiveCopyDir = p } }
                        Button("Показати") {
                            try? FileManager.default.createDirectory(at: Archive.copyDir, withIntermediateDirectories: true)
                            NSWorkspace.shared.open(Archive.copyDir)
                        }
                    }
                }
                Toggle("Зберігати «Оригінали»: без втрат (FLAC) або як був, з тими самими тегами", isOn: $archiveOriginals)
                LabeledContent("Папка") {
                    HStack {
                        Text(Archive.originalsDir.path).font(.caption).textSelection(.enabled).lineLimit(1).truncationMode(.middle)
                        Button("Змінити…") { if let p = pickFolder() { archiveOriginalsDir = p } }
                        Button("Показати") {
                            try? FileManager.default.createDirectory(at: Archive.originalsDir, withIntermediateDirectories: true)
                            NSWorkspace.shared.open(Archive.originalsDir)
                        }
                    }
                }
                Text("Обидві папки складено як Виконавець / Рік - Альбом / Трек, з cover.jpg. Їх можна просто записати на диск.")
                    .font(.caption).foregroundStyle(.secondary)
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
    @AppStorage(Pref.listenAlways) var listenAlways = false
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
                Toggle("Завжди перевіряти треки за звуком (повільно)", isOn: $listenAlways)
                Text("Вимкнено: програма бере альбом з назви папки й тегів, а за звуком перевіряє лише кнопкою «Перевірити за звуком».")
                    .font(.caption).foregroundStyle(.secondary)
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
                Text("Однакове ім'я для всіх треків збірки тримає її одним альбомом у Cover Flow. Збірку робиш у вкладці iPod: виділи пісні → меню → «Зробити збірку». Пункт «Compilations» на iPod вмикається в Settings → Music Menu.")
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
        Key(keys: "⌘↩", action: "Обробити закинуті файли"),
        Key(keys: "⌘S", action: "Синхронізувати iPod"),
        Key(keys: "⌘E", action: "Вийняти iPod"),
        Key(keys: "⌘R", action: "Перечитати iPod"),
        Key(keys: "⌘Z", action: "Скасувати останню зміну"),
        Key(keys: "⌘N", action: "Новий плейлист"),
        Key(keys: "⇧⌘K", action: "Перевірити всі теги"),
        Key(keys: "⌘1 … ⌘9", action: "Розділи: Додати, Виконавці, Альбоми, Пісні, Фільми, ТВ-шоу, Подкасти, Аудіокниги, Історія"),
        Key(keys: "⌫", action: "Видалити вибране з iPod (або з плейлиста)"),
        Key(keys: "Подвійне клацання", action: "Інформація і теги"),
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
