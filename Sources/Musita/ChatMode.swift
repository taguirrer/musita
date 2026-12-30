import AppKit
import Combine
import DictationCore
import Engines
import Foundation

/// A spoken conversation with a Claude Code session in the Claude app. The microphone stays open:
/// each phrase is written in Claude's message box when the user pauses, "enviar" presses Return
/// (or being quiet for longer, if the user prefers),
/// and the answer, found in the file Claude Code keeps of the session, is read aloud, or its gist.
/// `ChatFlow` decides what comes next; this listens, writes and speaks.
///
/// It lasts as long as the user wants, but it only listens with Claude in front, and it ends by
/// itself when nobody has spoken for a while.
final class ChatMode {
    static let appID = "com.anthropic.claudefordesktop"
    static var isAvailable: Bool { NSWorkspace.shared.urlForApplication(withBundleIdentifier: appID) != nil }

    /// How long the user has to say no to what is about to be sent.
    private static let confirmSeconds = 1.5
    /// A phrase pasted is in the box by then, however busy the app.
    private static let pasteSeconds = 2.0
    /// How often the box is looked at.
    private static let lookSeconds = 0.5
    /// Nobody has spoken for this long: it ends.
    private static let longestSilence: TimeInterval = 5 * 60
    /// The same while Claude works, which can take long.
    private static let longestWait: TimeInterval = 2 * 3600
    /// An order takes less than this to say. Longer things aren't even transcribed when only
    /// orders matter.
    private static let longestOrder = 3.5
    private static let deadInputSeconds = 3.0
    /// A Bluetooth headset is back from its call mode by then, with the volume it has out of it.
    private static let modeSeconds = 1.5

    /// The engine dictations use, if it is loaded.
    var engine: () -> Transcriber? = { nil }
    var onChange: () -> Void = {}
    /// It ended by itself, for this reason.
    var onEnd: (String?) -> Void = { _ in }
    /// A message was sent: its text and how many seconds were spoken.
    var onSent: (_ text: String, _ seconds: Double, _ engine: String) -> Void = { _, _, _ in }

    private(set) var isOn = false
    private var flow = ChatFlow()
    private let hud: HUD
    private let hotkeys: HotkeyMonitor
    private let slot: EngineSlot
    private let ducker: VolumeDucker
    private let recorder = Recorder()
    private let speaker = Speaker()
    private var speakerWatch: AnyCancellable?
    private let cutter = PhraseCutter()
    /// Used on `slot`.
    private var voiceDetector: VoiceDetector?
    private var languages = LanguageGuard(language: nil, preferred: [])
    /// Used on `slot`.
    private var spoken = SpokenLanguage()

    /// Goes up when a chat starts or ends: what comes back later from an earlier one is ignored.
    private var chatID = 0
    /// Goes up with each thing read, for the same.
    private var readID = 0
    /// What to read of an answer is being chosen: the voice hasn't started, so it can't be over.
    private var isPreparing = false
    private var confirmID = 0
    private var timer: Timer?
    /// Open, or being opened.
    private var micIsOpen = false
    /// Goes up with each opening: what an earlier one says later is ignored.
    private var micID = 0
    private var openedAt = Date()
    private var loudest: Float = 0
    /// Samples of the recording already dealt with.
    private var taken = 0
    private var isTalking = false
    /// What plays has been asked to be turned down.
    private var isLow = false
    /// When the user's turn to talk began.
    private var turnSince = Date()
    /// The microphone is that of the Bluetooth headset that plays, which changes mode, and may
    /// change volume, as it opens and closes.
    private var micIsHeadset = false
    /// Until then it may be changing mode, and its volume isn't touched.
    private var modeSettles = Date.distantPast
    /// When the user was last heard.
    private var quietSince = Date()
    /// When the user finished saying the last phrase that had words. Not `quietSince`: the clicks
    /// of a keyboard are heard too.
    private var spokeAt = Date()
    /// Phrases being transcribed.
    private var inFlight = 0
    /// To do once they are.
    private var afterPhrases: (() -> Void)?
    /// Another app is in front.
    private var isAway = false
    private var lastSign = Date()
    private var spokenSeconds = 0.0
    private var face: Face?
    private var captionID = 0
    private var frontObserver: NSObjectProtocol?

    /// The messages whose answers are awaited, the last one sent at the end. Each may have gone to
    /// another conversation.
    private var followed: [Followed] = []
    /// The conversations talked to in this chat: with more than one, each answer says whose it is.
    private var sessions: Set<URL> = []
    private let readerQueue = DispatchQueue(label: "musita.chat", qos: .utility)

