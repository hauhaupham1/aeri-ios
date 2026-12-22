#if DEBUG
import Foundation

/// The UI tests' own audio (UITests/server.py) in place of YouTube's, which turns build
/// servers away. Not in the app that's released.
enum TestAudio {
    private static let server = ProcessInfo.processInfo.environment["AERI_TEST_AUDIO"]
    /// Shows the signed-in screens with made-up contents, as no test can sign in.
    static let account = ProcessInfo.processInfo.environment["AERI_TEST_ACCOUNT"] != nil
    private static let lock = NSLock()
    private nonisolated(unsafe) static var first: String?

    static func stream(_ id: String) -> StreamInfo? {
        guard let server else { return nil }
        // The first song asked for is short, so that a test hears it end.
        let short = lock.withLock { () -> Bool in
            if first == nil { first = id }
            return first == id
        }
        return StreamInfo(hls: "\(server)/\(short ? "a" : "b")/index.m3u8", file: nil, duration_ms: short ? 14000 : 40000, loudness_db: 3, user_agent: "Aeri test")
    }

    static func download(to stem: URL) async throws -> SavedFile? {
        guard let server, let url = URL(string: "\(server)/song.m4a") else { return nil }
        let (data, _) = try await URLSession.shared.data(from: url)
        try data.write(to: stem.appendingPathExtension("m4a"))
        return SavedFile(ext: "m4a", bytes: data.count, duration_ms: 30000, loudness_db: nil)
    }
}
#endif
