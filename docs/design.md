# Design

Musita turns speech into text at the cursor, on this Mac only. This page says how it is built and why.

## One dictation

```
dictation key ─▶ HotkeyMonitor ─▶ HotkeyStateMachine ─▶ DictationController
                  (event tap)      hold / double tap          │
                                                              ▼
 microphone ─▶ Recorder ─▶ 16 kHz mono samples ─▶ Transcriber ─▶ TextCleaner ─▶ PersonalDictionary ─▶ Paster
               (Core Audio)                        │                                                  (clipboard + ⌘V)
                                                   ├─ TranscribeCppEngine ─▶ transcribe.cpp (Cohere)
                                                   └─ WhisperEngine ─▶ whisper.cpp
```

1. `HotkeyMonitor` sees the key go down. `HotkeyStateMachine` decides it is a dictation, and `Recorder` opens the microphone.
2. On release, a recording shorter than 0.3 s or quieter than -48 dBFS is dropped: speech models invent text when given silence.
3. The engine, already loaded, transcribes the samples on a background queue.
4. `TextCleaner` removes fillers and stutters and applies spoken layout commands. `PersonalDictionary` fixes known mishearings and `Snippets` expands spoken shortcuts.
5. If the app in front has a style, `Restyler` rewrites the text and the pill shows the rewrite to pick (see "Choosing a style").
   Vowels the user drew out are written into the text here too, if that app wants them (see "Drawn-out vowels").
6. `Paster` asks `FocusInspector` where the focus is, then pastes or leaves the text on the clipboard (see below).
7. `HistoryStore` records the dictation, and the window and menu show it.

## Targets

| Target | What it is |
|---|---|
| `DictationCore` | The logic with no hardware in it: key state machine, text cleanup, dictionary, snippets, history, resampling. Covered by `swift test`. |
| `Engines` | The `Transcriber` implementations and the code that finds models on disk. |
| `WhisperFramework`, `TranscribeCpp` | The engines, as binary frameworks their own projects publish, pinned by checksum. |
| `Musita` | The menu bar app: recording, key, paste, pill, menu, and the SwiftUI window (`Views/`) fed by `AppModel`. |
| `musita-cli` | Runs the engines, cleanup and dictionary on audio files. Needs no permission, so it is how an install is checked. |
| `musita-mcp` | The MCP server AI assistants start: reads the meetings in the history and transcribes audio files; the dictations, vocabulary, settings and log too if the user allows it, and the clipboard history if they allow that apart, asked at each call. What it is asked to change it passes to the open app ("Assistants ask the app, and the app asks the user"). A program of its own, inside the bundle, so it works with the app closed and `build-app.sh`, which quits `Musita` by name to update it, leaves it alone. The protocol is written by hand (`MCPServer`) because the official SDK needs macOS 15. |

## Decisions

### Three engines behind one protocol

Measured on an Apple M5 with 9.7 s of Spanish speech, model already loaded:

| Engine | Transcribe | Load | Notes |
|---|---|---|---|
| Cohere Transcribe 2.0 Q8 (transcribe.cpp, Metal) | 0.21 s | 1.1 s | No vocabulary hints |
| Whisper large-v3-turbo (whisper.cpp, Metal) | 0.57 s | 0.6 s (5 s the first time) | Vocabulary prompt fixes brand names by itself |

Cohere Transcribe is the default when installed. It was the more accurate model on Spanish in a separate test on 200 public TEDx clips (9.2 % word error rate against 10.4 % for Whisper large-v3), and it is faster. Whisper is the fallback and covers languages Cohere lacks, such as Catalan.

The third, `AppleEngine`, is the speech model that comes with macOS 26 (`SpeechTranscriber`), and lets someone dictate before downloading anything. On the same 200 clips, scored the same way on the same day, it got 10.2 % of the words wrong, Cohere 9.1 % and Whisper turbo 10.7 %; it took 0.1 s a clip against Cohere's 0.2 s. It isn't the default once Cohere is here because:

- It has to be told the language. With none chosen it goes by the Mac's, so whoever mixes two languages is better off with another engine. It has no Catalan.
- It writes fewer commas, which `SelfCorrection` needs, and now and then leaves out the last full stop.

It is given half a second of silence on each side of the audio: without it, a lone "sí" came back empty. macOS keeps a file per language and fetches the ones missing from Apple when the engine loads. Only Spanish has been tried.

### The engines are inside the app

whisper.cpp and transcribe.cpp both publish an xcframework with each build. SwiftPM downloads them, and `build-app.sh` copies them into `Contents/Frameworks` without their Intel half, so the app needs neither Homebrew nor Python and is about 25 MB.

transcribe.cpp is pre-1.0 and its C ABI changes with each release. The framework carries its own headers, so `TranscribeCppEngine` is always compiled against the library it runs with; moving to a new version means changing the URL and checksum in `Package.swift` and building again. It used to run in a Python helper process.

Each framework has its own ggml inside. The two don't clash: macOS binds each library's symbols to the library itself, and neither defines Objective-C classes. The app runs both at once when live words are on and Cohere is the main engine. What is lost is isolation: if transcribe.cpp aborts, it takes the app with it, as whisper.cpp always has.

ggml also aborts when a process exits with a model loaded, which macOS reports as a crash. The app lets go of its engines first (`EngineSlot`), or ends without ggml's clean-up if one is still busy.

`TranscribeCppEngine` splits recordings longer than 30 s at the quietest point (`QuietCuts`) and, when the model stops early on a piece, halves it and retries. When the Silero model is present, `WhisperEngine` skips silent stretches.

### Models are downloaded when the user says so

They weigh gigabytes, so nothing starts on its own: the first-run guide (`WelcomeView`) recommends an engine and waits for a click. On macOS 26 that is Apple's, if it knows the Mac's language, as there is nothing to download but the small voice-activity model. Otherwise it is Cohere Transcribe with 12 GB of memory or more, unless the Mac's language isn't one of its 14 (Catalan, for one), and Whisper turbo failing that. The model keeps downloading through the rest of the guide, and macOS isn't told to ask for anything until the guide has said what it is for. Someone who has already dictated never sees the guide.

### A new Mac starts with more switched on

What a missing setting means never changes, so an update changes nothing for whoever has the app already. A new user, who is whoever sees the guide, gets their own start (`Settings.startAsNew`): the volume goes down while dictating, drawn-out vowels are written, a chat waits for "escribe" after each answer and, with 12 GB of memory or more, names are matched to the screen. Only settings never touched are written.

What takes a download, memory or disk is offered instead, in a page of the guide (`StartingExtra`), next to opening at login and updating automatically, which are both on. Each extra is switched on if it fits: *Check names* with 16 GB, 3 GB of them to spare, and four performance cores; *Tell people apart* with 12 GB and 1 GB to spare; both only if the disk is left with 20 GB. *Learn my voice* is shown where it fits but always off, as it keeps recordings of the user. What is to spare is measured when the guide opens, before its own downloads and models (`SpareRoom`). Nothing is fetched until the page is left with **Continue**; leaving the guide earlier turns on opening at login and no extra. An extra still downloading when the app closes goes on at the next launch.

