import DictationCore
import Engines
import SwiftUI

/// What is left to set up, and the history. Nothing else: the numbers are in the title strip.
struct HomeView: View {
    @ObservedObject var model: AppModel
    @AppStorage(Settings.Key.hotkey) private var hotkey = Hotkey.rightCommand.rawValue
    @State private var search = ""
    @State private var filter = HistoryFilter.all

    private var keyCap: String { (Hotkey(rawValue: hotkey) ?? .rightCommand).keyCap }

    /// Today's words, all of them and the speaking pace, as one line.
    static func summary(_ stats: HistoryStore.Stats) -> String {
        var parts = [tr("\(stats.wordsToday.formatted()) hoy", "\(stats.wordsToday.formatted()) today"), tr("\(stats.words.formatted()) palabras", "\(stats.words.formatted()) words")]
        if stats.wordsPerMinute > 0 { parts.append(tr("\(stats.wordsPerMinute.formatted()) PPM", "\(stats.wordsPerMinute.formatted()) WPM")) }
        return parts.joined(separator: " · ")
    }

    @Environment(\.wide) private var wide

    var body: some View {
        if wide { roomy } else { compact }
    }

    // MARK: Wide

    private var roomy: some View {
        GeometryReader { geometry in
            let aside = geometry.size.width >= 640
            ScrollView {
                HStack(alignment: .top, spacing: 20) {
                    // Lazy, days and rows alike: a long history takes a second to draw whole.
                    LazyVStack(alignment: .leading, spacing: 18) {
                        Text(greeting).font(.ui(.heading, .semibold))
                        if !aside { StatsCard(stats: model.stats, inline: true) }
                        if model.needsSetup { SetupCard(model: model).card() }
                        if !model.needsSetup, model.offersPaste { PasteOffer(model: model).card() }
                        if model.history.count < 3 { hint }
                        if !model.history.isEmpty || !model.clips.isEmpty { history }
                    }
                    .frame(maxWidth: .infinity, alignment: .leading)
                    if aside { StatsCard(stats: model.stats, inline: false).frame(width: 178) }
                }
                .padding(.horizontal, 28)
                .padding(.vertical, 24)
            }
        }
    }

    /// By the clock, and by name when the Mac knows it.
    private var greeting: String {
        let hour = Calendar.current.component(.hour, from: Date())
        let words = hour < 5 ? tr("Buenas noches", "Good evening") : hour < 12 ? tr("Buenos días", "Good morning") : hour < 19 ? tr("Buenas tardes", "Good afternoon") : tr("Buenas noches", "Good evening")
        let first = model.isPreview ? "" : NSFullUserName().split(separator: " ").first.map(String.init) ?? ""
        return first.isEmpty ? words : "\(words), \(first)"
    }

    private var howToFinish: String {
        model.control == .none
            ? tr("Suelta y pega con ⌘V donde quieras. Doble toque para dictar sin manos, Esc cancela, ⌃⌘V vuelve a copiar el último.", "Release, then paste with ⌘V wherever you like. Double-tap for hands-free, Esc cancels, ⌃⌘V copies the last one again.")
            : tr("Suelta para pegar donde está el cursor. Doble toque para dictar sin manos, Esc cancela, ⌃⌘V vuelve a pegar el último.", "Release to paste where the cursor is. Double-tap for hands-free, Esc cancels, ⌃⌘V pastes the last one again.")
    }

    private var hint: some View {
        VStack(alignment: .leading, spacing: 5) {
            HStack(spacing: 5) {
                Text(tr("Mantén", "Hold"))
                KeyCap(title: keyCap)
                Text(tr("y habla en cualquier app", "and speak in any app"))
            }
            .fontWeight(.medium)
            Text(howToFinish)
                .font(.ui(.control))
                .foregroundStyle(Color.quiet)
                .fixedSize(horizontal: false, vertical: true)
        }
        .padding(.horizontal, 14)
        .padding(.vertical, 12)
        .card()
    }

    @ViewBuilder private var history: some View {
        ForEach(Array(days.enumerated()), id: \.element.title) { index, day in
            VStack(alignment: .leading, spacing: 8) {
                HStack(spacing: 10) {
                    Text(day.title.uppercased())
                        .font(.ui(.small, .semibold))
                        .kerning(0.5)
                        .foregroundStyle(Color.quiet)
                    Spacer()
                    if index == 0 {
                        filterPicker
                        searchField
                    }
                }
                .frame(height: 22)
                LazyVStack(spacing: 0) {
                    ForEach(day.items) { item in
                        row(item)
                        if item.id != day.items.last?.id { Divider().opacity(0.5) }
                    }
                }
                .card()
            }
        }
        if shown.isEmpty {
            HStack { Spacer(); filterPicker; searchField }
            Text(nothingShown).font(.ui(.control)).foregroundStyle(Color.quiet)
        }
    }