    /// When a phrase was last pasted: the box takes a moment to have it.
    private var wroteAt = Date.distantPast
    /// What the pill showed as about to be sent.
    private var shown = ""
    /// The last message sent, to not take it for another when its box is seen to empty.
    private var lastSent: (text: String, date: Date)?
    /// The box the user is writing in, as it was last seen. If it empties, the message may have
    /// been sent with Claude's own button, which presses no key.
    private var watched: (field: MessageBox.Field, date: Date)?
    /// Goes up when what is being looked at no longer matters.
    private var lookID = 0
    private var isLooking = false
    private var lookedAt = Date.distantPast
    private let lookQueue = DispatchQueue(label: "musita.chat.box", qos: .utility)

    /// A message sent and the session it went to. Used on the main thread, but for the reader.
    private final class Followed {
        let text: String
        let reader: ClaudeSessionReader
        /// Its box emptied, but it may have been deleted: it was sent only if a session has it.
        var isGuess: Bool
        var file: URL?
        var isAnswered = false
        var timer: DispatchSourceTimer?

        init(_ text: String, since: Date, isGuess: Bool) {
            self.text = text
            self.isGuess = isGuess
            reader = ClaudeSessionReader(sent: text, since: since)
        }
    }

    /// What the pill shows, to change it only when it is another.
    private enum Face: Equatable { case listening, confirming, working, idle, preparing, reading, paused, away }

    init(hud: HUD, hotkeys: HotkeyMonitor, slot: EngineSlot, ducker: VolumeDucker) {
        self.ducker = ducker
        self.hud = hud
        self.hotkeys = hotkeys
        self.slot = slot
        recorder.onLevel = { [weak self] level in
            guard let self, self.isOn else { return }
            self.loudest = max(self.loudest, level)
            self.hud.level(level)
        }
        speakerWatch = speaker.$state.dropFirst().receive(on: DispatchQueue.main).sink { [weak self] in self?.speakerChanged($0) }
    }

    // MARK: On and off

    /// The caller has checked that there is an engine, a microphone and the permission to paste.
    func start() {
        guard !isOn else { return }
        isOn = true
        chatID += 1
        flow = ChatFlow(waitsForWord: Settings.chatWaits, silence: Settings.chatSending.silence)
        languages = LanguageGuard(language: Settings.language, preferred: Locale.preferredLanguages)
        slot.async { [weak self] in
            self?.spoken = SpokenLanguage()
            if self?.voiceDetector == nil { self?.voiceDetector = .installed() }
        }
        lastSign = Date()
        spokenSeconds = 0
        inFlight = 0
        afterPhrases = nil
        face = nil
        sessions = []
        isPreparing = false
        lastSent = nil
        wroteAt = .distantPast
        modeSettles = .distantPast
        stopWatching()
        if Settings.chatReading == .gist { ReplySummary.prewarm() }
        Log.write("chat: started")

        frontObserver = NSWorkspace.shared.notificationCenter.addObserver(
            forName: NSWorkspace.didActivateApplicationNotification, object: nil, queue: .main) { [weak self] _ in self?.frontChanged() }
        isAway = !Self.isInFront
        if isAway { bringClaude() } else { FocusedElement.wake() }
        let timer = Timer(timeInterval: 0.15, repeats: true) { [weak self] _ in self?.tick() }
        RunLoop.main.add(timer, forMode: .common)
        self.timer = timer
        sync()
        caption(flow.silence == nil ? tr("Habla y di «enviar» para mandarlo", "Speak, and say “send” to send it")
            : tr("Habla: cuando te calles, se envía", "Speak: it is sent when you go quiet"), seconds: 6)
        onChange()
    }

    /// - Parameter why: said to the user, when it wasn't them who ended it.
    func end(_ why: String? = nil) {
        guard isOn else { return }
        isOn = false
        chatID += 1
        readID += 1
        timer?.invalidate()
        timer = nil
        if let frontObserver { NSWorkspace.shared.notificationCenter.removeObserver(frontObserver) }
        frontObserver = nil
        closeMicrophone()
        restoreVolume()
        followed.forEach { $0.timer?.cancel() }
        followed = []
        stopWatching()
        speaker.stop()
        speaker.dismiss()
        hotkeys.isChoosing = false
        hud.caption(nil)
        Log.write("chat: ended" + (why == nil ? "" : " by itself"))
        onChange()
        onEnd(why)
    }

