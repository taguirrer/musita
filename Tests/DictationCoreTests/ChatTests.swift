import Foundation
import Testing
@testable import DictationCore

@Suite struct ChatCommandTests {
    private func command(_ text: String) -> ChatCommand? { ChatCommand.parse(text).command }

    @Test func ordersAreHeardHoweverTheEngineWritesThem() {
        #expect(command("Enviar.") == .send)
        #expect(command("¡Envíalo!") == .send)
        #expect(command("envialo") == .send)
        #expect(command("Enter") == .send)
        #expect(command("Borra eso.") == .erase)
        #expect(command("Léemela entera.") == .whole)
        #expect(command("Termina la charla") == .end)
        #expect(command("Don’t send.") == .cancel)
        #expect(ChatCommand.parse("Enviar.").text == nil)
    }

    @Test func anOrderInsideASentenceIsJustText() {
        for text in ["Tengo que enviar el informe.", "Enviar el informe a Marta", "Pausa el despliegue.", "Sigue con el plan.", "¿Lo puedes enviar?"] {
            #expect(ChatCommand.parse(text).command == nil)
            #expect(ChatCommand.parse(text).text == text)
        }
    }

    @Test func enviarAsTheLastSentenceSendsTheRest() {
        let (text, command) = ChatCommand.parse("Arregla el test y súbelo. Enviar.")
        #expect(text == "Arregla el test y súbelo.")
        #expect(command == .send)
        // The rest have to be said on their own: they would throw away or hide what was said.
        #expect(ChatCommand.parse("Arregla el test. Borra eso.").command == nil)
        #expect(ChatCommand.parse("Quiero enviar").command == nil)
    }

    @Test func nothingIsNothing() {
        #expect(ChatCommand.parse("  ").text == nil)
        #expect(ChatCommand.parse("  ").command == nil)
    }

    @Test func noPhraseMeansTwoThings() {
        #expect(ChatCommand.allCases.allSatisfy { $0 == command(example[$0]!) })
    }

    private let example: [ChatCommand: String] = [
        .send: "envía", .erase: "bórralo", .pause: "pausa", .resume: "escribe", .again: "repite", .whole: "léela entera", .cancel: "cancela", .end: "fin de la charla",
    ]
}

@Suite struct ChatFlowTests {
    private func reply(_ text: String) -> ClaudeReplies.Event { .reply(text) }

    @Test func theMusicIsLowWhileSomeoneTalks() {
        var flow = ChatFlow()
        #expect(flow.wantsLowVolume(quietFor: 0))
        // A pause between two phrases doesn't bring it back, a long one does.
        #expect(flow.wantsLowVolume(quietFor: 5))
        #expect(!flow.wantsLowVolume(quietFor: 60))
        _ = flow.heard("Arregla el test. Enviar.")
        #expect(flow.wantsLowVolume(quietFor: 60))
        _ = flow.confirmed()
        flow.sent()
        #expect(!flow.wantsLowVolume(quietFor: 0))
        _ = flow.arrived(reply("Hecho."))
        #expect(flow.state == .reading)
        #expect(flow.wantsLowVolume(quietFor: 60))
        flow.readingEnded()
        _ = flow.heard("Pausa.")
        #expect(flow.state == .paused)
        #expect(!flow.wantsLowVolume(quietFor: 0))
    }

    @Test func theMusicStaysLowUntilBeingQuietSendsTheMessage() {
        // The longest there is to choose, after a phrase left hanging.
        #expect(ChatSilence.seconds(after: "Y luego,", usual: 4) < ChatFlow.longestPause)
    }

    @Test func aWholeExchange() {
        var flow = ChatFlow()
        #expect(flow.heard("Arregla el test.") == [.write("Arregla el test.")])
        #expect(flow.heard("Y súbelo.") == [.write("Y súbelo.")])
        #expect(flow.heard("Enviar.") == [.confirm])
        #expect(flow.state == .confirming)
        #expect(flow.confirmed() == [.send])
        flow.sent()
        #expect(flow.state == .waiting)
        #expect(flow.draft.isEmpty)
        #expect(flow.heard("Esto lo dice la tele.") == [])
        #expect(flow.arrived(reply("Hecho.")) == [.read("Hecho.", whole: false)])
        #expect(flow.state == .reading)
        flow.readingEnded()
        #expect(flow.state == .listening)
    }