    private var searchField: some View {
        HStack(spacing: 5) {
            Image(systemName: "magnifyingglass").font(.ui(.small)).foregroundStyle(Color.quiet)
            TextField(tr("Buscar", "Search"), text: $search).textFieldStyle(.plain).font(.ui(.control))
        }
        .padding(.horizontal, 8)
        .frame(width: 170, height: Metrics.control)
        .background(Color.primary.opacity(0.06), in: Capsule())
    }

    // MARK: Narrow

    private var compact: some View {
        ScrollView {
            LazyVStack(alignment: .leading, spacing: 0) {
                if model.needsSetup { SetupCard(model: model) }
                if !model.needsSetup, model.offersPaste {
                    PasteOffer(model: model)
                    Hairline()
                }
                if model.history.isEmpty {
                    HStack(spacing: 4) {
                        Text(tr("Mantén", "Hold"))
                        KeyCap(title: keyCap)
                        Text(tr("y habla en cualquier app.", "and speak in any app."))
                    }
                    .padding(.horizontal, 10)
                    .padding(.top, 10)
                    Notice(howToFinish)
                } else {
                    HStack(spacing: 5) {
                        Image(systemName: "magnifyingglass").font(.ui(.small)).foregroundStyle(.tertiary)
                        TextField(tr("Buscar", "Search"), text: $search).textFieldStyle(.plain).font(.ui(.small))
                        filterPicker
                    }
                    .padding(.horizontal, 10)
                    .frame(height: 28)
                    Hairline(inset: 0)
                    ForEach(days, id: \.title) { day in
                        SectionLabel(day.title)
                        ForEach(day.items) { item in
                            row(item)
                            Hairline()
                        }
                    }
                    if shown.isEmpty { Notice(nothingShown) }
                }
            }
        }
    }

    /// Dictations and clipboard entries, newest first, as the filter and the search say.
    private var shown: [HistoryEntry] {
        var entries: [HistoryEntry] = []
        if filter != .clipboard { entries += model.history.map(HistoryEntry.dictation) }
        if filter != .dictations { entries += model.clips.map(HistoryEntry.clip) }
        if !search.isEmpty { entries = entries.filter { $0.searchText.localizedCaseInsensitiveContains(search) } }
        return entries.sorted { $0.date > $1.date }
    }

    private var nothingShown: String {
        search.isEmpty ? tr("Aún no hay nada aquí.", "Nothing here yet.")
            : tr("Nada contiene «\(search)».", "Nothing contains “\(search)”.")
    }

    @ViewBuilder private func row(_ entry: HistoryEntry) -> some View {
        switch entry {
        case let .dictation(item):
            DictationRow(item: item, copy: { model.copy(item) }, remove: { model.remove(item) })
        case let .clip(clip):
            ClipHistoryRow(clip: clip, image: model.image(clip), speaker: model.speaker, copy: { model.copy(clip) }, remove: { model.remove(clip) })
        }
    }

    private var filterPicker: some View {
        HStack(spacing: 1) {
            ForEach(HistoryFilter.allCases) { option in
                Button { filter = option } label: {
                    Image(systemName: option.symbol)
                        .font(.ui(.small, filter == option ? .semibold : .regular))
                        .foregroundStyle(filter == option ? Color.primary : Color.quiet)
                        .frame(width: 28, height: Metrics.control - 4)
                        .background { if filter == option { Capsule().fill(Color.clear).glassCapsule() } }
                        .contentShape(Rectangle())
                }
                .buttonStyle(.plain)
                .help(option.title)
            }
        }
        .padding(2)
        .background(Capsule().fill(Color.primary.opacity(0.06)))
    }

    /// Entries grouped by day, newest day first.
    private var days: [(title: String, items: [HistoryEntry])] {
        let calendar = Calendar.current
        var groups: [(String, [HistoryEntry])] = []
        for item in shown {
            let title = calendar.isDateInToday(item.date) ? tr("Hoy", "Today")
                : calendar.isDateInYesterday(item.date) ? tr("Ayer", "Yesterday")
                : item.date.formatted(date: .abbreviated, time: .omitted)
            if groups.last?.0 == title {
                groups[groups.count - 1].1.append(item)
            } else {
                groups.append((title, [item]))
            }
        }
        return groups.map { (title: $0.0, items: $0.1) }
    }
}

