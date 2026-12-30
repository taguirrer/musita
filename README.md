# Musita

**Free, open-source voice dictation for macOS that never leaves your Mac.** Hold a key, speak, release: the text appears where your cursor is, in any app. Speech is transcribed on your own machine by Cohere Transcribe or OpenAI Whisper. No account, no subscription, no cloud.

It was made for the most private transcription possible, above all in meetings, and because many services charge every month for work a Mac with Apple silicon already does by itself, fast and for free. It is a local alternative to cloud dictation services such as Wispr Flow. The first time it opens it helps you download a model; after that, nothing leaves your Mac.

<img src="docs/images/home.png" width="480" alt="Musita's window: the day's numbers and the history">

## Features

- **Talk with Claude.** Press **Chat** in the menu bar panel and speak: each phrase is written in your Claude Code session (in the Claude desktop app) as you pause. Say *"send"* and it is sent (or choose in Settings to send it by going quiet); when Claude answers, Musita reads you the gist. Also: *"delete that"*, *"pause"*, *"resume"*, *"repeat"*, *"read it all"*, *"end chat"*, or the same in Spanish, each said on its own. The dictation key hushes the voice. It never answers Claude's permission prompts: you do, on the screen. Needs the [permission](#permissions) to paste for you.
- **Dictate anywhere.** Hold the dictation key (Right Command by default; in Settings, click it and press any key to change it) and talk; release and the text is pasted at the cursor, or left on the clipboard for you to paste if you'd rather not give the [permission](#permissions) that takes. Tap the key twice, or click the small line at the bottom of the screen, to dictate hands-free until the next press. Escape cancels.
- **Never lose a dictation.** If the focus isn't on a text field, the text is left on the clipboard and Musita says so. ⌃⌘V pastes the last dictation again, anywhere.
- **Three local engines.** Start with nothing to download: on macOS 26 Musita can use the speech model macOS comes with. Or download Cohere Transcribe through [transcribe.cpp](https://github.com/handy-computer/transcribe.cpp) and Whisper through [whisper.cpp](https://github.com/ggml-org/whisper.cpp), both on the GPU. The model stays loaded, so a sentence comes back in a fraction of a second.
- **Your words.** A dictionary lists the names and jargon to prefer and fixes what the model mishears (`ChargeB → Chargebee`).
- **Learns how you say it.** Fix a word by hand after dictating and Musita notes that this is how you pronounce it: `Javespot → HubSpot`, with the recording, to train the model on your voice. It makes no text rules.
- **Learns your voice while you're away.** With **Settings → Learning → Learn my voice** on (off by default; Apple chip and 16 GB), Musita trains the engine you dictate with, Cohere Transcribe or Whisper large-v3-turbo, on your dictations when nobody is using the Mac, and stops the moment you touch it. The new model has to get you right more often, on dictations it never saw, and be no worse at general Spanish and English, nor at Catalan with Whisper; otherwise it is thrown away. See [Learning your voice](#learning-your-voice).
- **Names, checked twice.** Turn on **Settings → Learning → Check names** and, when Cohere Transcribe writes something that looks like one of your names, Whisper hears that stretch again knowing them, and the name goes in only if it hears it right there.
- **A guided start.** The first time, Musita suggests an engine for your Mac (the one in macOS 26, Cohere Transcribe, 2.4 GB, or Whisper large-v3-turbo, 1.6 GB), lets you try a dictation, and then offers to paste for you, which takes a permission you can skip. A download goes on where it was if the connection drops or you quit, and is checked against its checksum. Features with a model of their own (live words, Whisper large-v3) download it when you turn them on, and only turn on once it is here: the switch shows the bar, the megabytes and a ✕ to cancel.
- **Live words.** While you speak, a light Whisper model (tiny, base or small) writes the last five words above the pill; the pasted text still comes from the main engine. Turning it on in Settings → Voice downloads Whisper base (148 MB) the first time.
- **Menu bar panel.** Click the icon for a row of glass buttons (meeting, chat, clipboard; the window at the other end) over a text sheet you can type, paste or dictate into with the key. Right-click for a short menu: the window, Settings, What's New, the off switch and Quit.
- **Clipboard history.** Text, images and files you copy sit in the history next to the dictations, each with its icon, and a filter shows all, only dictations or only copies. Hold the dictation key and press ← → to pick one; let go to paste it (this takes the optional permission). What password managers mark as concealed is skipped.
- **Meetings.** The meeting button records with no pill on screen: the icon turns red and the panel shows how long it has been going. Audio already transcribed is dropped as it goes. During a call (Teams, Meet, Zoom, FaceTime…) it also records what the call's app plays, so the others are transcribed even if you wear headphones, and the transcript has a line per turn: `[0:12:05] Others: …`. Turn on **Settings → Voice → Tell people apart** (a 109 MB model) and it says `Person 1`, `Person 2`… instead, in a meeting in a room too; it doesn't know who they are, and with four or more it may count somebody twice. **Settings → Voice → Audio in meetings** changes it to everything the Mac plays, or the microphone only. When a call starts, a notice at the top of the screen says that it will be transcribed, and 10 seconds later it is unless you cancel; when it ends, the recording stops 10 seconds later unless you say to keep going. **Transcribe calls**, in the same place, turns that off.
- **From your AI.** Ask ChatGPT or Claude to *"transcribe the audio in Downloads with Musita and sum it up"*, or what was decided in last week's meeting: Musita is a local MCP server for them. See [Use it from an AI assistant](#use-it-from-an-ai-assistant).
- **Off switch.** **Switch Musita Off**, in the right-click menu, unloads the engines and stops the hotkey and the clipboard history until you turn it back on, there or in the panel.
- **Turns the volume down.** With *Lower the volume a little while dictating* on (Settings), the Mac's volume fades down while you speak, to about two thirds as loud, and back to where it was when you stop, whatever is playing: Spotify, Music, Tidal, a video in the browser. No permission needed. Move the volume meanwhile and it stays where you put it. In a chat it goes down while you speak and while the answer is read, and back up while Claude works. It doesn't change during meetings, and outputs with no volume of their own (some HDMI screens and audio interfaces) stay as they are; Settings tells you when yours is one.
- **Read aloud.** The speaker under the panel's sheet, and next to each copied text, reads with the voices macOS has: offline, with nothing to download. It picks the best one for the text's language and your region. For a more natural one, download an enhanced or premium voice in System Settings › Accessibility › Read & Speak (**Settings → General → Read aloud** takes you there); Musita uses it by itself. `Musita --say "text"` does the same from the terminal.
- **What's new.** After an update, the first launch shows one sheet with what it brings: a symbol and a sentence per feature, and an arrow that opens the real thing. It shows once; the menu's "What's New…" brings it back. Each release is an entry at the top of `Sources/Musita/NewsCatalog.swift`.
- **A style per app.** In Settings → Style, choose how dictations are written in each app: as spoken, casual, semi-formal or very formal. Apple's on-device model does the rewriting and the pill shows it first: Return pastes it, Escape pastes what you said. It is never pasted unseen, because small models sometimes change the meaning. Needs macOS 26 with Apple Intelligence. A website counts as its browser.
- **Siiiii, as it sounds.** Hold a vowel and it is written drawn out, in the apps you choose (Settings → Style). Works with Cohere Transcribe and Whisper and needs no language model.
- **Snippets.** Say "my email" and your address is typed.
- **Tuned to your Mac.** The first-run guide looks at the chip, the memory and the free disk space and switches on what fits, which you can change right there. Later, Musita times how long the text takes after you release the key and, in Settings → Voice, suggests lighter settings on a slow Mac (Whisper turbo, no screen-name matching) and richer ones on a fast one (learning, screen-name matching, Whisper large-v3). One click applies a suggestion; only timings are kept.
- **History and statistics.** Search, copy or delete past dictations; see how many words you dictate and how fast.
- **Any microphone.** Follow the system's input or pick one, such as a headset next to an audio interface. Settings shows each input's level live, and the pill says so when the microphone gives no audio at all.
- **Clean text.** Filler sounds and stutters ("de de", "the the") are removed, and "new line" / "nueva línea" / "new paragraph" / "punto y aparte" become line breaks.
- **Correct yourself aloud.** "Let's meet on Tuesday, no, on Thursday" is written "Let's meet on Thursday". Pause briefly as you correct yourself; when in doubt the text is left as you said it. Not in meetings. **Settings → General → Understand corrections** turns it off. It hears more of them with Cohere Transcribe than with Apple's engine.
- **Your clipboard is restored** after a paste into a text field, and such dictations are marked so clipboard managers skip them.
- **Private by construction.** The app only downloads: the models you ask for, its own updates and, if you turn on *Learn my voice*, what training takes. macOS may also fetch, from Apple, the language data that finds repeated words and, if you use Apple's engine, its speech model for your language. Musita never uploads anything. Audio lives in memory for the length of a dictation and isn't saved, unless you turn on *Keep my voice for training*; those recordings stay on your Mac. The history is a file on your Mac that you can limit or turn off; the log records timings, never text.

| Engine | 10 s of speech (M5) | Model in memory | Vocabulary hints | Languages |
|---|---|---|---|---|
| Cohere Transcribe 2.0 (Q8) | ~0.2 s | 2.3 GB | No (corrections only) | 14, including Spanish and English |
| Whisper large-v3-turbo | ~0.6 s | 1.6 GB | Yes | ~100, including Catalan |
| Apple (macOS 26) | ~0.2 s | Held by macOS | No (corrections only) | One at a time: Spanish, English, French, German, Italian or Portuguese |

## Requirements

- **macOS 14.2 or later**, Apple Silicon. Tested on macOS 27.
- **To build: Xcode 26 or later**, or its Command Line Tools. The window and the pill are Liquid Glass, which older SDKs don't have, so an older Xcode fails to compile; the fix is a newer Xcode, not a change to the code.
- About 4.5 GB of disk for both downloaded engines and their models, 1.7 GB for Whisper alone, and next to nothing for Apple's.

## Install

Musita is in beta. Apple hasn't checked it yet, so macOS blocks it the first time:

1. [Download the beta](https://github.com/taguirrer/musita/releases/tag/beta) (the `.dmg` file), open it and drag Musita to Applications.
2. Open it from Applications and close the warning with **Done**, without moving the app to the Trash.
3. In System Settings › Privacy & Security, scroll down to **Security** and click **Open Anyway**. The button is there for an hour after you try to open the app.

Do this only if you trust where it comes from; the other way is to build it yourself, below. After that it keeps itself up to date.

### From source

```bash
git clone https://github.com/taguirrer/musita.git
```

```bash
cd musita && scripts/install.sh
```

The script checks the requirements above and stops with a message if one is missing. Then it creates the signing certificate (see [Permissions](#permissions)), builds the app into `~/Applications` and opens it. It can be run again; each step skips what is already done.

Both engines, whisper.cpp and transcribe.cpp, go inside the app: the build downloads the frameworks their projects publish (78 MB, pinned by checksum in `Package.swift`), so there is nothing else to install.

The app's window does the rest: it downloads the model you choose and asks for the [permissions](#permissions), which can't be scripted.

To do the steps by hand instead:

```bash
scripts/make-cert.sh
```

```bash
scripts/build-app.sh --install
```

### Updates

This is how a Musita built with `install.sh` keeps up. One that was downloaded looks for new versions on GitHub every six hours with [Sparkle](https://sparkle-project.org), takes only those signed with Musita's key, and installs them when you aren't dictating. The same switch in Settings turns either off.

The app keeps itself up to date from the checkout it was built from, so keep that folder where it is. `scripts/build-app.sh` records the folder and the commit in the app's `Info.plist`; on launch and every four hours the app fetches `origin/main` there, and when it has new commits:

1. fast-forwards the checkout (`git merge --ff-only origin/main`),
2. runs `scripts/build-app.sh` in the background while you keep dictating,
3. waits until no dictation is under way (and none for a minute and a half) and you aren't still fixing the last message by hand, then runs `scripts/build-app.sh --install-only`, which asks the app to quit (it saves what it learned first), replaces `~/Applications/Musita.app` and opens the new version. It is signed with the same `Musita Dev` certificate, so Microphone and Accessibility stay granted.

While a new version is being built or waits to install, the menu bar icon has a dot and the panel says so; right before the app closes the pill says "Updating Musita…". It comes back with the window where it was, if it was open, and the pill says which version it now is.

It leaves the checkout alone if it isn't on `main`, has uncommitted changes to tracked files, or has commits `origin/main` doesn't; to work on Musita, use another clone or a worktree. If the build fails, the running app stays, the pill says so, and that commit isn't tried again until a newer one arrives or you click **Check for updates now**. Both the switch (**Update automatically**, on by default) and the button are in Settings → General. What git and the build print goes to `~/Library/Logs/Musita-update.log`; each step is noted in `~/Library/Logs/Musita.log`.

Fetching uses your git credentials without asking for anything: a clone over SSH needs a key the SSH agent already has (or one without a passphrase).

### Engines

Cohere Transcribe and Whisper each need a model file. The window downloads the one you pick the first time, and Settings → Voice the others (the menu marks the ones still to download with ↓), into `~/Library/Application Support/Musita/Models`. On **Auto**, Musita uses Cohere Transcribe when its model is there, then Whisper, and with neither, the engine in macOS 26.

To download them without the app, for `musita-cli` for example:

```bash
scripts/download-model.sh
```

```bash
scripts/download-cohere.sh
```

The first gets Whisper large-v3-turbo and the voice-activity model; the second, Cohere Transcribe, into `~/.local/share/asr/models`, where the app finds it too. Models already in `~/.local/share/whisper` are also found.

To keep the Cohere model in another folder, set it before running the script, which downloads there too; the model goes in its `models/`:

```bash
defaults write io.github.taguirrer.musita asrHome /path/to/asr
```

`MUSITA_ASR_HOME=/path/to/asr` does the same for one run of a script or of `musita-cli`.

Check what Musita finds, and try an engine on a recording, without the app:

```bash
swift run musita-cli --doctor
```

```bash
swift run musita-cli --engine whisper --language es recording.m4a
```

### Permissions

Musita needs one permission, and works better with a second one. It asks for a third the first time you record a meeting during a call:

- **Microphone**, to hear you. The microphone is open only while you dictate, during a chat with Claude in front, and while Settings › Voice shows the inputs' levels (measured, never recorded).
- **System & App Protection Override** (called **Accessibility** before macOS 27.3), optional, so that Musita pastes for you. The guide offers it last, and it is in **Settings → General → Paste for you**.
- **System Audio Recording**, to hear the others in a call. Only the call's app is recorded, unless you choose otherwise, and only during a meeting. If you deny it, your voice is still transcribed. It is under *Screen & System Audio Recording* in System Settings.

| | Without the second permission | With it |
|---|---|---|
| Dictation key, double tap, Escape | Yes | Yes |
| The text | Left on the clipboard: paste with ⌘V | Pasted at the cursor |
| ⌃⌘V | Copies the last dictation again | Pastes it |
| Learning from your fixes, names on screen | No | Yes |
| Clipboard history with the dictation key and ← → | No (use the menu bar panel) | Yes |
| 🌐 as the dictation key | Also does what macOS has it do: set it to *Do Nothing* | Kept from macOS |

When you turn it on, macOS asks which apps Musita may control. **Override System Protections**, the button on the left, covers them all; **Choose Apps** covers the ones you pick, and elsewhere the text is left on the clipboard. With the first, macOS shows a red warning with everything the permission would allow, photos, mail and passwords included. Musita uses it to see the keys go by (`HotkeyMonitor`; what you type isn't kept), to press ⌘V (`Paster`), and to read the text field and the window you dictate in (`FieldWatcher`, `ScreenContext`). It doesn't open your photos, your mail or your browsing history.

Without it, macOS tells Musita when a modifier key goes up or down and how many keys have been pressed, but not which ones (`KeyWatcher`).

The window opens by itself until there is a model and a microphone; later, open it from the menu bar icon. While it is open, Musita also has its menus at the top of the screen and its icon in the Dock.

Builds that aren't signed with a stable certificate are treated as a new app after each rebuild, so macOS asks again. To avoid this, `scripts/install.sh` runs `scripts/make-cert.sh`, which creates a self-signed code-signing certificate named `Musita Dev` in your login keychain, which `scripts/sign.sh` then uses automatically. Grant the permissions one more time after the first build signed with it; from then on they stay.

## Dictionary

Edit it in the window's **Dictionary** pane, or by hand: it is a Markdown file, `~/Library/Application Support/Musita/Dictionary.md`, read again before each dictation.

```markdown
## Terms
- Tanot
- Chargebee · billing

## Corrections
- ChargeB; Charge B → Chargebee
- Javespot → HubSpot
```

- A **term** is a name to prefer. Whisper takes these as a hint; Cohere Transcribe has no such hint, so Whisper can check its doubtful words (see below).
- A **correction** replaces what the model mishears. It works with every engine, on whole words, in any case. List only variants that aren't ordinary words.
- Text after ` · ` is a note.

### Learning from your edits

After a paste, Musita watches the text field until you send, move to another field or leave it for fifteen minutes, and compares what you send with what it wrote, every dictation in the message included. Only a word replaced by one that sounds like it counts; rewording a sentence teaches nothing.

What it takes note of is a pronunciation, not a replacement: "when I say *HubSpot*, the model hears *Javespot*". The note points at the recordings where you said it, which is what the model is trained on. It never replaces a word by itself. Until the model is trained the word may come out wrong again, unless *Check names* puts it right; you can also add a correction to the dictionary yourself.

| What you fixed | What happens |
|---|---|
| A non-word (`Javespot` → `HubSpot`) | Noted for training. In the other recordings too, `Javespot` is taken to be `HubSpot`. |
| A real word or name (`Matías` → `Mathieu`) | Noted for training, for the recordings where you fixed it only: elsewhere `Matías` may be right. |
| An ordinary word (`cuenta` → `cuentas`) | No note, but the recording is trained on with your text. |
| A word drawn out (`Si` → `siiiii`) | Nothing: it is the same word. |

The recordings are only there with **Settings → Learning → Keep my voice for training** on. Without it the note is taken, marked *no audio*, and there is nothing to train on. Recordings last 14 days; the note stays.

Whenever something is noted the pill says what (`Noted for training: Matías → Mathieu`) while a line under the words runs out for six seconds. Click the pill before it does and it isn't learned, nor is that recording trained on; leave it and it stands. In a chat this appears a moment after you send the message.

The Dictionary pane lists the pronunciations noted, each with its recordings; hover one to stop learning it (✕).

**Practise**, next to each, gives you five sentences with the word to read aloud, which teaches it far better than waiting for it to come up. It needs *Learn my voice* on. Press **Record**, read, press **Done**: Musita checks that what it heard is the sentence and keeps the recording with your dictations, encrypted and for as long as them. One of the five is never trained on: it tells whether the word was learned. After a training, a word that your model wrote right every time in recordings it hadn't been trained on is marked as **learned**; otherwise the pane says how many it got (*gets 1 of 3*). Fix it by hand again and the mark goes.

#### Learning your voice

**Settings → Learning → Learn my voice** trains the engine you dictate with on the dictations kept, your fixes included. That can be Cohere Transcribe, in Spanish and English, or Whisper large-v3-turbo, in Spanish, English and Catalan; large-v3 and Apple's can't be trained. Turning it on downloads what it needs, about 1 GB (Python with PyTorch, in a folder of its own, and some 500 sentences read by strangers), and keeps your voice from then on. Then, by itself:

1. It waits for half an hour of new dictations, and for the Mac to be left alone for ten minutes, plugged in, with the lid open, enough free memory and no film or call on the screen.
2. It lets go of its own engine and trains, leaving out one dictation in five: for a few minutes with Cohere Transcribe, for about three quarters of an hour with Whisper. Touch the keyboard or the mouse, unplug the Mac or close the lid and it stops within a second or two, and dictation comes back as soon as the engine has loaded.
3. The new model transcribes the dictations left out and the strangers' sentences, and so do the one in use and the original (a few minutes, or some twenty with Whisper; if you come back, this part alone is left for another time). It is used only if it gets more of your names right (counting against it those it writes where you didn't say them) and no more words wrong than the one in use, and is no more than half a point worse than the original in each language it is trained in.
4. If it is used, the dictations it learned from are deleted. If not, they stay for the next try, for their 14 days at most.

The pane says what it is waiting for and how the last training went. **Use Original…** goes back to the model you downloaded, which is never changed. Turning the switch off deletes the download, and what was learned stays in use. The trained model takes 2.4 GB of disk, or 1.6 GB if it is Whisper's.

Each engine learns on its own. Change to the other and it starts from what it had learned itself, with the dictations still kept; those one has learned from are gone. On the only voice measured, Cohere Transcribe learned much more than Whisper, so in Spanish or English it is the one to choose. Whisper is for those who dictate in Catalan, where how much it learns hasn't been measured: the exam is what tells. *Check names* always asks the Whisper you downloaded.

Some apps don't let their text fields be read (terminals, some web apps); there Musita learns nothing. Electron apps such as Claude only show theirs when asked, so Musita asks when a dictation starts; the first one after opening such an app may still go unwatched. **Settings → Learning** turns all of this off, and has an experimental switch to also match names you never taught to the ones on screen.

Other files in the same format can be added:

```bash
defaults write io.github.taguirrer.musita extraDictionaries -array "/path/to/glossary.md"
```

### Checking names

The first-run guide offers it, switched on where the Mac has room. With *Check names* on, Cohere Transcribe as the engine and Whisper large-v3-turbo (or large-v3) on the Mac, Musita looks in each dictation for words that may be a misheard name: those that sound like a term in the dictionary or a name you fixed before and aren't a word in any language, and those you have already fixed into a name by hand. Only then does Whisper hear that stretch, told your names, and only a name it hears in that very place goes into the text. A doubt adds about a second when it is in the last part of the dictation, and up to four seconds the first time, while the model loads. Whisper takes about 2 GB of memory and is let go after ten minutes without a doubt.

**Settings → Learning → Check names** turns it on or off, and downloads the model (1.6 GB) if it is missing. Meetings and files transcribed for an assistant aren't checked.

## Use it from an AI assistant

The app carries `musita-mcp`, a [Model Context Protocol](https://modelcontextprotocol.io) server that an assistant on this Mac starts by itself. In **Settings → Privacy**, turn on *Use from ChatGPT* or *Use from Claude*, then quit and reopen that app. The switch adds Musita to the assistant's own configuration file (`~/.codex/config.toml`, shared by the ChatGPT app and Codex, or `claude_desktop_config.json`) and takes it out again. For Claude Code:

```bash
claude mcp add --scope user musita -- ~/Applications/Musita.app/Contents/MacOS/musita-mcp
```

Any other client that starts local (stdio) servers works with that same path. The ChatGPT and Claude websites can't start programs on your Mac, so they can't use it.

| Tool | What it does |
|---|---|
| `list_meetings` | Lists the meetings in the history, or those that mention some words, between two days |
| `read_transcript` | Reads a meeting or a transcribed file, in parts when it is long |
| `list_audio_files` | Finds the recordings in a folder, `~/Downloads` by default |
| `transcribe_audio` | Transcribes an audio or video file with the engine, language and dictionary set in the app |
| `list_dictations` * | What you dictated, by words, app and days |
| `read_vocabulary` * | The dictionary, the snippets and the words learned from your corrections |
| `read_statistics` * | How much you dictate, into which apps, and how long you wait for the text |
| `read_settings` * | What every setting is set to |
| `read_log` * | What Musita noted as it worked, or only what went wrong |
| `read_state` * | What Musita is doing now: recording, a meeting or a chat, the engine loaded, downloads, updates and what stops it from working |
| `read_clipboard` ‡ | The clipboard history: text, images (their size and file) and files (their paths) |
| `change_setting` † | Changes a setting |
| `set_app_style` † | Gives an app a style of its own, or takes it away |
| `edit_dictionary` †, `edit_snippets` † | Add, change or remove a word or a snippet |
| `ignore_learned_word` † | Has Musita not learn a word noted from your corrections |
| `delete_from_history` † | Deletes dictations or meetings |
| `control_musita` † | Starts or stops a meeting or a chat, goes back to the original model, opens the window |

\* Only with **Settings → Privacy → Read my dictations too**, off until you turn it on. It is one switch for every assistant connected, and counts at once.

‡ Only with **Settings → Privacy → Read the clipboard history**, a switch of its own, off until you turn it on. It is everything you copy in any app: what password managers mark as concealed isn't in it, but a password copied from anywhere else is. An assistant can't copy, paste or delete anything there.

† Only with **Settings → Privacy → Control Musita**, also off until you turn it on, and with the app open, as the app is what does it. Before it records, keeps more of what you say or copy, deletes, downloads a model or adds a snippet or a correction, Musita asks you itself, at the top of the screen, and without an answer in 45 seconds nothing happens. The rest is done at once and the pill says so. An assistant can't change its own permissions, the update branch or the extra dictionaries.

- It works with the app closed, except `read_state` and what changes something. It loads its own copy of the model (about 2 GB) for the first file and lets go of it after two minutes unused. An hour of audio takes a minute or two with Cohere Transcribe on an M5.
- M4A, MP3, WAV, AIFF, FLAC, OGG, Opus, MP4 and MOV work; WebM and MKV don't. Speakers aren't told apart in files, only in meetings recorded with Musita.
- Meetings are there for as long as **Settings → Privacy → Keep history** says; with it off, they can't be read.
- A file's transcript isn't saved: it lasts until the assistant closes the server.
- The first time, macOS may ask whether the assistant's app can open Downloads.
- **What leaves the Mac:** the audio doesn't. The text the assistant reads goes to whoever runs that assistant. It has no tool to read the recordings of your voice.

## Where the text goes

| The focus is on… | What Musita does |
|---|---|
| A text field | Pastes, then puts back what was on the clipboard. |
| Something that isn't text (a button, a file list) | Doesn't paste. The text stays on the clipboard and the pill says so. |
| An app that doesn't say (some web and Electron apps) | Pastes, and also leaves the text on the clipboard in case nothing took it. |

## How it works

See **[Design](docs/design.md)** for the architecture and the measurements behind it.

```bash
swift test
```

## Privacy

Musita only touches the network to download: the models you choose, from Hugging Face; its own updates, which you can turn off in Settings → General; and, if you turn on *Learn my voice*, what training takes, from GitHub, the Python Package Index and Hugging Face. Nothing is ever sent: no audio, no text, no statistics. The exception is yours to make: an AI assistant you [connect](#use-it-from-an-ai-assistant) gets the text it asks for. `scripts/download-model.sh` fetches the same files by hand.

To take out repeated words, Musita uses the grammar data macOS has for each language. If yours is missing, it asks macOS for it, and macOS downloads it from Apple; all Musita gives it is the name of the language.

Learning, if you let Musita control other apps, reads the text field you dictated into, and the names in its window, through Accessibility. That text is compared in memory and dropped; only the corrected word pairs, with which recordings they are in, are saved to `Learned.json` next to the history. Password fields are never read. Names are matched to the ones on screen by comparing letters, with no model involved.

A chat with Claude reads, on this Mac, the files Claude Code keeps of your sessions (`~/.claude/projects`) to find the answer to what you sent. It keeps nothing of the answers; what you send goes to Anthropic, as when you type it, and to Musita's history.

Audio isn't written to disk unless you turn on **Settings → Learning → Keep my voice for training** (off by default): then each dictation's audio and final text are kept in `~/Library/Application Support/Musita/Voice/`, encrypted with a key in your Keychain (which keeps them from other accounts and from anyone with a copy of the disk, not from programs you run yourself), out of Time Machine backups, and deleted after 14 days, past 2 GB, or when you turn it off. With *Learn my voice* on, those a new model has learned from are deleted as soon as it is in use. Training reads them in memory: no audio or text is written anywhere else. The trained model stays in `~/Library/Application Support/Musita/Training/`, out of Time Machine backups; it is made from your voice, so treat it as yours. Dictated text is kept in `~/Library/Application Support/Musita/History.json`, and what you copy in `Clipboard.json` (images as PNGs in `Clipboard/`), readable by your user only; the clipboard history follows the same retention and turns off in **Settings → Privacy**. In **Settings → Privacy** you can keep it for 30 days, for 24 hours, or not at all.

### Your data and updates

Updating or reinstalling replaces only the app; everything above stays where it is. Besides:

- The first time a new version runs, it copies the history, the dictionary, the learned words and the snippets to `~/Library/Application Support/Musita/Backups/` before touching them. The last three copies are kept. What you delete in the app, and what outlives the retention you chose, is taken out of the copies too. To go back to one, quit Musita and copy its files over the ones in the folder above.
- A file that can't be read is copied there as `damaged` before anything is written over it, and what can still be read is kept. If nothing can, the last copy is used.
- Keeping the history for less time, or turning off *Keep my voice for training*, says what it will delete and asks first.
- `scripts/build-app.sh --install` waits for a dictation under way to end.

The recordings kept for training are never copied: they are meant to last as little as possible.

## Support it

Musita is free and has no paid version. If it saves you time, you can [donate](https://github.com/sponsors/taguirrer); it pays for Apple's yearly fee and the hours that go into it.

## License

[GPL-3.0](LICENSE). The engines inside the app have their own licenses, in [ThirdPartyLicenses.txt](Resources/ThirdPartyLicenses.txt). Musita is not affiliated with Wispr, Superwhisper, Cohere, OpenAI or Apple; their names are trademarks of their owners.
