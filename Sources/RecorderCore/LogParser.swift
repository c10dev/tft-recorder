import Foundation

public enum Phase: String, Sendable { case planning, combat, draft }

public enum LogEvent: Equatable, Sendable {
    /// `authoritative` is true for a line that holds `playerCredentials`. The credentials are not kept.
    case gameId(Int64, authoritative: Bool)
    case gameplayStarted(Date)
    case gameplayEnded(Date)
    case phase(Phase, Date)
    case purchase(champion: String, actor: String, Date)
    case starUp(champion: String, actor: String, stars: Int, Date)
    case itemDrop(item: String, itemActor: String, receiver: String, Date)
}

/// Parses one log line. It keeps only the fields it extracts.
/// It never stores or returns the raw line.
public struct LogParser {
    public static func parse(_ line: some Collection<UInt8>) -> LogEvent? {
        if let result = line.withContiguousStorageIfAvailable({ parse(UnsafeRawBufferPointer($0)) }) {
            return result
        }
        return Array(line).withUnsafeBytes { parse($0) }
    }

    public static func parse(_ line: UnsafeRawBufferPointer) -> LogEvent? {
        var start = 0
        if line.count >= 3, line[0] == 0xEF, line[1] == 0xBB, line[2] == 0xBF { start = 3 }
        // Header: [YYYY.MM.DD-HH.mm.ss:mmm][ nnn]
        guard line.count >= start + 28, line[start] == UInt8(ascii: "["),
              line[start + 24] == UInt8(ascii: "]"), line[start + 25] == UInt8(ascii: "[")
        else { return nil }
        var msgStart = -1
        var i = start + 26
        let limit = min(line.count, start + 40)
        while i < limit {
            if line[i] == UInt8(ascii: "]") { msgStart = i + 1; break }
            i += 1
        }
        if msgStart < 0 { return nil }
        let msg = UnsafeRawBufferPointer(rebasing: line[msgStart...])

        if msg.starts(with: Pattern.tftClient) {
            let rest = UnsafeRawBufferPointer(rebasing: msg[Pattern.tftClient.count...])
            if rest.starts(with: Pattern.audio) {
                return parseAudio(UnsafeRawBufferPointer(rebasing: rest[Pattern.audio.count...]), line, start)
            }
            if rest.starts(with: Pattern.itemDrop) {
                return parseItemDrop(UnsafeRawBufferPointer(rebasing: rest[Pattern.itemDrop.count...]), line, start)
            }
            if rest.starts(with: Pattern.perf) {
                return parsePhase(rest, line, start)
            }
            return nil
        }
        if msg.starts(with: Pattern.sessionPrefix) {
            return parseSession(UnsafeRawBufferPointer(rebasing: msg[Pattern.sessionPrefix.count...]), line, start)
        }
        if msg.starts(with: Pattern.rgiop) {
            if let id = lastGameId(msg) {
                return .gameId(id, authoritative: find(Pattern.credentialsKey, in: msg) != nil)
            }
        }
        return nil
    }

    // MARK: Patterns

    private enum Pattern {
        static let tftClient = Array("TFT: [Client] ".utf8)
        static let audio = Array("TFTAudioEventSubsystem: ".utf8)
        static let itemDrop = Array("TFTItemSubsystem: HandleDragDropPayloadDroppedOnViewModel ".utf8)
        static let perf = Array("TFTPerformanceSubsystem".utf8)
        static let phaseMarker = Array("Phase[ETFTPhaseType::".utf8)
        static let sessionPrefix = Array(
            "RGIOPRiotGamesApiInternal: product-session: Session for teamfighttactics.live updated phase from ".utf8)
        static let rgiop = Array("RGIOP".utf8)
        static let gameIdKey = Array("gameId".utf8)
        static let credentialsKey = Array("playerCredentials".utf8)
        static let purchase = Array("Audio.Event.VO.Unit.Purchase".utf8)
        static let starUp = Array("Audio.Event.VO.Unit.StarUp.".utf8)
        static let trigger = Array("Trigger[".utf8)
        static let actorOpen = Array("Actor[".utf8)
        static let andEvent = Array(" and Event[".utf8)
        static let blocked = Array(" was blocked by".utf8)
        static let droppedOpen = Array("DroppedItem[".utf8)
        static let receiverOpen = Array(" ReceiverItem[".utf8)
        static let to = Array(" to ".utf8)
        static let after = Array(" after ".utf8)
        static let gameplay = Array("Gameplay".utf8)
    }

    // MARK: Line types

