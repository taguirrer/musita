"""Does recording sentences with the words Cohere gets wrong teach it those words?

    python lab_import.py      sentences already read in one dictation
    python lab.py record      the user reads sentences with their words (queues the run)
    python lab_run.py run     trains and transcribes; when_idle.sh starts it when the Mac is free
    python lab.py review      the user picks, blind, what was said where the models disagree
    python lab.py leave-out   words, one a line, whose sentences stay recorded but aren't used
    python lab_run.py report  numbers only, in results/user-lab.json
    python lab_run.py again dictations both    trains those anew, keeping the former round aside
    python lab.py delete      the recordings and transcriptions of this test

Always measured on the user's real dictations, never on the sentences read. Three ways to train,
each from the original weights, with FLEURS mixed in as in user_spike.py:

    dictations   the kept dictations, cross-validated
    both         the dictations, cross-validated, and all the sentences
    phrases      the sentences alone, so every dictation is held out

Transcriptions are kept encrypted with the app's key until `delete`.
"""

import argparse
import sys
import time

import numpy as np

import common
import user_spike
import voice

LAB = common.SPIKE / "lab"
PROGRESS, VERDICTS, LEFT_OUT = LAB / "progress.sealed", LAB / "verdicts.sealed", LAB / "left-out.sealed"
ARMS = {"dictations": 1, "both": 2, "phrases": 3}  # and how many times each, to see the noise
FOLDS = 5
RECIPE = argparse.Namespace(lr=1e-4, epochs=4, batch=8, micro=2)
GENERAL, REHEARSE = 150, 16


def sealed(path, secret, default):
    return voice.read(path, secret)[1] if path.exists() else default


def stored(secret):
    """Every sentence the user read, as (samples, text, meta), used or not."""
    out = [voice.read(p, secret) for p in sorted((LAB / "phrases").glob("*.voice"))]
    return [(audio, meta["text"], meta) for audio, meta in out]


def phrases(secret, unchecked=False):
    """Those of the test: without the words left out, nor what is still to be checked by ear."""
    left_out = sealed(LEFT_OUT, secret, [])
    return [p for p in stored(secret) if p[2]["term"] not in left_out and (unchecked or not p[2].get("check"))]


def dictations(secret):
    """The real ones: not a dictation whose sentences were taken into this test."""
    read = {m.get("from") for _, _, m in stored(secret)}
    return [(a, t, m) for a, t, m in voice.load() if m["id"].upper() not in read and user_spike.words(t)]


def terms(secret):
    """The words the user read, fixed or the app noted, less those left out: normalised, and as written."""
    out = {m["term"]: m["word"] for _, _, m in phrases(secret, unchecked=True) if "word" in m}
    for meant in ([f["meant"] for _, _, m in voice.load() for f in m.get("fixes", [])]
                  + [n["meant"] for n in voice.pronunciations()]):
        out.setdefault(common.normalize(meant), meant)
    left_out = sealed(LEFT_OUT, secret, [])
    return {k: out[k] for k in sorted(out) if k and k not in left_out}


def steps(done):
    """(name, arm, repetition, fold) of every training; fold is None for the general measure."""
    for arm in done.get("arms", ARMS):
        for n in range(ARMS[arm]):
            for k in ([0] if arm == "phrases" else range(FOLDS)):
                yield f"{arm} {n + 1}.{k + 1}", arm, n, k
        if arm != "phrases":
            yield f"{arm}, general", arm, 0, None


def again(arms):
    """Starts a new round with these ways to train. What the untouched model wrote, the folds and
    what the user judged stay; the former round is kept next to it."""
    if not arms or set(arms) - set(ARMS):
        sys.exit(__doc__)
    secret = voice.key()
    done = sealed(PROGRESS, secret, {})
    former = LAB / f"progress-{len(list(LAB.glob('progress*.sealed')))}.sealed"
    voice.write(former, done, secret)
    kept = ("ids", "fold", "refs", "sentences", "base", "base, general")
    voice.write(PROGRESS, {**{k: done[k] for k in kept if k in done}, "arms": arms}, secret)
    print(f"the former round is in {former.name}")


