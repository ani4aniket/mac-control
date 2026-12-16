// Turns a voice message into text for the Telegram agent, on this Mac (macOS 26 or newer). Nothing is sent anywhere.
// Prints {"text":"..."} or {"error":"..."}.
import AVFoundation
import Speech

enum Hear {
    static func run(_ path: String) -> Never {
        Task {
            do { finish("text", try await words(in: URL(fileURLWithPath: path))) } catch { finish("error", error.localizedDescription) }
        }
        dispatchMain()
    }

    private static func finish(_ key: String, _ value: String) -> Never {
        FileHandle.standardOutput.write((try? JSONEncoder().encode([key: value])) ?? Data("{}".utf8))
        exit(0)
    }

    private struct Problem: LocalizedError { let errorDescription: String? }

    private static func words(in url: URL) async throws -> String {
        guard #available(macOS 26, *), SpeechTranscriber.isAvailable else { throw Problem(errorDescription: "Voice messages need macOS 26 or newer.") }
        let mine = await SpeechTranscriber.supportedLocale(equivalentTo: .current)
        let locale = mine ?? Locale(identifier: "en_US")
        let ears = SpeechTranscriber(locale: locale, preset: .transcription)
        if let get = try await AssetInventory.assetInstallationRequest(supporting: [ears]) { try await get.downloadAndInstall() }  // macOS's own language files, once
        guard let file = try? AVAudioFile(forReading: url) else { throw Problem(errorDescription: "The recording couldn't be opened.") }
        let analyzer = SpeechAnalyzer(modules: [ears])
        let heard = Task {
            var all = ""
            for try await part in ears.results { all += String(part.text.characters) }
            return all
        }
        if let end = try await analyzer.analyzeSequence(from: file) { try await analyzer.finalizeAndFinish(through: end) } else { await analyzer.cancelAndFinishNow() }
        return try await heard.value.trimmingCharacters(in: .whitespacesAndNewlines)
    }
}