    private static func parseSession(_ s: UnsafeRawBufferPointer, _ line: UnsafeRawBufferPointer, _ start: Int) -> LogEvent? {
        // "<from> to <to> after ..."
        guard let toPos = find(Pattern.to, in: s) else { return nil }
        let from = UnsafeRawBufferPointer(rebasing: s[..<toPos])
        let afterTo = UnsafeRawBufferPointer(rebasing: s[(toPos + Pattern.to.count)...])
        let toEnd = find(Pattern.after, in: afterTo) ?? afterTo.count
        let to = UnsafeRawBufferPointer(rebasing: afterTo[..<toEnd])
        let fromIsGameplay = equals(from, Pattern.gameplay)
        let toIsGameplay = equals(to, Pattern.gameplay)
        if toIsGameplay && !fromIsGameplay { return date(line, start).map { .gameplayStarted($0) } }
        if fromIsGameplay && !toIsGameplay { return date(line, start).map { .gameplayEnded($0) } }
        return nil
    }

    private static func parsePhase(_ s: UnsafeRawBufferPointer, _ line: UnsafeRawBufferPointer, _ start: Int) -> LogEvent? {
        guard let pos = find(Pattern.phaseMarker, in: s) else { return nil }
        let after = UnsafeRawBufferPointer(rebasing: s[(pos + Pattern.phaseMarker.count)...])
        guard let end = after.firstIndex(of: UInt8(ascii: "]")) else { return nil }
        let value = UnsafeRawBufferPointer(rebasing: after[..<end])
        let phase: Phase
        if equals(value, Array("PlanningDeparture".utf8)) { phase = .planning }
        else if equals(value, Array("CombatDeparture".utf8)) { phase = .combat }
        else if equals(value, Array("DraftDeparture".utf8)) { phase = .draft }
        else { return nil }
        return date(line, start).map { .phase(phase, $0) }
    }

    private static func parseAudio(_ s: UnsafeRawBufferPointer, _ line: UnsafeRawBufferPointer, _ start: Int) -> LogEvent? {
        var eventName: UnsafeRawBufferPointer
        var actorSection: UnsafeRawBufferPointer
        if s.starts(with: Pattern.trigger) {
            // Trigger[<event>] Actor[<actor> {<champion>}] Plays ...
            let afterTrigger = UnsafeRawBufferPointer(rebasing: s[Pattern.trigger.count...])
            guard let close = afterTrigger.firstIndex(of: UInt8(ascii: "]")) else { return nil }
            eventName = UnsafeRawBufferPointer(rebasing: afterTrigger[..<close])
            let rest = UnsafeRawBufferPointer(rebasing: afterTrigger[(close + 1)...])
            guard let actorPos = find(Array(" Actor[".utf8), in: rest) else { return nil }
            actorSection = UnsafeRawBufferPointer(rebasing: rest[(actorPos + 7)...])
        } else if s.starts(with: Pattern.actorOpen) {
            // Actor[<actor> {<champion>}] and Event[<event>] was blocked by ...
            let afterActor = UnsafeRawBufferPointer(rebasing: s[Pattern.actorOpen.count...])
            actorSection = afterActor
            guard let ev = find(Pattern.andEvent, in: afterActor) else { return nil }
            let afterEvent = UnsafeRawBufferPointer(rebasing: afterActor[(ev + Pattern.andEvent.count)...])
            guard let close = afterEvent.firstIndex(of: UInt8(ascii: "]")) else { return nil }
            eventName = UnsafeRawBufferPointer(rebasing: afterEvent[..<close])
            let tail = UnsafeRawBufferPointer(rebasing: afterEvent[(close + 1)...])
            guard tail.starts(with: Pattern.blocked) else { return nil }
        } else {
            return nil
        }
        guard let (actor, champion) = actorAndName(actorSection) else { return nil }
        if equals(eventName, Pattern.purchase) {
            return date(line, start).map { .purchase(champion: champion, actor: actor, $0) }
        }
        if eventName.starts(with: Pattern.starUp) {
            let tail = UnsafeRawBufferPointer(rebasing: eventName[Pattern.starUp.count...])
            var stars = 0
            var idx = 0
            while idx < tail.count, tail[idx] >= 48, tail[idx] <= 57, idx < 3 {
                stars = stars * 10 + Int(tail[idx] - 48)
                idx += 1
            }
            guard idx > 0, stars > 0, equals(UnsafeRawBufferPointer(rebasing: tail[idx...]), Array("Star".utf8))
            else { return nil }
            return date(line, start).map { .starUp(champion: champion, actor: actor, stars: stars, $0) }
        }
        return nil
    }

