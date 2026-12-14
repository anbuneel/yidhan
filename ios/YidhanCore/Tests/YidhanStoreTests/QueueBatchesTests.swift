import Foundation
import Testing
@testable import YidhanCore
@testable import YidhanStore

// Web reference: `describe('buildQueueBatches')` in src/services/syncEngine.state.test.ts.
@Suite("Queue batches: buildQueueBatches")
struct QueueBatchesTests {
    let noteA = SyncKit.id()
    let noteB = SyncKit.id()
    let tagA = SyncKit.id()
    let tagB = SyncKit.id()

    // Web: 'starts a new batch when the same entity appears twice'
    @Test func startsANewBatchWhenTheSameEntityAppearsTwice() {
        let first = SyncKit.row(1, .note, noteA, .update)
        let second = SyncKit.row(2, .note, noteA, .pin)
        #expect(QueueBatches.build([first, second]) == [[first], [second]])
    }

    // Web: 'uses noteTag operations as a dependency barrier'
    @Test func usesNoteTagOperationsAsADependencyBarrier() {
        let note = SyncKit.row(1, .note, noteA, .update)
        let link = SyncKit.row(2, .noteTag, "\(noteA):\(tagA)", .addTag)
        let tag = SyncKit.row(3, .tag, tagA, .update)
        #expect(QueueBatches.build([note, link, tag]) == [[note], [link], [tag]])
    }

    // Web: 'allows independent noteTag operations to share a batch'
    @Test func allowsIndependentNoteTagOperationsToShareABatch() {
        let first = SyncKit.row(1, .noteTag, "\(noteA):\(tagA)", .addTag)
        let second = SyncKit.row(2, .noteTag, "\(noteB):\(tagB)", .removeTag)
        #expect(QueueBatches.build([first, second]) == [[first, second]])
    }

    @Test func independentNotesAndTagsShareABatch() {
        let note = SyncKit.row(1, .note, noteA, .create)
        let tag = SyncKit.row(2, .tag, tagA, .create)
        #expect(QueueBatches.build([note, tag]) == [[note, tag]])
    }

    @Test func anEmptyQueueHasNoBatches() {
        #expect(QueueBatches.build([]).isEmpty)
    }
}

@Suite("Queue batches: where they must not merge")
struct QueueBatchesShouldNotFireTests {
    /// Random queues, in the order `pendingQueue` reads them. Over every split:
    /// a noteTag link is in a later batch than every note or tag entry before it that
    /// it depends on; no batch holds two writes to one entity; order is kept.
    @Test func aNoteTagIsNeverInTheSameOrAnEarlierBatchThanItsParentAcrossEverySplit() {
        var rng = SplitMix64(state: 0x168_1)
        let notes = (0..<4).map { _ in SyncKit.id() }
        let tags = (0..<3).map { _ in SyncKit.id() }
        for _ in 0..<500 {
            var queue: [QueueEntryRow] = []
            let length = Int.random(in: 1...24, using: &rng)
            for index in 0..<length {
                let id = Int64(index + 1)
                switch Int.random(in: 0..<3, using: &rng) {
                case 0:
                    let op: QueueOperation = [.create, .update, .pin, .softDelete, .delete].randomElement(using: &rng)!
                    queue.append(SyncKit.row(id, .note, notes.randomElement(using: &rng)!, op))
                case 1:
                    let op: QueueOperation = [.create, .update, .delete].randomElement(using: &rng)!
                    queue.append(SyncKit.row(id, .tag, tags.randomElement(using: &rng)!, op))
                default:
                    let op: QueueOperation = Bool.random(using: &rng) ? .addTag : .removeTag
                    let link = "\(notes.randomElement(using: &rng)!):\(tags.randomElement(using: &rng)!)"
                    queue.append(SyncKit.row(id, .noteTag, link, op))
                }
            }
            // The order `pendingQueue` gives: creates, then entities, then links.
            queue.sort { rank($0) != rank($1) ? rank($0) < rank($1) : $0.id < $1.id }

            let batches = QueueBatches.build(queue)
            #expect(batches.flatMap { $0 } == queue)
            var batchOf: [Int64: Int] = [:]
            for (index, batch) in batches.enumerated() {
                #expect(Set(batch.map(\.entityKey)).count == batch.count)
                #expect(Set(batch.map { $0.entityType == "noteTag" }).count == 1)
                for entry in batch { batchOf[entry.id] = index }
            }
            for (i, parent) in queue.enumerated() where parent.entityType != "noteTag" {
                for link in queue[(i + 1)...] where link.entityType == "noteTag" {
                    let parts = LocalNoteDatabase.noteTagParts(link.entityId)!
                    if parent.entityId == parts.noteId || parent.entityId == parts.tagId {
                        #expect(batchOf[link.id]! > batchOf[parent.id]!)
                    }
                }
            }
        }
    }