    private static var isInFront: Bool { NSWorkspace.shared.frontmostApplication?.bundleIdentifier == appID }

    private func bringClaude() {
        guard let url = NSWorkspace.shared.urlForApplication(withBundleIdentifier: Self.appID) else { return }
        NSWorkspace.shared.openApplication(at: url, configuration: NSWorkspace.OpenConfiguration())
    }

    private func frontChanged() {
        guard isOn, isAway == Self.isInFront else { return }
        isAway.toggle()
        if isAway {
            // Return would go to another app. Coming back is no reason to send anything either.
            run(flow.cancelled())
            flow.holdBack()
        } else {
            lastSign = Date()
            FocusedElement.wake()
        }
        sync()
    }

    // MARK: What the user presses

    /// The dictation key, or a click on the pill.
    func pressed() {
        guard isOn else { return }
        lastSign = Date()
        if isAway, flow.state != .reading { return bringClaude() }
        run(flow.pressed())
    }

    /// The pill was clicked: while listening it is its tick, which sends.
    func clicked() {
        guard isOn, !isAway, flow.state == .listening else { return pressed() }
        // What was said just before counts, without waiting for the pause.
        var eager = cutter
        eager.pause = 0
        let pending = recorder.samples(from: taken)
        if case let .phrase(range) = eager.cut(pending) { take(pending, range) }
        whenHeard { [weak self] in
            guard let self else { return }
            self.run(self.flow.sendPressed())
        }
    }

    /// The pill's offer to send was answered with a key.
    func answered(_ choice: HotkeyMonitor.Choice) {
        guard isOn, flow.state == .confirming else { return }
        confirmID += 1
        run(choice == .rewrite ? flow.confirmed() : flow.cancelled())
    }

    /// The user is pressing Return by hand, and the app in front hasn't seen it yet.
    func returnPressed() {
        guard isOn, !isAway, flow.state != .reading, let field = MessageBox.focused, !MessageBox.isBlank(field.text) else { return }
        let id = chatID, sentAt = Date()
        DispatchQueue.main.asyncAfter(deadline: .now() + 0.6) { [weak self] in
            // ⇧↩ only adds a line.
            guard let self, self.chatID == id, let now = MessageBox.text(now: field), !MessageBox.holds(field.text, in: now),
                  !self.wasJustSent(field.text) else { return }
            self.wasSent(field.text, at: sentAt)
            self.sync()
        }
    }

    // MARK: Listening

    private func openMicrophone() {
        guard !micIsOpen else { return }
        taken = 0
        loudest = 0
        isTalking = false
        // Not counted as silent until it is open: a microphone can take seconds.
        openedAt = .distantFuture
        micIsOpen = true
        micID += 1
        let id = micID
        // The system is only asked if it matters: while a microphone opens it may not answer.
        micIsHeadset = Settings.lowerVolume && VolumeDucker.outputIsBluetooth
            && AudioInputs.current(preferring: Settings.inputDeviceUID)?.isBluetooth == true
        if micIsHeadset {
            restoreVolume(atOnce: true)
            modeSettles = .distantFuture
        }
        recorder.start(deviceUID: Settings.inputDeviceUID, onOpen: { [weak self] failure in
            guard let self, self.isOn, self.micIsOpen, self.micID == id else { return }
            self.openedAt = Date()
            guard let failure else { return }
            Log.error("chat: \(failure.localizedDescription)")
            self.end(failure.localizedDescription)
        }, onFirstAudio: { [weak self] in
            guard let self, self.isOn, self.micIsOpen, self.micID == id else { return }
            if self.micIsHeadset { self.modeSettles = Date() }
            guard self.flow.state == .listening, Settings.sounds else { return }
            self.recorder.expectChime()
            Chime.start.play(volume: 0.35)
        })
    }

    private func closeMicrophone() {
        guard micIsOpen else { return }
        micIsOpen = false
        isTalking = false
        if micIsHeadset {
            restoreVolume(atOnce: true)
            modeSettles = Date() + Self.modeSeconds
        }
        _ = recorder.stop()
    }

    // MARK: The volume of what plays

    /// Turns down what plays while the user talks and while the answer is read, and back up while
    /// Claude works.
    private func tuneVolume() {
        // What to read is being chosen: `speak` turns it down when there is something to hear.
        if flow.state == .reading, isPreparing { return }
        let quiet = isTalking || inFlight > 0 ? 0 : Date().timeIntervalSince(max(quietSince, turnSince))
        let wantsLow = Settings.lowerVolume && Date() >= modeSettles && (flow.state == .reading || !isAway) && flow.wantsLowVolume(quietFor: quiet)
        guard wantsLow != isLow else { return }
        if wantsLow { lowerVolume() } else { restoreVolume() }
    }