struct DictationRow: View {
    let item: Dictation
    let copy: () -> Void
    let remove: () -> Void
    @State private var copied = false
    @Environment(\.wide) private var wide

    var body: some View {
        HoverRow { hovering in
            HStack(alignment: .firstTextBaseline, spacing: wide ? 14 : 8) {
                Text(item.date.formatted(date: .omitted, time: .shortened))
                    .font(.ui(wide ? .control : .small))
                    .monospacedDigit()
                    .foregroundStyle(Color.quiet)
                    .frame(width: wide ? 44 : 36, alignment: .leading)
                Image(systemName: item.isMeeting == true ? "person.2.wave.2" : "waveform")
                    .font(.ui(.small, .medium))
                    .foregroundStyle(Color.quiet)
                    .frame(width: 16)
                    .help(item.isMeeting == true ? tr("Reunión", "Meeting") : tr("Dictado", "Dictation"))
                // A few lines keep the list short; the rest is in the tooltip and on the clipboard.
                Text(item.text).lineLimit(wide ? 6 : 2).fixedSize(horizontal: false, vertical: true)
                    .help("\(item.text)\n\n\(detail)")
                Spacer(minLength: wide ? 44 : 0)
            }
            // Over the end of the row rather than beside the text, so the text keeps its width.
            .overlay(alignment: .topTrailing) {
                HStack(spacing: wide ? 8 : 4) {
                    RowButton(symbol: copied ? "checkmark" : "doc.on.doc", help: tr("Copiar", "Copy")) {
                        copy()
                        copied = true
                        DispatchQueue.main.asyncAfter(deadline: .now() + 1.2) { copied = false }
                    }
                    RowButton(symbol: "trash", help: tr("Borrar", "Delete"), action: remove)
                }
                .padding(.horizontal, 4)
                .padding(.vertical, 2)
                .background(Color(nsColor: .windowBackgroundColor).opacity(wide ? 0 : 1), in: RoundedRectangle(cornerRadius: Radius.small, style: .continuous))
                .opacity(hovering || copied ? 1 : 0)
            }
            .padding(.horizontal, wide ? 14 : 10)
            .padding(.vertical, wide ? 10 : 5)
            .background(Color.primary.opacity(wide && hovering ? 0.035 : 0))
            .contentShape(Rectangle())
        }
    }

    private var detail: String {
        var parts = [tr("\(item.words) palabras", "\(item.words) words"), String(format: "%.0f s", item.audioSeconds), item.engine]
        if let app = item.app { parts.append(app) }
        return parts.joined(separator: " · ")
    }
}

/// The numbers: every word dictated, the pace, and the days in a row. A card beside the
/// history when there is room, one line under the greeting when there isn't.
struct StatsCard: View {
    let stats: HistoryStore.Stats
    let inline: Bool

    private var figures: [(value: String, label: String, help: String)] {
        [(stats.words.formatted(.number.notation(.compactName)), stats.words == 1 ? tr("palabra", "word") : tr("palabras", "words"),
          tr("\(stats.words.formatted()) palabras en \(stats.dictations.formatted()) dictados, \(stats.wordsToday.formatted()) de ellas hoy", "\(stats.words.formatted()) words in \(stats.dictations.formatted()) dictations, \(stats.wordsToday.formatted()) of them today")),
         (stats.wordsPerMinute > 0 ? stats.wordsPerMinute.formatted() : "–", tr("ppm", "wpm"), tr("Palabras por minuto mientras hablas", "Words per minute while speaking")),
         (stats.streak.formatted(), stats.streak == 1 ? tr("día seguido", "day in a row") : tr("días seguidos", "days in a row"), tr("Días seguidos con algún dictado", "Days in a row with a dictation"))]
    }

    var body: some View {
        if inline {
            HStack(spacing: 18) {
                ForEach(figures, id: \.label) { figure in
                    HStack(alignment: .firstTextBaseline, spacing: 4) {
                        Text(figure.value).font(.ui(.title, .semibold, design: .rounded)).monospacedDigit()
                        Text(figure.label).font(.ui(.control)).foregroundStyle(Color.quiet)
                    }
                    .help(figure.help)
                }
            }
        } else {
            VStack(alignment: .leading, spacing: 12) {
                ForEach(figures, id: \.label) { figure in
                    HStack(alignment: .firstTextBaseline, spacing: 6) {
                        Text(figure.value).font(.ui(.heading, .semibold, design: .rounded)).monospacedDigit()
                        Text(figure.label).font(.ui(.control)).foregroundStyle(Color.quiet)
                    }
                    .help(figure.help)
                }
                Divider().opacity(0.5)
                HStack(spacing: 5) {
                    Circle().fill(Color.accentColor).frame(width: 5, height: 5)
                    Text(tr("\(stats.wordsToday.formatted()) hoy", "\(stats.wordsToday.formatted()) today")).font(.ui(.control)).foregroundStyle(Color.quiet)
                }
            }
            .padding(16)
            .card()
        }
    }
}

