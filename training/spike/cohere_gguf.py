"""Writes a fine-tuned Cohere Transcribe 2.0 into the GGUF the app already runs.

LoRA only changes the weights of the linear layers it targets, and merging keeps their shapes.
So the GGUF needs no rebuilding: copy the installed file and overwrite those tensors' bytes in
place, re-quantized to the type each already has (Q8_0 for these). Metadata, tokenizer, every
other tensor and every offset stay exactly as they were.

    python cohere_gguf.py check                           # names map, and the GGUF matches the HF weights
    python cohere_gguf.py patch --adapter DIR --out FILE  # merged copy of the installed GGUF
"""

import argparse
import re
import shutil
from pathlib import Path

import numpy as np
import torch

import common

INSTALLED = Path.home() / ".local/share/asr/models/cohere-transcribe-2.0-Q8_0.gguf"


def gguf_name(hf_name):
    """GGUF name of a weight LoRA may change, or None (from transcribe.cpp's convert-cohere_v2.py)."""
    m = re.fullmatch(r"model\.encoder\.layers\.(\d+)\.self_attn\.(q|k|v|o)_proj\.weight", hf_name)
    if m:
        part = {"q": "linear_q", "k": "linear_k", "v": "linear_v", "o": "linear_out"}[m[2]]
        return f"enc.blocks.{m[1]}.attn.{part}.weight"
    m = re.fullmatch(r"model\.encoder\.layers\.(\d+)\.feed_forward([12])\.(gate|up|down)_proj\.weight", hf_name)
    if m:
        return f"enc.blocks.{m[1]}.ff{m[2]}.{m[3]}_proj.weight"
    m = re.fullmatch(r"model\.decoder\.layers\.(\d+)\.(self_attn|encoder_attn)\.(q|k|v|o)_proj\.weight", hf_name)
    if m:
        block = "self_attn" if m[2] == "self_attn" else "cross_attn"
        return f"dec.blocks.{m[1]}.{block}.{'out' if m[3] == 'o' else m[3]}.weight"
    m = re.fullmatch(r"model\.decoder\.layers\.(\d+)\.mlp\.(gate|up|down)_proj\.weight", hf_name)
    if m:
        return f"dec.blocks.{m[1]}.ffn.{m[2]}_proj.weight"
    return None


def tensors(path):
    from gguf import GGUFReader

    return {t.name: t for t in GGUFReader(path).tensors}


def check():
    """Every mapped HF weight has a GGUF tensor of the same shape, and their values agree."""
    from gguf.quants import dequantize
    from safetensors import safe_open
    from transformers import AutoConfig, AutoModelForSpeechSeq2Seq

    import cohere_spike

    found = tensors(INSTALLED)
    model = AutoModelForSpeechSeq2Seq.from_pretrained(cohere_spike.HF_DIR, torch_dtype=torch.bfloat16)
    mapped, worst = 0, (0.0, "")
    for name, tensor in model.state_dict().items():
        target = gguf_name(name)
        if target is None:
            continue
        t = found[target]
        reference = tensor.float().numpy()
        q = dequantize(t.data, t.tensor_type).reshape(reference.shape)
        error = float(np.abs(q - reference).max() / (np.abs(reference).max() + 1e-12))
        worst = max(worst, (error, name))
        mapped += 1
    result = {"mapped_tensors": mapped, "worst_relative_error": round(worst[0], 5), "worst_tensor": worst[1]}
    common.save_result("cohere-gguf-check", result)


def installed_name(hf_name):
    """GGUF name of any quantized weight, also those LoRA leaves alone."""
    m = re.fullmatch(r"model\.encoder\.layers\.(\d+)\.conv\.pointwise_conv([12])\.weight", hf_name)
    if m:
        return f"enc.blocks.{m[1]}.conv.pointwise{m[2]}.weight"
    return {"model.encoder.subsampler.linear.weight": "enc.pre_encode.out.weight",
            "model.multi_modal_projector.linear.weight": "enc_dec_proj.weight",
            "model.decoder.embed_tokens.weight": "dec.embed.token.weight"}.get(hf_name) or gguf_name(hf_name)


def use_installed(model):
    """Gives a model loaded from the original weights the values of the installed GGUF: as if it
    had been loaded from there, since the rest of its tensors are in the GGUF as they were."""
    from gguf.quants import dequantize

    quantized = {name: t for name, t in tensors(INSTALLED).items() if t.tensor_type.name == "Q8_0"}
    for name, tensor in model.state_dict().items():
        t = quantized.pop(installed_name(name), None)
        if t is not None:
            values = torch.from_numpy(dequantize(t.data, t.tensor_type).copy()).reshape(tensor.shape)
            difference = (values - tensor.float().cpu()).abs().max() / values.abs().max()
            assert difference < 0.02, (name, float(difference))  # another tensor's values
            tensor.copy_(values)
    assert not quantized, sorted(quantized)[:5]
    return sum(t.tensor_type.name == "Q8_0" for t in tensors(INSTALLED).values())


def patch(adapter, out):
    from gguf.quants import quantize
    from peft import PeftModel
    from transformers import AutoModelForSpeechSeq2Seq

    import cohere_spike

    with common.Meter() as meter:
        model = AutoModelForSpeechSeq2Seq.from_pretrained(cohere_spike.HF_DIR, torch_dtype=torch.float32)
        model = PeftModel.from_pretrained(model, adapter).merge_and_unload()
        found = tensors(INSTALLED)
        shutil.copyfile(INSTALLED, out)
        changed = 0
        with open(out, "r+b") as file:
            for name, tensor in model.state_dict().items():
                target = gguf_name(name)
                if target is None:
                    continue
                t = found[target]
                data = quantize(tensor.numpy().astype(np.float32), t.tensor_type)
                assert data.nbytes == t.n_bytes, (target, data.nbytes, t.n_bytes)
                file.seek(t.data_offset)
                file.write(data.tobytes())
                changed += 1
    common.save_result("cohere-gguf-patch", {"adapter": adapter, "out": out, "tensors_rewritten": changed,
                                             "patch": meter.report()})


def main():
    parser = argparse.ArgumentParser()
    sub = parser.add_subparsers(dest="command", required=True)
    sub.add_parser("check")
    p = sub.add_parser("patch")
    p.add_argument("--adapter", required=True)
    p.add_argument("--out", required=True)
    args = parser.parse_args()
    if args.command == "check":
        check()
    else:
        patch(args.adapter, args.out)


if __name__ == "__main__":
    main()