    private func lowerVolume(then: ((Bool) -> Void)? = nil) {
        isLow = true
        // Not whether the output is in use, which it also is by Musita's own voice.
        ducker.lower(isPlaying: { AudioProcesses.others().contains(where: \.plays) }, then: then)
    }

    private func restoreVolume(atOnce: Bool = false) {
        guard isLow else { return }
        isLow = false
        ducker.restore(atOnce: atOnce)
    }

    /// Reads `text`. What plays goes down first, and as Musita's voice goes down with it, it is
    /// made louder by as much.
    private func speak(_ text: String) {
        let id = readID
        let start = { [weak self] (isDown: Bool) in
            guard let self, self.isOn, self.readID == id else { return }
            self.isPreparing = false
            self.speaker.toggle(text, louderBy: isDown ? LoweredVolume.decibels : 0)
            self.run(self.speaker.isBusy ? [] : self.flow.readingEnded())  // there may be nothing to read
        }
        guard Settings.lowerVolume else { return start(false) }
        isPreparing = true
        // Before the volume is looked at: closing it may change it.
        closeMicrophone()
        DispatchQueue.main.asyncAfter(deadline: .now() + max(0, modeSettles.timeIntervalSinceNow)) { [weak self] in
            guard let self, self.isOn, self.readID == id else { return }
            self.lowerVolume(then: start)
        }
    }

    private func tick() {
        guard isOn else { return }
        let quiet = Date().timeIntervalSince(lastSign)
        if flow.state != .reading, quiet > (flow.expectsReply ? Self.longestWait : Self.longestSilence) {
            return end(tr("Charla terminada: hace rato que no hablas", "Chat over: you haven't spoken for a while"))
        }
        if !isAway { look() }
        tuneVolume()
        guard micIsOpen else { return }
        if loudest < AudioInputs.deadLevel, Date().timeIntervalSince(openedAt) > Self.deadInputSeconds {
            return end(tr("Charla terminada: no llega audio del micrófono", "Chat over: no audio from the microphone"))
        }
        let pending = recorder.samples(from: taken)
        switch cutter.cut(pending) {
        case let .wait(talking): isTalking = talking
        case let .drop(count):
            isTalking = false
            letGo(count)
        case let .phrase(range):
            take(pending, range)
            quietSince = Date() - cutter.pause
        }
        if isTalking { quietSince = Date() } else if inFlight == 0 { sendIfQuiet() }
    }

    /// Being quiet for long enough sends the message, if the user chose so.
    private func sendIfQuiet() {
        guard let wait = flow.silenceToSend, Date().timeIntervalSince(quietSince) > wait else { return }
        // Someone who types is quiet too, and not done. Keys pressed while the phrase was being
        // transcribed count; Musita's own don't. The system's count was seen to be up to 0.5 s late.
        let typed = CGEventSource.secondsSinceLastEventType(.hidSystemState, eventType: .keyDown)
        if typed < Date().timeIntervalSince(spokeAt) + 0.5 { return leaveToUser() }
        run(flow.wentQuiet())
    }

    /// Something was changed by hand, so the user has to say when.
    private func leaveToUser() {
        _ = flow.cancelled()
        flow.holdBack()
        caption(tr("No lo envío solo: di «enviar»", "Not sending it by myself: say “send”"), seconds: 4)
    }

    private func letGo(_ count: Int) {
        taken += count
        recorder.discard(upTo: taken)
    }

    private func take(_ pending: [Float], _ range: Range<Int>) {
        isTalking = false
        letGo(range.upperBound)
        let phrase = Array(pending[range]), seconds = Audio.seconds(phrase), endedAt = Date() - cutter.pause
        if flow.heedsOnlyOrders, flow.state != .confirming, seconds > Self.longestOrder { return }
        guard let engine = engine() else { return }
        let id = chatID, languages = languages
        inFlight += 1
        slot.async { [weak self] in
            let text = self?.transcribe(phrase, with: engine, languages) ?? ""
            DispatchQueue.main.async {
                guard let self, self.chatID == id else { return }
                self.inFlight -= 1
                self.heard(text, seconds: seconds, endedAt: endedAt, from: engine.name)
                if self.inFlight == 0, let next = self.afterPhrases {
                    self.afterPhrases = nil
                    next()
                }
            }
        }
    }

