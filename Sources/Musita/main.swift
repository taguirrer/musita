import AppKit
import DictationCore

// `Musita --snapshot <folder>` draws the window's panes to PNG files and exits.
if let flag = CommandLine.arguments.firstIndex(of: "--snapshot"), CommandLine.arguments.count > flag + 1 {
    Snapshot.render(to: URL(fileURLWithPath: CommandLine.arguments[flag + 1]))
    exit(0)
}

// `Musita --demo window` or `--demo pill:recording` shows that piece with sample data for a
// few seconds: see `Demo`.
if let flag = CommandLine.arguments.firstIndex(of: "--demo"), CommandLine.arguments.count > flag + 1 {
    Demo.run(CommandLine.arguments[flag + 1])
}

// `Musita --say "text"` reads the text aloud as the panel's speaker button does, and prints
// what it does: see `Speaker`.
if let flag = CommandLine.arguments.firstIndex(of: "--say"), CommandLine.arguments.count > flag + 1 {
    let louder = CommandLine.arguments.firstIndex(of: "--louder").flatMap { CommandLine.arguments.dropFirst($0 + 1).first }.flatMap(Float.init)
    Speaker.say(CommandLine.arguments[flag + 1], louderBy: louder ?? 0)
}

// `Musita --summarize <file>` prints what chat mode would read of an answer of Claude's.
if let flag = CommandLine.arguments.firstIndex(of: "--summarize"), CommandLine.arguments.count > flag + 1 {
    ReplySummary.print(CommandLine.arguments[flag + 1])
}

// The app runs itself like this to mark a model trained on the user's voice: see `Examiner`.
if CommandLine.arguments.contains("--examine") { Examiner.run() }

// `Musita --train <folder>` tries a night's training there, changing nothing, with the chosen engine
// or, after the folder, `cohere` or `whisper`: see `NightTrial`.
if let flag = CommandLine.arguments.firstIndex(of: "--train"), CommandLine.arguments.count > flag + 1 {
    let named = CommandLine.arguments.dropFirst(flag + 2).first.flatMap(TeachableEngine.init(rawValue:))
    NightTrial.run(in: URL(fileURLWithPath: CommandLine.arguments[flag + 1]), named ?? Settings.teachable ?? .cohere)
}

Installation.quitUnlessInstalled()
Installation.adoptFormerName()

// Two copies would both paste every dictation and write over each other's history. The second
// asks the first to show its window, which is what opening the app again does, and leaves.
guard let instanceLock = InstanceLock(at: Settings.runningURL) else {
    FileHandle.standardError.write(Data("Musita is already running\n".utf8))
    AppDelegate.askRunningCopyToShow()
    exit(0)
}

let app = NSApplication.shared
let delegate = AppDelegate()
app.delegate = delegate
app.setActivationPolicy(.accessory)
withExtendedLifetime(instanceLock) { app.run() }
