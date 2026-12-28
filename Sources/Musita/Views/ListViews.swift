import AppKit
import DictationCore
import SwiftUI

/// A field of a dictionary or snippet row: its first or its second.
private enum RowField: Hashable {
    case first(UUID), second(UUID)

    var row: UUID {
        switch self { case let .first(id), let .second(id): return id }
    }
}

/// Moves the cursor to `field`, scrolling to its row. Rows are drawn as they come into view,
/// so the cursor waits for the next turn.
private func go(to field: RowField, with scroll: ScrollViewProxy, focus: FocusState<RowField?>.Binding) {
    DispatchQueue.main.async {
        scroll.scrollTo(field.row)
        DispatchQueue.main.async { focus.wrappedValue = field }
    }
}

private extension View {
    /// Tab and Shift-Tab between the fields of a list's rows, in order and round its ends. Left
    /// to the window, Tab skips rows added later or out of view.
    func tabs(through rows: [UUID], from field: RowField, go: @escaping (RowField) -> Void) -> some View {
        onKeyPress(phases: [.down, .repeat]) { press in
            let back = press.characters == "\u{19}" || (press.key == .tab && press.modifiers.contains(.shift))
            guard back || press.key == .tab, let row = rows.firstIndex(of: field.row) else { return .ignored }
            let fields = rows.flatMap { [RowField.first($0), .second($0)] }
            let index = row * 2 + (field == .second(field.row) ? 1 : 0)
            go(fields[(index + (back ? fields.count - 1 : 1)) % fields.count])
            return .handled
        }
    }
}

/// The words Musita should get right. Edits go straight to Dictionary.md.
struct DictionaryView: View {
    @ObservedObject var model: AppModel
    @FocusState private var focus: RowField?
    @Environment(\.wide) private var wide

    var body: some View {
        ScrollViewReader { scroll in
            pane(add: { go(to: .first(model.addEntry()), with: scroll, focus: $focus) },
                 move: { go(to: $0, with: scroll, focus: $focus) })
        }
        .onAppear { model.loadLists() }
        .onDisappear { model.endPractice() }
    }

    /// Instead of the sentences, while there is nothing that would learn from them.
    private var practiceNeedsTraining: some View {
        HStack(spacing: 8) {
            Text(tr("Practicar sirve para «Aprender mi voz», que está apagado.", "Practice is for “Learn my voice”, which is off."))
                .font(.ui(.control)).foregroundStyle(Color.quiet).fixedSize(horizontal: false, vertical: true)
            Spacer(minLength: 6)
            Button(tr("Cerrar", "Close")) { model.endPractice() }.buttonStyle(.action)
            Button(tr("Abrir Ajustes", "Open Settings")) { model.openSettings(.learning) }.buttonStyle(.mainAction)
        }
        .padding(.horizontal, Metrics.rowInset(wide))
        .padding(.bottom, wide ? 14 : 10)
    }

    /// Return in an entry's last field: the next entry, or a new one after the last.
    private func next(after id: UUID, add: () -> Void, move: (RowField) -> Void) {
        guard let index = model.entries.firstIndex(where: { $0.id == id }) else { return }
        if index + 1 < model.entries.count { move(.first(model.entries[index + 1].id)) } else { add() }
    }

