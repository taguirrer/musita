"""Three questions before the nightly training is built, on the data of lab_run.py's test.

    python lab_checks.py run      when_idle.sh starts it when the Mac is free; goes on where it was
    python lab_checks.py report   numbers only, in results/user-checks.json

    installed   Cohere trained from the model the app already has (Q8_0) instead of the original
                weights, which would take another 4.3 GB of the user's disk
    batches     the older half of the dictations and the sentences first; then, going on from
                there, the newer half alone, as if the audio of the first had been deleted
    whisper     Whisper turbo, on what is no longer than 30 s, which is all it hears at once

The same dictations, folds and recipe as lab_run.py's "both", which they are compared with, and
the same true text of each dictation, so there is nothing new to review. Transcriptions are kept
encrypted, next to that test's, until `lab.py delete`.
"""

import argparse
import os
import random
import sys
import time

import numpy as np
import torch

import common
import lab_run
import user_spike
import voice

CHECKS = lab_run.LAB / "checks.sealed"
KINDS = ["installed", "batches", "whisper"]
RECIPES = {"installed": lab_run.RECIPE, "batches": lab_run.RECIPE,
           # Each sentence costs Whisper 30 s of audio, however short: fewer rounds.
           "whisper": argparse.Namespace(lr=1e-4, epochs=3, batch=8, micro=2)}


def steps(kind):
    """(name, fold) of every measure; fold is None for the general one, "base" ones don't train."""
    if kind != "batches":  # its base is the original's, measured by lab_run.py
        yield f"{kind}, base", "base"
        yield f"{kind}, base general", "base"
    for k in range(lab_run.FOLDS):
        yield f"{kind} {k + 1}", k
    yield f"{kind}, general", None


def pending(done):
    return [kind for kind in KINDS if any(name not in done for name, _ in steps(kind))]


def adapted(model, targets):
    from peft import LoraConfig, get_peft_model

    model.gradient_checkpointing_enable()
    model.enable_input_require_grads()
    model = get_peft_model(model, LoraConfig(r=16, lora_alpha=32, lora_dropout=0.05, target_modules=targets))
    for p in model.parameters():
        if p.requires_grad:
            p.data = p.data.float()
    return model


def cohere(installed):
    """(model, processor, transcribe, inputs for training)"""
    import cohere_gguf
    import cohere_spike

    model, processor = cohere_spike.load(torch.bfloat16)
    if installed:
        print(f"{cohere_gguf.use_installed(model)} tensors taken from the installed model", flush=True)
    return adapted(model, cohere_spike.TARGETS), processor, cohere_spike.transcribe, user_spike.inputs_for


def whisper():
    import whisper_spike

    model, processor = whisper_spike.load("ggml", torch.bfloat16)
    return adapted(model, whisper_spike.TARGETS), processor, whisper_spike.transcribe, whisper_spike.inputs_for


