import CryptoKit
import Foundation

public struct BoardPiece: Equatable, Sendable {
    public var championName: String
    public var itemNames: [String]
    public var starLevel: Int
}

public struct SnapshotPlayer: Equatable, Sendable {
    public var puuid: String
    public var health: Int?
    public var board: [BoardPiece]
}

public struct ParsedSnapshot: Equatable, Sendable {
    public var gameId: Int64
    public var queueType: String?
    public var setName: String?
    public var gameSeconds: Int64?
    public var players: [SnapshotPlayer]
}

/// A snapshot read from disk, ready for the store.
public struct SnapshotFile: Sendable {
    public var parsed: ParsedSnapshot
    public var rawJSON: String
    public var sha256: String
    public var mtimeMs: Int64
}

public enum SnapshotParser {
    /// Needs a non-zero `gameId` and `statsBlock.players`. Ignores unknown fields.
    public static func parse(_ data: Data) -> ParsedSnapshot? {
        guard let root = (try? JSONSerialization.jsonObject(with: data)) as? [String: Any] else { return nil }
        guard let gameId = int64(root["gameId"]), gameId != 0 else { return nil }
        guard let stats = root["statsBlock"] as? [String: Any],
              let rawPlayers = stats["players"] as? [Any]
        else { return nil }
        var players: [SnapshotPlayer] = []
        for item in rawPlayers {
            guard let p = item as? [String: Any], let puuid = p["PUUID"] as? String else { continue }
            var board: [BoardPiece] = []
            for piece in (p["boardPieces"] as? [Any]) ?? [] {
                guard let b = piece as? [String: Any], let name = b["championName"] as? String else { continue }
                board.append(BoardPiece(
                    championName: name,
                    itemNames: ((b["itemNames"] as? [Any]) ?? []).compactMap { $0 as? String },
                    starLevel: Int(int64(b["starLevel"]) ?? 1)))
            }
            players.append(SnapshotPlayer(puuid: puuid, health: int64(p["health"]).map { Int($0) }, board: board))
        }
        return ParsedSnapshot(
            gameId: gameId,
            queueType: root["queueType"] as? String,
            setName: stats["setCoreName"] as? String,
            gameSeconds: int64(stats["gameLengthSeconds"]),
            players: players)
    }

    private static func int64(_ value: Any?) -> Int64? {
        if let n = value as? NSNumber { return n.int64Value }
        if let s = value as? String { return Int64(s) }
        return nil
    }

    public static func sha256Hex(_ data: Data) -> String {
        SHA256.hash(data: data).map { String(format: "%02x", $0) }.joined()
    }
}

/// Watches `TFTEoGStats.json`. The caller calls `poll()` about every 0.5 seconds.
public final class SnapshotWatcher {
    public let path: String
    public var onSnapshot: (SnapshotFile) -> Void
    private var lastSeen: (ino: UInt64, sec: Int, nsec: Int, size: Int64)?

    public init(path: String, onSnapshot: @escaping (SnapshotFile) -> Void) {
        self.path = path
        self.onSnapshot = onSnapshot
    }

    public func poll() {
        var probe = stat()
        guard stat(path, &probe) == 0 else { return }
        let signature = Self.signature(probe)
        if let seen = lastSeen, seen == signature { return }
        // Use the signature and the content of the same open file.
        let fd = open(path, O_RDONLY)
        if fd < 0 { return }
        defer { close(fd) }
        var st = stat()
        guard fstat(fd, &st) == 0 else { return }
        let opened = Self.signature(st)
        if let seen = lastSeen, seen == opened { return }
        var data = Data()
        var chunk = [UInt8](repeating: 0, count: 64 * 1024)
        while true {
            let n = chunk.withUnsafeMutableBytes { read(fd, $0.baseAddress, $0.count) }
            if n < 0 {
                if errno == EINTR { continue }
                return
            }
            if n == 0 { break }
            data.append(contentsOf: chunk[0..<n])
        }
        guard let parsed = SnapshotParser.parse(data) else { return }  // Read again at the next poll.
        lastSeen = opened
        let mtimeMs = Int64(opened.sec) * 1000 + Int64(opened.nsec / 1_000_000)
        onSnapshot(SnapshotFile(
            parsed: parsed, rawJSON: String(decoding: data, as: UTF8.self),
            sha256: SnapshotParser.sha256Hex(data), mtimeMs: mtimeMs))
    }

    private static func signature(_ st: stat) -> (ino: UInt64, sec: Int, nsec: Int, size: Int64) {
        (ino: UInt64(st.st_ino), sec: Int(st.st_mtimespec.tv_sec), nsec: Int(st.st_mtimespec.tv_nsec), size: Int64(st.st_size))
    }
}
