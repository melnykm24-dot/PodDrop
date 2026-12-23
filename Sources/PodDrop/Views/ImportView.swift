import SwiftUI
import UniformTypeIdentifiers

struct ImportView: View {
    @EnvironmentObject var state: AppState
    @State private var editing: EditTarget?

    struct EditTarget: Identifiable { var group: UUID; var item: UUID; var id: UUID { item } }

    var body: some View {
        VStack(spacing: 0) {
            DropZone().padding(16)
            if state.groups.isEmpty {
                Spacer()
                VStack(spacing: 6) {
                    Text("Поки нічого не кинуто").foregroundStyle(.secondary)
                    if !state.queued.isEmpty {
                        Text("У черзі на iPod: \(state.queued.count) трек(ів)").font(.caption).foregroundStyle(.secondary)
                    }
                }
                Spacer()
            } else {
                List {
                    ForEach($state.groups) { $group in
                        Section {
                            ForEach($group.items) { $item in
                                ImportRow(item: $item)
                                    .contentShape(Rectangle())
                                    .onTapGesture(count: 2) { editing = EditTarget(group: group.id, item: item.id) }
                                    .contextMenu {
                                        Button("Змінити теги…") { editing = EditTarget(group: group.id, item: item.id) }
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
            SpaceMeter(adding: state.pendingImportSize + state.queuedSize).frame(maxWidth: 420)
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
                Label(state.iPodConnected ? "Обробити й закинути на iPod" : "Обробити й поставити в чергу", systemImage: "arrow.down.to.line")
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
                    Text("Моя збірка (Cover Flow)").tag(2)
                }
                .labelsHidden()
                .frame(width: 230)
                if destinationKind.wrappedValue != 0 {
                    TextField("Назва", text: $group.newName)
                        .frame(width: 180)
                        .onSubmit { applyName() }
                        .onChange(of: group.newName) { _ in applyName() }
                }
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

    var body: some View {
        HStack(spacing: 10) {
            Toggle("", isOn: $item.include).labelsHidden().toggleStyle(.checkbox)
            CoverView(data: item.cover, size: 44)
            VStack(alignment: .leading, spacing: 2) {
                HStack(spacing: 6) {
                    if item.tags.trackNumber > 0 { Text("\(item.tags.trackNumber).").foregroundStyle(.secondary) }
                    Text(item.tags.title.isEmpty ? item.url.lastPathComponent : item.tags.title).fontWeight(.medium).lineLimit(1)
                    if item.tags.compilation { tag("Збірка") }
                    if !item.tags.lyrics.isEmpty { tag("текст") }
                }
                Text([item.tags.artist, item.tags.album, item.tags.year].filter { !$0.isEmpty }.joined(separator: " · "))
                    .font(.caption).foregroundStyle(.secondary).lineLimit(1)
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
                if let by = item.recognizedBy { Text("впізнано \(by)").font(.caption2).foregroundStyle(.green) }
            }
            Picker("", selection: $item.kind) {
                ForEach(MediaKind.allCases) { Text($0.title).tag($0) }
            }
            .labelsHidden().frame(width: 120)
            .disabled(item.kind == .video)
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

    var body: some View {
        VStack(alignment: .leading, spacing: 14) {
            HStack(alignment: .top, spacing: 16) {
                CoverView(data: cover, size: 140, corner: 8)
                    .onDrop(of: [.fileURL, .image], isTargeted: nil) { providers in
                        FileDrop.load(providers) { urls in
                            if let u = urls.first, let d = try? Data(contentsOf: u) {
                                cover = ImageUtil.normalizedCover(d, maxSide: Pref.d.integer(forKey: Pref.coverMaxSize)) ?? d
                            }
                        }
                        return true
                    }
                    .help("Перетягни сюди картинку, щоб замінити обкладинку")
                Form {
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
                    Picker("Тип", selection: $kind) { ForEach(MediaKind.allCases) { Text($0.title).tag($0) } }
                }
            }
            Text("Текст пісні").font(.caption).foregroundStyle(.secondary)
            TextEditor(text: $tags.lyrics).font(.callout).frame(height: 140)
                .overlay(RoundedRectangle(cornerRadius: 4).stroke(.separator))
            HStack {
                Spacer()
                Button("Готово") { dismiss() }.keyboardShortcut(.defaultAction)
            }
        }
        .padding(20)
        .frame(width: 640)
    }
}
