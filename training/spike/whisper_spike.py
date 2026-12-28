"""Whisper large-v3-turbo: measure, fine-tune with LoRA, merge and write back as ggml.

    python whisper_spike.py eval   --name base [--adapter DIR] [--source ggml|hf]
    python whisper_spike.py train  --name lora-r32 --train 160 --epochs 2
    python whisper_spike.py export --adapter DIR --out ggml-turbo-tuned.bin

The model starts from the app's own ggml file by default (--source ggml), which is what the
real feature would do; --source hf loads the Hugging Face download instead, to check the two
agree.
"""

import argparse
import math
import random
import time
from pathlib import Path

import numpy as np
import torch

import common
import ggml_whisper

HF_DIR = common.SPIKE / "models" / "whisper-large-v3-turbo"
GGML = Path.home() / ".local/share/whisper/ggml-large-v3-turbo.bin"
DEVICE = "mps" if torch.backends.mps.is_available() else "cpu"
TARGETS = ["q_proj", "k_proj", "v_proj", "out_proj", "fc1", "fc2"]


def load(source, dtype):
    from transformers import GenerationConfig, WhisperForConditionalGeneration, WhisperProcessor

    processor = WhisperProcessor.from_pretrained(HF_DIR)
    if source == "hf":
        model = WhisperForConditionalGeneration.from_pretrained(HF_DIR, torch_dtype=dtype)
    else:
        model = ggml_whisper.to_hf(ggml_whisper.read(GGML), HF_DIR, dtype=dtype)
        model.generation_config = GenerationConfig.from_pretrained(HF_DIR)  # language and task tokens
    model.generation_config.forced_decoder_ids = None
    return model.to(DEVICE), processor


def features(processor, batch):
    audio = [samples for samples, _ in batch]
    out = processor.feature_extractor(audio, sampling_rate=common.SAMPLE_RATE, return_tensors="pt")
    return out.input_features


def transcribe(model, processor, data, language, batch_size=8):
    model.eval()
    texts = []
    with torch.no_grad():
        for i in range(0, len(data), batch_size):
            batch = data[i:i + batch_size]
            inputs = features(processor, batch).to(DEVICE, dtype=model.dtype)
            ids = model.generate(inputs, language=language, task="transcribe", max_new_tokens=220)
            texts += processor.batch_decode(ids, skip_special_tokens=True)
    return [t.strip() for t in texts]


def evaluate(model, processor, es_count=150, en_count=80):
    es = common.load_fleurs("es_419-test", es_count, seed=1)
    en = common.load_fleurs("en_us-test", en_count, seed=1)
    with common.Meter() as meter:
        es_hyp = transcribe(model, processor, es, "es")
    es_audio = sum(len(s) for s, _ in es) / common.SAMPLE_RATE
    en_hyp = transcribe(model, processor, en, "en")
    examples = [{"ref": r, "hyp": h} for (_, r), h in list(zip(es, es_hyp))[:5]]
    return {
        "wer_es": round(common.wer([t for _, t in es], es_hyp), 4),
        "wer_en": round(common.wer([t for _, t in en], en_hyp), 4),
        "es_utterances": len(es),
        "es_audio_minutes": round(es_audio / 60, 1),
        "es_eval": meter.report(),
        "examples": examples,
    }


def cmd_eval(args):
    dtype = torch.float16
    with common.Meter() as meter:
        model, processor = load(args.source, dtype)
    if args.adapter:
        from peft import PeftModel

        model = PeftModel.from_pretrained(model, args.adapter).to(DEVICE)
    result = {"model": args.name, "source": args.source, "adapter": args.adapter, "load": meter.report()}
    result.update(evaluate(model, processor))
    common.save_result(f"whisper-eval-{args.name}", result)


def labels_for(processor, texts, language="es"):
    tokenizer = processor.tokenizer
    tokenizer.set_prefix_tokens(language=language, task="transcribe", predict_timestamps=False)
    ids = [tokenizer(t).input_ids for t in texts]
    start = tokenizer.convert_tokens_to_ids("<|startoftranscript|>")
    ids = [i[1:] if i and i[0] == start else i for i in ids]  # the model adds it back when shifting
    longest = max(len(i) for i in ids)
    return torch.tensor([i + [-100] * (longest - len(i)) for i in ids])


