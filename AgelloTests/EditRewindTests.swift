import SwiftData
import XCTest

@testable import Agello

/// End-to-end unit tests for `RT-40` (`< 1 ms` in-place KV rewind on last-turn Edit + transparent
/// fallback to full reseed when editing earlier turns, after ring wrap, or after conversation drops).
@MainActor
final class EditRewindTests: XCTestCase {
  private var container: ModelContainer!
  private var appState: AppState!
  private var mock: MockChatEngine { appState.engine as! MockChatEngine }
  private var context: ModelContext { container.mainContext }
  private var savedSelection: Any?

  override func setUp() async throws {
    savedSelection = UserDefaults.standard.object(forKey: "selectedThreadID")
    container = try ModelContainer(
      for: ChatStore.schema,
      configurations: ModelConfiguration(isStoredInMemoryOnly: true))
    appState = AppState(useMockEngine: true)
    appState.modelContext = container.mainContext
  }

  override func tearDown() async throws {
    appState = nil
    container = nil
    UserDefaults.standard.set(savedSelection, forKey: "selectedThreadID")
  }

  /// Two completed exchanges: `"One" -> "A1"`, `"Two" -> "A2"`.
  private func twoExchanges() async -> ChatThread {
    let thread = appState.newThread(in: context)
    await mock.setScript("A1")
    await appState.send(text: "One", imageData: nil, audioFileURL: nil, in: thread)
    await mock.setScript("A2")
    await appState.send(text: "Two", imageData: nil, audioFileURL: nil, in: thread)
    return thread
  }

  /// Editing the exact last completed user turn rewinds the live KV cache in place without calling
  /// `reseed(history:)`, and a consecutive second edit of that turn also rewinds in place.
  func testEditLastUserTurnRewindsInPlaceWithoutReseed() async throws {
    let thread = await twoExchanges()
    let lastUserTurn = try XCTUnwrap(thread.orderedTurns.last(where: \.isUser))
    let reseedsBefore = await mock.reseedLog.count

    await mock.setScript("A2 edited")
    let accepted = await appState.edit(lastUserTurn, text: "Two edited", in: thread)
    XCTAssertTrue(accepted)
    XCTAssertEqual(thread.orderedTurns.map(\.text), ["One", "A1", "Two edited", "A2 edited"])

    let rewindCalls = await mock.rewindCallCount
    let rewindSuccesses = await mock.rewindSuccessCount
    let reseedsAfterFirstEdit = await mock.reseedLog.count
    let heldBeforeEditedSend = await mock.heldAtSend.last
    let lastSent = await mock.sendLog.last
    XCTAssertEqual(rewindCalls, 1)
    XCTAssertEqual(rewindSuccesses, 1)
    XCTAssertEqual(reseedsAfterFirstEdit, reseedsBefore, "In-place rewind must skip full reseed")
    XCTAssertEqual(heldBeforeEditedSend, ["One", "A1"])
    XCTAssertEqual(lastSent, "Two edited")

    // A second consecutive edit of the newly created last user turn also rewinds in place.
    let editedUserTurn = try XCTUnwrap(thread.orderedTurns.last(where: \.isUser))
    await mock.setScript("A2 edited twice")
    let acceptedSecond = await appState.edit(editedUserTurn, text: "Two edited twice", in: thread)
    XCTAssertTrue(acceptedSecond)
    XCTAssertEqual(
      thread.orderedTurns.map(\.text), ["One", "A1", "Two edited twice", "A2 edited twice"])
    let rewindSuccessesAfterSecond = await mock.rewindSuccessCount
    let reseedsAfterSecondEdit = await mock.reseedLog.count
    let heldBeforeSecondEdit = await mock.heldAtSend.last
    XCTAssertEqual(rewindSuccessesAfterSecond, 2)
    XCTAssertEqual(reseedsAfterSecondEdit, reseedsBefore)
    XCTAssertEqual(heldBeforeSecondEdit, ["One", "A1"])
  }

  /// Editing an earlier user turn (not `lastSentUserTurnID`) must never attempt `rewindLastTurn()`
  /// and always rebuilds via `reseed(history:)`.
  func testEditEarlierTurnAlwaysReseedsWithoutCallingRewind() async throws {
    let thread = await twoExchanges()
    let firstUserTurn = try XCTUnwrap(thread.orderedTurns.first(where: \.isUser))
    let reseedsBefore = await mock.reseedLog.count

    await mock.setScript("B1")
    let accepted = await appState.edit(firstUserTurn, text: "Uno", in: thread)
    XCTAssertTrue(accepted)
    XCTAssertEqual(thread.orderedTurns.map(\.text), ["Uno", "B1"])

    let rewindCalls = await mock.rewindCallCount
    let reseedsAfter = await mock.reseedLog
    XCTAssertEqual(rewindCalls, 0, "Earlier-turn edit must not call rewindLastTurn()")
    XCTAssertEqual(reseedsAfter.count, reseedsBefore + 1)
    XCTAssertEqual(reseedsAfter.last, [])
  }

