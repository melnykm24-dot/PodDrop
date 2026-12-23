import Foundation

/// Аудіовідбиток через fpcalc (Chromaprint). fpcalc кладеться всередину програми при збиранні.
enum Fingerprinter {
    struct Result { var fingerprint: String; var duration: Int }

    static var fpcalcURL: URL? {
        if let u = Bundle.main.url(forResource: "fpcalc", withExtension: nil), FileManager.default.isExecutableFile(atPath: u.path) { return u }
        for p in ["/opt/homebrew/bin/fpcalc", "/usr/local/bin/fpcalc"] where FileManager.default.isExecutableFile(atPath: p) {
            return URL(fileURLWithPath: p)
        }
        return nil
    }

    static var isAvailable: Bool { fpcalcURL != nil }

    static func fingerprint(_ url: URL) async -> Result? {
        guard let exe = fpcalcURL else { return nil }
        return await withCheckedContinuation { cont in
            DispatchQueue.global(qos: .userInitiated).async {
                let p = Process()
                p.executableURL = exe
                p.arguments = ["-json", "-length", "120", url.path]
                let out = Pipe()
                p.standardOutput = out
                p.standardError = Pipe()
                do { try p.run() } catch { cont.resume(returning: nil); return }
                let data = out.fileHandleForReading.readDataToEndOfFile()
                p.waitUntilExit()
                struct J: Decodable { let duration: Double; let fingerprint: String }
                guard p.terminationStatus == 0, let j = try? JSONDecoder().decode(J.self, from: data) else {
                    cont.resume(returning: nil); return
                }
                cont.resume(returning: Result(fingerprint: j.fingerprint, duration: Int(j.duration.rounded())))
            }
        }
    }
}
