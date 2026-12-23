import SwiftUI

struct QueueView: View {
    @EnvironmentObject var state: AppState
    @State private var selection = Set<UUID>()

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
                } label: { Label("Закинути зараз", systemImage: "arrow.down.to.line") }
                .buttonStyle(.borderedProminent)
                .disabled(!state.iPodConnected || state.queued.isEmpty || state.isSyncing)
            }
            .padding(16)

            SpaceMeter(adding: state.queuedSize).padding(.horizontal, 16).padding(.bottom, 10)

            List(selection: $selection) {
                Section("У черзі (\(state.queued.count))") {
                    ForEach(state.queued) { rec in
                        TrackLine(rec: rec)
                            .contextMenu {
                                Button("Змінити обкладинку альбому…") { state.chooseAlbumCover(for: [rec.id]) }
                                Button("Прибрати з черги (лишити тільки на Маку)") {
                                    state.update(rec.id) { $0.location = .onlyMac }
                                    state.save()
                                }
                            }
                    }
                }
                if !state.onlyMac.isEmpty {
                    Section("Тільки на Маку (\(state.onlyMac.count))") {
                        ForEach(state.onlyMac) { rec in
                            TrackLine(rec: rec)
                                .contextMenu {
                                    Button("Поставити в чергу на iPod") { state.enqueue([rec.id]) }
                                    Button("Змінити обкладинку альбому…") { state.chooseAlbumCover(for: [rec.id]) }
                                }
                        }
                    }
                }
            }
            .listStyle(.inset(alternatesRowBackgrounds: true))
            .overlay {
                if state.queued.isEmpty && state.onlyMac.isEmpty {
                    Text("Черга порожня").foregroundStyle(.secondary)
                }
            }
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
