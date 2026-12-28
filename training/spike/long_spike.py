"""Do the dictations over 30 s, trained on in pieces, make the trained model better?

    ./long_night.sh            waits until the Mac can take it, and goes on after a stop
    python long_spike.py       right now

A fifth of the dictations is held out at a time, and the rest trained on twice from the original
weights: only those up to 30 s ("short"), and with the pieces of the longer ones too ("all").
Both, and the original model ("base"), are measured on the same held-out dictations. As in
user_spike.py the references flatter the original model, so the comparison that counts is "all"
against "short".

Each measurement is saved as soon as it is made (results/long.partial.json, numbers only), and a
run that was stopped goes on from there. It stops by itself, with exit code 3, when the Mac runs
out of memory.
"""

import argparse
import hmac
import json
import os
import random
import re
import subprocess
import threading
import time

# Metal keeps what it frees for later: here it has to give it back.
os.environ.setdefault("PYTORCH_MPS_HIGH_WATERMARK_RATIO", "0.7")
os.environ.setdefault("PYTORCH_MPS_LOW_WATERMARK_RATIO", "0.45")

import numpy as np
import torch

import common
import pieces
import user_spike
import voice

PARTIAL = common.RESULTS / "long.partial.json"
ARMS = ("base", "short", "all")
NO_MEMORY = 3


def say(*what):
    print(time.strftime("%T"), *what, flush=True)


def swap_used():
    out = subprocess.run(["sysctl", "-n", "vm.swapusage"], capture_output=True, text=True).stdout
    return float(re.search(r"used = ([\d.]+)M", out)[1])


def watch_memory(least_free=10, most_swap=6000):
    """Ends the run if for half a minute there is little memory free or much more swap (MB) in use
    than at the start: past that the Mac crawls, and so does the training."""
    start = swap_used()

    def watch():
        low = 0
        while True:
            out = subprocess.run(["memory_pressure"], capture_output=True, text=True).stdout
            free, swap = int(re.search(r"free percentage: (\d+)%", out)[1]), swap_used()
            low = low + 1 if free < least_free or swap > start + most_swap else 0
            if low >= 3:
                say(f"stopping: {free} % of memory free, {swap - start:+.0f} MB of swap")
                os._exit(NO_MEMORY)
            time.sleep(10)

    threading.Thread(target=watch, daemon=True).start()


def begin(kept):
    """The dictations to use and what was measured on them before: those a stopped run started
    with, if they are all still there and say the same. If not, it starts over."""
    done = json.loads(PARTIAL.read_text()) if PARTIAL.exists() else {}
    secret = voice.key()

    def mark(items):  # keyed, so nothing of the text can be worked out from it
        return hmac.new(secret, json.dumps([[m["id"], t] for _, t, m in items]).encode(), "sha256").hexdigest()

    before = [item for item in kept if item[2]["id"] in done.get("ids", [])]
    if done and mark(before) == done["mark"]:
        return before, done
    return kept, {"ids": [m["id"] for _, _, m in kept], "mark": mark(kept), "measured": {}}


def save(done):
    common.RESULTS.mkdir(parents=True, exist_ok=True)
    fresh = PARTIAL.with_suffix(".new")
    fresh.write_text(json.dumps(done))
    fresh.replace(PARTIAL)


def errors(reference, hypothesis):
    """Wrong words, and words said."""
    import jiwer

    out = jiwer.process_words(common.normalize(reference), common.normalize(hypothesis))
    return [out.substitutions + out.deletions + out.insertions, out.hits + out.substitutions + out.deletions]


def summary(measured, folds, draws=2000):
    """Error rates over the folds that have all three, and 95 % intervals of the differences,
    drawing the dictations again and again."""
    whole = [k for k in range(folds) if all(f"{k}-{arm}" in measured for arm in ARMS)]
    if not whole:
        return {}
    wrong = {arm: np.array([e[0] for k in whole for e in measured[f"{k}-{arm}"]["errors"]]) for arm in ARMS}
    said = np.array([e[1] for k in whole for e in measured[f"{k}-base"]["errors"]])
    long = np.array([x for k in whole for x in measured[f"{k}-base"]["long"]], dtype=bool)
    picks = np.random.default_rng(0).integers(0, len(said), (draws, len(said)))
    out = {"folds": len(whole), "dictations": len(said)}
    for arm in ARMS:
        out[arm] = {"wer": round(wrong[arm].sum() / said.sum(), 4),
                    "wer_long": round(wrong[arm][long].sum() / max(1, said[long].sum()), 4),
                    "wer_short": round(wrong[arm][~long].sum() / max(1, said[~long].sum()), 4),
                    "terms_said_found_invented": np.sum([measured[f"{k}-{arm}"]["terms"] for k in whole], axis=0).tolist()}
    for a, b in (("all", "short"), ("all", "base"), ("short", "base")):
        change = (wrong[a] - wrong[b])[picks].sum(1) / said[picks].sum(1)
        out[f"{a}_minus_{b}_95"] = [round(float(x), 4) for x in np.percentile(change, [2.5, 97.5])]
    return out