    @Test func eraseTakesBackTheLastPhrase() {
        var flow = ChatFlow()
        _ = flow.heard("Uno.")
        _ = flow.heard("Dos.")
        #expect(flow.heard("Borra eso.") == [.erase("Dos.")])
        #expect(flow.draft == ["Uno."])
        flow.restore("Dos.")
        #expect(flow.draft == ["Uno.", "Dos."])
        var empty = ChatFlow()
        #expect(empty.heard("Borra eso.") == [.notice(.nothingToErase)])
    }

    @Test func goingOnTalkingCallsTheSendingOff() {
        var flow = ChatFlow()
        _ = flow.heard("Uno.")
        _ = flow.heard("Enviar.")
        #expect(flow.heard("Y otra cosa.") == [.notice(.notSent), .write("Y otra cosa.")])
        #expect(flow.state == .listening)
        #expect(flow.confirmed() == [])

        _ = flow.heard("Enviar.")
        #expect(flow.heard("Cancela.") == [.notice(.notSent)])
        #expect(flow.draft == ["Uno.", "Y otra cosa."])
    }

    @Test func anAnswerDoesNotInterruptAMessageHalfSaid() {
        var flow = ChatFlow()
        flow.sent()
        _ = flow.heard("Escribe.")
        _ = flow.heard("Además, mira el otro.")
        #expect(flow.arrived(reply("Hecho.")) == [.notice(.answerWaiting)])
        #expect(flow.state == .listening)
        #expect(flow.heard("Repite.") == [.read("Hecho.", whole: false)])
        flow.readingEnded()
        #expect(flow.state == .listening)
        #expect(flow.draft == ["Además, mira el otro."])
    }

    @Test func pausedItWritesNothingAndKeepsTheAnswer() {
        var flow = ChatFlow()
        flow.sent()
        #expect(flow.heard("Pausa.") == [])
        #expect(flow.state == .paused)
        #expect(flow.heard("Hola, ¿qué tal?") == [])
        #expect(flow.arrived(reply("Hecho.")) == [])
        #expect(flow.heard("Sigue.") == [.read("Hecho.", whole: false)])
    }

    @Test func canWaitForTheWordAfterAnAnswer() {
        var flow = ChatFlow(waitsForWord: true)
        flow.sent()
        _ = flow.arrived(reply("Hecho."))
        flow.readingEnded()
        #expect(flow.state == .waiting)
        #expect(flow.heard("Hola.") == [])
        #expect(flow.heard("Escribe.") == [])
        #expect(flow.heard("Hola.") == [.write("Hola.")])
    }

