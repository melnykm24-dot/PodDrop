import Foundation

/// Аудіовідбиток через fpcalc (Chromaprint). fpcalc кладеться всередину програми при збиранні.
enum Fingerprinter {
    struct Result { var fingerprint: String; var duration: Int }

    enum FPError: LocalizedError {
        case missing, launch(String), failed(String)
        var errorDescription: String? {
            switch self {
            case .missing: return "Модуль розпізнавання за звуком (fpcalc) не знайдено в програмі."
            case .launch(let s): return "Модуль розпізнавання за звуком не запустився: \(s)"
            case .failed(let s): return "Модуль розпізнавання не зміг прочитати файл: \(s)"
            }
        }
    }

    static var fpcalcURL: URL? {
        if let u = Bundle.main.url(forResource: "fpcalc", withExtension: nil), FileManager.default.fileExists(atPath: u.path) { return u }
        for p in ["/opt/homebrew/bin/fpcalc", "/usr/local/bin/fpcalc"] where FileManager.default.isExecutableFile(atPath: p) {
            return URL(fileURLWithPath: p)
        }
        return nil
    }

    static var isAvailable: Bool { fpcalcURL != nil }

    /// Запускає fpcalc з аргументами. Повертає (код виходу, stdout, stderr).
    static func run(_ args: [String]) async -> (Int32, Data, String, Error?) {
        guard let exe = fpcalcURL else { return (-1, Data(), "", FPError.missing) }
        return await withCheckedContinuation { cont in
            DispatchQueue.global(qos: .userInitiated).async {
                // Якщо файл втратив біт виконання (буває після розпакування) — повертаємо.
                if !FileManager.default.isExecutableFile(atPath: exe.path) {
                    try? FileManager.default.setAttributes([.posixPermissions: 0o755], ofItemAtPath: exe.path)
                }
                let p = Process()
                p.executableURL = exe
                p.arguments = args
                let out = Pipe(), err = Pipe()
                p.standardOutput = out
                p.standardError = err
                do { try p.run() } catch {
                    cont.resume(returning: (-1, Data(), "", FPError.launch(error.localizedDescription)))
                    return
                }
                let data = out.fileHandleForReading.readDataToEndOfFile()
                let e = String(decoding: err.fileHandleForReading.readDataToEndOfFile(), as: UTF8.self).trimmed
                p.waitUntilExit()
                if p.terminationReason == .uncaughtSignal {
                    cont.resume(returning: (p.terminationStatus, data, e, FPError.launch("macOS зупинила його (сигнал \(p.terminationStatus)). Можливо, його заблокував захист Gatekeeper.")))
                    return
                }
                cont.resume(returning: (p.terminationStatus, data, e, nil))
            }
        }
    }

    static func fingerprint(_ url: URL) async -> Swift.Result<Result, FPError> {
        let (code, data, err, launchError) = await run(["-json", "-length", "120", url.path])
        if let e = launchError as? FPError { return .failure(e) }
        struct J: Decodable { let duration: Double; let fingerprint: String }
        guard code == 0, let j = try? JSONDecoder().decode(J.self, from: data) else {
            return .failure(.failed(err.isEmpty ? "код \(code)" : err))
        }
        return .success(Result(fingerprint: j.fingerprint, duration: Int(j.duration.rounded())))
    }

    /// Для Налаштувань: чи запускається модуль.
    static func selfTest() async -> String {
        guard isAvailable else { return FPError.missing.localizedDescription }
        let (code, data, err, launchError) = await run(["-version"])
        if let e = launchError { return e.localizedDescription }
        let v = String(decoding: data, as: UTF8.self).trimmed
        return code == 0 ? "Працює (\(v.isEmpty ? err : v))" : "Помилка: \(err.isEmpty ? "код \(code)" : err)"
    }
}