def run():
    secret = voice.key()
    former = lab_run.sealed(lab_run.PROGRESS, secret, {})
    done = lab_run.sealed(CHECKS, secret, {})
    left = pending(done)
    if not left:
        return print("all measured: python lab_checks.py report")
    kind = left[0]
    fold = former["fold"]
    mine = {m["id"]: (a, t, m) for a, t, m in lab_run.dictations(secret) if m["id"] in former["ids"]}
    if kind == "whisper":
        mine = {i: d for i, d in mine.items() if len(d[0]) <= user_spike.LONGEST}
    phrases = lab_run.phrases(secret)
    read = [(a, t, "es") for a, t, m in phrases if not m.get("held")]
    held = [(a, t, m) for a, t, m in phrases if m.get("held")]
    by_date = sorted(mine, key=lambda i: (mine[i][2].get("date", ""), i))
    # Fixed at the first run: some of the dictations may expire before the last.
    done.setdefault("older", by_date[:len(by_date) // 2])
    general = [(a, t, "es") for a, t in common.load_fleurs("es_419-train", lab_run.REHEARSE, seed=3)]
    general += [(a, t, "en") for a, t in common.load_fleurs("en_us-test", lab_run.REHEARSE, seed=1, skip=lab_run.GENERAL)]
    print(f"{kind}: {len(mine)} dictations, {len(read)} sentences and {len(held)} held out", flush=True)

    model, processor, transcribe, inputs = whisper() if kind == "whisper" else cohere(kind == "installed")
    original = {name: b.clone() for name, b in model.named_buffers()}

    def hear(items, language="es"):
        model.gradient_checkpointing_disable()
        out = transcribe(model, processor, items, language, batch_size=4)
        model.gradient_checkpointing_enable()
        return out

    def heard(ids):
        return {"heard": dict(zip(ids, hear([mine[i][:2] for i in ids]))),
                "held": dict(zip([m["id"] for _, _, m in held], hear([(a, t) for a, t, _ in held]) if held else []))}

    def heard_general():
        sets = [(lang, common.load_fleurs(name, lab_run.GENERAL, seed=1)) for lang, name in (("es", "es_419-test"), ("en", "en_us-test"))]
        return [round(common.wer([t for _, t in d], hear(d, lang)), 4) for lang, d in sets]

    def train(ids, sentences, k):
        data = general + [(mine[i][0], mine[i][1], "es") for i in ids if fold[i] != k and len(mine[i][0]) <= user_spike.LONGEST]
        user_spike.train(model, processor, data + sentences, RECIPES[kind], inputs)
        if any(not torch.equal(b, original[name]) for name, b in model.named_buffers()):
            sys.exit("training changed more than the adapter: the next one wouldn't start from the original")

    def measure(name, k):
        user_spike.reset(model)
        if k == "base":
            return heard_general() if name.endswith("general") else heard(list(mine))
        torch.manual_seed(lab_run.FOLDS if k is None else k)
        random.seed(lab_run.FOLDS if k is None else k)
        out = [i for i in mine if fold[i] == k]
        if kind != "batches":
            train(mine, read, k)
            return heard_general() if k is None else heard(out)
        train([i for i in mine if i in done["older"]], read, k)
        first = None if k is None else heard(out)
        train([i for i in mine if i not in done["older"]], [], k)
        return heard_general() if k is None else {"first": first, **heard(out)}

    for name, k in steps(kind):
        if name in done:
            continue
        start = time.time()
        done[name] = measure(name, k)
        voice.write(CHECKS, done, secret)
        print(f"{time.strftime('%T')} {name}: {time.time() - start:.0f} s", flush=True)
    if pending(done):  # as a new program, so this model's memory is given back; same pid, for when_idle.sh
        os.execv(sys.executable, [sys.executable, *sys.orig_argv[1:]])


def report():
    secret = voice.key()
    former, done = lab_run.sealed(lab_run.PROGRESS, secret, {}), lab_run.sealed(CHECKS, secret, {})
    names = list(lab_run.terms(secret))
    refs, known, _, _ = lab_run.known(secret, former)
    held = {m["id"]: t for _, t, m in lab_run.phrases(secret) if m.get("held")}
    both = {k: v for k, v in lab_run.heard(former).items() if k[0] in ("base", "both")}
    result = {"not_measured_yet": pending(done)}

    def of(kind, part=None):
        folds = [done[f"{kind} {k + 1}"] for k in range(lab_run.FOLDS)]
        folds = [f[part] if part else f for f in folds]
        return {i: t for f in folds for i, t in f["heard"].items()}, folds[0]["held"]

    def compare(models, base):
        """Each model on the dictations all of them were measured on, against `base`."""
        ids = [i for i in known if all(i in m for m, _ in models.values())]
        lengths = np.array([len(user_spike.words(refs[i])) for i in ids])
        scores = {n: [user_spike.score(names, refs[i], m[i]) for i in ids] for n, (m, _) in models.items()}
        errors = {n: np.array([x["errors"] for x in s]) for n, s in scores.items()}
        out = {"dictations": len(ids), "words": int(lengths.sum())}
        for n, s in scores.items():
            row = {"wer": round(errors[n].sum() / lengths.sum(), 4),
                   "terms_said_found_invented": np.array([x["terms"] for x in s]).sum((0, 1)).tolist()}
            if models[n][1]:
                row["held_sentences_said_found_invented"] = np.array(
                    [user_spike.score(names, t, models[n][1][i])["terms"] for i, t in held.items()]).sum((0, 1)).tolist()
            if n != base:
                row["wer_change_95"] = user_spike.wer_change({"base": errors[base], "tuned": errors[n]}, lengths)
                row["better_worse"] = [int((errors[n] < errors[base]).sum()), int((errors[n] > errors[base]).sum())]
            out[n] = row
        return out

    original = {"original": (both["base", 0], former["base"]["held"])}
    full = {f"original, trained {n + 1}": (both["both", n], former[f"both {n + 1}.1"]["held"]) for n in range(lab_run.ARMS["both"])}
    ready = [kind for kind in KINDS if kind not in result["not_measured_yet"]]
    if "installed" in ready:
        base = done["installed, base"]
        result["installed"] = compare({"installed": (base["heard"], base["held"]), "installed, trained": of("installed"), **original, **full}, "installed")
        result["installed"]["general_es_en"] = [done["installed, base general"], done["installed, general"]]
    if "batches" in ready:
        result["batches"] = compare({**original, "after the first": of("batches", "first"), "after the second": of("batches"), **full}, "original")
        result["batches"]["general_es_en"] = [former["base, general"], done["batches, general"]]
    if "whisper" in ready:
        base = done["whisper, base"]
        result["whisper"] = compare({"whisper": (base["heard"], base["held"]), "whisper, trained": of("whisper"), **original, **full}, "whisper")
        result["whisper"]["general_es_en"] = [done["whisper, base general"], done["whisper, general"]]
    common.save_result("user-checks", result)


if __name__ == "__main__":
    if sys.argv[1:] == ["run"]:
        run()
    elif sys.argv[1:] == ["report"]:
        report()
    else:
        sys.exit(__doc__)
