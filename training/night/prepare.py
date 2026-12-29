"""Fetches what the training needs besides Python's packages: how Cohere Transcribe and Whisper
large-v3-turbo are put together (their weights come from the models the app already has) and a few
hundred sentences read by strangers, which keep the models' general Spanish, English and Catalan
and measure them.

    python prepare.py FOLDER        makes FOLDER/cohere, FOLDER/whisper and FOLDER/speech

Everything comes from Hugging Face, each from a fixed revision, and is checked here against the
checksum of what it was when this was written. The sentences are from FLEURS (Google, CC BY 4.0);
its files are read only until there are enough, some 300 MB of their 6 GB. The recordings are in
them in no particular order.
"""

import hashlib
import json
import shutil
import struct
import sys
import tarfile
import time
import urllib.request
from pathlib import Path

HUB = "https://huggingface.co"
MODELS = {"cohere": (f"{HUB}/CohereLabs/cohere-transcribe-2.0/resolve/e7a14c47621a0b2f905fe22e42f601ac0e218201", {
    "config.json": "ef82fbeab78cb16d616784ca68a0b718c1fefde75bb22de1703fb7a9fa006a68",
    "generation_config.json": "66f1c7bee7c16a0ec29b660a9c178693aa3aebc527b5b49491eae5485f947bf4",
    "processor_config.json": "c6b8badb39b4621af0348edf9c2fca088ff178d8b6e664933c5023ced493b773",
    "special_tokens_map.json": "d385b32b139031cd70ae6d5010b6ad47803e4e5e672418a8e2a10353eddb09bf",
    "tokenizer.json": "e1d0e811976d86979b8d4320d26b52c626b45588b1d9bb39846613bdb054fee5",
    "tokenizer_config.json": "9acb489676f6933e83f121cb0974d1f055b283dca5b7bf7c99cc647c7942abc3",
    "chat_template.jinja": "54a355aeca36937a3152140f93316847497717c68bdcbd534ec0db154812746c",
    "alignment_tokenizer/tokenizer.json": "f8cc0473d6eddf38289a2084c3a12bbf211911ff95819fe5f3ee43c113bb1587",
    "alignment_tokenizer/tokenizer_config.json": "0c661b8af99274bf302673793b8e85ae90050d330a8be42cf121f61c64c75f68",
}), "whisper": (f"{HUB}/openai/whisper-large-v3-turbo/resolve/41f01f3fe87f28c78e2fbf8b568835947dd65ed9", {
    "config.json": "c5b526b3e3cd64cd8940dabb45e8ba726629e22d8ed389c29b552f9140daf04a",
    "generation_config.json": "cce11bfe3aaa6ae9e072ea2637caaec8795e68d9b67e655a5af16ee509681a4c",
    "preprocessor_config.json": "7ccc62c6f2765af1f3b46c00c9b5894426835a05021c8b9c01eecb6dfb542711",
    "tokenizer.json": "297b13372ac43916285644fb9687add3cc62ee2a1adb60da3dc25cc94c1871fd",
    "tokenizer_config.json": "844b642c73a91359722f47b35705f7174686df33d252695d8572cf9ac03a6389",
    "special_tokens_map.json": "baea4ea09372eb4fca86b4e4346139fd73cb807d5087e9de0948e971739c3e74",
    "added_tokens.json": "3c51f66c4c21f9e126970078f11ae77a78c74aee8df606ee9daba86e467108e0",
    "normalizer.json": "bf1c507dc8724ca9cf9903640dacfb69dae2f00edee4f21ceba106a7392f26dd",
    "merges.txt": "2df2990a395e35e8dfbc7511e08c12d56018d8d04691e0133e5d63b21e154dc6",
    "vocab.json": "e2aa043ef015641d363d8288e7c241c85e36a5c761fb303598e0710233344387",
})}
FLEURS = f"{HUB}/datasets/google/fleurs/resolve/70bb2e84b976b7e960aa89f1c648e09c59f894dd/data"
# What for, language, file, how many different sentences. The files have no sentence in common:
# the "exam" ones are never trained on.
SETS = [("exam", "es", "es_419/{}test", 150), ("exam", "en", "en_us/{}test", 150),
        ("exam", "ca", "ca_es/{}test", 150),
        ("study", "es", "es_419/{}train", 16), ("study", "en", "en_us/{}train", 16), ("study", "ca", "ca_es/{}train", 16)]