/// What still stands between the user and a first dictation: one line each, the why in the
/// tooltip.
struct SetupCard: View {
    @ObservedObject var model: AppModel
    @Environment(\.wide) private var wide

    var body: some View {
        VStack(spacing: 0) {
            SectionLabel(tr("Termina de configurar", "Finish setting up"))
            row(done: model.microphone == .granted, title: tr("Micrófono", "Microphone"),
                detail: tr("Para oírte. Solo está abierto mientras dictas.", "To hear you. It is only open while you dictate."),
                button: model.microphone == .notAsked ? tr("Permitir", "Allow") : tr("Abrir Ajustes", "Open Settings"), action: model.requestMicrophone)
            if model.status == .downloading {
                DownloadBar(title: tr("Descargando el modelo para dictar", "Downloading the model to dictate"), job: model.engineDownload) {
                    model.cancelDownload(Settings.missingModels)
                }
                .padding(.horizontal, Metrics.rowInset(wide))
                .padding(.vertical, 6)
                Hairline()
            }
            if model.status == .noModel, let file = Settings.missingModels.first {
                let size = ByteCountFormatter.string(fromByteCount: file.bytes, countStyle: .file)
                row(done: false, title: tr("Modelo: \(file.title) · \(size)", "Model: \(file.title) · \(size)"),
                    detail: tr("Lo que transcribe tu voz en este Mac. En Ajustes › Voz puedes elegir otro.", "What transcribes your voice on this Mac. Settings › Voice has others."),
                    button: tr("Descargar", "Download"), action: { model.start(with: Settings.engine) })
            }
            if case let .failed(why) = model.status {
                // Its model didn't arrive: offer to try again.
                let fetchable = !Settings.missingModels.isEmpty
                row(done: false, title: tr("Motor: \(why)", "Engine: \(why)"), detail: why,
                    button: fetchable ? tr("Descargar", "Download") : nil, action: { model.start(with: Settings.engine) })
            }
        }
    }

    private func row(done: Bool, title: String, detail: String, button: String?, action: @escaping () -> Void) -> some View {
        VStack(spacing: 0) {
            HStack(spacing: 6) {
                Image(systemName: done ? "checkmark.circle.fill" : "circle")
                    .foregroundStyle(done ? Color.green : Color.quiet)
                    .font(.ui(.small))
                Text(title).lineLimit(1)
                Spacer(minLength: 8)
                if let button, !done { Button(button, action: action).buttonStyle(.mainAction) }
            }
            .padding(.horizontal, Metrics.rowInset(wide))
            .frame(height: wide ? 38 : 32)
            .help(detail)
            Hairline()
        }
    }
}

/// For whoever pastes by hand: that Musita can do it, once.
struct PasteOffer: View {
    @ObservedObject var model: AppModel

    var body: some View {
        HStack(spacing: 10) {
            Image(systemName: "doc.on.clipboard").foregroundStyle(Color.accentColor)
            VStack(alignment: .leading, spacing: 2) {
                Text(tr("¿Que Musita pegue por ti?", "Let Musita paste for you?")).fontWeight(.medium)
                Text(tr("Ahora deja el texto copiado y pegas con ⌘V.", "For now it leaves the text copied and you paste with ⌘V."))
                    .font(.ui(.control))
                    .foregroundStyle(Color.quiet)
                    .fixedSize(horizontal: false, vertical: true)
            }
            Spacer(minLength: 8)
            Button(tr("Ver cómo", "See how"), action: model.openPasteGuide).buttonStyle(.action)
            Button(action: model.declinePaste) { Image(systemName: "xmark").font(.ui(.small, .semibold)) }
                .buttonStyle(.plain)
                .foregroundStyle(Color.quiet)
                .help(tr("No, prefiero pegar yo. Está también en Ajustes › General.", "No, I'd rather paste. It is also in Settings › General."))
                .accessibilityLabel(tr("No mostrar más", "Don't show again"))
        }
        .padding(.horizontal, 14)
        .padding(.vertical, 11)
    }
}

