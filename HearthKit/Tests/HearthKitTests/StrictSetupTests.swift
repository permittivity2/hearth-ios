import XCTest
import HearthAPI
@testable import HearthChatKit

// Chat release 1 (0.14.0): the strict setup's steps and the reset rule, in plain Swift (the words come from the core's
// generator in the app; here they are made-up stand-ins, and the core's normaliser is a closure).

/// A stand-in for the core's `normalizePasscodeWords`: lowercase, split at anything that is not a letter, each word
/// of a made-up list; the list check is what makes a typo fail.
private let list: Set<String> = ["abacus", "zoning", "hurry", "mango", "otter", "lamp"]
private func normalize(_ t: String) throws -> String {
    let ws = t.lowercased().split(whereSeparator: { !$0.isLetter }).map(String.init)
    guard ws.count >= 4, ws.allSatisfy({ list.contains($0) }) else { throw APIError(status: 0, message: "not the words") }
    return ws.joined(separator: " ")
}

final class StrictSetupTests: XCTestCase {
    func testThreeStepsInOrder() {
        var s = StrictSetup(words: ["abacus", "zoning", "hurry", "mango"])
        XCTAssertEqual(s.step, .show)
        XCTAssertEqual(s.line, "abacus zoning hurry mango")
        XCTAssertFalse(s.check(normalize: normalize), "nothing is checked before step 2")
        s.saved()
        XCTAssertEqual(s.step, .type)
        s.typed = "Abacus, zoning-hurry MANGO"
        XCTAssertTrue(s.check(normalize: normalize))
        XCTAssertEqual(s.step, .ready)
        XCTAssertNil(s.error)
    }

    func testAWrongWordGivesTheSentenceAndStaysOnStepTwo() {
        var s = StrictSetup(words: ["abacus", "zoning", "hurry", "mango"])
        s.saved()
        s.typed = "abacus zoning hurry otter"
        XCTAssertFalse(s.check(normalize: normalize))
        XCTAssertEqual(s.step, .type)
        XCTAssertEqual(s.error, "Those are not the same words. Look again.")
        s.typed = "abacus zoning hurry"              // too few: the core's shape check refuses too
        XCTAssertFalse(s.check(normalize: normalize))
        XCTAssertEqual(s.error, StrictSetup.mismatch)
        s.typed = "abacus zoning hurry zzzz"          // not on the list at all
        XCTAssertFalse(s.check(normalize: normalize))
        XCTAssertEqual(s.step, .type)
    }

    func testSameWordsInAnotherOrderAreNotTheSameKey() {
        var s = StrictSetup(words: ["abacus", "zoning", "hurry", "mango"])
        s.saved()
        s.typed = "zoning abacus hurry mango"
        XCTAssertFalse(s.check(normalize: normalize))
    }

    func testLookAgainAndWipe() {
        var s = StrictSetup(words: ["abacus", "zoning", "hurry", "mango"])
        s.saved()
        s.typed = "abacus"
        s.lookAgain()
        XCTAssertEqual(s.step, .show)
        XCTAssertEqual(s.typed, "")
        s.wipe()
        XCTAssertTrue(s.words.isEmpty)
        s.saved()
        XCTAssertEqual(s.step, .show, "a wiped setup has nothing to move on with")
    }

    func testTheWordsAreShownThenHiddenByATap() {
        var s = StrictSetup(words: ["a", "b", "c", "d"])
        XCTAssertTrue(s.revealed)
        s.revealed.toggle()
        XCTAssertFalse(s.revealed)
    }

    func testTheWordsPasscodeProblem() {
        var e = PasscodeEntry(kind: .words, limits: PasscodeLimits())
        XCTAssertTrue(e.isEmpty)
        XCTAssertNotNil(e.problem(PasscodeLimits()))
        e.text = "abacus zoning hurry mango"
        XCTAssertNil(e.problem(PasscodeLimits()))
        XCTAssertEqual(PasscodeKindChoice.words.rawValue, "words")
    }
}

/// A relay that answers what the test says and remembers what it was asked.
private final class Scripted: ChatTransport, @unchecked Sendable {
    var answers: [String: Result<String, Error>] = [:]
    var log: [(String, String, String?)] = []
    func call(_ method: String, _ path: String, query: [URLQueryItem], body: String?, device: String?, timeout: TimeInterval?) async throws -> String {
        log.append((method, path, body))
        switch answers["\(method) \(path)"] ?? .success("{}") {
        case .success(let s): return s
        case .failure(let e): throw e
        }
    }
}

private func reset409(_ epoch: Int) -> APIError {
    APIError(status: 409, message: "Chat has been reset. Set it up again.",
             details: ["error": .string("Chat has been reset. Set it up again."), "code": .string("chat_reset_required"), "reset_epoch": .number(Double(epoch))])
}