    private func pane(add: @escaping () -> Void, move: @escaping (RowField) -> Void) -> some View {
        PaneFrame(title: tr("Diccionario", "Dictionary"),
                  about: tr("Nombres y jerga que hay que acertar. Añade cómo sale mal una palabra y Musita la reemplaza en cada dictado. Si la corriges a mano después de dictar, se anota cómo la pronuncias para entrenar el modelo.", "Names and jargon to get right. Add how a word comes out wrong and Musita replaces it in every dictation. Fix one by hand after dictating and how you say it is noted to train the model.")) {
                HStack(spacing: 10) {
                    Button(tr("+ Añadir palabra", "+ Add word")) { add() }
                    Spacer()
                    Button(tr("Abrir archivo", "Open file")) { NSWorkspace.shared.open(Settings.dictionaryURL) }
                        .disabled(model.entries.isEmpty)
                        .help(tr("Dictionary.md, un archivo Markdown que también puedes editar a mano", "Dictionary.md, a Markdown file you can also edit by hand"))
                }
                .buttonStyle(.action)
                .padding(.horizontal, Metrics.rowInset(wide))
                .frame(height: Metrics.listHeader(wide))
                .help(tr("Una palabra sola es una pista para Whisper. Cohere Transcribe no admite pistas, así que dale las formas mal oídas, y solo las que no sean palabras normales.", "A word alone is a hint for Whisper. Cohere Transcribe takes no hints, so give it the misheard forms, and only ones that aren't ordinary words."))
                Hairline(inset: 0)
                if !model.learned.isEmpty {
                    SectionLabel(tr("Pronunciaciones para entrenar", "Pronunciations to train on"))
                    ForEach(model.learned) { pair in
                        LearnedRow(pair: pair, recordings: pair.recordings.filter(model.recordings.contains).count,
                                   practise: model.canPractise && model.practising != pair.id ? { model.practise(pair) } : nil,
                                   ignore: { model.ignore(pair) })
                        if model.practising == pair.id {
                            if let session = model.practice {
                                PracticeCard(session: session, close: model.endPractice)
                            } else {
                                practiceNeedsTraining
                            }
                        }
                        Hairline()
                    }
                    SectionLabel(tr("Diccionario", "Dictionary"))
                }
                if model.entries.isEmpty {
                    Notice(tr("Nombres y jerga que hay que acertar. Añade cómo sale mal una palabra y Musita la reemplaza en cada dictado.", "Names and jargon to get right. Add how a word comes out wrong and Musita replaces it in every dictation."))
                }
                ForEach(model.entries) { entry in
                    HoverRow { hovering in
                        HStack(spacing: 6) {
                            TextField(tr("Palabra", "Word"), text: model.binding(entry: entry.id, \.term), prompt: Text(""))
                                .hint(entry.term.isEmpty ? tr("Palabra", "Word") : nil)
                                .fontWeight(.medium)
                                .frame(width: wide ? 160 : 96)
                                .focused($focus, equals: .first(entry.id))
                                .tabs(through: model.entries.map(\.id), from: .first(entry.id), go: move)
                                .onSubmit { focus = .second(entry.id) }
                            Image(systemName: "arrow.left").font(.ui(.mini)).foregroundStyle(.tertiary)
                            TextField(tr("Se oye como", "Heard as"), text: model.binding(entry: entry.id, \.misheard), prompt: Text(""))
                                .hint(entry.misheard.isEmpty ? tr("se oye como… (varias con ;)", "heard as… (several with ;)") : nil)
                                .foregroundStyle(Color.quiet)
                                .focused($focus, equals: .second(entry.id))
                                .tabs(through: model.entries.map(\.id), from: .second(entry.id), go: move)
                                .onSubmit { next(after: entry.id, add: add, move: move) }
                            RowButton(symbol: "trash", help: tr("Quitar", "Remove")) { model.removeEntry(entry.id) }
                                .opacity(hovering ? 1 : 0)
                        }
                        .textFieldStyle(.plain)
                        .padding(.horizontal, Metrics.rowInset(wide))
                        .frame(minHeight: Metrics.row(wide))
                        .contentShape(Rectangle())
                    }
                    .id(entry.id)
                    if entry.id != model.entries.last?.id { Hairline() }
                }
        }
    }
}

private extension View {
    /// What an empty field is for, drawn over it: the field's own placeholder doesn't take a
    /// colour, and on glass, in dark, the one it has all but disappears.
    func hint(_ text: String?) -> some View {
        overlay(alignment: .leading) {
            if let text { Text(text).fontWeight(.regular).foregroundStyle(Color.faint).lineLimit(1).allowsHitTesting(false).accessibilityHidden(true) }
        }
    }
}

/// A word the engine doesn't recognise when the user says it, noted for training.
private struct LearnedRow: View {
    let pair: LearnedPair
    /// How many of its recordings are still kept.
    let recordings: Int
    /// Nil when it can't be practised, or already is being.
    let practise: (() -> Void)?
    let ignore: () -> Void
    @Environment(\.wide) private var wide

