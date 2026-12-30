import Foundation

/// Where a spoken conversation with Claude is, and what comes next: the user talks and each phrase
/// is written, "enviar" sends it (or being quiet, if the user prefers), the answer is read aloud, and the user talks again. It only
/// decides; `ChatMode` in the app listens, writes, presses Return and speaks.
public struct ChatFlow: Equatable {
    public enum State: Equatable, Sendable {
        /// What is said is written, unless it is an order.
        case listening
        /// About to send, for a moment in which the user can say no.
        case confirming
        /// Only orders are heeded: Claude is working, or the user has to say when to write again.
        case waiting
        /// Claude's answer is being read. The microphone is closed, or it would hear it.
        case reading
        /// Held by the user. Only orders are heeded.
        case paused
    }

    public enum Effect: Equatable, Sendable {
        case write(String)
        /// Deletes this phrase, the last written. Followed by `restore` if it couldn't.
        case erase(String)
        /// Shows what is about to be sent.
        case confirm
        /// Presses Return.
        case send
        /// Reads an answer: the gist, or all of it. `from` is the conversation it is of, when
        /// there are several and it has to be said.
        case read(String, whole: Bool, from: String? = nil)
        /// Reads something short as it is.
        case say(String)
        case stopReading
        case notice(Notice)
        case end
    }

    public enum Notice: Equatable, Sendable {
        case nothingToErase, nothingToRepeat, notSent
        /// Claude has answered while the user was in the middle of a message.
        case answerWaiting
    }

    public private(set) var state = State.listening
    /// The phrases written and not sent.
    public private(set) var draft: [String] = []
    /// A message was sent and its answer hasn't come, in this conversation or in another.
    public private(set) var expectsReply = false
    /// Claude's last answer.
    public private(set) var lastReply: Reply?
    /// After an answer, wait for "escribe" before writing anything.
    public var waitsForWord: Bool
    /// How long being quiet takes to send the message by itself; nil when only "enviar" does.
    public var silence: TimeInterval?
    /// The message is about to be sent because the user went quiet, not because they said so.
    public private(set) var isBySilence = false
    /// The last thing the user did was say a phrase of the message, so being quiet means they are
    /// done. After anything else (deleting, pausing, "no envíes") it takes another phrase.
    private var isTalkedOut = false
    /// Answers that came while paused, to read on resuming.
    private var held: [Reply] = []
    /// What is being read is an answer just come: it is the user's turn, whatever else is awaited.
    private var isTheirTurn = false

    public struct Reply: Equatable, Sendable {
        /// In Markdown.
        public var text: String
        /// The conversation it is of, when it has to be said.
        public var from: String?
    }

    public init(waitsForWord: Bool = false, silence: TimeInterval? = nil) {
        self.waitsForWord = waitsForWord
        self.silence = silence
    }

    /// How long the user has to be quiet from now for the message to be sent; nil if it won't be.
    public var silenceToSend: TimeInterval? {
        guard let silence, isTalkedOut, state == .listening, let last = draft.last else { return nil }
        return ChatSilence.seconds(after: last, usual: silence)
    }

    /// The user has been quiet for `silenceToSend`.
    public mutating func wentQuiet() -> [Effect] {
        guard silenceToSend != nil else { return [] }
        state = .confirming
        isBySilence = true
        return [.confirm]
    }

    /// How long the user can be quiet in their turn before what plays gets its volume back: more
    /// than any pause while talking, and than being quiet takes to send the message.
    static let longestPause: TimeInterval = 8

    /// Whether what plays has to be turned down: while the user talks, and while the answer is read.
    /// - Parameter quiet: how long the user has been quiet, in their turn.
    public func wantsLowVolume(quietFor quiet: TimeInterval) -> Bool {
        switch state {
        case .reading, .confirming: return true
        case .listening: return quiet < Self.longestPause
        case .waiting, .paused: return false
        }
    }

    /// Something else is going on than talking: being quiet sends nothing until the next phrase.
    public mutating func holdBack() { isTalkedOut = false }

    /// Whether what is heard matters only if it is an order.
    public var heedsOnlyOrders: Bool { state != .listening }

    /// A phrase was heard.
    public mutating func heard(_ phrase: String) -> [Effect] {
        let (text, command) = ChatCommand.parse(phrase)
        var effects: [Effect] = []
        if state == .confirming {
            if command == .send { return confirmed() }
            // Anything else said now means the user wasn't done. If they hadn't asked to send it,
            // there is nothing to tell them.
            let isNews = !isBySilence || command == .cancel
            effects = cancelled()
            if !isNews { effects = [] }
            if command == .cancel { return effects }
        }
        if state == .listening, let text {
            draft.append(text)
            isTalkedOut = true
            effects.append(.write(text))
        }
        if let command { effects += obey(command) }
        return effects
    }