def run():
    import random

    import torch
    from peft import LoraConfig, get_peft_model

    from cohere_spike import TARGETS, load, transcribe

    secret = voice.key()
    everything = phrases(secret)
    read = [p for p in everything if not p[2].get("held")]
    held = [p for p in everything if p[2].get("held")]
    if not read:
        sys.exit("no sentences recorded: python lab.py record")
    done = sealed(PROGRESS, secret, {})
    kept = dictations(secret)
    done.setdefault("ids", [m["id"] for _, _, m in kept])
    mine = {m["id"]: (a, t, m) for a, t, m in kept if m["id"] in done["ids"]}
    order = sorted(done["ids"])  # also those deleted since, so the folds stay the same
    if "fold" not in done:
        order.sort(key=lambda i: not mine[i][2].get("fixes"))
        done["fold"] = {i: n % FOLDS for n, i in enumerate(order)}
        done["refs"] = {i: t for i, (_, t, _) in mine.items()}
    sentences = sorted([m["id"], t, len(a)] for a, t, m in everything)
    if done.get("sentences") != sentences:  # what was trained or measured on others doesn't count
        done = {k: v for k, v in done.items() if not k.startswith(("both", "phrases", "dictations 1.1", "base")) or k.endswith("general")
                and not k.startswith(("both", "phrases"))}
        done["sentences"] = sentences
    fold = done["fold"]
    general = [(a, t, "es") for a, t in common.load_fleurs("es_419-train", REHEARSE, seed=3)]
    general += [(a, t, "en") for a, t in common.load_fleurs("en_us-test", REHEARSE, seed=1, skip=GENERAL)]
    print(f"{len(mine)} dictations, {len(read)} sentences and {len(held)} held out", flush=True)

    model, processor = load(torch.bfloat16)
    model.gradient_checkpointing_enable()
    model.enable_input_require_grads()
    model = get_peft_model(model, LoraConfig(r=16, lora_alpha=32, lora_dropout=0.05, target_modules=TARGETS))
    for p in model.parameters():
        if p.requires_grad:
            p.data = p.data.float()

    def hear(items, language="es"):
        model.gradient_checkpointing_disable()
        out = transcribe(model, processor, items, language, batch_size=4)
        model.gradient_checkpointing_enable()
        return out

    def hear_mine(ids):
        return dict(zip(ids, hear([mine[i][:2] for i in ids])))

    def hear_held():
        return dict(zip([m["id"] for _, _, m in held], hear([(a, t) for a, t, _ in held]) if held else []))

    def hear_general():
        sets = (("es", common.load_fleurs("es_419-test", GENERAL, seed=1)), ("en", common.load_fleurs("en_us-test", GENERAL, seed=1)))
        return [round(common.wer([t for _, t in d], hear(d, lang)), 4) for lang, d in sets]

    def step(name, measure):
        if name in done:
            return
        start = time.time()
        done[name] = measure()
        voice.write(PROGRESS, done, secret)
        print(f"{time.strftime('%T')} {name}: {time.time() - start:.0f} s", flush=True)

    def measure(arm, n, k):
        torch.manual_seed(100 * n + (FOLDS if k is None else k))
        random.seed(100 * n + (FOLDS if k is None else k))
        user_spike.reset(model)
        data = list(general)
        if arm != "phrases":
            data += [(a, t, "es") for i, (a, t, _) in mine.items() if len(a) <= user_spike.LONGEST and fold[i] != k]
        if arm != "dictations":
            data += [(a, t, "es") for a, t, _ in read]
        before = {name: b.clone() for name, b in model.named_buffers()}
        user_spike.train(model, processor, data, RECIPE)
        if any(not torch.equal(b, before[name]) for name, b in model.named_buffers()):
            sys.exit("training changed more than the adapter: the next one wouldn't start from the original")
        if k is None:
            return hear_general()
        out = hear_mine([i for i in mine if arm == "phrases" or fold[i] == k])
        out = {"heard": out}
        if k == 0:
            out["held"] = hear_held()
        if arm == "phrases" and n == 0:
            out["general"] = hear_general()
        return out

    if "base" not in done or "base, general" not in done:
        user_spike.reset(model)
    step("base", lambda: {"heard": hear_mine(list(mine)), "held": hear_held()})
    step("base, general", hear_general)
    for name, arm, n, k in steps(done):
        step(name, lambda: measure(arm, n, k))