def inputs_for(processor, part):
    """What user_spike.train feeds the model: (samples, text, language) each."""
    labels = [labels_for(processor, [t], lang)[0] for _, t, lang in part]
    labels = torch.nn.utils.rnn.pad_sequence(labels, batch_first=True, padding_value=-100)
    return {"input_features": features(processor, [(s, t) for s, t, _ in part]).to(DEVICE, dtype=torch.bfloat16),
            "labels": labels.to(DEVICE)}


def cmd_train(args):
    from peft import LoraConfig, get_peft_model

    torch.manual_seed(0)
    random.seed(0)
    dtype = torch.bfloat16 if args.bf16 else torch.float32
    model, processor = load(args.source, dtype)
    model.config.use_cache = False
    if args.checkpointing:
        model.gradient_checkpointing_enable()
        model.enable_input_require_grads()
    config = LoraConfig(r=args.rank, lora_alpha=args.rank * 2, lora_dropout=0.05, target_modules=TARGETS)
    model = get_peft_model(model, config)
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
    model.train()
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
                    inputs = features(processor, part).to(DEVICE, dtype=dtype)
                    labels = labels_for(processor, [t for _, t in part]).to(DEVICE)
                    loss = model(input_features=inputs, labels=labels).loss * len(part) / len(batch)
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

    out = common.SPIKE / "adapters" / args.name
    model.save_pretrained(out)
    result = {
        "model": args.name, "source": args.source, "dtype": str(dtype), "rank": args.rank,
        "trainable_params": trainable, "train_utterances": len(data),
        "train_audio_minutes": round(audio_minutes, 1), "epochs": args.epochs, "lr": args.lr,
        "batch": args.batch, "micro": args.micro, "checkpointing": args.checkpointing,
        "train": meter.report(),
        "seconds_per_audio_minute_per_epoch": round(meter.seconds / audio_minutes / args.epochs, 1),
        "loss_first": losses[:3], "loss_last": losses[-3:], "adapter": str(out),
        "adapter_mb": round(sum(f.stat().st_size for f in out.rglob("*") if f.is_file()) / 1e6, 1),
    }
    common.save_result(f"whisper-train-{args.name}", result)


def cmd_export(args):
    from peft import PeftModel

    with common.Meter() as meter:
        original = ggml_whisper.read(GGML)
        model = ggml_whisper.to_hf(original, HF_DIR, dtype=torch.float32)
        model = PeftModel.from_pretrained(model, args.adapter).merge_and_unload()
        ggml_whisper.write_like(original, model.state_dict(), args.out)
    common.save_result("whisper-export", {"adapter": args.adapter, "out": args.out, "export": meter.report()})


def main():
    parser = argparse.ArgumentParser()
    sub = parser.add_subparsers(dest="command", required=True)
    e = sub.add_parser("eval")
    e.add_argument("--name", required=True)
    e.add_argument("--adapter")
    e.add_argument("--source", choices=["ggml", "hf"], default="ggml")
    t = sub.add_parser("train")
    t.add_argument("--name", required=True)
    t.add_argument("--source", choices=["ggml", "hf"], default="ggml")
    t.add_argument("--train", type=int, default=160)
    t.add_argument("--epochs", type=int, default=2)
    t.add_argument("--rank", type=int, default=32)
    t.add_argument("--lr", type=float, default=2e-4)
    t.add_argument("--batch", type=int, default=8)
    t.add_argument("--micro", type=int, default=4)
    t.add_argument("--bf16", action="store_true")
    t.add_argument("--checkpointing", action="store_true")
    x = sub.add_parser("export")
    x.add_argument("--adapter", required=True)
    x.add_argument("--out", required=True)
    args = parser.parse_args()
    {"eval": cmd_eval, "train": cmd_train, "export": cmd_export}[args.command](args)


if __name__ == "__main__":
    main()