    private mutating func obey(_ command: ChatCommand) -> [Effect] {
        holdBack()
        switch (command, state) {
        case (.end, _):
            return [.end]
        case (.send, .listening):
            state = .confirming
            isBySilence = false
            return [.confirm]
        case (.erase, .listening):
            guard let last = draft.popLast() else { return [.notice(.nothingToErase)] }
            return [.erase(last)]
        case (.pause, .listening), (.pause, .waiting):
            state = .paused
        case (.resume, .waiting):
            // Something to add while Claude works: it takes messages meanwhile.
            state = .listening
        case (.resume, .paused):
            return resume()
        case (.again, .listening), (.again, .waiting):
            return again(whole: false)
        case (.whole, .listening), (.whole, .waiting):
            return again(whole: true)
        default:
            break
        }
        return []
    }

    private mutating func again(whole: Bool) -> [Effect] {
        guard let lastReply else { return [.notice(.nothingToRepeat)] }
        isTheirTurn = false
        state = .reading
        return [.read(lastReply.text, whole: whole, from: lastReply.from)]
    }

    private mutating func read(_ reply: Reply) -> [Effect] {
        lastReply = reply
        isTheirTurn = true
        state = .reading
        return [.read(reply.text, whole: false, from: reply.from)]
    }

    /// The dictation key, or a click on the pill: whatever the user most likely wants stopped, or
    /// started again.
    public mutating func pressed() -> [Effect] {
        holdBack()
        switch state {
        case .reading:
            return [.stopReading] + readingEnded()
        case .confirming:
            return cancelled()
        case .paused:
            return resume()
        case .listening:
            state = .paused
        case .waiting:
            state = .listening
        }
        return []
    }

    /// The pill's tick: as saying "enviar".
    public mutating func sendPressed() -> [Effect] { state == .listening ? obey(.send) : [] }

    private mutating func resume() -> [Effect] {
        if !held.isEmpty { return read(held.removeFirst()) }
        state = expectsReply && draft.isEmpty ? .waiting : .listening
        return []
    }

    /// The moment to say no has gone by.
    public mutating func confirmed() -> [Effect] {
        guard state == .confirming else { return [] }
        return [.send]
    }

    public mutating func cancelled() -> [Effect] {
        guard state == .confirming else { return [] }
        state = .listening
        holdBack()
        return [.notice(.notSent)]
    }

    /// The message was sent, by Musita or by the user.
    /// - Parameter left: phrases that weren't part of it, being in another conversation's box or
    ///   said since.
    public mutating func sent(leaving left: [String] = []) {
        draft = left
        if left.isEmpty { holdBack() }
        expectsReply = true
        isTheirTurn = false
        if state != .paused, state != .reading { state = left.isEmpty ? .waiting : .listening }
    }

    /// Phrases that are no longer in the box: the user deleted them, or went to another
    /// conversation.
    public mutating func forget(where isGone: (String) -> Bool) { draft.removeAll(where: isGone) }

    /// It couldn't be sent, or no session has it.
    /// - Parameter stillWaiting: the answer to another message hasn't come yet.
    public mutating func notSent(stillWaiting: Bool = false) {
        expectsReply = stillWaiting
        holdBack()
        if state == .confirming || state == .waiting { state = .listening }
    }

    /// The phrase given by `erase` is still there.
    public mutating func restore(_ phrase: String) { draft.append(phrase) }

    /// A phrase given by `write` ended up nowhere.
    public mutating func unwritten() {
        _ = draft.popLast()
        holdBack()
    }

    /// Claude has something to say.
    /// - Parameters:
    ///   - from: the conversation it is of, when it has to be said.
    ///   - stillWaiting: the answer to another message hasn't come yet.
    public mutating func arrived(_ event: ClaudeReplies.Event, from: String? = nil, stillWaiting: Bool = false) -> [Effect] {
        switch event {
        case .interrupted:
            expectsReply = stillWaiting
            if state == .waiting { state = .listening }
            return []
        case let .question(text):
            return ask(SpokenReply.heading(from) + text + "\n" + tr("Contéstale en la pantalla.", "Answer it on the screen."))
        case .plan:
            return ask(SpokenReply.heading(from) + tr("Claude propone un plan. Revísalo en la pantalla.", "Claude proposes a plan. Look at it on the screen."))
        case let .reply(text):
            expectsReply = stillWaiting
            let reply = Reply(text: text, from: from)
            switch state {
            case .waiting,
                 .listening where draft.isEmpty:
                return read(reply)
            case .paused:
                held.append(reply)
                return []
            case .listening, .confirming, .reading:
                lastReply = reply
                return [.notice(.answerWaiting)]
            }
        }
    }

    /// Claude waits for an answer that is given on the screen, not by voice: a permission or an
    /// option misheard would be carried out.
    private mutating func ask(_ text: String) -> [Effect] {
        guard state == .waiting || state == .listening && draft.isEmpty else { return [] }
        isTheirTurn = false
        state = .reading
        return [.say(text)]
    }

    /// The voice is done, or was stopped.
    /// - Returns: the next answer to read, if more came while paused.
    @discardableResult
    public mutating func readingEnded() -> [Effect] {
        guard state == .reading else { return [] }
        if !held.isEmpty { return read(held.removeFirst()) }
        state = !draft.isEmpty ? .listening : expectsReply && !isTheirTurn || waitsForWord ? .waiting : .listening
        return []
    }
}