  /// When `rewindLastTurn()` returns `false` (simulating a > 1,024-token ring buffer wrap),
  /// `AppState` transparently falls back to a full `reseed(history:)` and completes the edit.
  func testEditLastTurnFallsBackToReseedWhenRewindReturnsFalse() async throws {
    let thread = await twoExchanges()
    let lastUserTurn = try XCTUnwrap(thread.orderedTurns.last(where: \.isUser))
    let reseedsBefore = await mock.reseedLog.count
    await mock.setAllowRewindLastTurn(false)

    await mock.setScript("A2 fallback")
    let accepted = await appState.edit(lastUserTurn, text: "Two fallback", in: thread)
    XCTAssertTrue(accepted)
    XCTAssertEqual(thread.orderedTurns.map(\.text), ["One", "A1", "Two fallback", "A2 fallback"])

    let rewindCalls = await mock.rewindCallCount
    let rewindSuccesses = await mock.rewindSuccessCount
    let reseeds = await mock.reseedLog
    let heldBeforeSend = await mock.heldAtSend.last
    XCTAssertEqual(rewindCalls, 1)
    XCTAssertEqual(rewindSuccesses, 0)
    XCTAssertEqual(reseeds.count, reseedsBefore + 1, "Failed rewind must fall back to full reseed")
    XCTAssertEqual(reseeds.last, ["One", "A1"])
    XCTAssertEqual(heldBeforeSend, ["One", "A1"])
  }

  /// After a helper drops the main conversation (`afterHelper()` unbinds `conversationThreadID`),
  /// editing the last user turn skips `rewindLastTurn()` and reseeds cleanly.
  func testEditLastTurnAfterHelperDropAlwaysReseeds() async throws {
    let thread = await twoExchanges()
    await mock.setHelpersKeepConversation(false)
    let generatedTitle = await appState.generateTitleIfNeeded(for: thread)
    XCTAssertTrue(generatedTitle)

    let lastUserTurn = try XCTUnwrap(thread.orderedTurns.last(where: \.isUser))
    let reseedsBefore = await mock.reseedLog.count
    await mock.setScript("A2 after helper")
    let accepted = await appState.edit(lastUserTurn, text: "Two after helper", in: thread)
    XCTAssertTrue(accepted)

    let rewindCalls = await mock.rewindCallCount
    let reseeds = await mock.reseedLog
    XCTAssertEqual(rewindCalls, 0)
    XCTAssertEqual(reseeds.count, reseedsBefore + 1)
    XCTAssertEqual(reseeds.last, ["One", "A1"])
  }

  /// Changing conversation options before editing invalidates `lastSentUserTurnID` so the edit
  /// rebuilds with the new options instead of rewinding stale config.
  func testEditLastTurnAfterOptionChangeReseeds() async throws {
    let thread = await twoExchanges()
    let lastUserTurn = try XCTUnwrap(thread.orderedTurns.last(where: \.isUser))

    appState.options.enableThinking.toggle()
    appState.scheduleApplyOptions()

    await mock.setScript("A2 with think")
    let accepted = await appState.edit(lastUserTurn, text: "Two with think", in: thread)
    XCTAssertTrue(accepted)

    let rewindCalls = await mock.rewindCallCount
    let reseeds = await mock.reseedLog
    XCTAssertEqual(rewindCalls, 0, "Pending option change must rebuild instead of rewinding")
    XCTAssertEqual(reseeds.last, ["One", "A1"])
  }

  /// Regenerate stays on `reseedSampling` (MTP off + fresh seed, probe 18) and never takes the
  /// greedy in-place `rewindLastTurn()` path.
  func testRegenerateStaysOnReseedSampling() async throws {
    let thread = await twoExchanges()
    let lastReply = try XCTUnwrap(thread.orderedTurns.last)

    await mock.setScript("A2 sampled")
    let accepted = await appState.regenerate(lastReply, in: thread, seed: 9_999)
    XCTAssertTrue(accepted)

    let rewindCalls = await mock.rewindCallCount
    let seeds = await mock.samplingSeeds
    XCTAssertEqual(rewindCalls, 0)
    XCTAssertEqual(seeds, [9_999])
  }
}