    @Test func questionsAreReadButAnsweredOnTheScreen() {
        var flow = ChatFlow()
        flow.sent()
        guard case let .say(text)? = flow.arrived(.question("¿A o B?")).first else { return #expect(Bool(false)) }
        #expect(text.hasPrefix("¿A o B?"))
        flow.readingEnded()
        #expect(flow.state == .waiting)
        #expect(flow.heard("La primera.") == [])
        #expect(flow.arrived(reply("Hecho.")) == [.read("Hecho.", whole: false)])
    }

    @Test func theKeyStopsWhateverIsGoingOn() {
        var flow = ChatFlow()
        #expect(flow.pressed() == [])
        #expect(flow.state == .paused)
        _ = flow.pressed()
        #expect(flow.state == .listening)
        _ = flow.heard("Uno.")
        _ = flow.heard("Enviar.")
        #expect(flow.pressed() == [.notice(.notSent)])
        flow.sent()
        _ = flow.arrived(reply("Hecho."))
        #expect(flow.pressed() == [.stopReading])
        #expect(flow.state == .listening)
    }

    @Test func whatIsWrittenInAnotherPaneIsNotPartOfTheMessage() {
        var flow = ChatFlow()
        _ = flow.heard("Para el correo.")
        _ = flow.heard("Para el código.")
        flow.forget { $0 == "Para el correo." }
        #expect(flow.draft == ["Para el código."])
        // Sent with Claude's own button, and noticed once the next phrase was being said.
        flow.sent(leaving: ["Y esto después."])
        #expect(flow.state == .listening)
        #expect(flow.expectsReply)
        #expect(flow.draft == ["Y esto después."])
    }

    @Test func severalConversationsAreAnsweredInTurn() {
        var flow = ChatFlow()
        flow.sent()
        _ = flow.heard("Escribe.")
        flow.sent()
        #expect(flow.arrived(reply("Uno."), from: "Correo", stillWaiting: true) == [.read("Uno.", whole: false, from: "Correo")])
        #expect(flow.expectsReply)
        // The user can answer it at once, though the other is still to come.
        flow.readingEnded()
        #expect(flow.state == .listening)
        #expect(flow.arrived(reply("Dos."), from: "Código") == [.read("Dos.", whole: false, from: "Código")])
        flow.readingEnded()
        #expect(!flow.expectsReply)
        #expect(flow.heard("Repite.") == [.read("Dos.", whole: false, from: "Código")])
    }

    @Test func answersThatCameWhilePausedAreAllRead() {
        var flow = ChatFlow()
        flow.sent()
        _ = flow.heard("Pausa.")
        _ = flow.arrived(reply("Uno."), stillWaiting: true)
        _ = flow.arrived(reply("Dos."))
        #expect(flow.heard("Sigue.") == [.read("Uno.", whole: false)])
        #expect(flow.pressed() == [.stopReading, .read("Dos.", whole: false)])
        #expect(flow.readingEnded() == [])
        #expect(flow.state == .listening)
    }

    @Test func aMessageLostDoesNotForgetTheOther() {
        var flow = ChatFlow()
        flow.sent()
        flow.notSent(stillWaiting: true)
        #expect(flow.expectsReply)
        #expect(flow.state == .listening)
    }

    @Test func aMessageThatIsNowhereLetsTheUserTalkAgain() {
        var flow = ChatFlow()
        flow.sent()
        flow.notSent()
        #expect(flow.state == .listening)
        #expect(!flow.expectsReply)
        flow.sent()
        #expect(flow.arrived(.interrupted) == [])
        #expect(flow.state == .listening)
    }
}

@Suite struct ChatSilenceTests {
    private func quiet() -> ChatFlow { ChatFlow(silence: 2.5) }

    @Test func aPhraseLeftHangingGetsMoreTime() {
        for phrase in ["Arregla el test y.", "Arregla el test, pero", "Mira el correo de", "Lo que pasa es que...", "Primero,", "Fix it and"] {
            #expect(ChatSilence.seconds(after: phrase, usual: 2.5) == 5, "\(phrase)")
        }
        for phrase in ["Arregla el test.", "Creo que sí.", "¿Por qué?", "¿Para que?", "Turn it on.", "Versión 2", ""] {
            #expect(ChatSilence.seconds(after: phrase, usual: 2.5) == 2.5, "\(phrase)")
        }
    }

    @Test func onlyTheWordSendsUnlessAsked() {
        var flow = ChatFlow()
        _ = flow.heard("Arregla el test.")
        #expect(flow.silenceToSend == nil)
        #expect(flow.wentQuiet() == [])
        #expect(flow.state == .listening)
    }

    @Test func beingQuietSends() {
        var flow = quiet()
        #expect(flow.silenceToSend == nil)  // nothing said yet
        _ = flow.heard("Arregla el test.")
        #expect(flow.silenceToSend == 2.5)
        #expect(flow.wentQuiet() == [.confirm])
        #expect(flow.isBySilence)
        #expect(flow.confirmed() == [.send])
        flow.sent()
        #expect(flow.silenceToSend == nil)
        _ = flow.arrived(.reply("Hecho."))
        flow.readingEnded()
        #expect(flow.state == .listening)
        #expect(flow.silenceToSend == nil)
        _ = flow.heard("Súbelo.")
        #expect(flow.silenceToSend == 2.5)
    }

    @Test func goingOnTalkingSaysNothingAndWaitsAgain() {
        var flow = quiet()
        _ = flow.heard("Uno.")
        _ = flow.wentQuiet()
        #expect(flow.heard("Y dos.") == [.write("Y dos.")])
        #expect(flow.state == .listening)
        #expect(flow.silenceToSend == 2.5)
        _ = flow.wentQuiet()
        #expect(flow.heard("Enviar.") == [.send])
    }

