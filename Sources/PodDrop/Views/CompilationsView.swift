import SwiftUI
import UniformTypeIdentifiers

struct CompilationsView: View {
    @EnvironmentObject var state: AppState
    @State private var selected: UUID?
    @State private var newName = ""
    @State private var askingName = false

    var body: some View {
        VStack(spacing: 0) {
            HStack {
                VStack(alignment: .leading, spacing: 2) {
                    Text("Мої збірки").font(.title2.bold())
                    Text("На iPod кожна збірка — це альбом з обкладинкою, тож він є в Cover Flow. Рідні альбоми треків програма пам'ятає.")
                        .font(.callout).foregroundStyle(.secondary)
                }
                Spacer()
                Button { askingName = true } label: { Label("Нова збірка", systemImage: "plus") }
            }
            .padding(16)

            if state.db.compilations.isEmpty {
                Spacer()
                Text("Збірок ще немає. Створи першу або вибери «Моя збірка», коли кидаєш файли.").foregroundStyle(.secondary)
                Spacer()
            } else {
                CoverFlow(items: state.db.compilations, selected: $selected)
                    .frame(height: 300)
                Divider()
                if let id = selected ?? state.db.compilations.first?.id, state.compilation(id) != nil {
                    CompilationEditor(cid: id).id(id)
                } else {
                    Spacer()
                }
            }
        }
        .onAppear { if selected == nil { selected = state.db.compilations.first?.id } }
        .onChange(of: state.pendingNewCompilation) { v in if v { askingName = true; state.pendingNewCompilation = false } }
        .alert("Нова збірка", isPresented: $askingName) {
            TextField("Назва", text: $newName)
            Button("Створити") {
                selected = state.createCompilation(newName)
                newName = ""
            }
            Button("Скасувати", role: .cancel) { newName = "" }
        }
    }
}

/// Cover Flow як у старому iTunes: обкладинки повертаються в 3D, центральна — прямо.
struct CoverFlow: View {
    @EnvironmentObject var state: AppState
    var items: [Compilation]
    @Binding var selected: UUID?
    let side: CGFloat = 190

    var body: some View {
        GeometryReader { outer in
            let center = outer.frame(in: .global).midX
            ScrollViewReader { proxy in
                ScrollView(.horizontal, showsIndicators: false) {
                    HStack(spacing: -30) {
                        Spacer().frame(width: max(outer.size.width / 2 - side / 2, 0))
                        ForEach(items) { c in
                            GeometryReader { geo in
                                let mid = geo.frame(in: .global).midX
                                let offset = (mid - center) / max(outer.size.width / 2, 1)
                                let angle = max(min(-offset * 70, 60), -60)
                                VStack(spacing: 6) {
                                    cover(c)
                                    cover(c)
                                        .scaleEffect(x: 1, y: -1)
                                        .frame(height: side * 0.3, alignment: .top)
                                        .clipped()
                                        .mask(LinearGradient(colors: [.black.opacity(0.35), .clear], startPoint: .top, endPoint: .bottom))
                                }
                                .rotation3DEffect(.degrees(angle), axis: (x: 0, y: 1, z: 0), perspective: 0.6)
                                .scaleEffect(1 - min(abs(offset), 1) * 0.18)
                                .zIndex(-Double(abs(offset)))
                                .onTapGesture {
                                    selected = c.id
                                    withAnimation(.spring(response: 0.45)) { proxy.scrollTo(c.id, anchor: .center) }
                                }
                            }
                            .frame(width: side, height: side * 1.35)
                            .id(c.id)
                        }
                        Spacer().frame(width: max(outer.size.width / 2 - side / 2, 0))
                    }
                    .padding(.top, 20)
                }
                .onAppear { if let s = selected { proxy.scrollTo(s, anchor: .center) } }
            }
            .overlay(alignment: .bottom) {
                if let s = selected, let c = state.compilation(s) {
                    VStack(spacing: 2) {
                        Text(c.name).font(.headline)
                        Text("\(c.trackIDs.count) трек(ів)").font(.caption).foregroundStyle(.secondary)
                    }
                    .padding(.bottom, 8)
                }
            }
        }
        .background(LinearGradient(colors: [Color.black.opacity(0.06), Color.black.opacity(0.18)], startPoint: .top, endPoint: .bottom))
    }

    func cover(_ c: Compilation) -> some View {
        CoverView(path: c.coverFile, size: side, corner: 2)
            .shadow(color: .black.opacity(0.3), radius: 6, y: 4)
            .overlay(RoundedRectangle(cornerRadius: 2).stroke(selected == c.id ? Color.accentColor : .clear, lineWidth: 3))
    }
}

struct CompilationEditor: View {
    @EnvironmentObject var state: AppState
    let cid: UUID
    @State private var name = ""
    @State private var adding = false
    @State private var confirmDelete = false