def heard(done):
    """What each model wrote: {(arm, repetition): {dictation: text}}."""
    out = {("base", 0): done["base"]["heard"]}
    for name, arm, n, k in steps(done):
        if k is not None:
            out.setdefault((arm, n), {}).update(done[name]["heard"])
    return out


def disagreements(done):
    """{dictation: the different versions of it}, where any model or the pasted text differs."""
    out = {}
    models = heard(done)
    for i, ref in done["refs"].items():
        versions = {}
        for text in [ref] + [m[i] for m in models.values() if i in m]:
            versions.setdefault(common.normalize(text), text)
        if len(versions) > 1:
            out[i] = list(versions.values())
    return out


def known(secret, done):
    """(true texts, the dictations whose text is known, those still to review, the unclear ones).
    Known: all the models agree, or the user said. The text pasted is mostly the untouched model's
    own, so it would count in its favour."""
    verdicts, models = sealed(VERDICTS, secret, {}), heard(done)
    pending = [i for i in disagreements(done) if i not in verdicts]
    refs = {**done["refs"], **{i: v["text"] for i, v in verdicts.items() if v.get("text")}}
    unclear = {i for i, v in verdicts.items() if not v.get("text")}
    ids = [i for i in refs if i not in unclear and i not in pending and all(i in m for m in models.values()) and user_spike.words(refs[i])]
    return refs, ids, pending, unclear


def report():
    """Only over the dictations where what was said is known."""
    secret = voice.key()
    done = sealed(PROGRESS, secret, {})
    models, names = heard(done), list(terms(secret))
    refs, ids, pending, unclear = known(secret, done)
    if not ids:
        sys.exit("nothing to compare yet: python lab.py review")
    lengths = np.array([len(user_spike.words(refs[i])) for i in ids])
    spoken = {}
    for _, _, m in phrases(secret):
        if m.get("held"):
            continue
        spoken[common.normalize(m["term"])] = spoken.get(common.normalize(m["term"]), 0) + 1
    result = {"dictations": len(ids), "unclear": len(unclear), "reviewed": len(sealed(VERDICTS, secret, {})), "not_reviewed_yet": len(pending),
              "sentences_per_term": [spoken.get(t, 0) for t in names]}
    # Read in one sitting with the ones trained on: whether the word was learned at all, no more.
    held = {m["id"]: t for _, t, m in phrases(secret) if m.get("held")}
    result["sentences_held_out"] = len(held)
    base = None
    for arm in ["base", *done.get("arms", ARMS)]:
        runs = [[user_spike.score(names, refs[i], m[i]) for i in ids] for (a, _), m in models.items() if a == arm]
        errors = np.array([[x["errors"] for x in r] for r in runs])
        counts = np.array([[x["terms"] for x in r] for r in runs]).sum(1)  # repetition, term, (said, found, invented)
        row = {"wer_each_time": [round(e.sum() / lengths.sum(), 4) for e in errors],
               "terms_said_found_invented": [c.sum(0).tolist() for c in counts],
               "each_term_mean": counts.mean(0).round(1).tolist()}
        if held:
            sources = [done["base"]] if arm == "base" else [done[f"{arm} {n + 1}.1"] for n in range(ARMS[arm])]
            row["held_sentences_said_found_invented"] = [
                np.array([user_spike.score(names, t, s["held"][i])["terms"] for i, t in held.items()]).sum((0, 1)).tolist() for s in sources]
        mean = errors.mean(0)
        if base is None:
            base, row["general_es_en"] = mean, done["base, general"]
        else:
            row["wer_change_95"] = user_spike.wer_change({"base": base, "tuned": mean}, lengths)
            row["better_worse"] = [int((mean < base).sum()), int((mean > base).sum())]
            row["general_es_en"] = done["phrases 1.1"]["general"] if arm == "phrases" else done[f"{arm}, general"]
        result[arm] = row
    common.save_result("user-lab", result)


if __name__ == "__main__":
    if sys.argv[1:] == ["run"]:
        run()
    elif sys.argv[1:] == ["report"]:
        report()
    elif sys.argv[1:2] == ["again"]:
        again(sys.argv[2:])
    else:
        sys.exit(__doc__)
