import Foundation
import XCTest
@testable import RecorderCore

final class ParserTests: XCTestCase {
    private func parse(_ s: String) -> LogEvent? { LogParser.parse(Array(s.utf8)) }

    private func date(_ offsetMs: Int64) -> Date {
        Date(timeIntervalSince1970: Double(baseEpochMs + offsetMs) / 1000)
    }

    func testHeaderTimeIsUTC() {
        let line = "[2026.12.08-02.30.11:577][701]RGIOPRiotGamesApiInternal: product-session: Session for teamfighttactics.live updated phase from Idle to Gameplay after 86802ms."
        guard case .gameplayStarted(let date)? = parse(line) else { return XCTFail("not parsed") }
        // 2026-12-08T02:30:11.577Z
        XCTAssertEqual(Int64((date.timeIntervalSince1970 * 1000).rounded()), 1_796_697_011_577)
    }

    func testGameplayTransitions() {
        XCTAssertEqual(parse(L.gameplayStart(sec(5))), .gameplayStarted(date(sec(5))))
        XCTAssertEqual(parse(L.gameplayEnd(sec(7))), .gameplayEnded(date(sec(7))))
        let other = header(0) + "RGIOPRiotGamesApiInternal: product-session: Session for teamfighttactics.live updated phase from Pending to Idle after 1694ms."
        XCTAssertNil(parse(other))
    }

    func testPhaseValues() {
        XCTAssertEqual(parse(L.draft(sec(1))), .phase(.draft, date(sec(1))))
        XCTAssertEqual(parse(L.combat(sec(2))), .phase(.combat, date(sec(2))))
        XCTAssertEqual(parse(L.planning(sec(3))), .phase(.planning, date(sec(3))))
        XCTAssertNil(parse(L.phase(0, "Planning")))
        let noPhase = header(0) + "TFT: [Client] TFTPerformanceSubsystem_1: Scheduled phase garbage collection - time since last GC start: [55.3]"
        XCTAssertNil(parse(noPhase))
    }

    func testPurchaseTriggerForm() {
        XCTAssertEqual(
            parse(L.purchase(sec(4))),
            .purchase(champion: "DA_Lillia19", actor: "TFTCharacter_2147457495", date(sec(4))))
    }

    func testPurchaseBlockedForm() {
        let line = header(sec(4)) + "TFT: [Client] TFTAudioEventSubsystem: Actor[TFTCharacter_2147457439 {DA_Lillia19}] and Event[Audio.Event.VO.Unit.Purchase] was blocked by InterruptChannel[AC_VO_Action_Shop]"
        XCTAssertEqual(
            parse(line), .purchase(champion: "DA_Lillia19", actor: "TFTCharacter_2147457439", date(sec(4))))
    }

    func testActorWithoutTFTCharacterPrefix() {
        let line = header(0) + "TFT: [Client] TFTAudioEventSubsystem: Trigger[Audio.Event.VO.Unit.Purchase] Actor[BP_Yorick_Skin0_C_123 {DA_Yorick19}] Plays Event[A_VO_Yorick19_Purchase_Cue] with Interrupt Channel [AC_VO_Action_Shop]"
        XCTAssertEqual(parse(line), .purchase(champion: "DA_Yorick19", actor: "BP_Yorick_Skin0_C_123", date(0)))
    }

    func testStarUpBothForms() {
        let trigger2 = header(0) + "TFT: [Client] TFTAudioEventSubsystem: Trigger[Audio.Event.VO.Unit.StarUp.2Star] Actor[TFTCharacter_2147458779 {DA_Illaoi19}] Plays Event[A_VO_Illaoi19_StarUp_Cue] with Interrupt Channel [AC_VO_Action_Power]"
        XCTAssertEqual(parse(trigger2), .starUp(champion: "DA_Illaoi19", actor: "TFTCharacter_2147458779", stars: 2, date(0)))
        let blocked3 = header(0) + "TFT: [Client] TFTAudioEventSubsystem: Actor[TFTCharacter_2146737567 {DA_TwistedFate19}] and Event[Audio.Event.VO.Unit.StarUp.3Star] was blocked by InterruptChannel[AC_VO_Action_Power]"
        XCTAssertEqual(parse(blocked3), .starUp(champion: "DA_TwistedFate19", actor: "TFTCharacter_2146737567", stars: 3, date(0)))
    }

    func testItemDrop() {
        XCTAssertEqual(
            parse(L.itemDrop(sec(9))),
            .itemDrop(
                item: "DA_Component_NegatronCloak", itemActor: "TFTItem_2147456194",
                receiver: "DA_Component_ChainVest", date(sec(9))))
    }

    func testThreadFieldWithSpaceAndBOM() {
        let line = "\u{FEFF}" + header(sec(1), thread: " 80") + "TFT: [Client] TFTAudioEventSubsystem: Trigger[Audio.Event.VO.Unit.Purchase] Actor[TFTCharacter_1 {DA_Zoe19}] Plays Event[x] with Interrupt Channel [y]"
        XCTAssertEqual(parse(line), .purchase(champion: "DA_Zoe19", actor: "TFTCharacter_1", date(sec(1))))
    }

    func testUnknownAudioEventAndGarbage() {
        let sell = header(0) + "TFT: [Client] TFTAudioEventSubsystem: Trigger[Audio.Event.VO.Unit.Sell] Actor[TFTCharacter_1 {DA_Zoe19}] Plays Event[x]"
        XCTAssertNil(parse(sell))
        XCTAssertNil(parse(""))
        XCTAssertNil(parse("short"))
        XCTAssertNil(parse(header(0) + "LogMetal: Display: nothing"))
    }

    func testGameIdPlainAndEscaped() {
        let plain = header(0) + "RGIOPRms: Received RMS message payload '{\"gameId\":8490713688,\"x\":1}'"
        XCTAssertEqual(parse(plain), .gameId(8490713688, authoritative: false))
        let escaped = header(0) + "RGIOPRiotGamesApiInternal: riot-messaging: {\\\"gameId\\\":8490713688}"
        XCTAssertEqual(parse(escaped), .gameId(8490713688, authoritative: false))
    }

    func testGameIdKeepsLastNonZero() {
        let line = header(0) + "RGIOPRms: payload '{\"gameId\":111,\"a\":{\"gameId\":222},\"b\":{\"gameId\":0}}'"
        XCTAssertEqual(parse(line), .gameId(222, authoritative: false))
        let zero = header(0) + "RGIOPRms: payload '{\"gameId\":0}'"
        XCTAssertNil(parse(zero))
    }

    func testCredentialLineYieldsOnlyGameId() {
        let secret = "eyJFAKEFAKEFAKE.token.value"
        let line = header(0) + "RGIOPRms: Received RMS message ID 'abc' for resource 'r' service 'gsm' payload '{\"id\":123,\"gameState\":\"IN_PROGRESS\",\"playerCredentials\":{\"gameId\":8490713688,\"serverIp\":\"1.2.3.4\",\"encryptionKey\":\"\(secret)\",\"token\":\"\(secret)\"}}'"
        let event = parse(line)
        XCTAssertEqual(event, .gameId(8490713688, authoritative: true))
        XCTAssertFalse(String(describing: event).contains("eyJ"))
        XCTAssertFalse(String(describing: event).contains("credential"))
    }

    func testGameIdOutsideRGIOPLinesIsIgnored() {
        XCTAssertNil(parse(header(0) + "LogOther: gameId\":123"))
    }
}