    var body: some View {
        let c = state.compilation(cid)
        HStack(alignment: .top, spacing: 16) {
            VStack(spacing: 8) {
                CoverView(path: c?.coverFile, size: 150, corner: 6)
                    .onDrop(of: [.fileURL], isTargeted: nil) { providers in
                        FileDrop.load(providers) { urls in
                            if let u = urls.first, let d = try? Data(contentsOf: u) { state.setCompilationCover(cid, imageData: d) }
                        }
                        return true
                    }
                Button("Вибрати обкладинку…") { chooseCover() }.buttonStyle(.link)
                Text("або перетягни картинку").font(.caption2).foregroundStyle(.secondary)
            }
            VStack(alignment: .leading, spacing: 8) {
                HStack {
                    TextField("Назва збірки", text: $name)
                        .textFieldStyle(.roundedBorder)
                        .font(.title3)
                        .onSubmit { state.renameCompilation(cid, to: name) }
                    Button("Перейменувати") { state.renameCompilation(cid, to: name) }
                        .disabled(name.trimmed.isEmpty || name == c?.name)
                    Button { adding = true } label: { Label("Додати треки", systemImage: "plus") }
                    Button(role: .destructive) { confirmDelete = true } label: { Label("Розібрати", systemImage: "trash") }
                }
                List {
                    ForEach(Array((c?.trackIDs ?? []).enumerated()), id: \.element) { i, id in
                        if let r = state.record(id) {
                            HStack {
                                Text("\(i + 1)").font(.caption.monospacedDigit()).foregroundStyle(.secondary).frame(width: 24, alignment: .trailing)
                                TrackLine(rec: r)
                            }
                            .contextMenu {
                                Button("Прибрати зі збірки (повернути в рідний альбом)") { state.removeTracks([id], from: cid) }
                                Menu("Перенести в іншу збірку") {
                                    ForEach(state.db.compilations.filter { $0.id != cid }) { other in
                                        Button(other.name) { state.addTracks([id], to: other.id) }
                                    }
                                }
                            }
                        }
                    }
                    .onMove { from, to in state.moveTracks(in: cid, from: from, to: to) }
                }
                .listStyle(.inset(alternatesRowBackgrounds: true))
                Text("Перетягуй треки, щоб змінити порядок. Зміни потрапляють і на iPod (якщо він не підключений — при наступному підключенні).")
                    .font(.caption).foregroundStyle(.secondary)
            }
        }
        .padding(16)
        .onAppear { name = c?.name ?? "" }
        .sheet(isPresented: $adding) { AddTracksSheet(cid: cid) }
        .confirmationDialog("Розібрати збірку «\(c?.name ?? "")»?", isPresented: $confirmDelete) {
            Button("Розібрати", role: .destructive) { state.deleteCompilation(cid) }
        } message: {
            Text("Треки нікуди не зникнуть: вони повернуться у свої рідні альбоми, і на iPod теж.")
        }
    }

    func chooseCover() {
        let p = NSOpenPanel()
        p.allowedContentTypes = [.image]
        if p.runModal() == .OK, let u = p.url, let d = try? Data(contentsOf: u) { state.setCompilationCover(cid, imageData: d) }
    }
}

struct AddTracksSheet: View {
    @EnvironmentObject var state: AppState
    @Environment(\.dismiss) private var dismiss
    let cid: UUID
    @State private var search = ""
    @State private var picked = Set<UUID>()

    var candidates: [TrackRecord] {
        let list = state.db.tracks.filter { $0.compilationID != cid && $0.kind == .music && $0.location != .failed }
        guard !search.trimmed.isEmpty else { return list }
        let k = search.normalizedKey
        return list.filter { ($0.tags.title + $0.tags.artist + $0.tags.album).normalizedKey.contains(k) }
    }

    var body: some View {
        VStack(alignment: .leading, spacing: 10) {
            Text("Додати треки в збірку").font(.headline)
            TextField("Пошук: назва, виконавець, альбом", text: $search).textFieldStyle(.roundedBorder)
            List(candidates, selection: $picked) { r in
                TrackLine(rec: r).tag(r.id)
            }
            .frame(minHeight: 320)
            Text("Треки, яких уже немає на Маку, теж можна додати: теги зміняться прямо на iPod.")
                .font(.caption).foregroundStyle(.secondary)
            HStack {
                Spacer()
                Button("Скасувати") { dismiss() }
                Button("Додати (\(picked.count))") {
                    state.addTracks(Array(picked), to: cid)
                    dismiss()
                }
                .keyboardShortcut(.defaultAction)
                .disabled(picked.isEmpty)
            }
        }
        .padding(20)
        .frame(width: 620, height: 520)
    }
}
