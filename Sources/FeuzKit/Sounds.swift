import Foundation

enum Sounds {
    static let defaultName = "Glass"

    private static var directories: [String] {
        ["/System/Library/Sounds", "/Library/Sounds", ("~/Library/Sounds" as NSString).expandingTildeInPath]
    }

    static func available() -> [String] {
        var names = Set<String>()
        for dir in directories {
            for file in (try? FileManager.default.contentsOfDirectory(atPath: dir)) ?? [] where !file.hasPrefix(".") {
                names.insert((file as NSString).deletingPathExtension)
            }
        }
        return names.sorted()
    }

    // resolve validates a --sound value and returns what the overlay should play: a canonical sound
    // name, an absolute file path, or nil for silence.
    static func resolve(_ input: String) throws -> String? {
        let s = input.trimmingCharacters(in: .whitespaces)
        if ["", "none", "off", "silent"].contains(s.lowercased()) {
            return nil
        }
        if s.contains("/") {
            let path = URL(fileURLWithPath: (s as NSString).expandingTildeInPath).standardizedFileURL.path
            guard FileManager.default.fileExists(atPath: path) else { throw FeuzError("no sound file at \(path)") }
            return path
        }
        if let match = available().first(where: { $0.caseInsensitiveCompare(s) == .orderedSame }) {
            return match
        }
        throw FeuzError("unknown sound \"\(s)\" (see `feuz sounds`, pass a file path, or use `none`)")
    }
}