SPEECH = "3d8d4f653f6af06b3469551bc989658a27467c7cf3272c7a7c0ed3d88512b19c"  # of all the sentences and their audio
RATE = 16000


def get(url):
    return urllib.request.urlopen(urllib.request.Request(url, headers={"User-Agent": "Musita"}), timeout=60)


def patiently(work):
    """What `work` returns, trying again if the connection breaks."""
    for pause in (2, 10, 30, None):
        try:
            return work()
        except (OSError, EOFError, tarfile.ReadError):
            if pause is None:
                raise
            time.sleep(pause)


def fetch(url):
    def whole():
        with get(url) as answer:
            return answer.read()

    return patiently(whole)


def samples(wav):
    """The audio of a WAV file, of 16-bit or 32-bit float samples, as 16-bit ones."""
    import numpy

    at, kind, rate, data = 12, None, None, None
    while at + 8 <= len(wav):
        name, size = wav[at:at + 4], struct.unpack("<I", wav[at + 4:at + 8])[0]
        body = wav[at + 8:at + 8 + size]
        if name == b"fmt ":
            kind, channels, rate, _, _, bits = struct.unpack("<HHIIHH", body[:16])
            assert channels == 1 and rate == RATE
        elif name == b"data":
            data = body
        at += 8 + size + size % 2
    if kind == 1 and bits == 16:
        return numpy.frombuffer(data, "<i2")
    assert bits == 32
    return (numpy.clip(numpy.frombuffer(data, "<f4"), -1, 1) * 32767).astype("<i2")


def sentences(name, count):
    """The first recording of each different sentence, as they come."""
    rows = [line.split("\t") for line in fetch(f"{FLEURS}/{name.format('')}.tsv").decode().splitlines()]
    known = {row[1]: (row[0], row[2]) for row in rows}  # by file: which sentence, and its text

    def some():
        out, seen = [], set()
        with get(f"{FLEURS}/{name.format('audio/')}.tar.gz") as answer, tarfile.open(fileobj=answer, mode="r|gz") as files:
            for file in files:
                sentence, text = known.get(Path(file.name).name, (None, None))
                if file.isfile() and sentence and sentence not in seen:
                    seen.add(sentence)
                    out.append((samples(files.extractfile(file).read()), text))
                    if len(out) == count:
                        return out
        sys.exit("not enough sentences")

    return patiently(some)


def fresh(folder):
    shutil.rmtree(folder, ignore_errors=True)
    folder.mkdir(parents=True)
    return folder


def model(folder, name):
    source, files = MODELS[name]
    new = fresh(folder / f"{name}.new")
    for file, checksum in files.items():
        data = fetch(f"{source}/{file}")
        if hashlib.sha256(data).hexdigest() != checksum:
            sys.exit(f"{file} isn't what it should be")
        (new / file).parent.mkdir(exist_ok=True)
        (new / file).write_bytes(data)
    shutil.rmtree(folder / name, ignore_errors=True)
    new.rename(folder / name)


def speech(folder):
    """Each sentence as 16-bit samples at 16 kHz in a file, and sentences.json, which names them."""
    new, listed, digest = fresh(folder / "speech.new"), [], hashlib.sha256()
    for part, (use, language, name, count) in enumerate(SETS):
        for number, (audio, text) in enumerate(sentences(name, count)):
            file = f"{use}-{language}-{number:03}.pcm"
            (new / file).write_bytes(audio.tobytes())
            listed.append({"file": file, "use": use, "language": language, "text": text})
            digest.update(audio.tobytes() + text.encode())
        print(json.dumps({"part": (part + 1) / len(SETS)}), flush=True)  # for the app's progress bar
    if digest.hexdigest() != SPEECH:
        sys.exit(f"the sentences aren't what they should be: {digest.hexdigest()}")
    (new / "sentences.json").write_text(json.dumps(listed, ensure_ascii=False))
    shutil.rmtree(folder / "speech", ignore_errors=True)
    new.rename(folder / "speech")


if __name__ == "__main__":
    place = Path(sys.argv[1])
    for each in MODELS:
        model(place, each)
    speech(place)