    var body: some View {
        HoverRow { hovering in
            HStack(spacing: 6) {
                Text(pair.heard).foregroundStyle(Color.quiet)
                Image(systemName: "arrow.right").font(.ui(.mini)).foregroundStyle(.tertiary)
                Text(pair.meant).fontWeight(.medium)
                Spacer(minLength: 6)
                if hovering {
                    RowButton(symbol: "xmark", help: tr("Ignorar: no aprender esto", "Ignore: don't learn this"), action: ignore)
                } else {
                    if pair.isLearned { Image(systemName: "checkmark.seal.fill").font(.ui(.small)).foregroundStyle(.green).accessibilityHidden(true) }
                    Text(status).font(.ui(.small)).foregroundStyle(Color.quiet)
                }
                // A learned word needs none, but may be practised.
                if let practise, !pair.isLearned || hovering {
                    Button(tr("Practicar", "Practise"), action: practise).buttonStyle(.action).fixedSize()
                        .help(tr("Lee cinco frases con esta palabra: es lo que más ayuda a que se aprenda", "Read five sentences with this word: nothing helps more to learn it"))
                }
            }
            .lineLimit(1)
            .padding(.horizontal, Metrics.rowInset(wide))
            .frame(minHeight: Metrics.row(wide))
            .contentShape(Rectangle())
            .help(help)
        }
    }

    private var status: String {
        if pair.isLearned { return tr("aprendida", "learned") }
        if let result = pair.result { return tr("acierta \(result.found) de \(result.said)", "gets \(result.found) of \(result.said)") }
        switch recordings {
        case 0: return tr("sin audio", "no audio")
        case 1: return tr("1 grabación", "1 recording")
        default: return tr("\(recordings) grabaciones", "\(recordings) recordings")
        }
    }

    private var help: String {
        let what = tr("Cuando dices «\(pair.meant)», el modelo entiende «\(pair.heard)». Queda anotado para entrenarlo con tu voz; el texto de tus dictados no se cambia.",
                      "When you say “\(pair.meant)”, the model hears “\(pair.heard)”. It is noted to train it on your voice; the text of your dictations isn't changed.")
        if let result = pair.result {
            return tr("Tu modelo la ha escrito bien en \(result.found) de \(result.said) grabaciones con las que no se había entrenado.",
                      "Your model got it right in \(result.found) of \(result.said) recordings it hadn't been trained on.")
        }
        guard recordings == 0 else { return what }
        return what + tr(" No hay ninguna grabación: con «Guardar mi voz para entrenar» activado, la próxima vez que la corrijas se guardará.",
                         " There is no recording of it: with “Keep my voice for training” on, the next time you fix it one is kept.")
    }
}

/// The sentences with a word, one at a time, to be read aloud.
private struct PracticeCard: View {
    @ObservedObject var session: PracticeSession
    let close: () -> Void
    @Environment(\.wide) private var wide

    var body: some View {
        VStack(alignment: .leading, spacing: 10) {
            if session.step == .done {
                Text(tr("Guardadas \(session.kept) frases, cifradas. Con ellas aprenderá en el próximo entrenamiento, menos una, que sirve para comprobar si lo ha hecho.",
                        "\(session.kept) sentences kept, encrypted. The next training learns from them, all but one, which tells whether it has."))
                    .foregroundStyle(Color.quiet)
                    .fixedSize(horizontal: false, vertical: true)
                HStack {
                    Spacer()
                    Button(tr("Cerrar", "Close"), action: close).buttonStyle(.mainAction).keyboardShortcut(.defaultAction)
                }
            } else {
                Text(tr("Frase \(session.index + 1) de \(session.lines.count)", "Sentence \(session.index + 1) of \(session.lines.count)"))
                    .font(.ui(.small)).foregroundStyle(Color.quiet)
                Text(session.lines[session.index]).font(.ui(.title, .medium))
                    .fixedSize(horizontal: false, vertical: true)
                    .textSelection(.disabled)
                HStack(spacing: 8) {
                    Text(hint).font(.ui(.small)).foregroundStyle(isProblem ? Color.primary : Color.quiet)
                        .fixedSize(horizontal: false, vertical: true)
                    if session.step == .recording { meter }
                    Spacer(minLength: 6)
                    Button(tr("Cerrar", "Close"), action: close).buttonStyle(.action)
                    Button(session.step == .recording ? tr("Listo", "Done") : tr("Grabar", "Record"), action: session.press)
                        .buttonStyle(.mainAction)
                        .keyboardShortcut(.defaultAction)
                        .disabled(session.step == .opening || session.step == .checking)
                }
            }
        }
        .font(.ui(.control))
        .padding(.horizontal, Metrics.rowInset(wide))
        .padding(.top, 4)
        .padding(.bottom, wide ? 14 : 10)
        .frame(maxWidth: .infinity, alignment: .leading)
    }

