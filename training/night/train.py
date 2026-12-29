"""Teaches Cohere Transcribe or Whisper how the user speaks, from their own dictations. Musita starts it at
night (see Sources/Musita/NightRun.swift), and nothing else has to.

On its input it gets blocks, each a 32-bit little-endian length and that much JSON. The first says
where things are:

    engine    "cohere" or "whisper": what differs between them is in cohere.py and whisper.py
    languages the ones it is taught in
    model     folder with the model's description, from prepare.py
    speech    folder with the sentences read by others, from prepare.py
    original  the model the app downloaded, which is never changed
    adapter   what was learned on earlier nights, to go on from; may be missing
    tuned     where to write the new model
    learned   and its adapter
    automatic whether the user lets the model tell the language, which is asked for differently

Each of the rest is a dictation: its text, its language if it was chosen, and how many samples
come right after it, 16-bit at 16 kHz. What was said only goes through this pipe and stays in memory. What this
prints, a JSON line at a time, are numbers; of an error, only its kind and place, since its
message may quote a dictation.

What is trained is a LoRA adapter: small matrices next to the attention's and the decoder's.
They are kept, so each night goes on from the last with no loss, and added to the original's
weights, never to the last result's, so rounding doesn't pile up.
"""

import importlib
import json
import math
import os
import random
import struct
import sys
import threading
import time
import traceback
from pathlib import Path

RATE = 16000
RANK, BATCH, AT_ONCE = 16, 8, 2


def say(**what):
    print(json.dumps(what), flush=True)


def leave_with_parent():
    """If the app goes, however it goes, nobody is left to stop this when the user comes back."""
    parent = os.getppid()

    def watch():
        while os.getppid() == parent:
            time.sleep(1)
        os._exit(1)

    threading.Thread(target=watch, daemon=True).start()


def blocks(source):
    """(JSON, samples) for each block, until the end."""
    import numpy

    def exactly(count):
        data = source.read(count)
        if len(data) != count:
            raise EOFError("cut short")
        return data

    while head := source.read(4):
        block = json.loads(exactly(struct.unpack("<I", head)[0]))
        yield block, numpy.frombuffer(exactly(2 * block.get("samples", 0)), "<i2").astype("float32") / 32767


def study(folder, languages):
    """The sentences read by others that are mixed in, so what the model knew isn't lost."""
    import numpy

    return [(numpy.fromfile(folder / s["file"], "<i2").astype("float32") / 32767, s["text"], s["language"])
            for s in json.loads((folder / "sentences.json").read_text()) if s["use"] == "study" and s["language"] in languages]


def adapt(model, targets):
    from peft import LoraConfig, get_peft_model

    model.gradient_checkpointing_enable()
    model.enable_input_require_grads()
    model = get_peft_model(model, LoraConfig(r=RANK, lora_alpha=2 * RANK, lora_dropout=0.05, target_modules=targets))
    for p in model.parameters():
        if p.requires_grad:
            p.data = p.data.float()  # the adapter learns in 32 bits; the model stays in 16
    return model


def adapter(model):
    """What the adapter has of its own, by name."""
    return {n: p for n, p in model.named_parameters() if p.requires_grad}


def restore(model, path):
    from safetensors.torch import load_file

    import torch

    saved, own = load_file(path), adapter(model)
    if saved.keys() != own.keys():
        raise ValueError("the adapter is another model's")
    with torch.no_grad():
        for name, p in own.items():
            p.copy_(saved[name])


def save(model, path):
    from safetensors.torch import save_file

    save_file({n: p.detach().cpu().contiguous() for n, p in adapter(model).items()}, path)


def changes(model, share):
    """What the adapter adds to each weight, or that share of it, worked out when it is asked for."""
    import torch

    def added(module):
        with torch.no_grad():
            a, b = (m["default"].weight.float().cpu() for m in (module.lora_A, module.lora_B))
            return (b @ a * module.scaling["default"] * share).numpy()

    prefix = "base_model.model."
    return {f"{name.removeprefix(prefix)}.weight": (lambda module=module: added(module))
            for name, module in model.named_modules() if hasattr(module, "lora_A") and "default" in module.lora_A}


def train(model, kind, teacher, data):
    import torch

    parameters = list(adapter(model).values())
    optimizer = torch.optim.AdamW(parameters, lr=kind.RATE_OF_LEARNING, weight_decay=0.01)
    steps = math.ceil(len(data) / BATCH) * kind.EPOCHS
    warmup = max(1, steps // 10)
    schedule = torch.optim.lr_scheduler.LambdaLR(
        optimizer, lambda s: min(1.0, (s + 1) / warmup) * max(0.0, (steps - s) / max(1, steps - warmup)))
    model.train()
    # The batch norms would go on averaging what they hear, which isn't part of the adapter.
    for module in model.modules():
        if isinstance(module, torch.nn.modules.batchnorm._BatchNorm):
            module.eval()
    data = list(data)
    done = 0
    for epoch in range(kind.EPOCHS):
        random.shuffle(data)
        total = 0.0
        for i in range(0, len(data), BATCH):
            batch = data[i:i + BATCH]
            optimizer.zero_grad()
            for j in range(0, len(batch), AT_ONCE):
                part = batch[j:j + AT_ONCE]
                loss = teacher.loss(model, part) * len(part) / len(batch)
                loss.backward()
                total += loss.item() * len(batch)
            torch.nn.utils.clip_grad_norm_(parameters, 1.0)
            optimizer.step()
            schedule.step()
            done += 1
            say(progress=round(done / steps, 3))
        if not math.isfinite(total):
            raise ArithmeticError("the training went astray")
        say(epoch=epoch + 1, of=kind.EPOCHS, loss=round(total / len(data), 4))


def main():
    source = blocks(sys.stdin.buffer)
    job, _ = next(source)
    mine = [(audio, block["text"], block.get("language")) for block, audio in source]
    import torch

    kind = importlib.import_module(job["engine"])
    torch.manual_seed(0)
    random.seed(0)
    device = "mps"
    teacher = kind.Teacher(job["model"], job["languages"], job["automatic"], device)
    model = kind.load(job["model"], job["original"], device)
    data = teacher.ready(model, study(Path(job["speech"]), job["languages"]) + mine)
    model = adapt(model, kind.TARGETS)
    if job.get("adapter"):
        restore(model, job["adapter"])
    say(dictations=len(mine), minutes=round(sum(len(a) for a, _, _ in mine) / RATE / 60, 1))
    started = time.time()
    train(model, kind, teacher, data)
    say(trained=round(time.time() - started))
    save(model, job["learned"])
    kind.write(job["original"], changes(model, kind.SHARE), job["tuned"])
    say(done=True)


if __name__ == "__main__":
    leave_with_parent()
    try:
        main()
    except BaseException as error:
        where = traceback.extract_tb(error.__traceback__)[-1]
        say(error=type(error).__name__, at=f"{Path(where.filename).name}:{where.lineno}")
        os._exit(1)
    sys.stdout.flush()
    os._exit(0)  # without waiting for Metal to put everything away
