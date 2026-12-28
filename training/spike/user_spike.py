"""Does training on the user's own dictations help? Cohere Transcribe 2.0, cross-validated.

    python user_spike.py --name plain
    python user_spike.py --name focus --repeat-fixed 4 --epochs 6

There is little audio, so every dictation is held out once: train on four fifths, measure on
the rest, five times over, each time from the original weights. The references are what the app
pasted plus the user's fixes; the app's engine is this same model, so words it got wrong and
nobody fixed count in its favour. The error rate is therefore flattering to the base model, and
the hits on the words the user fixed or the app noted ("terms") are the fairer number. They are
counted apart for terms the fold trained on in some other dictation ("seen") and terms it never
met, which it can't have learned.

Dictations over 30 s are measured but not trained on: in pieces they take 40 % longer and gave
nothing (long_spike.py).

FLEURS sentences are mixed in so the model keeps its general Spanish and English, and measured
at the end. Only numbers are printed and written to disk, never what was dictated: not even the terms.
"""

import argparse
import hmac
import json
import math
import random
import time

import numpy as np
import torch

import common
import pieces
import voice
from cohere_spike import DEVICE, MODE, TARGETS, load, train_mode, transcribe

LONGEST = pieces.LONGEST * common.SAMPLE_RATE  # what training takes at once


def words(text):
    return common.normalize(text).split()


def times(term, text):
    """How often a term, of one word or several, is in a text."""
    term, text = words(term), words(text)
    return sum(text[i:i + len(term)] == term for i in range(len(text) - len(term) + 1)) if term else 0


def term_counts(terms, reference, hypothesis):
    """Times the terms were said, found, and written where they weren't said."""
    said = found = invented = 0
    for term in terms:
        r, h = times(term, reference), times(term, hypothesis)
        said, found, invented = said + r, found + min(r, h), invented + max(0, h - r)
    return np.array([said, found, invented])


def score(terms, reference, hypothesis):
    """What is kept of a transcription: how many words are wrong, and the counts of each term."""
    import jiwer

    out = jiwer.process_words(common.normalize(reference), common.normalize(hypothesis))
    return {"errors": out.substitutions + out.deletions + out.insertions,
            "terms": [term_counts([t], reference, hypothesis).tolist() for t in terms]}


def wer_change(errors, lengths, draws=2000):
    """95 % interval of tuned minus base error rate, drawing the dictations again and again."""
    change, lengths = errors["tuned"] - errors["base"], np.array(lengths)
    picks = np.random.default_rng(0).integers(0, len(lengths), (draws, len(lengths)))
    return [round(float(x), 4) for x in np.percentile(change[picks].sum(1) / lengths[picks].sum(1), [2.5, 97.5])]


class Progress:
    """The numbers measured so far, so a run stopped halfway goes on where it was. It keeps to the
    dictations it started with, and starts over if what is known of them has changed."""

    def __init__(self, name):
        self.path = common.RESULTS / f"user-{name}.partial.json"
        self.done = json.loads(self.path.read_text()) if self.path.exists() else {}

    def begin(self, ids, what):
        # Keyed, so that nothing of the text can be worked out from it.
        key = hmac.new(voice.key(), json.dumps(what, ensure_ascii=False).encode(), "sha256").hexdigest()
        if self.done.get("key") != key:
            self.done = {"key": key, "ids": ids}

    def step(self, name, measure):
        if name not in self.done:
            start = time.time()
            self.done[name] = measure()
            common.RESULTS.mkdir(parents=True, exist_ok=True)
            fresh = self.path.with_suffix(".new")
            fresh.write_text(json.dumps(self.done))
            fresh.replace(self.path)
            print(f"{time.strftime('%T')} {name}: {time.time() - start:.0f} s", flush=True)
        return self.done[name]


def inputs_for(processor, part):
    prompts = [processor.apply_transcription_request([s], language=lang, transcript_mode=MODE, tokenize=False)
               for s, _, lang in part]
    prompts = [p[0] if isinstance(p, list) else p for p in prompts]
    texts = [p + t + "<|endoftext|>" for p, (_, t, _) in zip(prompts, part)]
    inputs = processor(audio=[s for s, _, _ in part], text=texts, output_labels=True, return_tensors="pt")
    inputs.pop("audio_chunk_index", None)
    return {k: (v.to(DEVICE, dtype=torch.bfloat16) if v.is_floating_point() else v.to(DEVICE))
            for k, v in inputs.items() if isinstance(v, torch.Tensor)}