    private func whenHeard(_ then: @escaping () -> Void) {
        if inFlight == 0 { then() } else { afterPhrases = then }
    }

    /// On the engine queue.
    private func transcribe(_ phrase: [Float], with engine: Transcriber, _ languages: LanguageGuard) -> String {
        guard Audio.mayHoldSpeech(phrase, silenceLevel: cutter.silenceLevel), voiceDetector?.mayHoldVoice(phrase) ?? true else { return "" }
        let dictionary = PersonalDictionary(contentsOf: Settings.dictionaryURLs)
        // One word is too little to tell the language by.
        let isShort = Audio.seconds(phrase) < SpokenLanguage.short
        do {
            let text = try languages.transcribe(likely: isShort ? spoken.usual ?? languages.retry : nil) {
                try engine.hearAddresses(phrase, language: $0, vocabulary: engine.usesVocabulary ? dictionary.vocabulary : [], timings: false).text
            }
            guard !TextCleaner.isInvention(text) else { return "" }
            if !isShort { spoken.heard(text) }
            let cleaned = dictionary.apply(to: TextCleaner(removeFillers: Settings.cleanUp, spokenCommands: Settings.cleanUp, takesBack: Settings.takeBack).clean(text))
            return Snippets.apply(Snippets.load(Settings.snippetsURL), to: cleaned)
        } catch {
            Log.error("chat: \(error.localizedDescription)")
            return ""
        }
    }

    private var engineName = ""

    private func heard(_ text: String, seconds: Double, endedAt: Date, from engine: String) {
        guard !text.isEmpty else { return }
        engineName = engine
        spokeAt = endedAt
        let before = flow.state
        let effects = flow.heard(text)
        // Other people talking while Claude works are no sign of the user.
        if before == .listening || flow.state != before || !effects.isEmpty { lastSign = Date() }
        if before == .listening || before == .confirming { spokenSeconds += seconds }
        run(effects)
    }

    // MARK: Doing what the flow says

    private func run(_ effects: [ChatFlow.Effect]) {
        for effect in effects where isOn {
            switch effect {
            case let .write(text): write(text)
            case let .erase(phrase):
                if !MessageBox.erase(phrase) {
                    flow.restore(phrase)
                    caption(tr("No puedo borrarlo: hazlo tú en el cuadro", "I can't delete it: do it in the box"))
                }
            case .confirm: confirm()
            case .send: send()
            case let .read(text, whole, from): read(text, whole: whole, from: from)
            case let .say(text):
                readID += 1
                speak(text)
            case .stopReading:
                readID += 1
                isPreparing = false
                speaker.stop()
            case let .notice(notice): say(notice)
            case .end: end()
            }
        }
        sync()
    }

    private func say(_ notice: ChatFlow.Notice) {
        switch notice {
        case .nothingToErase: caption(tr("No hay nada que borrar", "Nothing to delete"))
        case .nothingToRepeat: caption(tr("Claude aún no ha respondido", "Claude hasn't answered yet"))
        case .notSent: caption(tr("No enviado", "Not sent"))
        case .answerWaiting: caption(tr("Claude ha respondido: di «repite» para oírlo", "Claude has answered: say “repeat” to hear it"), seconds: 5)
        }
    }

    private func write(_ text: String) {
        switch isAway ? .copied(.noTextField) : Paster.deliver(text.hasSuffix("\n") ? text : text + " ") {
        case .pasted, .pastedAndKept: wroteAt = Date()
        case .copied(.noTextField):
            flow.unwritten()
            caption(tr("Haz clic en el cuadro de mensaje de Claude", "Click on Claude's message box"), seconds: 4)
        case .copied(.noPermission):
            end(tr("Charla terminada: Musita ya no puede escribir en Claude", "Chat over: Musita can no longer write in Claude"))
        }
    }

    // MARK: Sending

    /// Shows what is about to be sent, and sends it unless the user says otherwise.
    private func confirm() {
        // "Mira el correo. Enviar." comes in one go: the box hasn't the phrase yet.
        if let last = flow.draft.last, Date().timeIntervalSince(wroteAt) < Self.pasteSeconds,
           let box = MessageBox.focused, !MessageBox.holds(last, in: box.text) {
            confirmID += 1
            let id = confirmID
            DispatchQueue.main.asyncAfter(deadline: .now() + 0.1) { [weak self] in
                guard let self, self.isOn, self.confirmID == id, self.flow.state == .confirming else { return }
                self.confirm()
                self.sync()
            }
            return
        }
        guard let text = message() else { return }
        shown = text
        hotkeys.isChoosing = true
        hud.caption(nil)
        hud.choose(text, hint: flow.isBySilence ? tr("Habla para seguir  ·  esc No enviar", "Speak to go on  ·  esc Don't send")
            : tr("↩ Enviar ya  ·  esc No enviar", "↩ Send now  ·  esc Don't send"), runsOutIn: Self.confirmSeconds) { [weak self] in self?.answered(.rewrite) }
        face = .confirming
        confirmID += 1
        waitToSend(confirmID, after: Self.confirmSeconds)
    }

