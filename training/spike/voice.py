"""The user's own dictations, kept by the app when "Keep my voice for training" is on.

Each file in ~/Library/Application Support/Musita/Voice is AES-GCM (12-byte nonce,
ciphertext, 16-byte tag) over: b"SVS1", the JSON length (uint32 little-endian), the JSON, and
the audio as int16 little-endian at 16 kHz. The key is in the login Keychain; macOS may ask once
before handing it to `security`. Audio is decrypted in memory only: nothing is written back.

    python voice.py stats
"""

import base64
import hashlib
import json
import os
import re
import struct
import subprocess
import sys
import unicodedata
from pathlib import Path

import numpy as np

FOLDER = Path(os.path.expanduser("~/Library/Application Support/Musita/Voice"))
NOTES = FOLDER.parent / "Learned.json"
SERVICE = "io.github.taguirrer.musita.voice"
ACCOUNT = "training-audio"


def key():
    out = subprocess.run(["security", "find-generic-password", "-s", SERVICE, "-a", ACCOUNT, "-w"],
                         capture_output=True, text=True)
    if out.returncode != 0:
        sys.exit("no training audio key in the Keychain: is 'Keep my voice for training' on?")
    return base64.b64decode(out.stdout.strip())


def read(path, secret):
    from cryptography.hazmat.primitives.ciphers.aead import AESGCM

    blob = path.read_bytes()
    plain = AESGCM(secret).decrypt(blob[:12], blob[12:], None)
    if plain[:4] != b"SVS1":
        raise ValueError(f"{path.name}: not a voice file")
    (length,) = struct.unpack("<I", plain[4:8])
    meta = json.loads(plain[8:8 + length])
    audio = np.frombuffer(plain[8 + length:], dtype="<i2").astype(np.float32) / 32767
    return audio, meta


def write(path, meta, secret, audio=()):
    """A file like the app's, only readable with the same key. For the spike's own recordings and
    transcriptions: what was said is never on disk in the clear."""
    from cryptography.hazmat.primitives.ciphers.aead import AESGCM

    head = json.dumps(meta, ensure_ascii=False).encode()
    pcm = (np.clip(np.asarray(audio, dtype=np.float32), -1, 1) * 32767).astype("<i2").tobytes()
    nonce = os.urandom(12)
    path.parent.mkdir(mode=0o700, parents=True, exist_ok=True)
    fresh = path.with_suffix(".new")
    with open(os.open(fresh, os.O_WRONLY | os.O_CREAT | os.O_TRUNC, 0o600), "wb") as f:
        f.write(nonce + AESGCM(secret).encrypt(nonce, b"SVS1" + struct.pack("<I", len(head)) + head + pcm, None))
    fresh.replace(path)


def pronunciations():
    """The words the app noted that the engine doesn't recognise when the user says them."""
    if not NOTES.exists():
        return []
    return [n for n in json.loads(NOTES.read_text()) if n["kind"] != "ignored"]


def text(meta, notes=()):
    """What was said: the pasted text with the user's fixes put in, as the app's
    VoiceSample.text does, and then the noted words the user didn't bother to fix again. Only
    where what was heard can't be right: "Javespot" is always HubSpot, but a "Matías" left as it
    was may be a Matías and not a Mathieu."""
    # The app puts each fix where the user made it. Recordings of earlier versions don't say
    # where that was: there, the first place it fits.
    out = meta.get("corrected") or meta["pasted"]
    for fix in [] if meta.get("corrected") else meta.get("fixes", []):
        pattern = r"(?<![\w])" + re.escape(fix["heard"]) + r"(?![\w])"
        out = re.sub(pattern, lambda _: fix["meant"], out, count=1)
    for note in notes:
        if not note.get("heardIsReal", note["kind"] != "pending"):
            pattern = r"(?<![\w])" + re.escape(note["heard"]) + r"(?![\w])"
            out = re.sub(pattern, lambda _: note["meant"], out, flags=re.IGNORECASE)
    # "nueva línea" became a line break when pasted; the speaker said words, not a break.
    return " ".join(out.split())


def drawn_out(said):
    """A letter written three times or more for emphasis ("siiiii"). The app once learned that
    as how "si" is spelt and wrote it into later dictations; nobody says it, so it isn't what
    the engine should learn to write. Capitals are let be: IEEE."""
    return any(run[1].islower() for run in re.finditer(r"([^\W\d_])\1\1", said))