def adapt(model, rank):
    """The model with an adapter to train; its own weights stay as they are."""
    from peft import LoraConfig, get_peft_model

    model.gradient_checkpointing_enable()
    model.enable_input_require_grads()
    model = get_peft_model(model, LoraConfig(r=rank, lora_alpha=rank * 2, lora_dropout=0.05, target_modules=TARGETS))
    for p in model.parameters():
        if p.requires_grad:
            p.data = p.data.float()
    return model


def reset(model):
    """Back to the original weights: an adapter that changes nothing."""
    for module in model.modules():
        if hasattr(module, "reset_lora_parameters"):
            module.reset_lora_parameters("default", True)


def train(model, processor, data, args, inputs=inputs_for):
    parameters = [p for p in model.parameters() if p.requires_grad]
    optimizer = torch.optim.AdamW(parameters, lr=args.lr, weight_decay=0.01)
    steps = math.ceil(len(data) / args.batch) * args.epochs
    warmup = max(1, steps // 10)
    schedule = torch.optim.lr_scheduler.LambdaLR(
        optimizer, lambda s: min(1.0, (s + 1) / warmup) * max(0.0, (steps - s) / max(1, steps - warmup)))
    train_mode(model)
    data, losses = list(data), []
    for _ in range(args.epochs):
        random.shuffle(data)
        for i in range(0, len(data), args.batch):
            batch, total = data[i:i + args.batch], 0.0
            optimizer.zero_grad()
            for j in range(0, len(batch), args.micro):
                part = batch[j:j + args.micro]
                loss = model(**inputs(processor, part)).loss * len(part) / len(batch)
                loss.backward()
                total += loss.item()
            torch.nn.utils.clip_grad_norm_(parameters, 1.0)
            optimizer.step()
            schedule.step()
            losses.append(total)
    torch.mps.empty_cache()
    return losses


def main():
    parser = argparse.ArgumentParser()
    parser.add_argument("--name", required=True)
    parser.add_argument("--epochs", type=int, default=4)
    parser.add_argument("--lr", type=float, default=1e-4)
    parser.add_argument("--rank", type=int, default=16)
    parser.add_argument("--repeat-fixed", type=int, default=1)
    parser.add_argument("--rehearse", type=int, default=16, help="FLEURS sentences per language")
    parser.add_argument("--general", type=int, default=150, help="FLEURS sentences per language to measure")
    parser.add_argument("--folds", type=int, default=5)
    parser.add_argument("--batch", type=int, default=8)
    parser.add_argument("--micro", type=int, default=2)
    args = parser.parse_args()
    torch.manual_seed(0)
    random.seed(0)

    kept = voice.load()
    progress = Progress(args.name)
    ids = progress.done.get("ids")
    mine = [(a, t, m) for a, t, m in kept if words(t) and (ids is None or m["id"] in ids)]
    short = {i for i, (a, _, _) in enumerate(mine) if len(a) <= LONGEST}
    terms = sorted({" ".join(words(f["meant"])) for _, _, m in mine for f in m.get("fixes", [])}
                   | {" ".join(words(n["meant"])) for n in voice.pronunciations()})
    # Dictations with fixes are spread over the folds.
    order = sorted(range(len(mine)), key=lambda i: (not mine[i][2].get("fixes"), mine[i][2]["id"]))
    fold = {i: n % args.folds for n, i in enumerate(order)}
    general = [(a, t, "es") for a, t in common.load_fleurs("es_419-train", args.rehearse, seed=3)]
    # English has no train split here: sentences beyond the ones measured below.
    general += [(a, t, "en") for a, t in common.load_fleurs("en_us-test", args.rehearse, seed=1, skip=args.general)]
    print(f"{len(mine)} dictations ({len(mine) - len(short)} over 30 s only measured), {len(terms)} terms", flush=True)

    model, processor = load(torch.bfloat16)
    model = adapt(model, args.rank)

    def hear(items):
        """What the model writes for each, the long ones cut like the app does: 30 s at most."""
        cut = [np.split(a, pieces.cuts(a) or []) for a, *_ in items]
        model.gradient_checkpointing_disable()
        out = iter(transcribe(model, processor, [(a, "") for c in cut for a in c], "es", batch_size=4))
        model.gradient_checkpointing_enable()
        return [" ".join(next(out) for _ in c) for c in cut]

    def training_set(indices):
        return general + [(mine[i][0], mine[i][1], "es") for i in indices if i in short
                          for _ in range(args.repeat_fixed if mine[i][2].get("fixes") else 1)]

    refs = [t for _, t, _ in mine]
    progress.begin([m["id"] for _, _, m in mine], [vars(args), refs, terms, [m["id"] for _, _, m in mine]])

    def seed(n):  # each step on its own, so stopping in between changes nothing
        torch.manual_seed(n)
        random.seed(n)

    def measure_fold(k):
        out = [i for i in range(len(mine)) if fold[i] == k]
        seed(k)
        reset(model)
        start = time.time()
        losses = train(model, processor, training_set([i for i in range(len(mine)) if fold[i] != k]), args)
        return {"seconds": round(time.time() - start), "loss": [round(losses[0], 2), round(losses[-1], 2)],
                "scores": {str(i): score(terms, refs[i], h) for i, h in zip(out, hear([mine[i] for i in out]))}}

    def general_wer():
        model.gradient_checkpointing_disable()
        out = [round(common.wer([t for _, t in d], transcribe(model, processor, d, lang)), 4)
               for lang, d in (("es", common.load_fleurs("es_419-test", args.general, seed=1)),
                               ("en", common.load_fleurs("en_us-test", args.general, seed=1)))]
        model.gradient_checkpointing_enable()
        return out

    def general_tuned():
        seed(args.folds)
        reset(model)
        train(model, processor, training_set(range(len(mine))), args)
        return general_wer()

    base = progress.step("base", lambda: [score(terms, r, h) for r, h in zip(refs, hear(mine))])
    folds = [progress.step(f"fold {k + 1}", lambda: measure_fold(k)) for k in range(args.folds)]
    tuned = [folds[fold[i]]["scores"][str(i)] for i in range(len(mine))]
    if "general, base" not in progress.done:
        reset(model)
    general_scores = {"base": progress.step("general, base", general_wer),
                      "tuned": progress.step("general, tuned", general_tuned)}

    lengths = [len(words(r)) for r in refs]
    fixed = [i for i in range(len(mine)) if mine[i][2].get("fixes")]
    # Whether the fold that measured a dictation had trained on each term in some other one.
    seen = np.array([[any(times(t, refs[j]) for j in short if fold[j] != fold[i]) for t in terms] for i in range(len(mine))])
    errors = {name: np.array([x["errors"] for x in scores]) for name, scores in (("base", base), ("tuned", tuned))}
    result = {"args": vars(args), "dictations": len(mine), "with_fixes": len(fixed), "trained_on": len(short),
              "minutes": round(sum(len(a) for a, _, _ in mine) / common.SAMPLE_RATE / 60, 1),
              "train_seconds_per_fold": [f["seconds"] for f in folds], "terms": len(terms),
              "wer_change_95": wer_change(errors, lengths),
              "better": int((errors["tuned"] < errors["base"]).sum()), "worse": int((errors["tuned"] > errors["base"]).sum())}
    for name, scores in (("base", base), ("tuned", tuned)):
        counts = np.array([x["terms"] for x in scores])  # dictation, term, (said, found, invented)
        result[name] = {
            "wer": round(errors[name].sum() / sum(lengths), 4),
            "wer_fixed": round(errors[name][fixed].sum() / sum(lengths[i] for i in fixed), 4) if fixed else None,
            "terms_said_found_invented": counts.sum((0, 1)).tolist(),
            "seen_terms_said_found_invented": (counts * seen[:, :, None]).sum((0, 1)).tolist(),
            # One row per term, unnamed, in the same order for both models.
            "each_term": counts.sum(0).tolist(),
            "fleurs_es_en": general_scores[name],
        }
    common.save_result(f"user-{args.name}", result)
    progress.path.unlink()


if __name__ == "__main__":
    main()