    @Test func aNoHoldsUntilTheNextPhrase() {
        var flow = quiet()
        _ = flow.heard("Uno.")
        _ = flow.wentQuiet()
        #expect(flow.heard("Espera.") == [.notice(.notSent)])
        #expect(flow.silenceToSend == nil)
        _ = flow.heard("Y dos.")
        #expect(flow.silenceToSend != nil)
        _ = flow.wentQuiet()
        #expect(flow.cancelled() == [.notice(.notSent)])  // esc
        #expect(flow.silenceToSend == nil)
        #expect(flow.heard("Enviar.") == [.confirm])
        #expect(!flow.isBySilence)
    }

    @Test func anythingButAPhraseHoldsItBack() {
        let ways: [(inout ChatFlow) -> Void] = [
            { _ = $0.heard("Borra eso.") },
            { _ = $0.heard("Pausa."); _ = $0.heard("Sigue.") },
            { _ = $0.pressed(); _ = $0.pressed() },
            { $0.holdBack() },
            { $0.unwritten() },
            { $0.sent(); $0.notSent(); $0.restore("Uno.") },
        ]
        for (index, way) in ways.enumerated() {
            var flow = quiet()
            _ = flow.heard("Uno.")
            _ = flow.heard("Dos.")
            way(&flow)
            #expect(flow.state == .listening, "\(index)")
            #expect(!flow.draft.isEmpty, "\(index)")
            #expect(flow.silenceToSend == nil, "\(index)")
        }
    }

    @Test func aPhraseForAnotherPaneIsSentToo() {
        var flow = quiet()
        _ = flow.heard("Uno.")
        _ = flow.heard("Para el otro.")
        flow.sent(leaving: ["Para el otro."])
        #expect(flow.silenceToSend == 2.5)
    }
}

@Suite struct PhraseCutterTests {
    private let cutter = PhraseCutter()
    private func silence(_ seconds: Double) -> [Float] { (0..<Int(seconds * 16_000)).map { $0 % 2 == 0 ? 0.0005 : -0.0005 } }
    private func voice(_ seconds: Double) -> [Float] { (0..<Int(seconds * 16_000)).map { 0.1 * sin(Float($0) * 0.08) } }