    private func waitToSend(_ id: Int, after seconds: Double) {
        DispatchQueue.main.asyncAfter(deadline: .now() + seconds) { [weak self] in
            guard let self, self.confirmID == id, self.flow.state == .confirming else { return }
            // It may be "no, espera".
            if self.isTalking || self.inFlight > 0 { return self.waitToSend(id, after: 0.2) }
            self.run(self.flow.confirmed())
        }
    }

    /// What the message box holds, if it can be sent. Otherwise says why not, and it isn't.
    private func message() -> String? {
        let why: String
        // Nobody asked for this to be sent: only if it still is where the user was talking.
        if flow.isBySilence, !isAway, let last = flow.draft.last, !(MessageBox.focused.map { MessageBox.holds(last, in: $0.text) } ?? false) {
            leaveToUser()
            return nil
        }
        if isAway {
            why = tr("No enviado: Claude no está delante", "Not sent: Claude isn't in front")
        } else if let box = MessageBox.focused {
            if !box.isLabelled, !(flow.draft.last.map { MessageBox.holds($0, in: box.text) } ?? false) {
                why = tr("No enviado: haz clic en el cuadro de mensaje", "Not sent: click on the message box")
            } else if MessageBox.isBlank(box.text) {
                why = tr("No hay nada que enviar", "Nothing to send")
            } else {
                // What counts is what the box holds, not what was dictated: the user may have
                // changed it by hand, or gone to another pane.
                flow.forget { !MessageBox.holds($0, in: box.text) }
                return box.text.trimmingCharacters(in: .whitespacesAndNewlines)
            }
        } else {
            why = tr("No veo el cuadro de Claude: pulsa ↩ tú", "I can't see Claude's box: press ↩ yourself")
        }
        _ = flow.cancelled()
        caption(why, seconds: 4)
        return nil
    }

    private func send() {
        hotkeys.isChoosing = false
        guard let text = message() else { return }
        // Another pane, or something typed meanwhile: nothing is sent without having been shown.
        guard text == shown else { return flow.isBySilence ? leaveToUser() : confirm() }
        guard Settings.chatReading == .claude, !text.contains(SpokenReply.request) else { return pressReturn(text) }
        guard Paster.deliver("\n\n" + SpokenReply.request) == .pasted else { return pressReturn(text) }
        let id = chatID
        DispatchQueue.main.asyncAfter(deadline: .now() + 0.5) { [weak self] in
            guard let self, self.chatID == id, self.flow.state == .confirming else { return }
            if self.message() != nil { self.pressReturn(text) }
            self.sync()
        }
    }

    private func pressReturn(_ text: String) {
        let draft = flow.draft, id = chatID, sentAt = Date(), box = MessageBox.focused
        MessageBox.pressReturn()
        let message = wasSent(text, at: sentAt)
        // It may not have taken it, as with something on the screen to be answered first.
        DispatchQueue.main.asyncAfter(deadline: .now() + 1.2) { [weak self] in
            guard let self, self.chatID == id, self.flow.state == .waiting, message.file == nil,
                  let now = box.flatMap(MessageBox.text(now:)), MessageBox.holds(text, in: now) else { return }
            Log.error("chat: Return didn't send the message")
            self.lastSent = nil
            self.stopFollowing(message)
            self.flow.notSent(stillWaiting: self.isWaiting)
            draft.forEach { self.flow.restore($0) }
            self.caption(tr("Claude no lo ha enviado: pulsa ↩ tú", "Claude didn't send it: press ↩ yourself"), seconds: 5)
            self.sync()
        }
    }

