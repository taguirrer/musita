"""Dictations too long to train on, cut at pauses into pieces that aren't, each with its part of
the text.

The text of a dictation (what was pasted, with the user's fixes) doesn't say when each word was
said. So the audio is cut first, the untrained model writes down each piece, and what it writes
is matched with the text: where the words of one piece end and those of the next begin is where
the text is cut. A piece is only used if both its ends are certain and most of its words match:
a word in the wrong piece would teach the model to make words up, or to leave them out.
"""

import difflib

import numpy as np

import common

RATE = common.SAMPLE_RATE
FRAME = RATE // 50  # 20 ms
LONGEST = 30  # seconds, as in the app's Chunker
SHORTEST = 15  # shorter than the app's: with all the audio at hand there is a better pause to find
LAST = 5  # not less than this for the last piece
PAUSE = 0.2  # a silence at least this long is between words
ALIKE = 0.7  # of the words of a piece, those the model has to have heard the same


def quiet(samples):
    """Which 20 ms frames are silence, as the app's SilenceTrimmer tells."""
    frames = samples[:len(samples) // FRAME * FRAME].reshape(-1, FRAME)
    levels = np.sqrt((frames ** 2).mean(axis=1))
    noise, loudest = np.sort(levels)[len(levels) // 10], levels.max()
    return levels < max(min(max(noise * 3, 0.003), (noise * loudest) ** 0.5), 0.002)


def cuts(samples):
    """Where to cut, in samples: the middle of the longest pause in reach, each time. None if
    somewhere there is no pause to cut at."""
    silent, out, start = quiet(samples), [], 0
    while len(samples) - start * FRAME > LONGEST * RATE:
        first = start + SHORTEST * 50
        last = min(start + LONGEST * 50, len(silent) - LAST * 50)
        best, run = (0, 0), 0
        for i in range(first, last):
            run = run + 1 if silent[i] else 0
            best = max(best, (run, i))
        if best[0] < PAUSE * 50:
            return None
        start = best[1] - best[0] // 2
        out.append(start * FRAME)
    return out


def share(text, heard):
    """The part of `text` said in each piece, given what was heard in each; None for the pieces
    where that isn't certain."""
    tokens = text.split()
    ref = [(w, i) for i, token in enumerate(tokens) for w in common.normalize(token).split()]
    pieces = [common.normalize(h).split() for h in heard]
    hyp = [w for piece in pieces for w in piece]
    blocks = difflib.SequenceMatcher(None, [w for w, _ in ref], hyp, autojunk=False).get_matching_blocks()
    pairs = [(-1, -1)] + [(b.a + k, b.b + k) for b in blocks for k in range(b.size)] + [(len(ref), len(hyp))]

    def boundary(at):
        """The first word of the text said from the word `at` of what was heard on."""
        left = max(p for p in pairs if p[1] < at)
        right = min(p for p in pairs if p[1] >= at)
        between = right[0] - left[0] - 1  # words of the text that nothing heard matches
        before, after = at - left[1] - 1, right[1] - at  # words heard that nothing in the text matches
        if between == 0 or (before and not after):
            return right[0]  # misheard at the end of the piece
        if after and not before:
            return left[0] + 1  # or at the start of the next
        return None

    ends, at = [0], 0
    for piece in pieces[:-1]:
        at += len(piece)
        end = boundary(at)
        if end is not None and 0 < end < len(ref) and ref[end - 1][1] == ref[end][1]:
            end = None  # in the middle of "e-mail"
        ends.append(end)
    ends.append(len(ref))

    out, at = [], 0
    for piece, start, end in zip(pieces, ends, ends[1:]):
        said = None
        if start is not None and end is not None and start < end:
            same = sum(start <= a < end and at <= b < at + len(piece) for a, b in pairs)
            if same >= ALIKE * max(end - start, len(piece)):
                # Up to the next piece's first word: a dash or an emoji goes with what is before it.
                stop = ref[end][1] if end < len(ref) else len(tokens)
                said = " ".join(tokens[ref[start][1] if start else 0:stop])
        out.append(said)
        at += len(piece)
    return out


def split(items, hear):
    """For each (samples, text) of `items`, its (samples, text) pieces of up to 30 s that can be
    trained on; itself if it is short enough. `hear` transcribes a list of samples."""
    parts = []
    for samples, _ in items:
        places = cuts(samples)
        parts.append(None if places is None else np.split(samples, places))
    long = [i for i, p in enumerate(parts) if p and len(p) > 1]
    heard = iter(hear([piece for i in long for piece in parts[i]]) if long else [])
    out = [[item] if p else [] for item, p in zip(items, parts)]
    for i in long:
        texts = share(items[i][1], [next(heard) for _ in parts[i]])
        out[i] = [(piece, text) for piece, text in zip(parts[i], texts) if text]
    return out
