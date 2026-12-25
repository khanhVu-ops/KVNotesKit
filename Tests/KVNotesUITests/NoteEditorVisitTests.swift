import Foundation
import KVNotesCore
import KVNotesTesting
import XCTest
@testable import KVNotesUI

/// How a visit to a note ends: what is written, what the screen is told, and what is never lost.
@MainActor
final class NoteEditorVisitTests: XCTestCase {
    private let note = NoteDigest(title: "Trip", snippet: "Passport", characterCount: 8, isTitleUserProvided: true)
    private var outcomes: [NoteEditorViewModel.Outcome] = []

    private func open(
        _ note: NoteDigest?,
        in store: any NoteStore
    ) async throws -> NoteEditorViewModel {
        let viewModel = NoteEditorViewModel(note: note, store: store, onFinish: { [weak self] in
            self?.outcomes.append($0)
        })
        viewModel.send(.onAppear)
        try await settle { !viewModel.state.isLoading }
        return viewModel
    }

    private func store() -> SwitchableNoteStore {
        SwitchableNoteStore(InMemoryNoteStore(notes: [note], bodies: [note.id: "Passport"]))
    }

    func testClosingWritesTheLastWordsFirst() async throws {
        let store = store()
        let viewModel = try await open(note, in: store)
        viewModel.send(.setBody("Passport, charger"))
        viewModel.send(.close)
        try await settle { !self.outcomes.isEmpty }
        XCTAssertEqual(outcomes, [.saved(isNew: false)])
        let body = try await store.body(note.id)
        XCTAssertEqual(body, "Passport, charger")
    }

    func testReadingChangesNothingAndANewEmptyNoteLeavesNoTrace() async throws {
        let store = store()
        let reading = try await open(note, in: store)
        reading.send(.close)
        try await settle { self.outcomes == [.unchanged] }
        reading.send(.leave)

        let empty = try await open(nil, in: store)
        empty.send(.close)
        try await settle { self.outcomes.count == 2 }
        XCTAssertEqual(outcomes, [.unchanged, .unchanged])
        let count = try await store.index().notes.count
        XCTAssertEqual(count, 1)
    }

    func testANewNoteSaysItIsNew() async throws {
        let viewModel = try await open(nil, in: store())
        viewModel.send(.setTitle("Gift ideas"))
        viewModel.send(.leave)
        try await settle { self.outcomes == [.saved(isNew: true)] }
    }

    func testAFailedWriteKeepsTheScreenAndTheDraft() async throws {
        let store = store()
        let viewModel = try await open(note, in: store)
        await store.setFails(true)
        viewModel.send(.setBody("Draft"))
        viewModel.send(.close)
        try await settle { viewModel.state.failure == .save }
        XCTAssertEqual(viewModel.state.body, "Draft")
        XCTAssertTrue(outcomes.isEmpty)

        await store.setFails(false)
        viewModel.send(.dismissFailure)
        viewModel.send(.close)
        try await settle { self.outcomes == [.saved(isNew: false)] }
    }

    func testEmptyingANoteMovesItToTheTrashInsteadOfKeepingTheOldText() async throws {
        let store = store()
        let viewModel = try await open(note, in: store)
        viewModel.send(.setTitle(""))
        viewModel.send(.setBody(""))
        viewModel.send(.leave)
        try await settle { self.outcomes == [.discarded(self.note.id)] }
        let count = try await store.index().notes.count
        XCTAssertEqual(count, 0)
    }

    func testLockingNeverLooksLikeEmptyingAndTheNoteComesBack() async throws {
        let store = store()
        let viewModel = try await open(note, in: store)
        viewModel.send(.setBody("Passport, charger"))
        viewModel.send(.save)
        viewModel.send(.sessionLocked)
        XCTAssertTrue(viewModel.state.body.isEmpty)
        viewModel.send(.save)
        viewModel.send(.leave)
        try await settle { !self.outcomes.isEmpty }
        XCTAssertNotEqual(outcomes, [.discarded(note.id)])
        let body = try await store.body(note.id)
        XCTAssertEqual(body, "Passport, charger")

        viewModel.send(.sessionUnlocked)
        try await settle { !viewModel.state.isLoading }
        XCTAssertEqual(viewModel.state.title, "Trip")
        XCTAssertEqual(viewModel.state.body, "Passport, charger")
    }

