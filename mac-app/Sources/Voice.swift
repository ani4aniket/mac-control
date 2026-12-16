// Voice control: Whisper, a free speech recognizer that runs on this Mac. The bot lets it listen along with macOS, so
// Claude can compare what both heard (see listen() in telegram-agent/bot.py).
import Foundation

enum Voice {
    static let folder = home + "/Library/Application Support/Mac Ctrl/speech"
    static let name = "ggml-large-v3-turbo-q5_0.bin"
    // One fixed version of the file, so it can be checked
    static let link = "https://huggingface.co/ggerganov/whisper.cpp/resolve/5359861c739e955e79d9a303bcbc70fb988958b1/" + name
    static let size = 574_041_195
    static let sha = "394221709cd5ad1f40c46e6031ca61bce88931e6e088c188294c6d5a55ffa7e2"

    static var ready: Bool { tool("whisper-cli") != nil && FileManager.default.fileExists(atPath: folder + "/" + name) }

    /// How much of the speech model is here, while it downloads.
    static var progress: String {
        let have = (try? FileManager.default.attributesOfItem(atPath: folder + "/model.part"))?[.size] as? Int ?? 0
        return have == 0 ? "Installing Whisper. This can take a few minutes." : have < size ? "Downloading the speech model: \(have * 100 / size)%" : "Checking the download…"
    }

    /// Downloads the speech model. Carries on where a broken download stopped. Returns what went wrong, or nil.
    static func download() -> String? {
        let fm = FileManager.default, part = folder + "/model.part", file = folder + "/" + name
        if fm.fileExists(atPath: file) { return nil }
        try? fm.createDirectory(atPath: folder, withIntermediateDirectories: true)
        let have = (try? fm.attributesOfItem(atPath: part))?[.size] as? Int ?? 0
        if have < size {
            let rc = sh("/usr/bin/curl", ["-fsSL", "--retry", "3", "-C", "-", "--proto", "=https", "--proto-redir", "=https", "-o", part, link], timeout: 7200).0
            if rc == 23 { return "The speech model couldn't be saved. It needs 574 MB of free space." }
            guard rc == 0 else { return "The speech model couldn't be downloaded. Check the internet connection and try again. It carries on where it stopped." }
        }
        guard sh("/usr/bin/shasum", ["-a", "256", part], timeout: 120).1.hasPrefix(sha) else {
            try? fm.removeItem(atPath: part)
            return "The speech model arrived damaged, so it wasn't used. Try again."
        }
        return (try? fm.moveItem(atPath: part, toPath: file)) == nil ? "The speech model couldn't be saved." : nil
    }
}