    private static func parseItemDrop(_ s: UnsafeRawBufferPointer, _ line: UnsafeRawBufferPointer, _ start: Int) -> LogEvent? {
        guard s.starts(with: Pattern.droppedOpen) else { return nil }
        let afterDropped = UnsafeRawBufferPointer(rebasing: s[Pattern.droppedOpen.count...])
        guard let (itemActor, item) = actorAndName(afterDropped) else { return nil }
        guard let recv = find(Pattern.receiverOpen, in: afterDropped) else { return nil }
        let afterReceiver = UnsafeRawBufferPointer(rebasing: afterDropped[(recv + Pattern.receiverOpen.count)...])
        guard let (_, receiver) = actorAndName(afterReceiver) else { return nil }
        return date(line, start).map { .itemDrop(item: item, itemActor: itemActor, receiver: receiver, $0) }
    }

    /// Reads `<actor> {<name>}]` and returns (actor, name).
    private static func actorAndName(_ s: UnsafeRawBufferPointer) -> (String, String)? {
        guard let space = s.firstIndex(of: UInt8(ascii: " ")), space > 0,
              space + 1 < s.count, s[space + 1] == UInt8(ascii: "{")
        else { return nil }
        let nameStart = space + 2
        guard nameStart < s.count else { return nil }
        let rest = UnsafeRawBufferPointer(rebasing: s[nameStart...])
        guard let close = rest.firstIndex(of: UInt8(ascii: "}")), close > 0 else { return nil }
        let actor = String(decoding: UnsafeRawBufferPointer(rebasing: s[..<space]), as: UTF8.self)
        let name = String(decoding: UnsafeRawBufferPointer(rebasing: rest[..<close]), as: UTF8.self)
        return (actor, name)
    }

    /// Last non-zero `"gameId":<digits>` value in the message. Handles `\"` escapes.
    private static func lastGameId(_ msg: UnsafeRawBufferPointer) -> Int64? {
        var result: Int64?
        var from = 0
        while from < msg.count {
            let tail = UnsafeRawBufferPointer(rebasing: msg[from...])
            guard let pos = find(Pattern.gameIdKey, in: tail) else { break }
            var i = from + pos + Pattern.gameIdKey.count
            from = i
            while i < msg.count, msg[i] == UInt8(ascii: "\\") || msg[i] == UInt8(ascii: "\"") { i += 1 }
            guard i < msg.count, msg[i] == UInt8(ascii: ":") else { continue }
            i += 1
            while i < msg.count, msg[i] == UInt8(ascii: " ") { i += 1 }
            var value: Int64 = 0
            var digits = 0
            while i < msg.count, msg[i] >= 48, msg[i] <= 57, digits < 18 {
                value = value * 10 + Int64(msg[i] - 48)
                digits += 1
                i += 1
            }
            if digits > 0, value != 0 { result = value }
        }
        return result
    }

    // MARK: Helpers

    private static func equals(_ a: UnsafeRawBufferPointer, _ b: [UInt8]) -> Bool {
        a.count == b.count && a.starts(with: b)
    }

    private static func find(_ needle: [UInt8], in hay: UnsafeRawBufferPointer) -> Int? {
        guard !needle.isEmpty, hay.count >= needle.count, let base = hay.baseAddress else { return nil }
        return needle.withUnsafeBytes { n -> Int? in
            guard let p = memmem(base, hay.count, n.baseAddress!, n.count) else { return nil }
            return base.distance(to: UnsafeRawPointer(p))
        }
    }

    /// Parses the UTC header time `[YYYY.MM.DD-HH.mm.ss:mmm]`.
    private static func date(_ line: UnsafeRawBufferPointer, _ start: Int) -> Date? {
        func num(_ from: Int, _ count: Int) -> Int? {
            var v = 0
            for k in 0..<count {
                let c = line[start + from + k]
                guard c >= 48, c <= 57 else { return nil }
                v = v * 10 + Int(c - 48)
            }
            return v
        }
        guard let y = num(1, 4), let mo = num(6, 2), let d = num(9, 2),
              let h = num(12, 2), let mi = num(15, 2), let s = num(18, 2), let ms = num(21, 3),
              (1...12).contains(mo), (1...31).contains(d)
        else { return nil }
        // Days from civil (proleptic Gregorian).
        let yy = mo <= 2 ? y - 1 : y
        let era = (yy >= 0 ? yy : yy - 399) / 400
        let yoe = yy - era * 400
        let doy = (153 * (mo + (mo > 2 ? -3 : 9)) + 2) / 5 + d - 1
        let doe = yoe * 365 + yoe / 4 - yoe / 100 + doy
        let days = era * 146097 + doe - 719468
        let seconds = Double(days * 86400 + h * 3600 + mi * 60 + s)
        return Date(timeIntervalSince1970: seconds + Double(ms) / 1000)
    }
}