def main():
    parser = argparse.ArgumentParser()
    parser.add_argument("--folds", type=int, default=5)
    parser.add_argument("--only", type=int, help="stop after this many folds")
    parser.add_argument("--epochs", type=int, default=4)
    parser.add_argument("--lr", type=float, default=1e-4)
    parser.add_argument("--rank", type=int, default=16)
    parser.add_argument("--rehearse", type=int, default=16, help="FLEURS sentences per language")
    parser.add_argument("--batch", type=int, default=8)
    parser.add_argument("--micro", type=int, default=1)
    args = parser.parse_args()
    watch_memory()

    mine, done = begin([item for item in voice.load() if user_spike.words(item[1])])
    recipe = {k: v for k, v in vars(args).items() if k != "only"}
    if done.setdefault("args", recipe) != recipe:
        done.update(args=recipe, measured={})
    measured = done["measured"]
    long = {i for i, (a, _, _) in enumerate(mine) if len(a) > pieces.LONGEST * common.SAMPLE_RATE}
    terms = sorted({w for _, _, m in mine for f in m.get("fixes", []) for w in user_spike.words(f["meant"])})
    # Dictations with fixes are spread over the folds.
    order = sorted(range(len(mine)), key=lambda i: (not mine[i][2].get("fixes"), mine[i][2]["id"]))
    fold = {i: n % args.folds for n, i in enumerate(order)}
    general = [(a, t, "es") for a, t in common.load_fleurs("es_419-train", args.rehearse, seed=3)]
    general += [(a, t, "en") for a, t in common.load_fleurs("en_us-test", args.rehearse, seed=1, skip=80)]

    model, processor = user_spike.load(torch.bfloat16)
    model = user_spike.adapt(model, args.rank)
    say(f"model loaded, {torch.mps.driver_allocated_memory() / 1e9:.1f} GB")

    def transcribe(audio):
        model.gradient_checkpointing_disable()
        out = []
        for samples in audio:  # one at a time takes the least memory
            out += user_spike.transcribe(model, processor, [(samples, "")], "es", batch_size=1)
            torch.mps.empty_cache()
        model.gradient_checkpointing_enable()
        return out

    def hear(items):
        cut = [np.split(a, pieces.cuts(a) or []) for a, _, _ in items]
        heard = iter(transcribe([piece for c in cut for piece in c]))
        return [" ".join(next(heard) for _ in c) for c in cut]

    user_spike.reset(model)
    parts = pieces.split([(a, t) for a, t, _ in mine], transcribe)
    say(f"{len(mine)} dictations, {len(long)} over 30 s: {sum(len(parts[i]) for i in long)} pieces; "
        f"{len(measured)} measurements already made")

    for k in range(args.folds if args.only is None else min(args.only, args.folds)):
        held = [i for i in range(len(mine)) if fold[i] == k]
        for arm in ARMS:
            if f"{k}-{arm}" in measured:
                continue
            torch.manual_seed(k)
            random.seed(k)
            user_spike.reset(model)
            start, note = time.time(), ""
            if arm != "base":
                data = general + [(a, t, "es") for i in range(len(mine)) if fold[i] != k and (arm == "all" or i not in long)
                                  for a, t in parts[i]]
                losses = user_spike.train(model, processor, data, args)
                note = (f", {sum(len(a) for a, _, _ in data) / common.SAMPLE_RATE / 60:.0f} min of audio in "
                        f"{time.time() - start:.0f} s, loss {np.mean(losses[:4]):.2f} -> {np.mean(losses[-4:]):.2f}")
            heard = hear([mine[i] for i in held])
            measured[f"{k}-{arm}"] = {
                "errors": [errors(mine[i][1], h) for i, h in zip(held, heard)], "long": [i in long for i in held],
                "terms": sum(user_spike.term_counts(terms, mine[i][1], h) for i, h in zip(held, heard)).tolist()}
            save(done)
            wrong, said = np.sum(measured[f"{k}-{arm}"]["errors"], axis=0)
            say(f"fold {k + 1}/{args.folds} {arm}: error rate {wrong / said:.4f}{note}")

    common.save_result("long", {"args": vars(args), "long_dictations": len(long), **summary(measured, args.folds)})


if __name__ == "__main__":
    main()
