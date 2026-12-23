import SwiftUI
import UniformTypeIdentifiers

/// Обкладинка з кешу або заглушка з ноткою.
struct CoverView: View {
    var path: String?
    var data: Data?
    var size: CGFloat = 44
    var corner: CGFloat = 4

    var body: some View {
        Group {
            if let data, let img = NSImage(data: data) {
                Image(nsImage: img).resizable().aspectRatio(contentMode: .fill)
            } else if let img = ImageUtil.image(fromFile: path) {
                Image(nsImage: img).resizable().aspectRatio(contentMode: .fill)
            } else {
                ZStack {
                    LinearGradient(colors: [.gray.opacity(0.35), .gray.opacity(0.15)], startPoint: .top, endPoint: .bottom)
                    Image(systemName: "music.note").font(.system(size: size * 0.4)).foregroundStyle(.secondary)
                }
            }
        }
        .frame(width: size, height: size)
        .clipShape(RoundedRectangle(cornerRadius: corner))
        .overlay(RoundedRectangle(cornerRadius: corner).stroke(.black.opacity(0.1)))
    }
}

/// Зона для кидання файлів угорі головного вікна.
struct DropZone: View {
    @EnvironmentObject var state: AppState
    @State private var targeted = false

    var body: some View {
        VStack(spacing: 8) {
            Image(systemName: "music.note.list")
                .font(.system(size: 34, weight: .light))
                .foregroundStyle(targeted ? Color.accentColor : .secondary)
            Text("Кинь сюди музику, папки, відео чи аудіокниги")
                .font(.headline)
            Text("Програма сама впізнає треки, поставить теги й обкладинки і закине на iPod")
                .font(.caption).foregroundStyle(.secondary)
            Button("Вибрати файли…") { state.chooseFiles() }
                .buttonStyle(.link)
        }
        .frame(maxWidth: .infinity)
        .frame(height: 150)
        .background(
            RoundedRectangle(cornerRadius: 14)
                .strokeBorder(style: StrokeStyle(lineWidth: 2, dash: [8, 6]))
                .foregroundStyle(targeted ? Color.accentColor : Color.secondary.opacity(0.5))
                .background(RoundedRectangle(cornerRadius: 14).fill(targeted ? Color.accentColor.opacity(0.08) : Color.clear))
        )
        .onDrop(of: [.fileURL], isTargeted: $targeted) { providers in
            FileDrop.load(providers) { urls in state.importURLs(urls) }
            return true
        }
    }
}

enum FileDrop {
    static func load(_ providers: [NSItemProvider], completion: @escaping @MainActor ([URL]) -> Void) {
        let group = DispatchGroup()
        var urls: [URL] = []
        let lock = NSLock()
        for p in providers where p.hasItemConformingToTypeIdentifier(UTType.fileURL.identifier) {
            group.enter()
            _ = p.loadObject(ofClass: URL.self) { url, _ in
                if let url { lock.lock(); urls.append(url); lock.unlock() }
                group.leave()
            }
        }
        group.notify(queue: .main) {
            Task { @MainActor in completion(urls) }
        }
    }
}

/// Шкала місця на iPod: зайнято, що додаємо, вільно.
struct SpaceMeter: View {
    @EnvironmentObject var state: AppState
    var adding: Int64

    var body: some View {
        if let snap = state.db.lastSnapshot, snap.capacity > 0 {
            let used = snap.capacity - snap.freeSpace
            let cap = Double(snap.capacity)
            VStack(alignment: .leading, spacing: 4) {
                GeometryReader { geo in
                    HStack(spacing: 0) {
                        Rectangle().fill(Color.accentColor).frame(width: geo.size.width * CGFloat(Double(used) / cap))
                        Rectangle().fill(adding > snap.freeSpace ? Color.red : Color.orange)
                            .frame(width: geo.size.width * CGFloat(min(Double(adding), Double(snap.freeSpace)) / cap))
                        Rectangle().fill(Color.secondary.opacity(0.2))
                    }
                }
                .frame(height: 8)
                .clipShape(Capsule())
                HStack {
                    Text("Вільно на iPod: \(Fmt.bytes(snap.freeSpace))")
                    if adding > 0 { Text("· додається: \(Fmt.bytes(adding))").foregroundStyle(adding > snap.freeSpace ? .red : .orange) }
                    Spacer()
                    if !state.iPodConnected { Text("дані з \(Fmt.date.string(from: snap.takenAt))").foregroundStyle(.secondary) }
                }
                .font(.caption)
            }
        } else {
            Text("Підключи iPod, щоб побачити, скільки на ньому місця.")
                .font(.caption).foregroundStyle(.secondary)
        }
    }
}

struct LocationBadge: View {
    var location: TrackLocation
    var info: (text: String, color: Color, icon: String) {
        switch location {
        case .onIPod: return ("на iPod", .green, "checkmark.circle.fill")
        case .onlyMac: return ("тільки на Маку", .blue, "laptopcomputer")
        case .queued: return ("у черзі", .orange, "clock.fill")
        case .failed: return ("проблема", .red, "exclamationmark.triangle.fill")
        }
    }
    var body: some View {
        Label(info.text, systemImage: info.icon)
            .font(.caption2)
            .foregroundStyle(info.color)
            .labelStyle(.titleAndIcon)
    }
}