final class ResetRuleTests: XCTestCase {
    func testEpochIsReadFromAnyAnswerThatHasIt() {
        XCTAssertEqual(ResetRule.epoch(inAnswer: #"{"devices":[],"reset_epoch":3}"#), 3)
        XCTAssertNil(ResetRule.epoch(inAnswer: #"{"devices":[]}"#), "a realm without the reset")
        XCTAssertNil(ResetRule.epoch(inAnswer: "not json"))
    }

    func testTheRuleByRecordedEpoch() {
        XCTAssertTrue(ResetRule.mustReset(recorded: 1, .epoch(2)), "a greater epoch")
        XCTAssertFalse(ResetRule.mustReset(recorded: 2, .epoch(2)))
        XCTAssertFalse(ResetRule.mustReset(recorded: 2, .epoch(1)), "a lower one is nothing to act on")
        XCTAssertTrue(ResetRule.mustReset(recorded: 0, .epoch(1)), "a phone set up on a realm with no epoch, which has one now")
        XCTAssertTrue(ResetRule.mustReset(recorded: 1, .required(nil)), "the 409")
        XCTAssertFalse(ResetRule.mustReset(recorded: nil, .required(1)), "a phone in setup is never reset by the relay's words")
        XCTAssertFalse(ResetRule.mustReset(recorded: nil, .epoch(9)))
    }

    func testTheOldAlphaStoreIsAStoreWithNoRecordedEpoch() {
        XCTAssertTrue(ResetRule.isOldAlphaStore(storeExists: true, recorded: nil))
        XCTAssertFalse(ResetRule.isOldAlphaStore(storeExists: true, recorded: 1))
        XCTAssertFalse(ResetRule.isOldAlphaStore(storeExists: false, recorded: nil), "no store: first use")
    }

    func testTheConflictIsRecognisedOnlyWithItsCode() {
        XCTAssertEqual(ResetRule.signal(for: reset409(4)), .required(4))
        XCTAssertNil(ResetRule.signal(for: APIError(status: 409, message: "busy")), "another 409")
        XCTAssertNil(ResetRule.signal(for: APIError(status: 403, message: "no", details: ["code": .string("chat_reset_required")])))
        XCTAssertNil(ResetRule.signal(for: URLError(.notConnectedToInternet)))
    }

    func testTheDeviceAddBodyCarriesSetupEpochOnlyWhenThereIsOne() {
        let with = RelayJSON.object(ResetRule.deviceAddBody(label: "iPhone", kind: "ios", setupEpoch: 1))
        XCTAssertEqual(with["setup_epoch"] as? Int, 1)
        XCTAssertEqual(with["label"] as? String, "iPhone")
        XCTAssertEqual(with["kind"] as? String, "ios")
        XCTAssertNil(RelayJSON.object(ResetRule.deviceAddBody(label: "iPhone", kind: "ios", setupEpoch: nil))["setup_epoch"])
    }

    func testTheWatchingTransportReportsEpochsAndConflictsAndChangesNothing() async throws {
        let inner = Scripted()
        inner.answers["GET /devices"] = .success(#"{"devices":[],"reset_epoch":2}"#)
        inner.answers["POST /keypackages"] = .failure(reset409(2))
        let seen = Box()
        let t = ResetWatchingTransport(inner) { seen.add($0) }
        let a = try await t.call("GET", "/devices")
        XCTAssertEqual(a, #"{"devices":[],"reset_epoch":2}"#, "the answer is passed on as it came")
        do { _ = try await t.call("POST", "/keypackages", body: "{}"); XCTFail("the error is rethrown") }
        catch let e as APIError { XCTAssertEqual(e.status, 409) }
        XCTAssertEqual(seen.all, [.epoch(2), .required(2)])
    }

    func testSetupEpochIsReadFromDevices() async throws {
        let inner = Scripted()
        inner.answers["GET /devices"] = .success(#"{"devices":[],"reset_epoch":7}"#)
        let e = try await SetupEpoch.read(relay: inner)
        XCTAssertEqual(e, 7)
        inner.answers["GET /devices"] = .success(#"{"devices":[]}"#)
        let none = try await SetupEpoch.read(relay: inner)
        XCTAssertNil(none)
    }

    func testAPendingRemovalTheRealmSaysIsResetIsDone() async {
        let inner = Scripted()
        inner.answers["DELETE /devices/d1"] = .failure(reset409(2))
        inner.answers["DELETE /devices/d2"] = .failure(APIError(status: 503, message: "down"))
        let left = await PendingRemovals.retry([PendingRemoval(account: "a", realm: "r", device: "d1"), PendingRemoval(account: "a", realm: "r", device: "d2")]) { _ in inner }
        XCTAssertEqual(left.map(\.device), ["d2"], "d1 is gone with the reset, d2 waits")
    }

    func testTheStrictWordsAreTheDecksWords() {
        XCTAssertEqual(StrictWords.resetBody, "Chat has been reset. Set it up again.")
        XCTAssertEqual(StrictWords.resetButton, "Set up chat")
        XCTAssertEqual(StrictWords.oneTitle, "Your chat key")
        XCTAssertEqual(StrictWords.oneNext, "I saved them")
        XCTAssertEqual(StrictSetup.mismatch, "Those are not the same words. Look again.")
    }
}

private final class Box: @unchecked Sendable {
    private let lock = NSLock()
    private var items: [ResetRule.Signal] = []
    func add(_ s: ResetRule.Signal) { lock.withLock { items.append(s) } }
    var all: [ResetRule.Signal] { lock.withLock { items } }
}
