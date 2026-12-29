import DictationCore

/// Every release that has something to tell, newest first. A new one goes at the top with an
/// id that never changes: whoever updates sees it once, when the app opens. Each feature is a
/// symbol, a few words and one sentence; where it can, the user tries it from there.
enum NewsCatalog {
    static var all: [NewsRelease] {
        let key = Settings.hotkey.keyCap
        let learnsVoice = NewsRelease(id: "2026-12-learn-voice", title: tr("Aprende cómo hablas", "It learns how you speak"), steps: [
            NewsStep(symbol: "moon.zzz",
                     title: tr("Aprender mi voz", "Learn my voice"),
                     body: tr("Mientras no usas el Mac, Musita entrena Cohere o Whisper con tus dictados. Usa el modelo nuevo solo si se equivoca menos contigo, y borra el audio del que aprendió. Actívalo en Ajustes.",
                              "While you aren't using the Mac, Musita trains Cohere or Whisper on your dictations. It uses the new model only if it makes fewer mistakes with you, and deletes the audio it learned from. Turn it on in Settings."),
                     action: .openLearningSettings),
        ])
        let practice = NewsRelease(id: "2026-12-practice", title: tr("Enséñale tus palabras", "Teach it your words"), steps: [
            NewsStep(symbol: "text.bubble",
                     title: tr("Practicar", "Practise"),
                     body: tr("En Diccionario, pulsa Practicar junto a una palabra que corriges a menudo y lee cinco frases. Cuando el modelo la acierte, verás «aprendida». Necesita «Aprender mi voz», en Ajustes.",
                              "In Dictionary, press Practise next to a word you keep fixing and read five sentences. Once the model gets it right, it says “learned”. It needs “Learn my voice”, in Settings."),
                     action: .openLearningSettings),
        ])
        let withWhisper = NewsRelease(id: "2026-12-learn-whisper", title: tr("Whisper también aprende", "Whisper learns too"), steps: [
            NewsStep(symbol: "moon.zzz",
                     title: tr("Aprender mi voz, con Whisper", "Learn my voice, with Whisper"),
                     body: tr("Mientras no usas el Mac, Musita entrena Whisper turbo con tus dictados, también en catalán. Usa el modelo nuevo solo si acierta más contigo. Actívalo en Ajustes.",
                              "While you aren't using the Mac, Musita trains Whisper turbo on your dictations, Catalan ones too. It uses the new model only if it gets you right more often. Turn it on in Settings."),
                     action: .openLearningSettings),
        ])
        // Whoever dictates with another engine has nothing to do with it.
        let learning = Settings.teachable == .whisper ? [withWhisper, practice, learnsVoice] : [practice, learnsVoice]
        return (NightTraining.isPossible ? learning : []) + [
            NewsRelease(id: "2026-12-corrections", title: tr("Corrígete al hablar", "Correct yourself aloud"), steps: [
                NewsStep(symbol: "arrow.uturn.backward",
                         title: tr("Se queda lo último", "The last one stays"),
                         body: tr("Di «quedamos el martes, no, el jueves» y se escribe «quedamos el jueves». Haz una pequeña pausa al corregirte. Se quita en Ajustes.",
                                  "Say “let's meet on Tuesday, no, on Thursday” and it writes “let's meet on Thursday”. Pause briefly as you correct yourself. Settings turns it off."),
                         action: nil),
            ]),
            NewsRelease(id: "2026-12-speakers", title: tr("Quién dice qué", "Who says what"), steps: [
                NewsStep(symbol: "person.line.dotted.person",
                         title: tr("Distingue a las personas", "Tells people apart"),
                         body: tr("La transcripción de una reunión pone «Persona 1», «Persona 2»…, en una llamada o en una sala. Todo en tu Mac. Actívalo en Ajustes: descarga un modelo de 109 MB.",
                                  "A meeting's transcript says “Person 1”, “Person 2”…, in a call or in a room. All on your Mac. Turn it on in Settings: it downloads a 109 MB model."),
                         action: .openVoiceSettings),
            ]),
            NewsRelease(id: "2026-12-chat", title: tr("Habla con Claude", "Talk to Claude"), steps: [
                NewsStep(symbol: "bubble.left.and.bubble.right",
                         title: tr("Modo charla", "Chat mode"),
                         body: tr("En el panel, pulsa Charla y habla: cada frase se escribe en tu sesión de Claude Code. Di «enviar» y Musita te lee lo esencial de la respuesta.",
                                  "In the panel, press Chat and speak: each phrase is written in your Claude Code session. Say “send” and Musita reads you the gist of the answer."),
                         action: .openPanel),
            ]),
            NewsRelease(id: "2026-12-check-names", title: tr("Tus nombres, bien escritos", "Your names, spelt right"), steps: [
                NewsStep(symbol: "person.wave.2",
                         title: tr("Revisar nombres", "Check names"),
                         body: tr("Si Cohere escribe algo parecido a uno de tus nombres, Whisper vuelve a oírlo y lo corrige solo si lo oye ahí. Actívalo en Ajustes.",
                                  "If Cohere writes something like one of your names, Whisper hears it again and fixes it only if it hears it there. Turn it on in Settings."),
                         action: .openLearningSettings),
            ]),
            NewsRelease(id: "2026-12-call-audio", title: tr("Las reuniones oyen a los demás", "Meetings hear the others"), steps: [
                NewsStep(symbol: "person.2.wave.2",
                         title: tr("También el audio de la llamada", "The call's audio too"),
                         body: tr("Graba una reunión durante una llamada de Teams, Meet o Zoom y la transcripción dirá qué dices tú y qué dicen los demás, aunque lleves cascos. macOS pedirá permiso la primera vez.",
                                  "Record a meeting during a Teams, Meet or Zoom call and the transcript will tell what you say from what the others say, even with headphones. macOS asks for permission the first time."),
                         action: .openVoiceSettings),
                NewsStep(symbol: "phone.badge.waveform",
                         title: tr("Empieza y acaba con la llamada", "Starts and ends with the call"),
                         body: tr("Al entrar en una llamada, un aviso arriba dice que va a transcribirla: en 10 segundos empieza, si no lo cancelas. Al colgar, deja de grabar sola.",
                                  "When you join a call, a notice at the top says it will be transcribed: it starts in 10 seconds unless you cancel. When you hang up, it stops recording by itself."),
                         action: .openVoiceSettings),
            ]),
            NewsRelease(id: "2026-12-assistants", title: tr("Musita desde tu IA", "Musita from your AI"), steps: [
                NewsStep(symbol: "sparkles",
                         title: tr("Pídeselo a ChatGPT o Claude", "Ask ChatGPT or Claude"),
                         body: tr("«Transcribe con Musita el audio de Descargas y resúmelo». También leen tus reuniones. Se activa en Ajustes → Privacidad.",
                                  "“Transcribe the audio in Downloads with Musita and sum it up.” They read your meetings too. Turn it on in Settings → Privacy."),
                         action: .openPrivacySettings),
            ]),
            NewsRelease(id: "2026-12-lower-volume", title: tr("Baja la música para oírte", "Turns the music down to hear you"), steps: [
                NewsStep(symbol: "speaker.wave.1",
                         title: tr("El volumen baja al dictar", "The volume drops while you dictate"),
                         body: tr("Ya no se pausa nada: suene lo que suene, baja un poco mientras hablas y vuelve a subir al acabar. Se activa en Ajustes.",
                                  "Nothing is paused any more: whatever is playing fades down a little while you speak and back up after. Turn it on in Settings."),
                         action: nil),
            ]),
            NewsRelease(id: "2026-12-writing-style", title: tr("Cada app, a su manera", "Each app its own way"), steps: [
                NewsStep(symbol: "text.quote",
                         title: tr("Un estilo por app", "A style per app"),
                         body: tr("Casual en WhatsApp, semi formal en Outlook. Antes de pegar ves la versión reescrita: ↩ la acepta, esc deja lo que has dicho.",
                                  "Casual in WhatsApp, semi-formal in Outlook. You see the rewrite before it is pasted: ↩ takes it, esc keeps what you said."),
                         action: .openStyleSettings),
                NewsStep(symbol: "waveform",
                         title: tr("Siiiii, como suena", "Yeeees, as it sounds"),
                         body: tr("Alarga una vocal y se escribe alargada, en las apps que elijas.",
                                  "Draw out a vowel and it is written drawn out, in the apps you choose."),
                         action: .openStyleSettings),
            ]),
            NewsRelease(id: "2026-12-pronunciations", title: tr("Aprende cómo pronuncias", "Learns how you say it"), steps: [
                NewsStep(symbol: "waveform.badge.mic",
                         title: tr("Pronunciaciones, no reglas de texto", "Pronunciations, not text rules"),
                         body: tr("Lo que corriges a mano se anota con su grabación para entrenar el modelo. Hasta entonces, la palabra puede volver a salir mal.",
                                  "What you fix by hand is noted with its recording to train the model. Until then, the word may come out wrong again."),
                         action: .openLearningSettings),
            ]),
            NewsRelease(id: "2026-12-voice", title: tr("Musita lee en voz alta", "Musita reads aloud"), steps: [
                NewsStep(symbol: "speaker.wave.2",
                         title: tr("Escucha lo que has escrito", "Hear what you wrote"),
                         body: tr("El altavoz del panel lee la hoja o lo que copiaste. Usa las voces de macOS, sin conexión.",
                                  "The panel's speaker reads the sheet, or what you copied. It uses the voices macOS has, offline."),
                         action: .openPanel),
            ]),
            NewsRelease(id: "2026-12-model-downloads", title: tr("Los modelos se descargan solos", "Models download themselves"), steps: [
                NewsStep(symbol: "arrow.down.circle",
                         title: tr("Descargas desde la app", "Downloads from the app"),
                         body: tr("Al activar Palabras en vivo o elegir otro modelo de Whisper, se descarga con una barra de progreso y se activa cuando está listo.",
                                  "Turn on live words or pick another Whisper model and it downloads with a progress bar, then turns on once it's ready."),
                         action: .openVoiceSettings),
            ]),
            NewsRelease(id: "2026-12-menu-panel", title: tr("Musita en la barra de menús", "Musita in the menu bar"), steps: [
                NewsStep(symbol: "menubar.rectangle",
                         title: tr("Un panel en la barra", "A panel in the menu bar"),
                         body: tr("Clic en el icono: reuniones, portapapeles y una hoja para escribir. Clic derecho: el menú.",
                                  "Click the icon: meetings, clipboard and a sheet to write on. Right click: the menu."),
                         action: .openPanel),
                NewsStep(symbol: "text.bubble",
                         title: tr("Palabras en vivo", "Live words"),
                         body: tr("Mientras hablas, las últimas palabras salen sobre la píldora.",
                                  "While you speak, the last words show over the pill."),
                         action: .openVoiceSettings),
                NewsStep(symbol: "doc.on.clipboard",
                         title: tr("Historial del portapapeles", "Clipboard history"),
                         body: tr("Lo que copias queda junto a tus dictados. Mantén \(key) y pulsa ← → para pegar uno anterior.",
                                  "What you copy stays next to your dictations. Hold \(key) and press ← → to paste an earlier one."),
                         action: .openHistory),
                NewsStep(symbol: "record.circle",
                         title: tr("Reuniones", "Meetings"),
                         body: tr("Graba hasta que la pares, sin píldora en pantalla. La transcripción va al historial.",
                                  "Records until you stop it, with no pill on screen. The transcript goes to the history."),
                         action: .openPanel),
                NewsStep(symbol: "power",
                         title: tr("Apagado", "Off switch"),
                         body: tr("Clic derecho en el icono: deja de escuchar la tecla y el portapapeles, y libera la memoria.",
                                  "Right-click the icon: it stops listening to the key and the clipboard, and frees memory."),
                         action: nil),
            ]),
        ]
    }
}