    private var isProblem: Bool {
        if case .ready(.some) = session.step { return true }
        return false
    }

    private var hint: String {
        switch session.step {
        case let .ready(problem): return problem ?? tr("Léela como hablas al dictar.", "Read it the way you talk when you dictate.")
        case .opening: return tr("Abriendo el micrófono…", "Opening the microphone…")
        case .recording: return tr("Lee ahora", "Read now")
        case .checking: return tr("Comprobando…", "Checking…")
        case .done: return ""
        }
    }

    /// Shows that the microphone hears.
    private var meter: some View {
        Capsule().fill(Color.primary.opacity(0.1)).frame(width: 60, height: 4)
            .overlay(alignment: .leading) {
                Capsule().fill(Color.red).frame(width: 60 * CGFloat(min(1, session.level * 8)), height: 4)
            }
            .accessibilityHidden(true)
    }
}

/// Phrases that expand into longer text. Edits go straight to Snippets.json.
struct SnippetsView: View {
    @ObservedObject var model: AppModel
    @FocusState private var focus: RowField?
    @Environment(\.wide) private var wide

    var body: some View {
        ScrollViewReader { scroll in
            pane(add: { go(to: .first(model.addSnippet()), with: scroll, focus: $focus) },
                 move: { go(to: $0, with: scroll, focus: $focus) })
        }
        .onAppear { model.loadLists() }
    }

    private func pane(add: @escaping () -> Void, move: @escaping (RowField) -> Void) -> some View {
        PaneFrame(title: tr("Fragmentos", "Snippets"),
                  about: tr("Di una frase corta y Musita escribe el texto completo: una dirección, una firma, un enlace.", "Say a short phrase and Musita types the full text: an address, a signature, a link.")) {
                HStack {
                    Button(tr("+ Añadir fragmento", "+ Add snippet")) { add() }.buttonStyle(.action)
                    Spacer()
                }
                .padding(.horizontal, Metrics.rowInset(wide))
                .frame(height: Metrics.listHeader(wide))
                Hairline(inset: 0)
                if model.snippets.isEmpty {
                    Notice(tr("Di una frase corta y Musita escribe el texto completo: una dirección, una firma, un enlace. Prueba «mi email» → tu dirección.", "Say a short phrase and Musita types the full text: an address, a signature, a link. Try “my email” → your address."))
                }
                ForEach(model.snippets) { snippet in
                    HoverRow { hovering in
                        HStack(alignment: .firstTextBaseline, spacing: 6) {
                            TextField(tr("Lo que dices", "What you say"), text: model.binding(snippet: snippet.id, \.trigger), prompt: Text(""))
                                .hint(snippet.trigger.isEmpty ? tr("Lo que dices", "What you say") : nil)
                                .fontWeight(.medium)
                                .frame(width: wide ? 160 : 96)
                                .focused($focus, equals: .first(snippet.id))
                                .tabs(through: model.snippets.map(\.id), from: .first(snippet.id), go: move)
                                .onSubmit { focus = .second(snippet.id) }
                            Image(systemName: "arrow.right").font(.ui(.mini)).foregroundStyle(.tertiary)
                            TextField(tr("Lo que se escribe", "What gets typed"), text: model.binding(snippet: snippet.id, \.expansion), prompt: Text(""), axis: .vertical)
                                .hint(snippet.expansion.isEmpty ? tr("lo que se escribe", "what gets typed") : nil)
                                .lineLimit(1...4)
                                .foregroundStyle(Color.quiet)
                                .focused($focus, equals: .second(snippet.id))
                                .tabs(through: model.snippets.map(\.id), from: .second(snippet.id), go: move)
                            RowButton(symbol: "trash", help: tr("Quitar", "Remove")) { model.removeSnippet(snippet.id) }
                                .opacity(hovering ? 1 : 0)
                        }
                        .textFieldStyle(.plain)
                        .padding(.horizontal, Metrics.rowInset(wide))
                        .padding(.vertical, wide ? 10 : 5)
                        .contentShape(Rectangle())
                    }
                    .id(snippet.id)
                    if snippet.id != model.snippets.last?.id { Hairline() }
                }
        }
    }
}
