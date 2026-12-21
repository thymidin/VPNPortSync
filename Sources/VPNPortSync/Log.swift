import Foundation

/// ~/Library/Logs/VPNPortSync.log, kept under about half a megabyte.
enum Log {
    static let maximumSize: UInt64 = 512 * 1024
    static let keptLines = 1000

    static let url: URL = {
        let dir = FileManager.default.homeDirectoryForCurrentUser
            .appendingPathComponent("Library/Logs", isDirectory: true)
        try? FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
        return dir.appendingPathComponent("VPNPortSync.log")
    }()

    static func append(_ message: String) {
        let formatter = DateFormatter()
        formatter.locale = Locale(identifier: "en_US_POSIX")
        formatter.dateFormat = "yyyy-MM-dd HH:mm:ss"
        let line = Data("\(formatter.string(from: Date())) \(message)\n".utf8)
        guard let handle = try? FileHandle(forWritingTo: url) else {
            try? line.write(to: url)
            return
        }
        let size = (try? handle.seekToEnd()) ?? 0
        try? handle.write(contentsOf: line)
        try? handle.close()
        if size > maximumSize {
            try? Data((lastLines(keptLines) + "\n").utf8).write(to: url, options: .atomic)
        }
    }

    static func lastLines(_ count: Int) -> String {
        guard let data = try? Data(contentsOf: url) else { return "" }
        return String(decoding: data, as: UTF8.self)
            .split(separator: "\n").suffix(count).joined(separator: "\n")
    }
}
