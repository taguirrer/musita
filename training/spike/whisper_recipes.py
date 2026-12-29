"""Which recipe teaches Whisper large-v3-turbo the user's voice without making it worse at the rest?
The first one tried (whisper_spike.py, lab_checks.py) helped a lot with the voice but took general
English from 4.0 to 4.8 % of words wrong, and four times as long as Cohere Transcribe.

    python whisper_recipes.py run PIECES      when_idle.sh starts it; goes on where it was
    python whisper_recipes.py report

PIECES is a folder made by training/night/prepare.py. Trains on four in five of the dictations kept
by the app, and measures on the rest and on 150 sentences read by others in Spanish, English and
Catalan. Only numbers are written, in results/whisper-recipes.json.

"decoder" recipes leave the encoder, which is nine tenths of the work, as it was: what it makes of
each recording is worked out once. "x0.6" adds only that share of what was learned.
"""

import json
import math
import random
import subprocess
import sys
import time
from pathlib import Path

import numpy as np
import torch

import common
import ggml_whisper
import voice

GGML = Path.home() / ".local/share/whisper/ggml-large-v3-turbo.bin"
OUT = common.RESULTS / "whisper-recipes.json"
LANGUAGES = ["es", "en", "ca"]
# name: (layers, learning rate, rounds)
RECIPES = {
    "decoder 1e-4 x4": ("decoder", 1e-4, 4),
    "decoder 5e-5 x4": ("decoder", 5e-5, 4),
    "decoder 2e-4 x3": ("decoder", 2e-4, 3),
    "all 5e-5 x2": ("all", 5e-5, 2),
    "all 1e-4 x3": ("all", 1e-4, 3),
}
SHARES = [1.0, 0.6]
PARTS = r"(self_attn|encoder_attn)\.(q|k|v|out)_proj|fc1|fc2"
BATCH, AT_ONCE, DEVICE = 8, 2, "mps"


class Whisper:
    def __init__(self, folder):
        from transformers import GenerationConfig, WhisperFeatureExtractor, WhisperTokenizerFast

        self.model = ggml_whisper.to_hf(ggml_whisper.read(GGML), folder, dtype=torch.bfloat16).to(DEVICE)
        self.extractor = WhisperFeatureExtractor.from_pretrained(folder)
        self.tokenizer = WhisperTokenizerFast.from_pretrained(folder)
        config = GenerationConfig.from_pretrained(folder)
        self.languages = {k.strip("<|>"): v for k, v in config.lang_to_id.items()}
        self.start, self.end = config.decoder_start_token_id, self.tokenizer.convert_tokens_to_ids("<|endoftext|>")
        self.after = [config.task_to_id["transcribe"], config.no_timestamps_token_id]
        self.never = [t for t in config.suppress_tokens]
        self.first = [t for t in config.begin_suppress_tokens]

    def mel(self, audio):
        return self.extractor(audio, sampling_rate=common.SAMPLE_RATE, return_tensors="pt").input_features.to(DEVICE, torch.bfloat16)

    @torch.no_grad()
    def encode(self, audio, at_once=4):
        """What the encoder makes of each recording, in main memory."""
        encoder = self.model.get_encoder()
        return [e for i in range(0, len(audio), at_once) for e in encoder(self.mel(audio[i:i + at_once])).last_hidden_state.cpu()]

    @torch.no_grad()
    def language(self, encoded):
        ids = list(self.languages.values())
        logits = self.model(encoder_outputs=(encoded[None].to(DEVICE),), decoder_input_ids=torch.tensor([[self.start]], device=DEVICE)).logits[0, -1]
        return list(self.languages)[int(logits[ids].argmax())]

    @torch.no_grad()
    def write(self, encoded, language, at_once=16, longest=200):
        """The text of each, taking the likeliest word every time, as the app does."""
        order, out = sorted(range(len(encoded)), key=lambda i: language[i]), [None] * len(encoded)
        for i in range(0, len(order), at_once):
            part = order[i:i + at_once]
            states = (torch.stack([encoded[j] for j in part]).to(DEVICE),)
            ids = torch.tensor([[self.start, self.languages[language[j]], *self.after] for j in part], device=DEVICE)
            said, over, past = [[] for _ in part], [False] * len(part), None
            for step in range(longest):
                made = self.model(encoder_outputs=states, decoder_input_ids=ids, past_key_values=past, use_cache=True)
                logits, past = made.logits[:, -1].float(), made.past_key_values
                logits[:, self.never + (self.first if step == 0 else [])] = -math.inf
                logits[:, self.end + 1:] = -math.inf
                ids = logits.argmax(-1, keepdim=True)
                for k, token in enumerate(ids[:, 0].tolist()):
                    over[k] = over[k] or token == self.end
                    if not over[k]:
                        said[k].append(token)
                if all(over):
                    break
            for j, tokens in zip(part, said):
                out[j] = self.tokenizer.decode(tokens).strip()
        return out

    def loss(self, part, encoder):
        """`part`: (audio, encoded, text, language) each."""
        rows = [[self.start, self.languages[l], *self.after, *self.tokenizer(" " + t, add_special_tokens=False).input_ids, self.end]
                for _, _, t, l in part]
        longest = max(map(len, rows))
        ids = torch.tensor([r[:-1] + [self.end] * (longest - len(r)) for r in rows], device=DEVICE)
        labels = torch.tensor([[-100] * 3 + r[4:] + [-100] * (longest - len(r)) for r in rows], device=DEVICE)
        given = {"input_features": self.mel([a for a, _, _, _ in part])} if encoder else {"encoder_outputs": (torch.stack([e for _, e, _, _ in part]).to(DEVICE),)}
        logits = self.model(**given, decoder_input_ids=ids).logits
        return torch.nn.functional.cross_entropy(logits.flatten(0, 1).float(), labels.flatten(), ignore_index=-100)


