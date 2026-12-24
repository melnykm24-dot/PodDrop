import SwiftUI
import UniformTypeIdentifiers

struct ContentView: View {
    @EnvironmentObject var state: AppState
    @Environment(\.openWindow) private var openWindow

    var body: some View {
        NavigationSplitView {
            List(selection: Binding<AppSection?>(get: { state.section }, set: { if let s = $0 { state.section = s } })) {
                ForEach(AppSection.allCases) { s in
                    Label {
                        HStack {
                            Text(s.title)
                            Spacer()
                            badge(for: s)
                        }
                    } icon: {
                        Image(systemName: s.icon)
                    }
                    .tag(s)
                }
            }
            .navigationSplitViewColumnWidth(min: 170, ideal: 190)
            .safeAreaInset(edge: .bottom) { iPodFooter }
        } detail: {
            VStack(spacing: 0) {
                if let v = state.newerVersionInstalled {
                    HStack {
                        Image(systemName: "arrow.triangle.2.circlepath").foregroundStyle(Color.accentColor)
                        Text("Встановлено нову версію PodDrop \(v), а працює ще стара. Перезапусти, щоб зміни запрацювали.")
                        Spacer()
                        Button("Перезапустити") { state.relaunch() }.buttonStyle(.borderedProminent)
                    }
                    .padding(10)
                    .background(Color.accentColor.opacity(0.1))
                }
                switch state.section {
                case .importer: ImportView()
                case .editor: EditorView()
                case .queue: QueueView()
                case .compilations: CompilationsView()
                case .ipod: IPodView()
                case .history: HistoryView()
                }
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
        .onAppear { state.openMainWindow = { openWindow(id: "main") } }
    }

    @ViewBuilder func badge(for s: AppSection) -> some View {
        switch s {
        case .queue where !state.queued.isEmpty:
            Text("\(state.queued.count)").font(.caption2.bold()).padding(.horizontal, 6).padding(.vertical, 1)
                .background(Capsule().fill(Color.orange.opacity(0.25)))
        case .importer where !state.groups.isEmpty:
            Text("\(state.groups.reduce(0) { $0 + $1.items.count })").font(.caption2).foregroundStyle(.secondary)
        default: EmptyView()
        }
    }

    var iPodFooter: some View {
        HStack(spacing: 8) {
            Circle().fill(state.iPodConnected ? Color.green : Color.secondary.opacity(0.4)).frame(width: 8, height: 8)
            VStack(alignment: .leading, spacing: 1) {
                Text(state.iPodName ?? state.iPodDisk?.lastPathComponent ?? "iPod не підключено").font(.caption.bold()).lineLimit(1)
                if let snap = state.db.lastSnapshot {
                    Text("вільно \(Fmt.bytes(snap.freeSpace))").font(.caption2).foregroundStyle(.secondary)
                }
                Text("PodDrop, \(AppState.versionString)").font(.caption2).foregroundStyle(.tertiary)
            }
            Spacer()
        }
        .padding(10)
    }
}
