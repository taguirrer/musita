"""Cohere Transcribe 2.0: measure and fine-tune with LoRA, like whisper_spike.py.

    python cohere_spike.py eval  --name base [--adapter DIR]
    python cohere_spike.py train --name lora-r16 --train 160 --epochs 2

Starts from the original weights (CohereLabs/cohere-transcribe-2.0, Apache-2.0, not gated) in
bf16. Prompts use the "clean" transcript mode: dictation wants text without fillers.
"""

import argparse
import math
import random
import time

import numpy as np
import torch

import common

HF_DIR = common.SPIKE / "models" / "cohere-transcribe-2.0"
DEVICE = "mps" if torch.backends.mps.is_available() else "cpu"
MODE = "clean"
# Attention everywhere and the decoder's MLP; the encoder's two feed-forwards per block are
# most of the model, so they are left out unless asked for.
TARGETS = r".*\.(encoder|decoder)\.layers\.\d+\.(self_attn|encoder_attn)\.(q|k|v|o)_proj|.*\.decoder\.layers\.\d+\.mlp\.(gate|up|down)_proj"
TARGETS_WITH_FFN = TARGETS + r"|.*\.encoder\.layers\.\d+\.feed_forward[12]\.(gate|up|down)_proj"


def load(dtype):
    from transformers import AutoModelForSpeechSeq2Seq, AutoProcessor

    processor = AutoProcessor.from_pretrained(HF_DIR)
    # Straight to the GPU: through the CPU there are two copies of its 4 GB for a while.
    model = AutoModelForSpeechSeq2Seq.from_pretrained(HF_DIR, torch_dtype=dtype, device_map={"": DEVICE})
    return model, processor


def train_mode(model):
    """Ready to train the adapter and nothing else. The encoder's batch norms would go on
    averaging what they are fed: that isn't in the adapter, so it wouldn't reach the app, and
    going back to the original weights wouldn't undo it."""
    model.train()
    for module in model.modules():
        if isinstance(module, torch.nn.modules.batchnorm._BatchNorm):
            module.eval()


def transcribe(model, processor, data, language, batch_size=8):
    model.eval()
    texts = []
    with torch.no_grad():
        for i in range(0, len(data), batch_size):
            audio = [s for s, _ in data[i:i + batch_size]]
            inputs = processor.apply_transcription_request(audio, language=language, transcript_mode=MODE,
                                                           return_tensors="pt")
            chunks = inputs.pop("audio_chunk_index", None)
            inputs = {k: (v.to(DEVICE, dtype=model.dtype) if v.is_floating_point() else v.to(DEVICE))
                      for k, v in inputs.items() if isinstance(v, torch.Tensor)}
            ids = model.generate(**inputs, max_new_tokens=256)
            texts += processor.decode(ids, skip_special_tokens=True, audio_chunk_index=chunks)
    return [t.strip() for t in texts]


def evaluate(model, processor, es_count=150, en_count=80):
    es = common.load_fleurs("es_419-test", es_count, seed=1)
    en = common.load_fleurs("en_us-test", en_count, seed=1)
    with common.Meter() as meter:
        es_hyp = transcribe(model, processor, es, "es")
    en_hyp = transcribe(model, processor, en, "en")
    return {
        "wer_es": round(common.wer([t for _, t in es], es_hyp), 4),
        "wer_en": round(common.wer([t for _, t in en], en_hyp), 4),
        "es_utterances": len(es),
        "es_audio_minutes": round(sum(len(s) for s, _ in es) / common.SAMPLE_RATE / 60, 1),
        "es_eval": meter.report(),
        "examples": [{"ref": r, "hyp": h} for (_, r), h in list(zip(es, es_hyp))[:5]],
    }


def cmd_eval(args):
    with common.Meter() as meter:
        model, processor = load(torch.bfloat16)
    if args.adapter:
        from peft import PeftModel

        model = PeftModel.from_pretrained(model, args.adapter).to(DEVICE)
    result = {"model": args.name, "adapter": args.adapter, "load": meter.report()}
    result.update(evaluate(model, processor))
    common.save_result(f"cohere-eval-{args.name}", result)


def training_inputs(processor, part):
    audio = [s for s, _ in part]
    prompts = processor.apply_transcription_request(audio, language="es", transcript_mode=MODE, tokenize=False)
    texts = [p + t + "<|endoftext|>" for p, (_, t) in zip(prompts, part)]
    inputs = processor(audio=audio, text=texts, output_labels=True, return_tensors="pt")
    inputs.pop("audio_chunk_index", None)
    return {k: v.to(DEVICE) for k, v in inputs.items() if isinstance(v, torch.Tensor)}