    func testANoteThatCannotBeReadIsNeverWrittenOver() async throws {
        let store = store()
        await store.setFails(true)
        let viewModel = try await open(note, in: store)
        XCTAssertTrue(viewModel.state.loadFailed)
        viewModel.send(.close)
        try await settle { self.outcomes == [.unchanged] }

        await store.setFails(false)
        viewModel.send(.retryLoad)
        try await settle { !viewModel.state.isLoading }
        XCTAssertFalse(viewModel.state.loadFailed)
        XCTAssertEqual(viewModel.state.body, "Passport")
    }

    func testAPinSurvivesASaveInFlightAndRollsBackAlone() async throws {
        let store = store()
        let viewModel = try await open(note, in: store)
        viewModel.send(.setBody("Longer"))
        viewModel.send(.save)
        viewModel.send(.togglePin)
        XCTAssertTrue(viewModel.state.isPinned)
        try await settle { if case .saved = viewModel.state.saveStatus { true } else { false } }
        XCTAssertTrue(viewModel.state.isPinned)

        await store.setFails(true)
        viewModel.send(.togglePin)
        XCTAssertFalse(viewModel.state.isPinned)
        try await settle { viewModel.state.isPinned }
        XCTAssertEqual(viewModel.state.body, "Longer")
    }

    func testDiscardingWaitsForTheSaveAndHappensOnce() async throws {
        let store = store()
        let viewModel = try await open(nil, in: store)
        viewModel.send(.setBody("Written, then thrown away"))
        viewModel.send(.save)
        viewModel.send(.discard)
        viewModel.send(.leave)
        try await settle { !self.outcomes.isEmpty }
        XCTAssertEqual(outcomes, [.discarded(try XCTUnwrap(viewModel.state.note?.id))])
        XCTAssertTrue(viewModel.state.isClosed)
        let titles = try await store.index().notes.map(\.title)
        XCTAssertEqual(titles, ["Trip"])
    }

    func testLineStyleFollowsTheCaret() async throws {
        let viewModel = try await open(nil, in: store())
        viewModel.send(.setBody("# One\n- [x] Two\nThree"))
        for (caret, kind) in [(3, NoteLineMarker.Kind.heading(level: 1)), (13, .task(isDone: true))] {
            viewModel.send(.setSelection(caret..<caret))
            XCTAssertEqual(viewModel.state.lineStyle, kind)
        }
        viewModel.send(.setSelection(20..<20))
        XCTAssertNil(viewModel.state.lineStyle)
    }

    private func settle(
        until condition: @escaping @MainActor () -> Bool,
        file: StaticString = #filePath,
        line: UInt = #line
    ) async throws {
        for _ in 0..<200 {
            if condition() { return }
            try await Task.sleep(for: .milliseconds(10))
        }
        XCTFail("Timed out waiting for state", file: file, line: line)
    }
}

private actor SwitchableNoteStore: NoteStore {
    struct Full: Error {}

    private let base: InMemoryNoteStore
    private var fails = false

    init(_ base: InMemoryNoteStore) { self.base = base }

    func setFails(_ fails: Bool) { self.fails = fails }
    private func check() throws { if fails { throw Full() } }

    func index() async throws -> NoteIndex { await base.index() }
    func body(_ id: NoteID) async throws -> String { try check(); return try await base.body(id) }
    func create(_ draft: NoteDraft) async throws -> NoteDigest { try check(); return await base.create(draft) }
    func update(_ id: NoteID, body: String, title: String?) async throws -> NoteDigest {
        try check()
        return try await base.update(id, body: body, title: title)
    }
    func apply(_ patch: NoteAttributePatch, to id: NoteID) async throws -> NoteDigest {
        try check()
        return try await base.apply(patch, to: id)
    }
    func duplicate(_ id: NoteID) async throws -> NoteDigest { try await base.duplicate(id) }
    func discard(_ id: NoteID) async throws { try check(); try await base.discard(id) }
    func renameFolder(_ name: String, to newName: String) async throws -> Int { 0 }
    func tintFolder(_ name: String, with tint: NoteFolderTint) async throws -> Int { 0 }
    func removeFolder(_ name: String) async throws -> Int { 0 }
}