    private func rank(_ entry: QueueEntryRow) -> Int {
        entry.operation == "create" ? 0 : (entry.entityType == "noteTag" ? 2 : 1)
    }
}

@Suite("Queue batches: retry delay (iOS only)")
struct RetryDelayTests {
    let now: Int64 = 1_800_000_000_000
    let policy = RetryPolicy(baseMilliseconds: 1_000, maxMilliseconds: 8_000)

    @Test func theDelayDoublesAndStopsAtTheCap() {
        #expect((0...6).map { policy.delay(afterRetries: $0) } == [0, 1_000, 2_000, 4_000, 8_000, 8_000, 8_000])
        #expect(RetryPolicy.standard.delay(afterRetries: 4) == 40_000)
        #expect(RetryPolicy.standard.delay(afterRetries: 1_000) == 300_000)
        #expect(RetryPolicy.immediate.delay(afterRetries: 3) == 0)
    }

    @Test func anEntryThatNeverFailedIsNotHeld() {
        let entry = SyncKit.row(1, .note, SyncKit.id(), .update)
        let split = QueueBatches.splitForRetryDelay([entry], now: now, policy: policy)
        #expect(split.ready == [entry])
        #expect(split.held.isEmpty)
        #expect(split.nextAttemptAt == nil)
    }

    @Test func anEntryInItsDelayIsHeldAndSaysWhenItIsDue() {
        let entry = retried(1, .note, SyncKit.id(), .update, retries: 2, lastAttempt: now - 500)
        let split = QueueBatches.splitForRetryDelay([entry], now: now, policy: policy)
        #expect(split.held == [entry])
        #expect(split.nextAttemptAt == now - 500 + 2_000)

        let due = QueueBatches.splitForRetryDelay([entry], now: now + 1_500, policy: policy)
        #expect(due.ready == [entry])
    }

    @Test func aHeldEntryHoldsLaterWritesToTheSameEntityButNotOthers() {
        let noteA = SyncKit.id()
        let first = retried(1, .note, noteA, .update, retries: 1, lastAttempt: now)
        let second = SyncKit.row(2, .note, noteA, .pin)
        let other = SyncKit.row(3, .note, SyncKit.id(), .pin)
        let split = QueueBatches.splitForRetryDelay([first, second, other], now: now, policy: policy)
        #expect(split.held == [first, second])
        #expect(split.ready == [other])
    }

    @Test func aHeldNoteOrTagHoldsItsLinks() {
        let note = SyncKit.id(), tag = SyncKit.id(), otherNote = SyncKit.id()
        let tagCreate = retried(1, .tag, tag, .create, retries: 1, lastAttempt: now)
        let linkToHeldTag = SyncKit.row(2, .noteTag, "\(note):\(tag)", .addTag)
        let noteUpdate = retried(3, .note, otherNote, .update, retries: 1, lastAttempt: now)
        let linkToHeldNote = SyncKit.row(4, .noteTag, "\(otherNote):\(SyncKit.id())", .addTag)
        let freeLink = SyncKit.row(5, .noteTag, "\(SyncKit.id()):\(SyncKit.id())", .addTag)
        let split = QueueBatches.splitForRetryDelay([tagCreate, linkToHeldTag, noteUpdate, linkToHeldNote, freeLink], now: now, policy: policy)
        #expect(split.held.map(\.id) == [1, 2, 3, 4])
        #expect(split.ready == [freeLink])
    }

    @Test func aClockThatMovedBackDoesNotHoldAnEntry() {
        let entry = retried(1, .note, SyncKit.id(), .update, retries: 3, lastAttempt: now + 60_000)
        #expect(QueueBatches.splitForRetryDelay([entry], now: now, policy: policy).ready == [entry])
    }

    private func retried(_ id: Int64, _ type: QueueEntityType, _ entityId: String, _ op: QueueOperation, retries: Int, lastAttempt: Int64) -> QueueEntryRow {
        QueueEntryRow(id: id, operation: op.rawValue, entityType: type.rawValue, entityId: entityId, createdAt: id, retryCount: retries, lastAttemptAt: lastAttempt)
    }
}
