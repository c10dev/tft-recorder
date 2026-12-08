import Foundation
import XCTest
@testable import RecorderCore

/// Base time of all synthetic lines: 2026-12-08 02:30:00 UTC.
let baseEpochMs: Int64 = 1_796_697_000_000

/// Header time string for an offset in milliseconds from the base time.
func stamp(_ offsetMs: Int64) -> String {
    let total = baseEpochMs + offsetMs
    let date = Date(timeIntervalSince1970: Double(total / 1000))
    var cal = Calendar(identifier: .gregorian)
    cal.timeZone = TimeZone(identifier: "UTC")!
    let c = cal.dateComponents([.year, .month, .day, .hour, .minute, .second], from: date)
    return String(
        format: "%04d.%02d.%02d-%02d.%02d.%02d:%03d", c.year!, c.month!, c.day!, c.hour!, c.minute!, c.second!,
        Int(total % 1000))
}

func header(_ offsetMs: Int64, thread: String = "701") -> String { "[\(stamp(offsetMs))][\(thread)]" }

/// Offset in ms from the base time, for readable tests.
func sec(_ s: Double) -> Int64 { Int64(s * 1000) }

enum L {
    static func gameplayStart(_ t: Int64) -> String {
        header(t) + "RGIOPRiotGamesApiInternal: product-session: Session for teamfighttactics.live updated phase from Idle to Gameplay after 86802ms."
    }
    static func gameplayEnd(_ t: Int64) -> String {
        header(t) + "RGIOPRiotGamesApiInternal: product-session: Session for teamfighttactics.live updated phase from Gameplay to Idle after 2242523ms."
    }
    static func gameId(_ t: Int64, _ id: Int64) -> String {
        header(t) + "RGIOPRms: Received RMS message ID 'x' for resource 'y' service 'gsm' payload '{\"id\":1,\"gameState\":\"IN_PROGRESS\",\"gameId\":\(id)}'"
    }
    /// A line with credential fields. The values are fake.
    static func gameIdWithCredentials(_ t: Int64, _ id: Int64) -> String {
        header(t) + "RGIOPRms: Received RMS message ID 'x' for resource 'y' service 'gsm' payload '{\"id\":1,\"playerCredentials\":{\"gameId\":\(id),\"token\":\"eyJFAKE\"}}'"
    }
    static func phase(_ t: Int64, _ name: String) -> String {
        header(t) + "TFT: [Client] TFTPerformanceSubsystem_2147482156: Scheduled phase garbage collection - time since last GC start: [55.3] / Phase[ETFTPhaseType::\(name)]"
    }
    static func draft(_ t: Int64) -> String { phase(t, "DraftDeparture") }
    static func combat(_ t: Int64) -> String { phase(t, "CombatDeparture") }
    static func planning(_ t: Int64) -> String { phase(t, "PlanningDeparture") }
    static func purchase(_ t: Int64, _ champ: String = "Lillia19", actor: Int = 2147457495) -> String {
        header(t) + "TFT: [Client] TFTAudioEventSubsystem: Trigger[Audio.Event.VO.Unit.Purchase] Actor[TFTCharacter_\(actor) {DA_\(champ)}] Plays Event[A_VO_\(champ)_Purchase_Cue] with Interrupt Channel [AC_VO_Action_Shop]"
    }
    static func itemDrop(_ t: Int64) -> String {
        header(t) + "TFT: [Client] TFTItemSubsystem: HandleDragDropPayloadDroppedOnViewModel DroppedItem[TFTItem_2147456194 {DA_Component_NegatronCloak}] ReceiverItem[TFTItem_2147453298 {DA_Component_ChainVest}]"
    }
}

/// Fresh temp folder, removed in tearDown.
class TempDirTestCase: XCTestCase {
    var tmp: URL!

    override func setUpWithError() throws {
        tmp = FileManager.default.temporaryDirectory.appendingPathComponent("tftrec-test-" + UUID().uuidString)
        try FileManager.default.createDirectory(at: tmp, withIntermediateDirectories: true)
    }

    override func tearDownWithError() throws {
        try? FileManager.default.removeItem(at: tmp)
    }

    func makeStore() throws -> Store { try Store(dataDir: tmp.appendingPathComponent("data")) }

    /// Parses lines and gives them to the tracker.
    func feed(_ lines: [String], to tracker: MatchTracker) {
        for line in lines {
            if let event = LogParser.parse(Array(line.utf8)) { tracker.handle(event) }
        }
    }

    func counts(_ store: Store) throws -> [Int] {
        [try store.matchCount(), try store.eventCount(), try store.snapshotCount()]
    }

    func write(_ text: String, to name: String, append: Bool = false) throws {
        let url = tmp.appendingPathComponent(name)
        if append, let handle = try? FileHandle(forWritingTo: url) {
            handle.seekToEndOfFile()
            handle.write(Data(text.utf8))
            try handle.close()
        } else {
            try Data(text.utf8).write(to: url)
        }
    }

    func snapshotJSON(gameId: Int64, players: [(puuid: String, health: Int)], extra: String = "", champ: String = "DA_Neeko19") -> String {
        let list = players.map {
            "{\"PUUID\":\"\($0.puuid)\",\"playerId\":1,\"health\":\($0.health),\"augments\":[],\"boardPieces\":[{\"championName\":\"\(champ)\",\"itemNames\":[\"DA_Item_X\"],\"price\":1,\"starLevel\":2}],\"unknownField\":true}"
        }.joined(separator: ",")
        return "{\"gameId\":\(gameId),\"gameMode\":\"TFT\",\"queueType\":\"RANKED_TFT\"\(extra),\"statsBlock\":{\"gameLengthSeconds\":592,\"setCoreName\":\"TFTSet19\",\"players\":[\(list)]}}"
    }
}
