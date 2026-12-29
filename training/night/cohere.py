"""Cohere Transcribe: between the model the app runs (transcribe.cpp's GGUF) and the one PyTorch
trains, and what is asked of it to learn.

The names on both sides are those of transcribe.cpp's convert-cohere_v2.py. The GGUF holds the
original weights: the big ones rounded to 8 bits (Q8_0), the rest as they were.
"""

import os
import re
import subprocess

import numpy as np
import torch

MODE = "clean"  # as dictation wants it: no fillers
TARGETS = (r".*\.(encoder|decoder)\.layers\.\d+\.(self_attn|encoder_attn)\.(q|k|v|o)_proj"
           r"|.*\.decoder\.layers\.\d+\.mlp\.(gate|up|down)_proj")
# Measured on a real voice in training/spike: see its README. All of what it learns goes into the model.
RATE_OF_LEARNING, EPOCHS, SHARE = 1e-4, 4, 1.0

LINEAR = {"q": "linear_q", "k": "linear_k", "v": "linear_v", "o": "linear_out"}
ENCODER = {"norm_feed_forward1": "norm_ff1", "norm_self_att": "norm_attn", "norm_conv": "norm_conv",
           "norm_feed_forward2": "norm_ff2", "self_attn.q_norm": "attn.q_norm", "self_attn.k_norm": "attn.k_norm",
           "conv.pointwise_conv1": "conv.pointwise1", "conv.pointwise_conv2": "conv.pointwise2",
           "conv.depthwise_conv": "conv.depthwise", "conv.norm": "conv.bn"}
DECODER = {"input_layernorm": "norm_self", "post_attention_layernorm": "norm_cross", "final_layernorm": "norm_ff"}
OTHERS = {"model.encoder.subsampler.linear": "enc.pre_encode.out", "model.encoder.out_norm": "enc.final_norm",
          "model.multi_modal_projector.linear": "enc_dec_proj", "model.decoder.embed_tokens": "dec.embed.token",
          "model.decoder.norm": "dec.final_norm"}


def gguf_name(name):
    """The GGUF's name for a weight of the PyTorch model; None for what it doesn't have or
    training doesn't use (the word times' own small model)."""
    path, _, kind = name.rpartition(".")
    if path in OTHERS:
        return f"{OTHERS[path]}.{kind}"
    if m := re.fullmatch(r"model\.encoder\.subsampler\.layers\.(\d+)", path):
        return f"enc.pre_encode.conv.{m[1]}.{kind}"
    if m := re.fullmatch(r"model\.(encoder|decoder)\.layers\.(\d+)\.(.+)", path):
        side, layer, part = m.groups()
        if side == "encoder":
            if a := re.fullmatch(r"self_attn\.(q|k|v|o)_proj", part):
                part = f"attn.{LINEAR[a[1]]}"
            elif f := re.fullmatch(r"feed_forward([12])\.(gate|up|down)_proj", part):
                part = f"ff{f[1]}.{f[2]}_proj"
            else:
                part = ENCODER.get(part)
            return part and kind != "num_batches_tracked" and f"enc.blocks.{layer}.{part}.{kind}" or None
        if a := re.fullmatch(r"(self|encoder)_attn\.(?:(q|k|v|o)_proj|(q_norm|k_norm))", part):
            part = f"{'self_attn' if a[1] == 'self' else 'cross_attn'}.{a[3] or ('out' if a[2] == 'o' else a[2])}"
        elif part.startswith("mlp."):
            part = part.replace("mlp.", "ffn.")
        else:
            part = DECODER.get(part)
        return part and f"dec.blocks.{layer}.{part}.{kind}"
    return None


def tensors(path):
    from gguf import GGUFReader

    return {t.name: t for t in GGUFReader(path).tensors}


def values(tensor):
    from gguf.quants import dequantize

    return dequantize(tensor.data, tensor.tensor_type)


def load(folder, path, device):
    """The model `folder` describes, with the weights of the GGUF at `path`."""
    from transformers import AutoConfig, AutoModelForSpeechSeq2Seq
    from transformers.initialization import no_init_weights

    with no_init_weights(), torch.device(device):  # there at once, and with nothing in it yet
        model = AutoModelForSpeechSeq2Seq.from_config(AutoConfig.from_pretrained(folder), dtype=torch.bfloat16)
    model.tie_weights()
    left = {n: t for n, t in tensors(path).items() if not n.startswith(("ts.", "frontend."))}
    with torch.no_grad():
        for name, weight in model.state_dict().items():
            if name.startswith("alignment_head.") or name == "proj_out.weight":
                continue  # not trained nor used to; the same tensor as the embeddings
            if name.endswith("num_batches_tracked"):
                weight.zero_()
                continue
            source = left.pop(gguf_name(name))
            weight.copy_(torch.from_numpy(np.array(values(source), np.float32)).reshape(weight.shape))
    if left:
        raise ValueError("the model has weights this doesn't know")
    return model


def write(original, changes, out):
    """A copy of the GGUF `original` with something added to some of its weights: `changes` has the
    PyTorch name of each and a function that gives what to add. On APFS the copy shares with the
    original everything that doesn't change."""
    from gguf.quants import quantize

    found = tensors(original)
    subprocess.run(["/bin/cp", "-c", original, out], check=True)
    with open(out, "r+b") as file:
        for name, change in changes.items():
            tensor = found[gguf_name(name)]
            new = values(tensor)
            new = new + change().reshape(new.shape)
            data = quantize(new.astype(np.float32), tensor.tensor_type)
            if data.nbytes != tensor.n_bytes:
                raise ValueError("the new weights don't take the room of the old ones")
            file.seek(int(tensor.data_offset))
            file.write(data.tobytes())
        file.flush()
        os.fsync(file.fileno())


class Teacher:
    """Makes what the model reads and writes out of recordings and their text."""

    def __init__(self, folder, languages, automatic, device):
        from transformers import AutoProcessor

        self.processor, self.automatic, self.device = AutoProcessor.from_pretrained(folder), automatic, device

    def ready(self, model, data):
        """If the user lets the model tell the language, it is asked for differently."""
        return [(audio, text, None if self.automatic else language) for audio, text, language in data]

    def loss(self, model, part):
        prompts = [self.processor.apply_transcription_request([a], language=language, transcript_mode=MODE, tokenize=False)
                   for a, _, language in part]
        prompts = [p[0] if isinstance(p, list) else p for p in prompts]
        texts = [p + text + "<|endoftext|>" for p, (_, text, _) in zip(prompts, part)]
        made = self.processor(audio=[a for a, _, _ in part], text=texts, output_labels=True, return_tensors="pt")
        made.pop("audio_chunk_index", None)
        return model(**{k: v.to(self.device, dtype=torch.bfloat16) if v.is_floating_point() else v.to(self.device)
                        for k, v in made.items() if isinstance(v, torch.Tensor)}).loss