`FileDownload` writes to `<file>.part` and, after a broken connection or a restart, asks for the rest with a `Range` request. URLSession's own resume data wasn't enough: there is none when the app is killed. The server's file is pinned to a revision and a SHA-256 in `ModelCatalog`, and only takes its real name once the checksum matches, so half a model is never loaded. Cancelling deletes the part; losing the connection keeps it.

### Two ways to update

A downloaded app updates with Sparkle, and one built here from its own checkout. `Updater` is the same for both: it says what is going on, and waits for a moment without dictation before closing the app. `ReleaseUpdater` is what differs, and it is only there when Info.plist has the address of the updates, which `build-app.sh --release` puts in. Both leave the new version ready in the background; Sparkle's own windows only show when the user asks.

The address is the `appcast.xml` of the newest GitHub release, so publishing is only adding files to it, with no server or website in between. The list and the image are signed with a key that isn't Apple's nor GitHub's: someone who got into the repository could publish a release, but no copy would install it. That key can't be lost, as the copies already out there accept no other.

### Controlling other apps is optional

Since macOS 27.3 the Accessibility permission is "System & App Protection Override" for apps like this one, and giving it means accepting a red warning about photos, mail and passwords. Pasting takes it: macOS files the smaller permission to post key events under it. Noticing the key doesn't, so the permission is only for what needs it, and the guide offers it last, once a dictation has worked without.

Without it, `KeyWatcher` stands in for the event tap:

- Any app is told when a modifier goes down or up (`NSEvent` monitors for flag changes), with the key and its side. That covers ⌘ ⌥ ⌃ ⇧ and Fn.
- Any app can register keys of its own (Carbon hot keys): the dictation key when it isn't a modifier, ⌃⌘V, Escape only while recording, and Return and Escape only while the pill offers a rewrite. While registered, no other app gets them.
- Which other keys are pressed isn't told, but how many so far is (`CGEventSource.counterForEventType`). If the count moves while the dictation key is held, it was a shortcut such as ⌘C and the recording is discarded.

What is lost: pasting, learning, names on screen, the clipboard with the arrows, and keeping Fn from macOS. In Musita's own windows the text is typed in directly, which needs no permission. `HotkeyMonitor` checks every three seconds which of the two ways is allowed and changes over, in both directions: a tap left in place after its permission is taken away can hold up the keyboard.

macOS also asks whether the permission covers every app or only some, with only some as the default button. `AXIsProcessTrusted` answers yes to both; `ControlAccess` tells them apart, and asks about the app in front, with the option 27.3 added. With only some, the key is noticed by `KeyWatcher`, and `Paster` pastes in those apps and leaves the text on the clipboard in the rest. The guide draws the dialog's buttons and marks the one for all apps.

### Text goes in through the clipboard

Typing synthetic key events is slow and breaks on accents and emoji. Writing through the Accessibility API fails in Electron apps, terminals and many web fields. Clipboard plus ⌘V works everywhere.

Before pasting, `FocusInspector` reads the focused element through the Accessibility API:

- **A text field** (a text role, or a movable text cursor): paste. The previous clipboard contents come back 0.6 s after the app has read the dictation, unless something else was copied meanwhile. `LentClipboard` hands the text over on request, so it knows when it was read: counting from the paste, an app that was busy for longer pasted the old contents instead. If nothing reads the text, it stays on the clipboard.
- **Clearly not text** (a button, a file list, a menu): don't paste. The dictation stays on the clipboard and the pill says so.
- **Unknown** (some web apps report nothing useful, and an Electron app takes about two seconds to start after `FocusedElement.wake` sets its `AXManualAccessibility`): paste, and leave the dictation on the clipboard too. Pasting where it wasn't wanted costs a beep; losing a dictation costs the dictation.

Tables and cells count as unknown, not as "not text", because spreadsheets take a paste on them.

### The key only listens

This is the event tap, with the permission to control every app; without it, see above.

The event tap runs on a thread of its own and stamps each press and release with the time it happened. Handled on the main thread, a release was timed only after the press before it had finished opening the microphone, a third of a second or more, so a quick tap measured as a hold and the double tap never locked; and every key typed anywhere waited for that too. A press under 0.3 s is a tap, and a second one within 0.5 s locks.

The dictation key is any single key, picked in Settings by pressing it. A modifier (left or right ⌘ ⌥ ⌃ ⇧, or Fn) is watched through flag changes and passed through; any other key is swallowed by the tap while it is the dictation key, so a function key is the cheap choice and Settings warns when the key is one other apps use. Escape and Caps Lock can't be picked. Otherwise the event tap passes every event through, except Return and Escape while the pill offers a restyled dictation. If another key is pressed while the dictation key is held, the press was a keyboard shortcut and the recording is discarded. Right Command is the default: Fn is taken by macOS and by other dictation apps, and Right Option types symbols on many layouts.

### The volume goes down, nothing is paused

`VolumeDucker` fades the output device's own volume down by 6.5 dB and back. macOS keeps apps from steering what others play, and asking each player by Apple Events only reached the ones it knew, each with a permission. The device's volume covers every app with a public API and no permission.

- **A little, whatever the volume.** 6.5 dB sounds about a third less loud. It was settled by ear, dictating with music on: 10 dB was too much and 5 a little short. It used to go down to 30% of the volume keys' scale, but that scale isn't loudness: on a MacBook's speakers it took away 27 dB at 88% and 21 dB at 56%, which is heard as the music being cut. The output itself says how many decibels it is at and which volume is 6.5 below. Bluetooth speakers answer nonsense there, so an answer that doesn't lead back to the volume they are at is dropped and the curve of the MacBook's speakers is used. At the bottom of the scale 6.5 dB would be silence, so half of the scale's volume is always left.
- **It is always put back.** The volume found is noted in the defaults before the first step and dropped once restored, so a crash, or headphones unplugged halfway, is repaired at the next launch or dictation. A dictation started while the last one's fade is still going up keeps the first original.
- **The user wins.** If the volume isn't where the fade left it, someone moved it, and it stays. The fades look at every step too, and stop as soon as the volume isn't theirs.
- **Only if something plays**, asked before opening the microphone: a USB headset is a single device, in use as soon as either half of it is.
- **Bluetooth headsets** change mode when their microphone opens or closes, and the volume may change with it. So the fade down waits for the first audio, and with the headset's own microphone the volume is put back in one step before closing it.
- **In a chat, in the user's turn and while the answer is read**, and up again while Claude works. The microphone is open for the whole turn, so 8 s without a word also bring it up (`ChatFlow.wantsLowVolume`): longer than a pause while thinking, so that it doesn't pump. What counts as something playing is another program's sound, not the output being in use, which it also is by the voice that reads.
- **The voice makes up for it.** The output's volume takes Musita's own voice down with the music, and `AVSpeechSynthesizer` has no volume above its usual one. So while it is down the voice is written to memory and played 6.5 dB louder through Apple's peak limiter (`LouderVoice`). macOS voices peak at 1 to 5 dB below the top, so the limiter only touches their loudest moments. With nothing turned down macOS plays the voice itself, as anywhere else.
- **Not in meetings**, where it would turn down the people in the call.

An output with no volume to set isn't touched. Settings says so under the switch while such an output is in use. Lowering the sound there would take a process tap that mutes the apps and plays them again quieter, with the system audio recording permission.