    @Test func aPauseEndsAPhrase() {
        #expect(cutter.cut(silence(1) + voice(1) + silence(0.5)) == .wait(talking: true))
        guard case let .phrase(range) = cutter.cut(silence(1) + voice(1) + silence(1)) else { return #expect(Bool(false)) }
        #expect(range.lowerBound > 10_000 && range.lowerBound < 16_000)
        #expect(range.upperBound > 32_000 && range.upperBound < 40_000)
    }

    @Test func aShortWordIsAPhraseAndAClickIsNot() {
        guard case .phrase = cutter.cut(silence(1) + voice(0.3) + silence(1)) else { return #expect(Bool(false)) }
        #expect(cutter.cut(silence(1) + voice(0.015) + silence(1)) == .wait(talking: false))
    }

    @Test func silenceIsLetGoOf() {
        #expect(cutter.cut(silence(0.1)) == .wait(talking: false))
        #expect(cutter.cut(silence(2)) == .wait(talking: false))
        guard case let .drop(count) = cutter.cut(silence(6)) else { return #expect(Bool(false)) }
        #expect(count == 4 * 16_000)
    }

    @Test func talkingWithoutAPauseIsCutAnyway() {
        #expect(cutter.cut(silence(1) + voice(20)) == .wait(talking: true))
        guard case let .phrase(range) = cutter.cut(silence(1) + voice(28.5)) else { return #expect(Bool(false)) }
        #expect(Double(range.count) / 16_000 > 22)
    }
}

@Suite struct SpokenReplyTests {
    @Test func markdownIsTakenOut() {
        let text = SpokenReply.plain("""
        ## Resumen

        **Listo.** He cambiado `Paster.swift` en [el PR](https://github.com/a/b/pull/1).

        ```swift
        let x = 1
        ```

        | A | B |
        |---|---|
        | 1 | 2 |

        - Los tests pasan
        - Mira https://example.com/algo
        ---
        ¿Lo *subo*? ✅
        """)
        #expect(text == """
        Resumen.
        Listo. He cambiado Paster.swift en el PR.
        Los tests pasan.
        Mira \(tr("un enlace", "a link")).
        ¿Lo subo?
        """)
    }

    @Test func plainWordsAreLeftAlone() {
        for text in ["Son 3 * 4 = 12 casos y/o más.", "El 24/12 a las 10:30, 5 < 6.", "Usa snake_case, no lo otro."] {
            #expect(SpokenReply.plain(text) == text)
        }
        #expect(SpokenReply.plain("Está en Sources/Musita/Views/HUD.swift ahora.") == "Está en HUD.swift ahora.")
    }

    @Test func theGistIsTheAnswersOwnSentences() {
        let gist = SpokenReply.Gist("""
        ## Resumen
        He encontrado el fallo: los avisos llegaban dos veces. Ya está arreglado en la rama.

        - El primer detalle no importa.
        - Falta probarlo en producción.

        > Hola, Marta: esto es un borrador.

        ¿Lo subo ya?
        """)
        #expect(gist.lead == 2)
        #expect(gist.choices == "3. El primer detalle no importa.\n4. Falta probarlo en producción.\n5. ¿Lo subo ya?")
        let start = "He encontrado el fallo: los avisos llegaban dos veces. Ya está arreglado en la rama."
        #expect(gist.spoken(picking: "4") == start + " Falta probarlo en producción. ¿Lo subo ya?")
        #expect(gist.spoken(picking: "5, 4.") == start + " Falta probarlo en producción. ¿Lo subo ya?")
        // Whatever the model says, nothing is read that isn't there.
        #expect(gist.spoken(picking: "Ninguna; 1, 99") == start + " ¿Lo subo ya?")
        #expect(gist.spoken(picking: nil) == start + " ¿Lo subo ya?")
    }

    @Test func aShortStartTakesMoreSentences() {
        let gist = SpokenReply.Gist("Sí. Hecho. He cambiado el botón y pasan todos los tests del panel. Otra cosa.")
        #expect(gist.lead == 3)
        #expect(SpokenReply.Gist("Hecho.").choices == nil)
        #expect(SpokenReply.Gist("Hecho.").spoken(picking: nil) == "Hecho.")
        #expect(SpokenReply.Gist("```\ncódigo\n```").spoken(picking: nil) == "")
    }

    @Test func aLongAnswerIsPickedFromItsEnd() {
        let gist = SpokenReply.Gist((1...900).map { "Esta es la frase número \($0) de la respuesta." }.joined(separator: "\n"))
        #expect(gist.choices!.count < 14_100)
        #expect(gist.choices!.hasSuffix("900. Esta es la frase número 900 de la respuesta."))
    }

    @Test func claudesOwnSummaryIsFound() {
        let written = SpokenReply.written(in: "Mucho detalle.\n\n**🔊** He arreglado `el fallo`. ¿Lo subo?")
        #expect(written?.summary == "He arreglado el fallo. ¿Lo subo?")
        #expect(written?.rest == "Mucho detalle.")
        #expect(SpokenReply.written(in: "Sin resumen.") == nil)
        #expect(SpokenReply.request.contains("🔊"))
    }
}

@Suite struct ClaudeRepliesTests {
    private let sentAt = Date(timeIntervalSince1970: 1_800_000_000)

    private func line(_ entry: [String: Any], after seconds: Double = 1) -> String {
        var entry = entry
        entry["timestamp"] = sentAt.addingTimeInterval(seconds).ISO8601Format(Date.ISO8601FormatStyle(includingFractionalSeconds: true))
        return String(decoding: try! JSONSerialization.data(withJSONObject: entry), as: UTF8.self)
    }

    private func user(_ text: String, after seconds: Double = 1, origin: String = "human") -> String {
        line(["type": "user", "origin": ["kind": origin], "message": ["role": "user", "content": text]], after: seconds)
    }

    private func assistant(_ id: String, _ blocks: [[String: Any]], stop: String) -> String {
        line(["type": "assistant", "message": ["id": id, "content": blocks, "stop_reason": stop]], after: 2)
    }

    private func said(_ text: String) -> [String: Any] { ["type": "text", "text": text] }

    @Test func twoSessionsWithAlmostTheSameMessage() throws {
        let folder = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        defer { try? FileManager.default.removeItem(at: folder) }
        // One word apart, the same words later on, and the one that was sent.
        for (name, text, delay, answer) in [("a", "Súbela a main", 0.1, "Otra"), ("b", "Súbelo a main", 9, "Más tarde"), ("c", "Súbelo a main", 0.2, "Subido")] {
            let project = folder.appendingPathComponent(name)
            try FileManager.default.createDirectory(at: project, withIntermediateDirectories: true)
            let lines = [line(["type": "custom-title", "customTitle": "Sesión \(name)"]), user(text, after: delay), assistant(name, [said(answer)], stop: "end_turn")].joined(separator: "\n") + "\n"
            let file = project.appendingPathComponent("\(name).jsonl")
            try lines.write(to: file, atomically: true, encoding: .utf8)
            try FileManager.default.setAttributes([.modificationDate: sentAt.addingTimeInterval(10)], ofItemAtPath: file.path)
        }
        let reader = ClaudeSessionReader(sent: "Súbelo a main", since: sentAt, folder: folder)
        let events = (0..<3).flatMap { _ in reader.poll(now: sentAt.addingTimeInterval(10)) }
        #expect(events == [.reply("Subido")])
        #expect(reader.title == "Sesión c")
        #expect(reader.file?.lastPathComponent == "c.jsonl")
        #expect(reader.isDelivered)
        #expect(SpokenReply.heading(reader.title).contains("«Sesión c»") || SpokenReply.heading(reader.title).contains("“Sesión c”"))
        #expect(SpokenReply.heading(nil).isEmpty)
    }

    @Test func findsTheAnswerToTheMessage() {
        var replies = ClaudeReplies(sent: "Arregla el test. Y súbelo.", since: sentAt)
        var events: [ClaudeReplies.Event] = []
        for text in [line(["type": "queue-operation", "operation": "enqueue", "content": "Arregla el test. Y súbelo."]),
                     user("Arregla el test. Y súbelo."),
                     assistant("1", [said("Voy a mirarlo.")], stop: "tool_use"),
                     assistant("1", [["type": "tool_use", "name": "Bash", "input": [:]]], stop: "tool_use"),
                     line(["type": "user", "message": ["content": [["type": "tool_result", "content": "Arregla el test. Y súbelo."]]]])] {
            events += replies.read(text[...]).map { [$0] } ?? []
        }
        #expect(replies.isDelivered)
        #expect(events.isEmpty)
        #expect(replies.settle() == nil)
        _ = replies.read(assistant("2", [["type": "thinking", "thinking": "…"]], stop: "end_turn")[...])
        #expect(replies.settle() == nil)
        _ = replies.read(assistant("2", [said("Hecho.")], stop: "end_turn")[...])
        #expect(replies.settle() == .reply("Hecho."))
        #expect(replies.settle() == nil)
        // A later turn, such as when something left running ends.
        _ = replies.read(assistant("3", [said("Y ya está subido.")], stop: "end_turn")[...])
        #expect(replies.settle() == .reply("Y ya está subido."))
    }

    @Test func theAnswerToAnEarlierMessageIsNotTakenForIt() {
        var replies = ClaudeReplies(sent: "Y mira también el otro", since: sentAt)
        _ = replies.read(line(["type": "queue-operation", "operation": "enqueue", "content": "Y mira también el otro"])[...])
        #expect(replies.isFound && !replies.isDelivered)
        _ = replies.read(assistant("1", [said("Lo primero está.")], stop: "end_turn")[...])
        #expect(replies.settle() == nil)
        _ = replies.read(line(["type": "attachment", "attachment": ["type": "queued_command", "prompt": "Y mira también el otro"]])[...])
        _ = replies.read(assistant("2", [said("Los dos están.")], stop: "end_turn")[...])
        #expect(replies.settle() == .reply("Los dos están."))
    }

    @Test func otherMessagesAreNotOurs() {
        for text in [user("Arregla el test", after: -60), user("Haz otra cosa distinta"), user("Arregla el test", origin: "peer"),
                     line(["type": "user", "isMeta": true, "message": ["content": "Arregla el test"]]), "no es JSON", ""] {
            var replies = ClaudeReplies(sent: "Arregla el test", since: sentAt)
            _ = replies.read(text[...])
            #expect(!replies.isFound)
        }
    }

    @Test func aMessageWrappedOrTouchedUpIsStillOurs() {
        for text in ["<pasted_content id=\"1\">\nArregla el test de pagos\n</pasted_content>", "Arregla el test de cobros"] {
            var replies = ClaudeReplies(sent: "Arregla el test de pagos", since: sentAt)
            _ = replies.read(user(text)[...])
            #expect(replies.isDelivered)
        }
    }

    @Test func tellsWhenClaudeWaitsForTheUser() {
        var replies = ClaudeReplies(sent: "Hola", since: sentAt)
        _ = replies.read(user("Hola")[...])
        let question: [String: Any] = ["type": "tool_use", "name": "AskUserQuestion",
                                       "input": ["questions": [["question": "¿Cuál?", "options": [["label": "Una"], ["label": "Otra"]]]]]]
        #expect(replies.read(assistant("1", [question], stop: "tool_use")[...]) == .question("¿Cuál?\n1. Una.\n2. Otra."))
        #expect(replies.read(assistant("2", [["type": "tool_use", "name": "ExitPlanMode", "input": [:]]], stop: "tool_use")[...]) == .plan)
        #expect(replies.read(user("[Request interrupted by user]")[...]) == .interrupted)
    }

    @Test func followsTheRightFileAsItGrows() throws {
        let folder = FileManager.default.temporaryDirectory.appendingPathComponent("chat-\(UUID().uuidString)")
        defer { try? FileManager.default.removeItem(at: folder) }
        try FileManager.default.createDirectory(at: folder.appendingPathComponent("a"), withIntermediateDirectories: true)
        try FileManager.default.createDirectory(at: folder.appendingPathComponent("b"), withIntermediateDirectories: true)
        let now = Date()
        func entry(_ value: [String: Any]) -> String {
            var value = value
            value["timestamp"] = now.ISO8601Format(Date.ISO8601FormatStyle(includingFractionalSeconds: true))
            return String(decoding: try! JSONSerialization.data(withJSONObject: value), as: UTF8.self) + "\n"
        }
        let ours = folder.appendingPathComponent("a/1.jsonl"), other = folder.appendingPathComponent("b/2.jsonl")
        try entry(["type": "user", "message": ["content": "Otra cosa"]]).write(to: other, atomically: false, encoding: .utf8)
        let reader = ClaudeSessionReader(sent: "Arregla el test", since: now, folder: folder)
        #expect(reader.poll().isEmpty)
        #expect(!reader.isFound)

        try entry(["type": "user", "message": ["content": "Arregla el test"]]).write(to: ours, atomically: false, encoding: .utf8)
        #expect(reader.poll().isEmpty)
        #expect(reader.isFound)

        // An answer written in two goes, cut in the middle of a line.
        let answer = entry(["type": "assistant", "message": ["id": "1", "content": [["type": "text", "text": "Hecho, señor."]], "stop_reason": "end_turn"]])
        let handle = try FileHandle(forWritingTo: ours)
        try handle.seekToEnd()
        let bytes = Data(answer.utf8)
        try handle.write(contentsOf: bytes.prefix(40))
        #expect(reader.poll().isEmpty)
        try handle.write(contentsOf: bytes.dropFirst(40))
        #expect(reader.poll().isEmpty)
        #expect(reader.poll().isEmpty)
        #expect(reader.poll() == [.reply("Hecho, señor.")])
        #expect(reader.poll().isEmpty)
    }

    @Test func givesUpOnAMessageThatIsNowhere() {
        let folder = FileManager.default.temporaryDirectory.appendingPathComponent("chat-none")
        let reader = ClaudeSessionReader(sent: "Hola", since: sentAt, folder: folder)
        #expect(reader.poll(now: sentAt.addingTimeInterval(5)).isEmpty)
        #expect(!reader.isLost)
        _ = reader.poll(now: sentAt.addingTimeInterval(30))
        #expect(reader.isLost)
    }
}
