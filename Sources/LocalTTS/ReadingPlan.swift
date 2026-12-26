import ChatGPTAccess
import ReaderCore

/// The source of a reading is the last accepted turn in each slot, never
/// simply the latest AX tree. The application has already checked the host,
/// conversation and pane. The player owns the corresponding audio clock.
@MainActor final class ReadingPlan {
    private(set) var messages: [ChatMessage]
    private let policy: CodePolicy
    private let tables: TableOptions
    private var incompleteFinalCaptures = 0
    private var evidence = StreamEvidence()
    private var skipped: SkippedRuns?
    private var stop = CodeStop()

    init(messages: [ChatMessage], policy: CodePolicy, tables: TableOptions) {
        self.messages = messages
        self.policy = policy
        self.tables = tables
        if policy == .skip, let last = messages.last { skipped = SkippedRuns(last) }
    }

    func reading(streaming: Bool) -> Reading {
        Reading(messages.map(\.passage), policy: policy, tables: tables, streaming: streaming)
    }

    func refresh(in snapshot: ChatSnapshot, player: Player) {
        guard player.active, let last = messages.last, last.role != .selection else { return }
        if player.streaming {
            advance(last, in: snapshot, player: player)
        }
        refreshCoordinates(in: snapshot, player: player)
    }

    private func advance(_ last: ChatMessage, in snapshot: ChatSnapshot, player: Player) {
        guard let next = snapshot.messages.last, last.id == next.id, last.role == next.role else {
            // AppModel already verified this session. Its composer outlives
            // virtual rows, so wait for the same reply to remount or finish.
            if snapshot.sessionID != nil, snapshot.sessionIsGenerating,
               !snapshot.messages.contains(where: { $0.id == last.id }) { return }
            player.endStream()
            return
        }
        if snapshot.isStreaming { incompleteFinalCaptures = 0 }
        if policy == .stop { stop.observe(next.passage, after: last.passage) }
        let observation = skipped?.observe(next, after: last)
        let incomplete = observation?.incomplete == true
        if !incomplete && snapshot.isStreaming && last.sameSource(as: next) { return }
        let status = evidence.refresh(from: last.passage, to: observation?.passage ?? next.passage,
                                      policy: policy, tables: tables)
        switch incomplete ? .incomplete : status {
        case .ended:
            player.endStream()
            return
        case .matching:
            guard let anchored = next.retainingOrigins(from: last, skippingCode: policy == .skip) else { break }
            var updated = messages
            updated[updated.count - 1] = anchored
            var input = updated.map(\.passage)
            if policy == .stop {
                guard let bounded = stop.applying(to: anchored.passage) else { break }
                input[input.count - 1] = bounded
            }
            let candidate = Reading(input, policy: policy, tables: tables, streaming: snapshot.isStreaming)
            if player.extend(candidate, streaming: snapshot.isStreaming && !candidate.stoppedAtCode) {
                messages = updated
                return
            }
        case .incomplete:
            break
        }
        // Stop can vanish before the last capture has settled. Allow two
        // more discoveries, then finish only what has already been accepted.
        if !snapshot.isStreaming {
            incompleteFinalCaptures += 1
            if incompleteFinalCaptures > 2 { player.endStream() }
        }
    }

    private func refreshCoordinates(in snapshot: ChatSnapshot, player: Player) {
        let fresh = Dictionary(uniqueKeysWithValues: snapshot.messages.map { ($0.id, $0) })
        var updated = messages
        var changed = false
        for (index, previous) in messages.enumerated() {
            guard let next = fresh[previous.id], next.role == previous.role else { continue }
            updated[index] = previous.renewingAnchors(from: next)
            if previous.sameSource(as: next) { continue }
            // Only advance() can change the source of a growing turn.
            guard policy == .skip, !player.streaming || index < messages.count - 1,
                  !previous.codeRanges.isEmpty || !next.codeRanges.isEmpty,
                  !next.exposesSkippedRun(from: previous),
                  previous.passage.sameProse(as: next.passage),
                  let anchored = next.retainingOrigins(from: previous, skippingCode: true) else { continue }
            updated[index] = anchored
            changed = true
        }
        guard changed else { messages = updated; return }
        let candidate = Reading(updated.map(\.passage), policy: policy, tables: tables,
                                streaming: player.streaming || player.reading.waitingForTable)
        if player.remapSources(from: candidate) { messages = updated }
    }
}

private extension ChatMessage {
    func sameSource(as other: ChatMessage) -> Bool {
        self == other && text.utf16.elementsEqual(other.text.utf16)
    }
}
