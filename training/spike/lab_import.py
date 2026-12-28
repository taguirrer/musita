"""Takes the sentences of one long dictation, where the user read them one after another, into the
recording test (lab_run.py): cuts it at the pauses, finds each sentence with the original model,
and keeps the pieces encrypted. The dictation itself is left where it is.

    python lab_import.py <dictation id>  < lines of "word<TAB>sentence", in the order they were read

A piece where the model heard anything but the sentence, the word itself aside, is kept to be
checked by ear in `lab.py record`, and isn't trained on until then. Prints numbers only.
"""

import difflib
import random
import sys
import uuid

import numpy as np

import common
import lab_run
import voice

FRAME = 320  # 20 ms
NUMBERS = set("uno una dos tres cuatro cinco seis siete ocho nueve diez 1 2 3 4 5 6 7 8 9 10".split())
HELD = 2  # sentences of each word kept out of training


def words(text):
    return common.normalize(text).split()


def distance(a, b):
    row = list(range(len(b) + 1))
    for i, x in enumerate(a, 1):
        last, row[0] = row[0], i
        for j, y in enumerate(b, 1):
            last, row[j] = row[j], min(row[j] + 1, row[j - 1] + 1, last + (x != y))
    return row[-1]


def pauses(audio, shortest):
    """The middle of every pause of at least `shortest` frames, in samples."""
    level = np.array([np.sqrt((audio[i:i + FRAME] ** 2).mean()) for i in range(0, len(audio) - FRAME + 1, FRAME)])
    level = 20 * np.log10(level + 1e-7)
    quiet = np.append(level < np.percentile(level, 10) + 9, False)
    out, start = [], None
    for i, q in enumerate(quiet):
        if q and start is None:
            start = i
        if not q and start is not None:
            if i - start >= shortest:
                out.append((start + i) // 2 * FRAME)
            start = None
    return out


def place(heard, sentences):
    """(first, last) piece of each sentence: the fewest wrong words, leaving out pieces with none of it."""
    n, m = len(heard), len(sentences)
    cost, back = np.full((m + 1, n + 1), 1e9), {}
    cost[0] = np.concatenate([[0], np.cumsum([0.6 * len(h) for h in heard])])
    for j in range(1, m + 1):
        for i in range(1, n + 1):
            cost[j, i], back[j, i] = cost[j, i - 1] + 0.6 * len(heard[i - 1]), None
            for first in range(max(0, i - 10), i):
                c = cost[j - 1, first] + distance(sentences[j - 1], sum(heard[first:i], []))
                if c < cost[j, i]:
                    cost[j, i], back[j, i] = c, first
    out, i, j = [], n, m
    while j:
        first = back[j, i]
        if first is None:
            i -= 1
        else:
            out.append((first, i))
            i, j = first, j - 1
    return out[::-1]


def as_read(sentence, heard, term):
    """Whether the model heard the sentence, whatever it made of the word being taught."""
    a, b, t = words(sentence), words(heard), words(term)
    for kind, i, j, k, l in difflib.SequenceMatcher(None, a, b, autojunk=False).get_opcodes():
        if kind == "equal":
            continue
        same = "".join(b[k:l]) == "".join(t)
        close = l - k <= len(t) and difflib.SequenceMatcher(None, "".join(t), "".join(b[k:l])).ratio() >= 0.5
        if a[i:j] != t or not (same or close):
            return False
    return True


def main():
    import torch

    from cohere_spike import load, transcribe

    if len(sys.argv) != 2:
        sys.exit(__doc__)
    lines = [line.rstrip("\n").split("\t") for line in sys.stdin if line.strip()]
    secret = voice.key()
    source = sys.argv[1].upper()
    if any(m.get("from") == source for _, _, m in lab_run.stored(secret)):
        sys.exit("already taken")
    audio, _ = voice.read(voice.FOLDER / f"{source}.voice", secret)
    model, processor = load(torch.bfloat16)

    def hear(pieces):
        return transcribe(model, processor, [(np.pad(p, 1600), "") for p in pieces], "es", batch_size=4)

    cuts = [0, *pauses(audio, 13), len(audio)]
    pieces = hear([audio[a:b] for a, b in zip(cuts, cuts[1:])])
    where = [[cuts[i], cuts[j]] for i, j in place([words(p) for p in pieces], [words(s) for _, s in lines])]
    heard = hear([audio[a:b] for a, b in where])

    # Two sentences read with hardly a pause between them: cut that stretch finer.
    wrong = lambda n: distance(words(lines[n][1]), words(heard[n]))
    for n in range(len(lines) - 1):
        if wrong(n) < 3 or wrong(n + 1) < 3:
            continue
        a, b = where[n][0], where[n + 1][1]
        fine = [a, *(a + p for p in pauses(audio[a:b], 5)), b]
        parts = place([words(t) for t in hear([audio[x:y] for x, y in zip(fine, fine[1:])])], [words(lines[m][1]) for m in (n, n + 1)])
        better = [[fine[i], fine[j]] for i, j in parts]
        texts = hear([audio[x:y] for x, y in better])
        if sum(distance(words(lines[n + m][1]), words(t)) for m, t in enumerate(texts)) < wrong(n) + wrong(n + 1):
            where[n:n + 2], heard[n:n + 2] = better, texts

    # The number read before a sentence, or before the next one, is often in the same breath.
    trimmed = 0
    for n, (_, sentence) in enumerate(lines):
        for end in (0, -1):
            now = words(heard[n])
            if not now or now[end] not in NUMBERS or words(sentence)[end] == now[end]:
                continue
            a, b = where[n]
            near = [a + p for p in pauses(audio[a:b], 3)]
            near = [p for p in near if 1600 < (p - a if end == 0 else b - p) < 24000]
            options = [(p, b) if end == 0 else (a, p) for p in near]
            texts = hear([audio[x:y] for x, y in options]) if options else []
            wanted = now[1:] if end == 0 else now[:-1]
            best = min(zip(options, texts), key=lambda o: distance(wanted, words(o[1])), default=None)
            if best and distance(wanted, words(best[1])) <= 1 and words(best[1])[end:][:1] != now[end:][:1]:
                where[n], heard[n], trimmed = list(best[0]), best[1], trimmed + 1

    order, counts, checked = {}, {}, {}
    for n, (term, _) in enumerate(lines):
        order.setdefault(common.normalize(term), []).append(n)
    held = {n for t, ns in order.items() for n in random.Random(t).sample(ns, min(HELD, len(ns) // 3))}
    for n, ((term, sentence), (a, b), text) in enumerate(zip(lines, where, heard)):
        key = common.normalize(term)
        ok = as_read(sentence, text, term)
        counts[key], checked[key] = counts.get(key, 0) + 1, checked.get(key, 0) + ok
        name = str(uuid.uuid4())
        voice.write(lab_run.LAB / "phrases" / f"{name}.voice",
                    {"id": name, "term": key, "word": term, "n": counts[key] - 1, "text": sentence, "from": source,
                     "held": n in held, "check": not ok, "heard": text}, secret, np.pad(audio[a:b], 800))
        print(f"{n + 1:2d}  {a / 16000:6.1f} s  {(b - a) / 16000:4.1f} s  wrong words {distance(words(sentence), words(text))}"
              f"  {'ok' if ok else 'to check'}{'  held out' if n in held else ''}")
    print(f"{len(lines)} sentences, {sum(checked.values())} as read, {trimmed} numbers trimmed; as read per word: {list(checked.values())}")


if __name__ == "__main__":
    main()