    /// - Parameter guess: the message already being followed, when it was sent with Claude's button.
    @discardableResult
    private func wasSent(_ text: String, at date: Date, guess: Followed? = nil) -> Followed {
        confirmID += 1
        hotkeys.isChoosing = false
        lastSent = (text, Date())
        stopWatching()
        flow.sent(leaving: guess == nil ? [] : flow.draft.filter { !MessageBox.holds($0, in: text) })
        lastSign = Date()
        Log.write("chat: sent \(text.count) characters" + (guess == nil ? "" : " with Claude's button"))
        onSent(text, spokenSeconds, engineName)
        spokenSeconds = 0
        // Those already answered were followed for what might come after, which is for the last one.
        for old in followed where old !== guess && (old.isAnswered || old.isGuess) { stopFollowing(old) }
        return guess ?? follow(text, since: date)
    }

    private func wasJustSent(_ text: String) -> Bool {
        guard let lastSent, Date().timeIntervalSince(lastSent.date) < 5 else { return false }
        return MessageBox.holds(text, in: lastSent.text) || MessageBox.holds(lastSent.text, in: text)
    }

    // MARK: Claude's own button

    /// Looks at the box now and then, away from the main thread: a busy app takes its time.
    private func look() {
        guard !isLooking, Date().timeIntervalSince(lookedAt) > Self.lookSeconds else { return }
        isLooking = true
        lookedAt = Date()
        let id = lookID, before = watched
        lookQueue.async { [weak self] in
            let left = before.flatMap { MessageBox.text(now: $0.field) }, focused = MessageBox.focused, seenAt = Date()
            DispatchQueue.main.async {
                guard let self else { return }
                self.isLooking = false
                guard self.isOn, self.lookID == id else { return }
                if let before, let left, MessageBox.isBlank(left) {
                    self.watched = nil
                    self.emptied(before.field.text, since: before.date)
                }
                if let focused, focused.isLabelled, !MessageBox.isBlank(focused.text) { self.watched = (focused, seenAt) }
            }
        }
    }

    private func stopWatching() {
        lookID += 1
        watched = nil
    }

    /// The text is no longer in its box. Sent, a session will have it; deleted, none.
    private func emptied(_ text: String, since: Date) {
        guard !wasJustSent(text) else { return }
        follow(text, since: since, isGuess: true)
    }

    // MARK: Claude's answers

    /// Whether some message hasn't been answered.
    private var isWaiting: Bool { isWaiting(besides: nil) }

    private func isWaiting(besides one: Followed?) -> Bool {
        followed.contains { $0 !== one && !$0.isAnswered && !$0.isGuess }
    }

    @discardableResult
    private func follow(_ text: String, since: Date, isGuess: Bool = false) -> Followed {
        let message = Followed(text, since: since, isGuess: isGuess), reader = message.reader
        followed.append(message)
        var known: (file: URL?, isDelivered: Bool) = (nil, false)
        let timer = DispatchSource.makeTimerSource(queue: readerQueue)
        timer.schedule(deadline: .now() + 0.3, repeating: 0.5, leeway: .milliseconds(100))
        timer.setEventHandler { [weak self] in
            let events = reader.poll(), isLost = reader.isLost, title = reader.title
            let now = (file: reader.file, isDelivered: reader.isDelivered)
            guard !events.isEmpty || isLost || now != known else { return }
            known = now
            DispatchQueue.main.async {
                guard let self, self.isOn, self.followed.contains(where: { $0 === message }) else { return }
                if isLost { return self.lost(message) }
                self.found(message, in: now.file, isDelivered: now.isDelivered)
                events.forEach { self.arrived($0, to: message, title: title) }
            }
        }
        message.timer = timer
        timer.resume()
        return message
    }

    private func stopFollowing(_ message: Followed) {
        message.timer?.cancel()
        followed.removeAll { $0 === message }
    }

    private func found(_ message: Followed, in file: URL?, isDelivered: Bool) {
        if message.file == nil, let file {
            message.file = file
            sessions.insert(file)
            Log.write("chat: found the session")
            if message.isGuess {
                message.isGuess = false
                wasSent(message.text, at: Date(), guess: message)
                sync()
            }
        }
        // From here on Claude's answer is to this one: an earlier one in the same conversation
        // would be told the same.
        guard isDelivered, let index = followed.firstIndex(where: { $0 === message }) else { return }
        for old in followed[..<index] where old.file == message.file { stopFollowing(old) }
    }

    private func lost(_ message: Followed) {
        stopFollowing(message)
        // It was deleted, not sent.
        guard !message.isGuess else { return }
        Log.write("chat: the message isn't in any session")
        flow.notSent(stillWaiting: isWaiting)
        caption(tr("No encuentro el mensaje: no podré leerte la respuesta", "I can't find the message, so I can't read you the answer"), seconds: 6)
        sync()
    }