### A call is recorded as two tracks

With headphones on, the microphone doesn't hear the others in a call. In a meeting, `CallRecorder` also records what the call's app plays, through a Core Audio process tap: a copy of the app's sound before it reaches the speakers, with a permission of its own and no screen recording.

- **Which app is the call.** One that listens to the microphone and plays sound at once (`CallFinder`). Calls often run in a helper (Teams' is `ModuleHost`), so every process inside the same outermost app bundle is tapped. The list is read every second, because the call may start after the recording; an app once found stays the call, as some let go of the microphone on mute.
- **The tap has a device of its own**, private and with nothing else in it, so plugging in headphones doesn't disturb it. `InputCapture` reads it as it reads a microphone.
- **One clock.** The call's track is placed by host time and filled with silence where nothing played (`TimedTrack`), so both tracks can be put in order.
- **Turns.** While a call is heard, pieces are cut at each pause of a second (`Chunker.turns`) instead of every 20–30 s. Both sides are transcribed by the same engine, and `CallTranscript` writes a line per turn: you, and everyone else together, or each on their own (below).
- **Echo.** Through speakers, the microphone hears the others too, and one piece would hold both sides. `EchoGate` learns how loud the call usually reaches the microphone and silences it where it hears no more than that, before cutting; where it is clearly louder, the user is talking and nothing is touched. What is said over the others keeps their echo, so then four or more words in a row that they were saying at that moment are taken out of the user's text. In a simulated call, at echo levels from 0 to 0.7 of the original, both sides came out whole and in order.
- **Its language.** A turn can be one "sí", too short to tell a language by: left to detect it, Cohere wrote some in Vietnamese or Japanese and lost others. `SpokenLanguage` learns the call's language from the longer pieces and asks for it in those under 5 s. A call held half in each of two languages has none, and each piece is detected.
- **Without the permission** macOS gives zeros and no error. After 30 s of them while the app plays, the pill says so; a call where nobody has talked yet looks the same.

### Telling people apart

With *Tell people apart* on, `SpeakerEngine` runs Nemotron 3 Diarization (109 MB, about 200 MB of memory during the meeting) in transcribe.cpp, next to the engine that transcribes. It hears each piece as it is cut, so no audio is kept for it, and at the end says which of up to eight voices spoke when. In a call that is asked of the others, as the microphone is the user's; without one, of the microphone, which hears the whole room. `CallTranscript.telling` then cuts the text by the times of its words, moving a change of speaker to the end of a sentence when there is one within two words.

Tried on 16 made-up meetings of 4 to 9 minutes, mixed from TEDx clips in Spanish with turns that overlap, half of them clean and half with a room's echo and noise added:

| | Turns given to the right voice | Words given to the right voice |
|---|---|---|
| Two or three people, clean | 199 of 200 | 99.9 % |
| Two or three people, in a room | 198 of 200 | 99.8 % |
| Four or six people, clean | 335 of 362 | 93 % |
| Four or six people, in a room | 358 of 362 | 99.4 % |

Nearly all the mistakes are one person counted as two, in three of the four clean meetings of four or six. Two hours of one of them repeated came out whole, in 13 s of work in all. No real meeting has been tried yet.

The voices aren't matched with anybody, in the meeting or between meetings, and nothing about them is kept. If the model fails, the transcript is the one there would be without it.

### Meetings start and end with the call

`CallWatcher` looks every two seconds at which programs use the audio, which needs no permission, and `CallWatch` tells what happened: an app that listens and plays at once for 4 s is in a call; one that does neither for 6 s has left it. Apps for making music or video do the same and are left out by their category. So does a room equalizer, which takes the Mac's sound, corrects it and plays it: Core Audio says it listens, as if to a microphone. An app that tells macOS why it wants the Mac's sound and not why it wants the microphone is taken not to listen; one that says neither may be in a call.

- **At the start it says so and starts by itself** after 10 s, unless the user cancels, in a notice at the top of the screen (`CallBanner`). An offer that waited for a click was there first, and a meeting went by untranscribed whenever it was missed. Nothing is recorded during those seconds. If a dictation is under way it waits for it, and if the app has just fallen silent it waits to know whether the call is over. A call that was cancelled, or whose recording the user ended, isn't started again. The notice sits 88 points under the menu bar because Notion puts its own right under it, and can be dragged away.
- **At the end it stops by itself**, after 10 s in which a click keeps it going. The recording is cut where the app fell silent (`CallCut`): from then on it waits, and is dropped if the call was over or transcribed if it goes on. Dropping text instead left in the end of a piece begun before the cut, and everything when nobody else had spoken. As the app is looked at every two seconds, the cut can be that much late.
- **When it isn't sure, it asks**: if the meeting began before the call, as there may be more to it, or if the app closed the microphone a minute ago but still plays, which is a browser tab after a call or somebody muted in an app that lets go of the microphone.

### The start sound is taken out of the recording

The start sound says the microphone is listening, so it plays once it is, and through speakers it is recorded: an empty dictation then holds something to transcribe, and the recordings kept for training begin with a whistle. Playing it before opening the microphone would make the user wait, and muting that stretch would lose the first word of whoever talks at once.

The app makes the sound itself, the same samples every time (`Chime`), so `ChimeRemover` finds it by correlation, even under a voice, and turns each frequency down at each moment by how much of it is the chime. In simulated rooms that left it near the background noise and changed the voice over it by under 1% of its energy. With headphones it isn't found and nothing changes. The closing sound plays after the microphone closes; it is cut short if another dictation starts at once.

### The window is optional

Musita is a menu bar app with no Dock icon, except while its window is open: then it is an app like the rest, with its menus at the top of the screen and its icon in the Dock and ⌘Tab (`MainWindow` switches the activation policy as it opens and closes). The window is SwiftUI in an `NSHostingView`; `AppModel` mirrors the controller's state and the system's permissions into published values, polling the permissions only while the window is open. Settings are plain `UserDefaults` keys (`Settings.Key`), written by the window through `@AppStorage` and read by the controller when it needs them.

Only one copy runs at a time, since two would both paste every dictation and write over each other's history. The first locks a file in Application Support (`InstanceLock`); a second finds it locked, asks the first to show its window and exits. The lock belongs to the process, so a crash leaves nothing behind.

`Musita --snapshot <folder>` draws every pane with sample data to PNG files, which is how the layout is checked without clicking through the app.

### Small and flat

Both pieces are small enough to forget.

The pill is a capsule of clear glass (`PillLook.standard`), after the search button on the iPhone's home screen and the Dock: one even grey film from top to foot, a fine bright line along both, and an edge that bends what is behind into an S. The film is as light as white words allow: over a white page they keep a contrast of 4.5 to 1, and over a dark one it lifts the pill off the page. While recording, seven bars have a light close round each, amber above and blue below, that grows with the voice, as the text cursor of the iPhone's search has. Cancel and done are circles of 16 points, 4 from the edge, so they share a centre with the pill's round ends. Words are in the system's small size, 11 points, medium, and what can be clicked in semibold; the card with a rewrite has continuous corners of 16. (Before, it was the clear lens of the system HUDs, whose bright rim drew the eye every time it appeared; then flat black, which was any other dictation pill; then smoked glass, 16 points tall, which `--look classic` still shows; then black at the top thinning out to bare glass at the foot, after the search bar of iOS 27, which nothing else on the Mac's screen looks like: `--look lens+mid+halo`.)

`NSGlassEffectView` blurs in both of its styles and has no setting for it, so `GlassLens` takes most of the blur out of the layers AppKit makes inside: 0.6 of the system's 5 stays behind the bars, where past 1 the bend can't be seen, and 2.5 behind words. That isn't public API: a macOS update may undo it, and then the glass is blurred and all else stays. It is set again whenever the pill changes, because AppKit puts its own values back. With Reduce Transparency the pill is smoked glass, switched while the app runs; with Reduce Motion the light round the bars stays still. Before macOS 26 the shade lies over the system's HUD blur.

Between dictations the pill is off the screen: the key starts a dictation, and the menu bar icon says what Musita is doing. When it has something to show it is 24 points tall, since much lower the bent edge can't be seen, and as wide as what it shows (58 while recording, 88 hands-free), 6 points above the Dock. A hands-free dictation adds a cancel and a done button, since no key is being held to end it; they are too small to aim at, so each answers for its end of the pill.

The menu bar icon is the same pill, drawn in code as a template image (`StatusIcon`): an outline holding a voice that trails off into dots, filled in while listening, three dots while the model loads, an exclamation mark if it failed, struck through when switched off. During a meeting it is the one icon in colour, the pill filled red around a white dot, and as wide as the others so nothing in the menu bar moves.

A click on the icon opens the panel (`MenuPanel`), a popover the system draws in glass. On it, one row of Liquid Glass buttons with their names always in view: meeting, chat (if the Claude app is on this Mac) and clipboard together on the left, the window on the right, which goes without its name when there is no room for all. There was a button to dictate into the panel, but the key does that already, and an off switch, which nobody pressed enough to earn a place; a button that is on takes its colour (the accent, or red for a meeting). Under them, a sheet of text to type, paste or dictate into, or the clipboard history. The state is already in the icon just above, so the panel says nothing while all is well; a line shows only when Musita is off (with a button to switch it on), loading or failed, or while it records a meeting, with its clock. Copy and clear appear under the sheet only when it has text; clearing asks nothing, and leaves an Undo in their place while the sheet is empty.

A right click opens a menu of what the panel doesn't hold: a line saying what Musita is doing, Open Musita, Settings (⌘,), What's New, the off switch and Quit. Meetings, chats and the clipboard are in the panel, and ⌃⌘V pastes the last dictation from anywhere. The icon has no tooltip: when macOS misses the pointer leaving the icon, a tooltip stays up, and every dictation, which sets it again, brings it next to the pointer over whatever app is there.

What's new after an update is one sheet, as Apple's apps tell it: a symbol, a few words and a sentence per feature, an arrow that opens the thing where it can be tried, and Continue.

The bars show how loud the voice is now, not a scrolling history: the level is taken in decibels and measured against the loudest heard lately, so a quiet microphone moves them as much as a loud one, and each bar eases towards its height at 30 frames a second with a little motion of its own. In silence they settle into dots.

The window is one sheet of regular Liquid Glass (`NSGlassEffectView`, or `NSVisualEffectView` before macOS 26) and has two layouts, chosen by its width. From 620 points (it opens at 860×540) a sidebar lies on the glass, with the app's mark, the panes by name, and the engine and Settings at the foot; the pane sits on a nearly opaque panel set into the glass, because glass is for the frame and not for reading through. The sidebar's glass has the window's own colour over it at 55 %, enough that grey names keep 4.5 to 1 over a strongly coloured desktop, and the pane's corners share a centre with the window's. Home greets by the clock, lists the dictations by day on cards with copy and delete under the pointer, and shows the numbers on a card beside them: words, words per minute, days in a row. Dictionary and Snippets get a heading and their rows on a card. Narrower than that the window folds into a title strip with the day's numbers, a rail of icons and the same rows without cards, down to 320×220.

Settings is the one pane with more furniture: four tabs (the chosen one a drop of glass) of faint cards, each row a glyph, a name, a line of small print and a control drawn to match: a key you click and then press to pick the dictation key, capsule switches for the choices of three or four, bare menus for the long lists. All of them are 22 points tall. Longer explanations live in tooltips. In the narrow layout only text goes in the title strip, because controls under a title bar don't reliably get clicks.

Sizes, corners and colours come from one short list (`Theme.swift`), measured against the system's own settings window: text in 11, 12, 13, 15, 22 and 26 points, with 10 for glyphs beside words; corners of 5, 8, 10 and 12; and one button, a grey capsule, in the accent colour only when it is the step the user is waiting on. Secondary text isn't the system's grey, which on glass falls to 3 to 1, but `Color.quiet`, solid with Increase Contrast. Lists have rows of 36 points in the wide layout and 26 in the narrow one. The notice about a call is made of the pill's glass, all its words white.

The app speaks Spanish or English: the one chosen in Settings or, until then, the one the Mac is in (English when it is in neither). Every visible string is written as `tr("español", "english")` (DictationCore), so both read as sentences where they are used; the window redraws and the menu bar is rebuilt when the choice changes.

Before a recording reaches the engine, `SilenceTrimmer` shortens every pause longer than 0.8 s to 0.4 s and trims the silence at both ends, judging speech by loudness against the recording's own background. The engine's time grows with the audio it is given, and long silence is where speech models invent text.

Loudness doesn't tell a breath or a knock from a word, and Cohere Transcribe writes "Thank you." or "Oh my god!" for them. So each piece also goes through Silero's voice-activity model (`VoiceDetector`), 3 s at a time until a voice turns up, and one without any isn't transcribed. It costs about 10 ms. The model goes by what it has heard so far and is easily wrong at the start of a recording, so it hears each stretch twice and only the second time counts. The threshold, 0.3, was chosen on the recordings of one user: of 235 pieces it leaves out 8, most of them a word or two made up from a noise. All 172 short words from synthetic voices at normal levels passed ("sí", "ya", "no"), and 1 of 105 made-up noises did. Two things can be missed: a single whispered word (11 of 43 simulated ones; whispered sentences all passed) and a voice no louder than the sound around it (of 144 stretches of dictation over a loud background, 142 kept with the voice 10 dB above it, 139 at 5 dB, 101 at the same level). Without the model, everything goes through as before.

A long dictation is transcribed while it goes on, in pieces of 20 to 30 s cut at pauses (`Chunker`). An engine takes the end of its audio for the end of a sentence, so a pause in the middle of one used to leave "o si es. Un una app". `SentenceCarry` keeps a piece only up to its last sentence end; the audio after it, 12 s at most, goes in front of the next piece and is heard again. With no sentence end near, the cut is at the longest pause, and the first word heard again gets back the capital or small letter it had. It goes by the engine's word times and punctuation, so it needs no rules per language. Meetings don't do this: a call's pieces are turns of two sides, each with its time. On 36 real dictations over 20 s with Cohere, nearly every wrong full stop at a cut went away (one stayed); Whisper, tried on 9, still leaves an odd join. The wait after the key is released grew from 0.19 to 0.25 s in one run and from 0.33 to 0.49 s in another with Cohere, and from 0.80 to 0.99 s with Whisper.

An e-mail address said aloud came back as a web address: Cohere Transcribe hears ".com" coming and writes "marta arroba gmail punto com" as "marta.gmail.com". The sign was heard, though: given only the audio around the join, without the ending, the same engine writes "marta arroba". So `SpokenAddress` has each such join heard again, in two short stretches, and it becomes an "@" only if its name comes right after the word before it. Those names are the one list per language here; a sign has one in each. "info arroba empresa.com", with the name written out, is joined without listening. Measured with Cohere on 74 sentences from synthetic voices in seven languages: 30 of 37 addresses right and all 37 web addresses left alone; in Spanish, Catalan, Portuguese and French none was missed. Of one user's kept dictations, the three addresses written with a dot came right and the one with two web addresses stayed as it was. It adds 0.13 s on average, 0.27 at most, to a piece with an address in it and nothing to the rest; with Whisper, 1.6 and 2.5 s. English is left as the engine writes it, "marta at gmail.com": "we met at gmail.com" is written the same.

`Stutter` takes out a small word said twice ("de de copyright", "send the the invoice"). The word tagger built into macOS says what kind of word it is: a repeated preposition, article or conjunction is a stumble, a repeated adverb or adjective is emphasis. Asked the same, Apple's language model was wrong nearly half the time (14 of 25 right), and Cohere's own "clean" transcript mode left eight of nine stutters in.

A Mac may not have the tagger's data for a language: GitHub's, just set up, had neither Spanish nor French, and there every Spanish and French stutter stayed in. `WordTaggers` asks macOS for what is missing, in the background and once per launch: when the app opens, when the settings change and after a dictation. The languages are the one chosen in Settings or, when it is detected, the Mac's preferred ones and that of what was just dictated. macOS downloads the data from Apple; on GitHub's Macs Spanish and French came in 5 s and worked without starting again. Until then, or if it can't, the repeated words stay in, and the log says so. Catalan isn't asked for: macOS has no tagger for it, and instead of saying so it never answers, which is also why a request without an answer in two minutes is written down.

`NameCheck` puts right names Cohere Transcribe misheard, with Whisper as a witness. It is off unless the user turns it on, in the guide or in Settings. Cohere can't be told which names to expect; Whisper can, but told them it also writes them over everyday words. So Whisper only settles doubts: a stretch that sounds like a name (from the dictionary, or one the user fixed before) and isn't a word for the spelling checker, or that the user has already fixed into that name. It becomes the name if Whisper, hearing the same audio, wrote the name between the same neighbouring words; nothing else of Whisper's text is used. Measured on 144 of one user's dictations, with 42 mentions of 11 names:

| | Names right | Names too many |
|---|---|---|
| Cohere and the dictionary | 24 | 1 |
| Any name Whisper hears goes in | 34 | 16 |
| Only over doubtful words (`NameCheck`) | 32 | 2 |
| The user's past fixes replaced as text, no Whisper | 34 | 9 |

The last two rows use only the fixes there were on the day of each dictation. The rule was chosen on these same recordings, and what was said is known only from the user's own fixes, so expect a little less. `NameListener` loads the model at the first doubt (about 1 s, 2 GB) and lets go of it after ten minutes without one. The parts of a long dictation are checked while it goes on; only the last one adds to the wait (0.9 s, in about one dictation in ten), and the text is pasted unchecked after 4 s. The kept recording and the edit watcher still get what Cohere wrote.

Glass refracts what is behind the window, so `--snapshot` can't draw it. `Musita --demo window` (or `window:settings:voice` for a pane and a tab), or `--demo pill:recording` (also `idle`, `handsfree`, `busy`, or any text as a message), or `--demo call` (or `call:end`), puts that piece on screen with sample data for a few seconds.

`--look` on the command line tries out another pill (`PillLook`), with the demo (`--demo pill:tour --look dot+glow`, where a click takes over) or with the app itself; nothing in Settings offers it and without it the pill is the one above, which is `dock+mid+halo`. Any other words start from `classic`. `glow` puts the icon's orange and pink light behind the pill, following the voice. `dot` makes it a round button of 20 points, a dot at rest, that widens only for words and, hands-free, for its cancel and done: for two seconds at the start and under the pointer (Escape cancels too). `float` is a round button of 26 points that is dragged and stays where it was left on each screen; it widens towards the middle of the screen, so the button itself doesn't move. It starts halfway up the right edge, where hardly anything is written, is see-through at rest, and when a dictation starts on top of the text cursor (asked for through Accessibility) it steps under that line until it ends. Where it is left goes in a preferences file of its own (`musita.pill-spots`), apart from the settings. `dock` is the even grey glass of the pill. `lens` makes any of them clear glass like the search bar of iOS: black at the top, and at the foot what is behind, sharp and mirrored by the edge; `glass` is the same with the system's blur; `mid` and `big` are 24 and 34 points tall; `halo` is the light round the bars and `halo-icon` the same in the icon's orange and pink. `left`, `right` and `sides`, which showed the voice as part of the notch, are set aside in `Island`.

The light lies over other apps' text, so it stops at 0.48 opacity. Reduce Motion keeps it still; Reduce Transparency takes it away. Changing its opacity through an animation made the window server three times as busy (41 % of a core against 14 %), because the screen then redraws 120 times a second; set with the bars, 30 times a second, it costs nothing that can be measured.

### Chat mode

A spoken conversation with a Claude Code session in the Claude app. `ChatFlow` is the state machine and holds no audio, keys or windows, so it is tested on its own; `ChatMode` listens, writes and speaks for it. Each phrase is cut at a pause of 0.9 s (`PhraseCutter`), transcribed, and either pasted into Claude's box or, if it is nothing but an order, obeyed (`ChatCommand`). Orders are a fixed list, never a model's guess.

Return is pressed only if the focused field can be read and is one of Claude's message boxes, which all have the same label (`MessageBox`); or, if that label ever changes, a text field that holds what was dictated. Anywhere else it could accept something Claude is asking permission for, so permissions and options are read aloud but answered by hand. What is sent is what the box holds, not what was dictated: the user may have edited it, or gone to another pane. The pill shows it for 1.5 s before, and if it changes meanwhile it is shown again. A phrase just pasted takes up to half a second to be in the box, so an order said in the same breath waits for it.

A message can also be sent with Claude's own button, which presses no key. The box is looked at twice a second, and when it empties, the message is looked for in the sessions: if one has it, it was sent; if not, it was deleted.

The answer comes from the file Claude Code keeps of each session (`ClaudeReplies`). The `Stop` hook is documented and the file isn't, but the hook means editing the user's Claude settings. All that is known of the format is in that one source file; if it changes, no answer is found and the chat says so. Replayed on 80 real messages, with up to eleven sessions going at once, it found the right answer to all of them. Messages to several conversations are followed at once; from the second one on, each answer starts with the name of its session.

What is read is made of the answer's own sentences (`SpokenReply.Gist`): the first two or so, one or two that Apple's on-device model picks by number, and the question at the end. Asked to write a summary instead, that model summed up five of eight real Spanish answers in English, said the opposite of one, and in another took a request in a draft e-mail for something the user had to decide.

The microphone is closed while the answer is read, and while Claude isn't in front. The chat ends by itself after five minutes without a word, or two hours waiting for an answer.

A message can be sent by being quiet instead of by saying so (Settings, off by default): 2.5 s after the last sound, or 4 s, and 2.5 s more if the phrase was left hanging (`ChatSilence`: it ends in a comma, or in a word like "pero" or "de", which costs nothing if it is wrong). It goes through the same 1.5 s on the pill, and talking calls it off. Nobody asked for that message to be sent, so it is held to more than one that was: the box must still have the last phrase, no key may have been pressed since it was said, and after deleting, pausing, saying no or leaving Claude it takes another phrase. In all those cases "enviar" still sends it.

### Learning from edits

`FieldWatcher` remembers the focused element after a paste and reads its value through Accessibility once a second, and once more when Return is on its way to the app (the event tap sees it first; chat apps empty the field on send). A message is often several dictations checked over once, before sending, so every dictation pasted into the same field is followed together (`EditWatch`, up to twelve): for each, the last reading that still holds most of it. The watch ends when the message is sent, when the user types in another field, or after fifteen minutes without a paste or a change; then `EditDiff` aligns each dictation with its reading by their common words and takes the runs of one to three words that were replaced by something that sounds alike. A word fixed in several places is one correction, but the text kept for training (`corrected`) has it in each of those places and no other, as the same word may be right elsewhere. If a dictation left the field without Return, the user may have been deleting it when it was last read, so a word that only lost letters at one end ("Matías" → "Mat") is not taken for a fix, and the recording isn't trained on.

"Sounds alike" is `SoundAlike`: a spelling-to-sound fold and an edit distance. On a dozen made-up pairs it told mishearings from rewordings every time, where Apple's on-device model, asked the same, got seven.

A correction is a pronunciation to learn, not a text rule. Replacing what the engine wrote breaks the word it is confused with, only works for spellings already seen, and leaves the engine as deaf as before; the sound is what tells the two apart, and it is in the recording. So `LearnedStore` keeps a note (`Learned.json`): what the engine wrote, what the user means, and the kept dictations where they said it. A note never changes a later dictation by itself; at most it makes `NameCheck` ask (below). The notes are for training on (next section).

The system's spelling checker sorts them. A correction to an everyday word gets no note, and neither does one typed without its accent ("sesion" where the checker would write "sesión"): a typo is never a name. A word with a letter drawn out ("Si" → "siiiii") is emphasis, not a correction. The note also says whether what was heard is a real word (`heardIsReal`). If it isn't ("Javespot", or a name split into words, "charge bee"), it can only have been the word meant, so training corrects it in every recording, even those the user left as they were; otherwise a mistake nobody fixed again would be taught as right. If it is (Matías / Mathieu), only the recordings where the user fixed it say so.

What the engine heard right and Musita changed, by the dictionary or a name on screen, teaches nothing when the user puts it back. A recording with other changes that can't be told from a rewording isn't linked to the note or trained on.

The note is taken at once and then announced: the pill says so with "Undo" and a line that runs out in six seconds. A click before then puts the notes back as they were and marks those recordings as not for training; the ✕ in the Dictionary pane does the same for a note's every recording. Nothing else does anything, so not looking is consent, and looking costs a glance. The watch ends as soon as a message is seen to be sent (Return, then the dictation gone from the field) so that the notice comes while the correction is still in mind; if the next dictation starts first, the notice waits for the pill to be free.

Matching names to the screen is a separate, experimental setting that does change the text: names are spelt as they are around the field. No recording tells "Mathieu" from "Matthieu"; the conversation does, and it beats what the user taught. `ScreenContext` reads outwards from the focused field, one text for each level of the window's tree, so the chat being written in comes before another one beside it and before the list of chats; in the first version, which started from the window, Claude's sidebar used up the whole allowance. `ScreenNames` then takes the nearest text with the name, and in it the spelling used most, since an earlier dictation may have left the wrong one there. A word is changed only if it sounds the same as a name there, the user has fixed it to that name before, or it is no word and is close to one. Two real names that merely resemble each other (Carla / Carlos) are left alone: the screen can't say which was meant. For the same reason a correction of one real name to another (Matías, meaning Mathieu) counts only if the conversation itself has the name. On 722 real dictations against five open chats, it changed 26 to 28 words, the doubtful ones checked in their sentence; the one mistake, a drawn-out word made short, is now left alone.

### Learning the user's voice

Off by default. `NightTraining` trains the engine dictated with, Cohere Transcribe or Whisper large-v3-turbo (`TeachableEngine`), on the kept dictations while nobody uses the Mac, and puts the result in use only if it measures better. What was measured first is in `training/spike/README.md`. Cohere: on 74 dictations, each transcribed by a model that hadn't been trained on it, errors went from 4.5 to 2.8 % of the words and the user's own words from 10 to 32 of 41, with general Spanish and English within 0.3 points.

Whisper is there for the languages Cohere lacks, Catalan above all, not because it measures as well. With Cohere's recipe it learned the voice but lost 0.8 points of English. Of five gentler ones, each with all of what it learned or 60 % of it, two passed the exam on 64 dictations, Catalan being where most failed: the decoder alone, at the very limit in Catalan, and the whole model, two rounds at half the rate with 60 % of it kept, which is the one used. Errors went from 9.7 to 8.4 % of the words and names from 4 to 6 of 11, with one made up: too little to tell from chance, and on another set untrained Cohere (5.4 %) did better than trained Whisper (6.9 %). Nobody's Catalan dictations have been measured, so there the exam is all there is to go by. It takes four times as long as Cohere, as Whisper hears every recording as if it lasted 30 s.

**Swift decides, Python only trains.** `NightRun` decrypts the recordings, picks them (`TrainingSet`) and writes them to `training/night/train.py`, which has the rest of what each engine needs in `cohere.py` and `whisper.py`, through a pipe (`SampleBlocks`), so neither audio nor text touches the disk or a command line; the key never leaves the app. `train.py` prints numbers, and of an error only its type and line, as its message could quote a dictation; what it writes to its error output is thrown away. Both programs the app starts end by themselves if it goes.

**What it trains on.** Dictations of up to 30 s, in Spanish or English, or in Catalan too with Whisper, that aren't in doubt, don't have a word drawn out or typed without its accent, and are half an hour old, so their fixes are in. A noted word that can only have been the one meant is put right in all of them. One in five, chosen by a hash of its id, is never trained on.

**The model** is built from the file the app dictates with, not from the 4 GB original: Cohere's GGUF has its large weights rounded to 8 bits, which cost nothing measurable, and the rest exact; Whisper's ggml file has them as they were published. What learns is a LoRA adapter (rank 16) on the attention and the decoder, and in Whisper on the encoder's other layers too, with 16 sentences per language read by strangers mixed in: four rounds at a learning rate of 1e-4 for Cohere, two at 5e-5 for Whisper. The adapter is kept, and each night goes on from it and adds it to the *original* weights, so rounding doesn't pile up; of Whisper's it adds 60 %, but keeps it whole. The batch normalisation is frozen: left to average, it drifted, and that isn't part of the adapter. The new file is a copy-on-write clone with only what changed rewritten: 280 of 1779 tensors in Cohere's, 232 in Whisper's, though those are 1.5 of its 1.6 GB.

**The exam** is `Musita --examine`, a process apart that loads each model in the engine the app uses, Whisper with its silences skipped and the dictionary's terms told to it, as when dictating: the original, the one in use and the new one, on the dictations left out and on 150 sentences in each language from FLEURS. `Exam.verdict` asks for no more wrong words than the one in use, more of the user's names, taking off those written where the text has something else, and at most half a point more errors than the original in each language. Those names don't rule a model out by themselves because the text is what the user pasted, which may hold a mistake they let go: against text checked by hand a trained model made up none, and against pasted text the first real one had 1, for 4 more right. General speech is held against the original because a little lost each night would never show against the night before.

**When.** `TrainingConditions`: plugged in, lid open, ten minutes without input, nothing keeping the screen on, the app idle, no low power mode or heat, and 6 GB to spare counting the app's own engine, which it lets go of first. While it runs it looks every second, and kills the program if someone is back; a program that keeps the screen on for an instant, as Chrome does to capture a page, is not someone. With enough new voice (30 min) it keeps the Mac awake for up to an hour after it was left; not all night. A training cut short starts again another time; a model that is trained and lacks its exam only needs the exam. The updater waits for it to end.

**The files** are in `Training/` in the support folder, left out of backups: `Pieces` (`TrainingPieces`: uv, which fetches Python and the packages, all of fixed versions and checked against checksums in the app; the model's description; the sentences), `New`, `Mine` (the user's model, with the original's file name, and its adapter) and `State.json` (dates, counts and the ids of the dictations a model waiting for its exam was trained on). Whisper has its own `New`, `Mine` and `State.json` in `Training/Whisper/`; Cohere, once the only one, keeps its in the open. `EngineLocator.tunedModel` gives the user's model if it was made from the original there is; if it doesn't load, the original is used until the app opens again. Once a new model is in place, the recordings it learned from are deleted, so the other engine can no longer learn from them: keeping them until both had would mean keeping them for good for whoever uses one.

**Practising a word** (`Practice`, `PracticeSession`). Sentences read aloud were what helped most: 24 of 41 words with dictations alone, 31 with sentences too. A noted word gets five at a time, out of 15 written to do for a person, a place or a company alike, so nobody is asked which it is; none comes back until all have been read. The engine in use hears each one: the words around the name have to be there, whatever it made of the name. The recording is kept as a dictation, marked as read aloud, so its text is trained on as it is. The ids are chosen so that the second of the five is always for the exam.

**Learned** is said by the exam: `Examiner` also counts name by name, giving numbers in the order the names were asked in, and `LearnedStore` keeps the result of the model that ends up in use. A word is learned if it was written right in every recording left out where it was said, often just one or two. Without such a recording it stays as it was; if the user fixes it again, or goes back to the original, the mark goes. What the original gets right isn't marked, as nothing was learned. The mark says which engine it is of (`LearnedPair.seen`): what Cohere has learned isn't shown while dictating with Whisper.

`Musita --train <folder>` tries a whole night in another folder, changing nothing; `cohere` or `whisper` after it picks the engine.

### Suggesting settings from measured waits

What the user feels is the wait between releasing the key and the text being ready, so that is what `DictationController` records for each dictation, with the engine's name and the part of it spent by `WordChooser`, in `PerformanceLog` (`Performance.json`, the last 60, timings only). `PerformanceAdvisor` takes the median of the last 20 with the engine loaded now, so switching engines starts its own count and one slow dictation after waking doesn't move it. Under 0.7 s the tier is full, over 1.5 s light, balanced between. Until five dictations are timed, memory decides instead (under 12 GB light, under 24 GB balanced), since the speech model and the system's language model both live in it.

A light tier suggests doing less: no screen-name matching, Whisper turbo over large-v3, Cohere over Whisper with 12 GB or more, Whisper turbo over Cohere below that (1.6 GB against 2.3 GB). A full tier suggests more: learning, then screen-name matching, then Whisper large-v3 when turbo answers in under 0.35 s. A slow language model (over 1 s per question) is reported on any tier. The two engine suggestions never point at each other on the same Mac, so they can't take turns. Settings → Voice shows the tier and the suggestions; one click applies a suggestion, and applied or dismissed ones aren't shown again. When the tier turns light, the pill says so once per suggestion.

### Choosing a style

Settings → Style offers four styles, for every app and for each app the user adds (`AppRules`): as spoken (the default), very formal, semi-formal and casual. With one of the last three, `Restyler` asks Apple's on-device model for the dictation in that style (greedy sampling, 5 s at most), `StyleCheck` tidies and checks what comes back, and the pill shows it in up to five lines. Return pastes the rewrite, Escape the dictation as spoken, and any other key, a new dictation or 30 s untouched pastes neither: the dictation goes to the history and ⌃⌘V pastes it.

A rewrite is never pasted unseen because none of the models tried is reliable enough. Twelve Spanish dictations, each in the three styles, were rewritten by Apple's model and by Qwen3.5 4B and 9B through MLX:

| | Apple | Qwen3.5-4B | Qwen3.5-9B |
|---|---|---|---|
| Very formal | 3–5 of 12 | 6–7 | 5–7 |
| Semi-formal | 10 | 8 | 9 |
| Casual | 10 | 10–11 | 8 |
| Median / slowest | 0.8 / 1.7 s | 1.0 / 1.6 s | 2.2 / 3.5 s |
| Extra disk / memory | none | 3 GB / 3.2 GB | 6 GB / 5.7 GB |

The misses read well and are easy to miss: "nos habéis cobrado de más" became "hemos cobrado", "échale un ojo" became "pásalo por alto", and the formal style made up "Estimado cliente" for a message to a friend. A bigger model didn't help, so the app uses the one it already has, and the user decides.

The instructions are in Spanish with four worked examples: written in English, they made the casual style translate to English. `StyleCheck.tidy` takes off a salutation or sign-off the dictation didn't have ("Estimada Marta, …" keeps "Marta, …"), and `StyleCheck.problems` refuses a rewrite that drops a figure or a name, changes the language, swears where the dictation didn't, or runs far longer; then the dictation is pasted as spoken. A rewrite that reads the same as the dictation is pasted without asking. The log notes the style, the time and the kind of problem, never the text.

The app that counts is the one in front once the text is ready, as that is where it is pasted. A website counts as its browser: telling WhatsApp Web from Outlook on the web would mean reading the page's address.

### Corrections said aloud

"Quedamos a las cinco, no, a las seis" is written "Quedamos a las seis". `SelfCorrection` does it with a rule and no model: the words people take something back with, set apart by commas; after them, a phrase that starts like one just before, by the word itself or its kind (`NLTagger`); and no verb between the two. When any of that is missing the text stays as it was. The words are listed for the seven languages the app offers; Spanish and English have been tried, and one sentence of each other but Portuguese.

| | Corrections put right | Other sentences spoiled |
|---|---|---|
| Apple's model writes the text without the slip | 11 of 23 | 16 of 24 |
| Apple's model points at the words, code deletes them | 13 of 23 | 0 of 24 |
| The rule | 21 of 23 | 0 of 24 |
| The rule, on sentences written after it | 17 of 20 | 0 of 22 |

On real speech: in 391 lines of dictations it changed one, the only correction in them. In 176,000 words of recorded classes it changed seven places, two or three of them wrongly. That is why it doesn't touch meetings, where the text should also be what was said. Said by a synthetic voice, 26 of 32 corrections came through with Cohere and 9 with Apple's engine, which leaves out the commas. A dictation it changed isn't kept for training, as its text is no longer all that was said.

### Changing a selected text by voice (tried and left out)

Select a text, say "make it more formal" or "translate it", see the result and accept it. Apple's on-device model was asked for 16 changes to texts it hadn't been tuned on: six came out right, five came back unchanged and five had mistakes that read well ("he quedado con Teresa" became "I have met with Teresa"). A preview doesn't help when the mistake is that easy to miss. Larger local models did no better at restyling (above).

### Drawn-out vowels

Say "síííí" and both engines write "Sí", however long it lasts. Showing Whisper examples ("Holaaaa") in its prompt works for the words shown and about half the time for others, and Cohere takes no prompt. So `DrawnOut` listens to the audio itself: a held vowel is a voiced sound whose spectrum hardly changes for far longer than speech needs. The engine's word times and the vowel's formants say which word and letter it was, as the times alone are off by up to a few tenths of a second. More seconds, more letters.

What is found is kept apart from the text and written into it last, so the dictionary, the snippets, the language model and the recordings kept for training all have the word as it is spelt. Taking a drawn-out word back by hand teaches nothing.

A sound counts from 0.9 s, in any word and any language. People also hold a vowel while they think of what to say next, and only how long tells the two apart: in 273 real dictations by one person (an hour, December 2026) the longest vowel held that way lasted 0.84 s ("crear"), and nothing is written drawn out any more. It used to be 0.7 s, or 0.5 s for a list of words people do draw out, with another of hesitations left alone: too low, and lists only serve the languages they are written in.

A hum isn't a vowel. The five longest sounds in those dictations, 0.85 to 1.12 s, were no voice but low noise in a pause, mostly at 50 Hz, as steady as a held vowel: one wrote "Españaaaaaa". So how loud a sound is gets measured without what is below 100 Hz, and a pause with a hum counts as silence.

With 116 vowels of those dictations made a second longer by repeating their middle, 76 were heard, 67 of them in the right word. The figures below are from before these changes. Measured on nine phrases by two synthetic voices, with a vowel made longer and its pitch and loudness moving as a real voice's do, and on 200 clips (about 40 minutes) of ordinary read speech in Spanish and English:

| | Cohere | Whisper |
|---|---|---|
| 1.5 s longer | 15 of 18 | 13 of 18 |
| 1 s longer | 13 | 14 |
| 0.6 s longer | 4 | 4 |
| Ordinary speech written drawn out | 1 of 200 | 1 of 200 |

Up to four times in eighteen the word next to it was drawn out instead ("muyyy guapa"), more often with Whisper, whose times are looser; the letter can also be another vowel of the same word. `musita-cli --drawn-out` shows what is heard in a recording. The word times cost Cohere nothing; Whisper has to write them among the words, which changes a word or a comma in one clip of ten and leaves its error rate as it was (2.84 % and 2.88 %), so they are only asked for when some app wants drawn-out vowels.

### Assistants ask the app, and the app asks the user

`musita-mcp` changes nothing itself. The app keeps the history, the learned words and the clipboard in memory and would write over a file changed under it, and most settings only count once the app is told. So the server passes each request to the open app over a socket in its folder that only this user can open (`AssistantChannel`), a line of JSON each way, and `AssistantDesk` does it with the functions the window's own controls use.

The same socket tells what the app is doing (`read_state`), which no file says: only that it is recording or loading, never the words. That takes either switch, to read or to control, as stopping a meeting starts by knowing there is one. With both off, the app doesn't even listen.

Reading the clipboard history has a switch of its own. Someone who lets an assistant read their dictations hasn't thought of what they copy in other apps, which is where passwords and other people's data are. The server reads the file itself, so it works with the app closed, and leaves out what is past the time the user keeps, which the app only deletes while open.

Changing things is off until the user turns on *Control Musita*, apart from letting assistants read. Some things then still wait for a click on a notice at the top of the screen, and no answer is a no: recording, keeping more, deleting, downloading, and adding a snippet or a correction. An assistant reads meetings, mail and web pages, any of which can carry a sentence written to be obeyed, and its own app may have been told not to ask any more. A snippet is on the list because it is typed wherever its words are dictated, a terminal included. Which settings ask is in `AppSetting`, next to what each one means, so that a new one has to say.

Its own permissions, the update branch (what code is built and run) and the extra dictionaries (what files are read) can't be changed this way at all. Any program the user runs can write to the socket, as it can already write to the preferences; the questions are what stands between one and the microphone.

### What is kept

Audio is held in memory until transcribed and not saved, unless the user turns on *Keep my voice for training* (off by default). Then `VoiceStore` keeps each dictation in `Voice/` in the support folder: the audio as 16-bit samples with what the engine heard, what was pasted and the words fixed by hand, one AES-GCM file each, encrypted with a key kept in the login Keychain. The key goes through macOS's `security` tool: the Keychain ties a key to the exact build of a self-signed app, so reading it directly made macOS ask again after every update, and nothing was kept until someone answered. The cost is that any program the user runs can read it the same way. When a recording can't be kept the pill says so, once per launch. The folder is readable by the user only and left out of backups; files go after 14 days or, oldest first, past 2 GB, and turning the setting off deletes them and the key. They are for learning the user's voice, and are deleted once a model that learned from them is in use. Dictated text goes to `History.json` in the app's support folder, readable by the user only, capped at 1000 entries; the user can limit it to 30 days or 24 hours, or turn it off, which deletes the file. The log has durations, character counts, app names and errors only; what went wrong is marked `ERROR`. What `FieldWatcher` and `ScreenContext` read is compared in memory and dropped; `Performance.json` holds only durations and engine names. `Learned.json`, also readable by the user only, holds just the word pairs and, for each, the ids of the kept dictations it was said in.

## Limits

- Text appears after you stop speaking, not while you speak. No engine is used streaming.
- Cleanup is rule-based. It does not rephrase, and it does not follow instructions such as "make this formal"; restyling is a separate, optional step that always asks first.
- A restyled dictation longer than five lines of the pill is cut off in the preview.
- ⌘V is sent as the key in the V position of a QWERTY layout.
- Reading aloud sounds as good as the voices macOS has: the ones it comes with are plain, and better ones are up to the user to download. Apps can't use Siri's.
- Learning needs the permission to control other apps, a text field that Accessibility can read, and at least two words dictated. What is learned changes nothing until the model is trained (*Learn my voice*, for Cohere Transcribe or Whisper large-v3-turbo on 16 GB), but for the names `NameCheck` settles. Matching names on screen works best on macOS 26 with Apple Intelligence on, and restyling needs both.

## Next

- Measuring what Whisper learns from someone who dictates in Catalan.
- A style per website.
- Telling the people apart in audio files too, for the assistants (`musita-cli --speakers` already does).
- Partial text while speaking, with a streaming model.
- A more natural voice for reading aloud, inside the app (Kokoro ran in Python until December 2026).
- A version signed with an Apple account and a Homebrew cask (see `releasing.md`).