def cmd_train(args):
    from peft import LoraConfig, get_peft_model

    torch.manual_seed(0)
    random.seed(0)
    dtype = torch.bfloat16
    model, processor = load(dtype)
    if args.checkpointing:
        model.gradient_checkpointing_enable()
        model.enable_input_require_grads()
    config = LoraConfig(r=args.rank, lora_alpha=args.rank * 2, lora_dropout=0.05,
                        target_modules=TARGETS_WITH_FFN if args.ffn else TARGETS)
    model = get_peft_model(model, config)
    for p in model.parameters():  # adapters train in float32, the frozen base stays bf16
        if p.requires_grad:
            p.data = p.data.float()
    trainable = sum(p.numel() for p in model.parameters() if p.requires_grad)

    data = common.load_fleurs("es_419-train", args.train, seed=2)
    audio_minutes = sum(len(s) for s, _ in data) / common.SAMPLE_RATE / 60
    parameters = [p for p in model.parameters() if p.requires_grad]
    optimizer = torch.optim.AdamW(parameters, lr=args.lr, weight_decay=0.01)
    steps = math.ceil(len(data) / args.batch) * args.epochs
    warmup = max(1, steps // 10)
    schedule = torch.optim.lr_scheduler.LambdaLR(
        optimizer, lambda s: min(1.0, (s + 1) / warmup) * max(0.0, (steps - s) / max(1, steps - warmup)))

    losses = []
    train_mode(model)
    with common.Meter() as meter:
        step = 0
        for epoch in range(args.epochs):
            random.shuffle(data)
            for i in range(0, len(data), args.batch):
                batch = data[i:i + args.batch]
                optimizer.zero_grad()
                total = 0.0
                for j in range(0, len(batch), args.micro):
                    part = batch[j:j + args.micro]
                    inputs = training_inputs(processor, part)
                    inputs = {k: (v.to(dtype) if v.is_floating_point() else v) for k, v in inputs.items()}
                    loss = model(**inputs).loss * len(part) / len(batch)
                    loss.backward()
                    total += loss.item()
                torch.nn.utils.clip_grad_norm_(parameters, 1.0)
                optimizer.step()
                schedule.step()
                step += 1
                losses.append(round(total, 4))
                if step % 5 == 0 or step == steps:
                    print(f"epoch {epoch + 1} step {step}/{steps} loss {np.mean(losses[-5:]):.3f} "
                          f"{time.time() - meter.start:.0f}s", flush=True)

    out = common.SPIKE / "adapters" / f"cohere-{args.name}"
    model.save_pretrained(out)
    result = {
        "model": args.name, "rank": args.rank, "ffn": args.ffn, "trainable_params": trainable,
        "train_utterances": len(data), "train_audio_minutes": round(audio_minutes, 1),
        "epochs": args.epochs, "lr": args.lr, "batch": args.batch, "micro": args.micro,
        "checkpointing": args.checkpointing, "train": meter.report(),
        "seconds_per_audio_minute_per_epoch": round(meter.seconds / audio_minutes / args.epochs, 1),
        "loss_first": losses[:3], "loss_last": losses[-3:], "adapter": str(out),
        "adapter_mb": round(sum(f.stat().st_size for f in out.rglob("*") if f.is_file()) / 1e6, 1),
    }
    common.save_result(f"cohere-train-{args.name}", result)


def main():
    parser = argparse.ArgumentParser()
    sub = parser.add_subparsers(dest="command", required=True)
    e = sub.add_parser("eval")
    e.add_argument("--name", required=True)
    e.add_argument("--adapter")
    t = sub.add_parser("train")
    t.add_argument("--name", required=True)
    t.add_argument("--train", type=int, default=160)
    t.add_argument("--epochs", type=int, default=2)
    t.add_argument("--rank", type=int, default=16)
    t.add_argument("--lr", type=float, default=1e-4)
    t.add_argument("--batch", type=int, default=8)
    t.add_argument("--micro", type=int, default=2)
    t.add_argument("--ffn", action="store_true")
    t.add_argument("--checkpointing", action="store_true")
    args = parser.parse_args()
    {"eval": cmd_eval, "train": cmd_train}[args.command](args)


if __name__ == "__main__":
    main()