    private func arrived(_ event: ClaudeReplies.Event, to message: Followed, title: String?) {
        guard isOn, followed.contains(where: { $0 === message }) else { return }
        // The user is saying something: it can wait until the phrase is over.
        let isSpeaking = flow.state == .listening && (isTalking || inFlight > 0)
        if flow.state == .confirming || flow.state == .reading || isSpeaking {
            DispatchQueue.main.asyncAfter(deadline: .now() + 0.5) { [weak self] in self?.arrived(event, to: message, title: title) }
            return
        }
        lastSign = Date()
        // Phrases the user deleted don't make this the middle of a message.
        if !isAway, !flow.draft.isEmpty, let box = MessageBox.focused, box.isLabelled, Date().timeIntervalSince(wroteAt) > Self.pasteSeconds {
            flow.forget { !MessageBox.holds($0, in: box.text) }
        }
        if case .question = event {} else if case .plan = event {} else {
            message.isAnswered = true
            // Only the last one is followed further, for what Claude may say later by itself.
            if message !== followed.last(where: { !$0.isGuess }) { stopFollowing(message) }
        }
        let from = sessions.count > 1 ? title ?? Self.start(of: message.text) : nil
        run(flow.arrived(event, from: from, stillWaiting: isWaiting(besides: message)))
    }

    /// The first words of a message, to tell its conversation by.
    private static func start(of text: String) -> String {
        let words = text.split(whereSeparator: \.isWhitespace)
        return words.prefix(6).joined(separator: " ") + (words.count > 6 ? "…" : "")
    }

    private func read(_ markdown: String, whole: Bool, from: String?) {
        readID += 1
        isPreparing = true
        let id = readID, whole = whole || Settings.chatReading == .whole
        Task {
            let text = SpokenReply.heading(from) + (await ReplySummary.spoken(markdown, whole: whole))
            DispatchQueue.main.async {
                guard self.isOn, self.readID == id else { return }
                self.speak(text)
            }
        }
    }

    private func speakerChanged(_ state: Speaker.State) {
        guard isOn else { return }
        switch state {
        case .preparing, .speaking:
            break
        case .idle, .failed:
            // One text gave way to another.
            guard flow.state == .reading, !isPreparing, !speaker.isBusy else { break }
            if case let .failed(why) = state {
                speaker.dismiss()
                caption(why, seconds: 5)
            }
            lastSign = Date()
            return run(flow.readingEnded())
        }
        sync()
    }

    // MARK: The microphone and the pill

    /// Opens or closes the microphone and shows on the pill what is going on.
    private func sync() {
        guard isOn else { return }
        if flow.state == .reading || isAway { closeMicrophone() } else { openMicrophone() }
        guard isOn else { return }  // the microphone couldn't be opened
        let next: Face
        switch flow.state {
        case .reading: next = speaker.isBusy ? .reading : .preparing
        case _ where isAway: next = .away
        case .listening: next = .listening
        case .confirming: next = .confirming
        case .waiting: next = flow.expectsReply ? .working : .idle
        case .paused: next = .paused
        }
        if next != .confirming { hotkeys.isChoosing = false }
        guard next != face else { return }
        face = next
        switch next {
        case .listening:
            turnSince = Date()
            hud.showRecording(handsFree: true)
        case .confirming: break  // shown with the message, by `confirm`
        case .working: hud.wait(tr("Claude está trabajando · «escribe» para añadir algo", "Claude is working · “start writing” to add something"))
        case .idle: hud.status(tr("Di «escribe» para seguir", "Say “start writing” to go on"))
        case .preparing: hud.wait(tr("Claude ha respondido", "Claude has answered"))
        case .reading: hud.status(tr("Leyendo · clic para callar", "Reading · click to hush"))
        case .paused: hud.status(tr("Charla en pausa · di «sigue»", "Chat paused · say “resume”"))
        case .away: hud.status(flow.expectsReply ? tr("Charla · esperando a Claude", "Chat · waiting for Claude") : tr("Charla en pausa · clic para volver a Claude", "Chat paused · click to go back to Claude"))
        }
    }

    /// Says something over the pill for a moment.
    private func caption(_ text: String, seconds: Double = 2.5) {
        captionID += 1
        let id = captionID
        hud.caption(text)
        DispatchQueue.main.asyncAfter(deadline: .now() + seconds) { [weak self] in
            guard let self, self.captionID == id, self.isOn else { return }
            self.hud.caption(nil)
        }
    }
}