# The words of stdin (a JSON list) that aren't in the user's first two languages, each with the
# suggestions that are: the app's Speller, asked from here.
SPELLER = """
ObjC.import('AppKit');
const input = $.NSFileHandle.fileHandleWithStandardInput.readDataToEndOfFile;
const words = JSON.parse($.NSString.alloc.initWithDataEncoding(input, $.NSUTF8StringEncoding).js);
const checker = $.NSSpellChecker.sharedSpellChecker;
const available = ObjC.deepUnwrap(checker.availableLanguages).map(l => l.slice(0, 2));
const known = ['es', 'en', 'fr', 'ca', 'de', 'it', 'pt'].filter(l => available.includes(l));
const mine = ObjC.deepUnwrap(checker.userPreferredLanguages).map(l => l.slice(0, 2));
const preferred = mine.filter(l => known.includes(l));
const own = (preferred.length ? preferred : known).slice(0, 2);
const ordinary = word => own.some(l => checker.checkSpellingOfStringStartingAtLanguageWrapInSpellDocumentWithTagWordCount(
    $(word.toLowerCase()), 0, $(l), false, 0, null).length == 0);
const guesses = word => own.flatMap(l => ObjC.deepUnwrap(checker.guessesForWordRangeInStringLanguageInSpellDocumentWithTag(
    $.NSMakeRange(0, word.length), $(word), $(l), 0)) || []);
const out = {};
for (const word of words) if (!ordinary(word)) out[word] = guesses(word).filter(ordinary);
JSON.stringify(out);
"""


def misaccented(words):
    """Those of `words` that are an everyday word but for its accents: "sesion", not "Matthieu"
    nor "esta", as the app's LearnedStore.isEveryday tells a typo from a name."""
    if not words:
        return set()
    out = subprocess.run(["osascript", "-l", "JavaScript", "-e", SPELLER],
                         input=json.dumps(sorted(words)), capture_output=True, text=True)
    if out.returncode != 0:
        sys.exit(f"the spelling checker failed: {out.stderr.strip()}")

    def bare(word):
        return "".join(c for c in unicodedata.normalize("NFD", word.lower()) if not unicodedata.combining(c))

    return {word for word, guesses in json.loads(out.stdout).items()
            if any(bare(g) == bare(word) and g.lower() != word.lower() for g in guesses)}


def typed(meta):
    """The words the user wrote in their fixes."""
    return {w for fix in meta.get("fixes", []) for w in re.findall(r"[^\W\d_]+", fix["meant"])}


def is_eval(meta, share=0.2):
    """A fixed fifth of the dictations, by id, held out to measure."""
    return hashlib.sha256(meta["id"].encode()).digest()[0] < 256 * share


def load(split=None):
    """(samples, text, meta) for each kept dictation, oldest first; split is "train", "eval" or None.

    Leaves out those the user changed in ways the app couldn't tell from a rewording, since what
    was said in them isn't known, those with a fix they said not to learn, those with a word
    drawn out ("siiiii"), and those with a fix typed without its accent ("sesion")."""
    secret = key()
    notes = pronunciations()
    out, stretched = [], 0
    for path in sorted(FOLDER.glob("*.voice"), key=lambda p: p.stat().st_mtime):
        audio, meta = read(path, secret)
        if meta.get("doubtful"):
            continue
        if split and (split == "eval") != is_eval(meta):
            continue
        said = text(meta, notes)
        if drawn_out(said):
            stretched += 1
            continue
        out.append((audio, said, meta))
    if stretched:
        print(f"left out {stretched} dictation(s) with a word drawn out", file=sys.stderr)
    typos = misaccented({w for _, _, meta in out for w in typed(meta)})
    kept = [item for item in out if not typed(item[2]) & typos]
    if len(kept) < len(out):
        print(f"left out {len(out) - len(kept)} dictation(s) with a fix missing its accent", file=sys.stderr)
    return kept


def stats():
    items = load()
    if not items:
        print("no dictations kept yet")
        return
    seconds = sum(len(a) for a, _, _ in items) / 16000
    fixed = [m for _, _, m in items if m.get("fixes")]
    engines = {}
    for _, _, m in items:
        engines[m["engine"]] = engines.get(m["engine"], 0) + 1
    held = sum(is_eval(m) for _, _, m in items)
    print(f"{len(items)} dictations, {seconds / 60:.1f} min of audio, {len(fixed)} with fixes")
    print(f"from {items[0][2]['date']} to {items[-1][2]['date']}")
    print("engines: " + ", ".join(f"{k} {v}" for k, v in engines.items()))
    print(f"train {len(items) - held}, eval {held}")
    for m in fixed[-10:]:
        print("  fixed: " + ", ".join(f"{f['heard']} → {f['meant']}" for f in m["fixes"]))
    usable = {m["id"].upper() for _, _, m in items}
    for note in pronunciations():
        count = sum(r.upper() in usable for r in note.get("recordings", []))
        print(f"  noted: {note['heard']} → {note['meant']}, {count} recording(s)")


if __name__ == "__main__":
    if sys.argv[1:] == ["stats"]:
        stats()
    else:
        sys.exit(__doc__)