def adapted(model, layers):
    from peft import LoraConfig, get_peft_model

    side = "decoder" if layers == "decoder" else "(encoder|decoder)"
    if layers == "all":
        model.gradient_checkpointing_enable()
        model.enable_input_require_grads()
    model = get_peft_model(model, LoraConfig(r=16, lora_alpha=32, lora_dropout=0.05, target_modules=rf".*\.{side}\.layers\.\d+\.({PARTS})"))
    for p in model.parameters():
        if p.requires_grad:
            p.data = p.data.float()
    return model


def train(whisper, data, layers, rate, rounds):
    parameters = [p for p in whisper.model.parameters() if p.requires_grad]
    optimizer = torch.optim.AdamW(parameters, lr=rate, weight_decay=0.01)
    steps = math.ceil(len(data) / BATCH) * rounds
    warmup = max(1, steps // 10)
    schedule = torch.optim.lr_scheduler.LambdaLR(
        optimizer, lambda s: min(1.0, (s + 1) / warmup) * max(0.0, (steps - s) / max(1, steps - warmup)))
    whisper.model.train()
    data = list(data)
    for _ in range(rounds):
        random.shuffle(data)
        for i in range(0, len(data), BATCH):
            batch = data[i:i + BATCH]
            optimizer.zero_grad()
            for j in range(0, len(batch), AT_ONCE):
                part = batch[j:j + AT_ONCE]
                (whisper.loss(part, layers == "all") * len(part) / len(batch)).backward()
            torch.nn.utils.clip_grad_norm_(parameters, 1.0)
            optimizer.step()
            schedule.step()
    whisper.model.eval()


def share(model, amount):
    for module in model.modules():
        if isinstance(getattr(module, "scaling", None), dict) and "default" in module.scaling:
            module.scaling["default"] = 2.0 * amount


def times(name, text):
    return sum(text[i:i + len(name)] == name for i in range(len(text) - len(name) + 1))


def score(reference, heard, names=()):
    import jiwer

    right, written = common.normalize(reference), common.normalize(heard)
    out = jiwer.process_words(right, written) if right and written else None
    errors = out.substitutions + out.deletions + out.insertions if out else max(len(right.split()), len(written.split()))
    said = [times(n, right.split()) for n in names]
    got = [times(n, written.split()) for n in names]
    return [len(right.split()), errors, sum(said), sum(map(min, said, got)), sum(max(0, g - s) for s, g in zip(said, got))]


def dictations():
    """(audio, text, for the exam) of each that can be used, and the user's names."""
    items = [(a, t, voice.is_eval({"id": m["id"].upper()}), m) for a, t, m in voice.load() if 0.5 <= len(a) / common.SAMPLE_RATE <= 30]
    fixes = {f["meant"] for *_, m in items for f in m.get("fixes", [])}
    words = {w for f in fixes for w in f.split()}
    out = subprocess.run(["osascript", "-l", "JavaScript", "-e", voice.SPELLER], input=json.dumps(sorted(words)), capture_output=True, text=True, check=True)
    odd = json.loads(out.stdout)
    names = {tuple(common.normalize(n).split()) for n in [p["meant"] for p in voice.pronunciations()] + [f for f in fixes if any(w in odd for w in f.split())]}
    return [i[:3] for i in items], [list(n) for n in names if n]


def run(pieces, few=None):
    done = json.loads(OUT.read_text()) if OUT.exists() and not few else {}
    if all(f"{name} x{s}" in done for name in RECIPES for s in SHARES):
        return print("all measured")
    listed = json.loads((pieces / "speech/sentences.json").read_text())
    if few:
        listed = [s for s in listed if int(s["file"].split("-")[2][:3]) < few]
    speech = [(np.fromfile(pieces / "speech" / s["file"], "<i2").astype(np.float32) / 32767, s["text"], s["language"], s["use"]) for s in listed]
    mine, names = ([], []) if few else dictations()
    whisper = Whisper(pieces / "whisper")
    start = time.time()
    made = {"speech": whisper.encode([a for a, *_ in speech]), "mine": whisper.encode([a for a, *_ in mine])}
    tongue = [whisper.language(e) for e in made["mine"]]
    own = [(a, e, t, l, exam) for (a, t, exam), e, l in zip(mine, made["mine"], tongue) if l in LANGUAGES]
    general = [(a, e, t, l) for (a, t, l, use), e in zip(speech, made["speech"]) if use == "exam"]
    data = [(a, e, t, l) for (a, t, l, use), e in zip(speech, made["speech"]) if use == "study"] + [o[:4] for o in own if not o[4]]
    exam = [o[:4] for o in own if o[4]]
    print(f"{len(data)} to train on, {len(exam)} of the user's to examine, {len(names)} names; heard in {time.time() - start:.0f} s", flush=True)

    def marks(encoder):
        out = {}
        for what, items in (("own", exam), *((l, [g for g in general if g[3] == l]) for l in LANGUAGES)):
            encoded = whisper.encode([a for a, *_ in items]) if encoder else [e for _, e, *_ in items]
            texts = whisper.write(encoded, [i[3] for i in items])
            scores = [score(i[2], t, names if what == "own" else ()) for i, t in zip(items, texts)]
            out[what] = [sum(s[k] for s in scores) for k in range(5)]
            if what == "own":
                out["errors"] = [s[1] for s in scores]
        return out

    def keep(name, what):
        done[name] = what
        if not few:
            OUT.write_text(json.dumps(done))
        print(time.strftime("%T"), name, {k: v for k, v in what.items() if k != "errors"}, flush=True)

    whisper.model.eval()
    if "original" not in done:
        keep("original", marks(False))
    plain = whisper.model
    for name, (layers, rate, rounds) in RECIPES.items():
        if all(f"{name} x{s}" in done for s in SHARES):
            continue
        torch.manual_seed(0)
        random.seed(0)
        start = time.time()
        whisper.model = adapted(plain, layers)
        train(whisper, data, layers, rate, rounds)
        took = round(time.time() - start)
        if layers == "all":
            whisper.model.gradient_checkpointing_disable()
        for s in SHARES:
            share(whisper.model, s)
            keep(f"{name} x{s}", {**marks(layers == "all"), "seconds": took, "gb": round(torch.mps.driver_allocated_memory() / 1e9, 1)})
        plain = whisper.model.unload()
        torch.mps.empty_cache()


def report():
    done = json.loads(OUT.read_text())
    base = done["original"]
    print(f"{'':22} own wrong   names (extra)   " + "   ".join(f"{l:>6}" for l in LANGUAGES) + "   min")
    for name, m in done.items():
        words, wrong, said, found, extra = m["own"]
        rng = np.random.default_rng(0)
        change = np.array(m["errors"]) - np.array(base["errors"])
        spread = np.percentile(change[rng.integers(0, len(change), (2000, len(change)))].sum(1), [2.5, 97.5])
        print(f"{name:22} {wrong:4} of {words}  {found:2} of {said} ({extra})   " + "   ".join(f"{100 * m[l][1] / m[l][0]:5.2f}%" for l in LANGUAGES)
              + f"   {m.get('seconds', 0) / 60:.1f}   change {change.sum():+} [{spread[0]:+.0f}, {spread[1]:+.0f}]")


if __name__ == "__main__":
    if sys.argv[1:2] == ["run"] and len(sys.argv) in (3, 4):
        run(Path(sys.argv[2]), int(sys.argv[3]) if len(sys.argv) == 4 else None)
    elif sys.argv[1:] == ["report"]:
        report()
    else:
        sys.exit(__doc__)