/// What the history lists: a dictation (or a meeting) and what was copied, side by side.
enum HistoryEntry: Identifiable {
    case dictation(Dictation)
    case clip(ClipItem)

    var id: UUID {
        switch self {
        case let .dictation(item): return item.id
        case let .clip(clip): return clip.id
        }
    }

    var date: Date {
        switch self {
        case let .dictation(item): return item.date
        case let .clip(clip): return clip.date
        }
    }

    var searchText: String {
        switch self {
        case let .dictation(item): return item.text
        case let .clip(clip): return clip.kind == .text ? clip.text : clip.summary
        }
    }
}

enum HistoryFilter: String, CaseIterable, Identifiable {
    case all, dictations, clipboard

    var id: String { rawValue }
    var title: String {
        switch self {
        case .all: return tr("Todo", "All")
        case .dictations: return tr("Dictados", "Dictations")
        case .clipboard: return tr("Portapapeles", "Clipboard")
        }
    }
    var symbol: String {
        switch self {
        case .all: return "tray.full"
        case .dictations: return "waveform"
        case .clipboard: return "doc.on.clipboard"
        }
    }
}

/// A clipboard entry in the history, laid out like a dictation's row: time, its icon (or the
/// image itself), what it was.
struct ClipHistoryRow: View {
    let clip: ClipItem
    let image: ClipPNG?
    let speaker: Speaker
    let copy: () -> Void
    let remove: () -> Void
    @State private var copied = false
    @Environment(\.wide) private var wide

    /// Known before the image is read, so the rows don't move when it comes.
    private var pictureSize: CGSize {
        let most = wide ? CGSize(width: 220, height: 120) : CGSize(width: 120, height: 60)
        guard let width = clip.pixelWidth, let height = clip.pixelHeight, width > 0, height > 0 else { return most }
        let scale = min(most.width / CGFloat(width), most.height / CGFloat(height))
        return CGSize(width: CGFloat(width) * scale, height: CGFloat(height) * scale)
    }

    var body: some View {
        HoverRow { hovering in
            HStack(alignment: .firstTextBaseline, spacing: wide ? 14 : 8) {
                Text(clip.date.formatted(date: .omitted, time: .shortened))
                    .font(.ui(wide ? .control : .small))
                    .monospacedDigit()
                    .foregroundStyle(Color.quiet)
                    .frame(width: wide ? 44 : 36, alignment: .leading)
                Image(systemName: clip.kind == .image ? "photo" : clip.kind == .files ? "doc" : "doc.on.clipboard")
                    .font(.ui(.small, .medium))
                    .foregroundStyle(Color.quiet)
                    .frame(width: 16)
                    .help(tr("Copiado", "Copied") + (clip.app.map { " · \($0)" } ?? ""))
                VStack(alignment: .leading, spacing: 6) {
                    Text(clip.kind == .text ? clip.text : clip.summary)
                        .lineLimit(wide ? 6 : 2)
                        .fixedSize(horizontal: false, vertical: true)
                    if clip.kind == .image, let image {
                        let size = pictureSize
                        ClipPicture(png: image, side: max(size.width, size.height)) { Color.primary.opacity(0.05) }
                            .frame(width: size.width, height: size.height)
                            .clipShape(RoundedRectangle(cornerRadius: Radius.small, style: .continuous))
                    }
                }
                .foregroundStyle(.primary.opacity(0.85))
                Spacer(minLength: wide ? 44 : 0)
            }
            .overlay(alignment: .topTrailing) {
                HStack(spacing: wide ? 8 : 4) {
                    if clip.kind == .text { RowSpeakButton(speaker: speaker, text: clip.text, hovering: true) }
                    RowButton(symbol: copied ? "checkmark" : "doc.on.doc", help: tr("Copiar otra vez", "Copy again")) {
                        copy()
                        copied = true
                        DispatchQueue.main.asyncAfter(deadline: .now() + 1.2) { copied = false }
                    }
                    RowButton(symbol: "trash", help: tr("Borrar", "Delete"), action: remove)
                }
                .padding(.horizontal, 4)
                .padding(.vertical, 2)
                .background(Color(nsColor: .windowBackgroundColor).opacity(wide ? 0 : 1), in: RoundedRectangle(cornerRadius: Radius.small, style: .continuous))
                .opacity(hovering || copied ? 1 : 0)
            }
            .padding(.horizontal, wide ? 14 : 10)
            .padding(.vertical, wide ? 10 : 5)
            .background(Color.primary.opacity(wide && hovering ? 0.035 : 0))
            .contentShape(Rectangle())
        }
    }
}
