"""Whisper large-v3-turbo: between the model the app runs (whisper.cpp's ggml file) and the one
PyTorch trains, and what is asked of it to learn.

The names on both sides are those of whisper.cpp's convert-h5-to-ggml.py. The file, all of it
little-endian: a magic number and eleven more; the mel filters; the vocabulary; and the weights to
the end, each with its number of dimensions, the length of its name, its type (0 for 32-bit
floats, 1 for 16-bit ones), its dimensions, innermost first, its name and its numbers.
"""

import os
import re
import struct
import subprocess

import numpy as np
import torch

RATE = 16000
TARGETS = r".*\.(encoder|decoder)\.layers\.\d+\.((self_attn|encoder_attn)\.(q|k|v|out)_proj|fc1|fc2)"
# Gentler than Cohere Transcribe's, or it gets worse at general speech: measured on a real voice in
# training/spike (whisper_recipes.py). Only this share of what it learns goes into the model.
RATE_OF_LEARNING, EPOCHS, SHARE = 5e-5, 2, 0.6

MAGIC = 0x67676D6C
TYPES = {0: "<f4", 1: "<f2"}
LAYER = {"self_attn.q_proj": "attn.query", "self_attn.k_proj": "attn.key", "self_attn.v_proj": "attn.value",
         "self_attn.out_proj": "attn.out", "self_attn_layer_norm": "attn_ln",
         "encoder_attn.q_proj": "cross_attn.query", "encoder_attn.k_proj": "cross_attn.key",
         "encoder_attn.v_proj": "cross_attn.value", "encoder_attn.out_proj": "cross_attn.out",
         "encoder_attn_layer_norm": "cross_attn_ln", "fc1": "mlp.0", "fc2": "mlp.2", "final_layer_norm": "mlp_ln"}
OTHERS = {"encoder.conv1.weight": "encoder.conv1.weight", "encoder.conv1.bias": "encoder.conv1.bias",
          "encoder.conv2.weight": "encoder.conv2.weight", "encoder.conv2.bias": "encoder.conv2.bias",
          "encoder.embed_positions.weight": "encoder.positional_embedding",
          "encoder.layer_norm.weight": "encoder.ln_post.weight", "encoder.layer_norm.bias": "encoder.ln_post.bias",
          "decoder.embed_positions.weight": "decoder.positional_embedding",
          "decoder.embed_tokens.weight": "decoder.token_embedding.weight",
          "decoder.layer_norm.weight": "decoder.ln.weight", "decoder.layer_norm.bias": "decoder.ln.bias"}


def ggml_name(name):
    """The ggml file's name for a weight of the PyTorch model; None for what it doesn't have."""
    name = name.removeprefix("model.")
    if m := re.fullmatch(r"(encoder|decoder)\.layers\.(\d+)\.(.+)\.(weight|bias)", name):
        return m[3] in LAYER and f"{m[1]}.blocks.{m[2]}.{LAYER[m[3]]}.{m[4]}" or None
    return OTHERS.get(name)


def tensors(path):
    """By name, where the numbers of each weight are in the file, their type and their shape."""
    size, found = os.path.getsize(path), {}
    with open(path, "rb") as file:
        def numbers(count):
            return struct.unpack(f"<{count}i", file.read(4 * count))

        magic, *_, rounded = numbers(12)
        if magic != MAGIC or rounded not in TYPES:
            raise ValueError("not a Whisper model this knows how to train")
        mels, bins = numbers(2)
        file.seek(4 * mels * bins, os.SEEK_CUR)
        for _ in range(numbers(1)[0]):
            file.seek(numbers(1)[0], os.SEEK_CUR)
        while file.tell() < size:
            dimensions, length, kind = numbers(3)
            shape = tuple(reversed(numbers(dimensions)))
            name = file.read(length).decode()
            found[name] = (file.tell(), TYPES[kind], shape)
            file.seek(int(np.prod(shape)) * np.dtype(TYPES[kind]).itemsize, os.SEEK_CUR)
        if file.tell() != size:
            raise ValueError("the model is cut short")
    return found


def values(path, tensor):
    offset, kind, shape = tensor
    return np.array(np.memmap(path, kind, "r", offset, shape), np.float32)


def load(folder, path, device):
    """The model `folder` describes, with the weights of the ggml file at `path`."""
    from transformers import AutoConfig, AutoModelForSpeechSeq2Seq
    from transformers.initialization import no_init_weights

    with no_init_weights(), torch.device(device):  # there at once, and with nothing in it yet
        model = AutoModelForSpeechSeq2Seq.from_config(AutoConfig.from_pretrained(folder), dtype=torch.bfloat16)
    model.tie_weights()
    left = tensors(path)
    with torch.no_grad():
        for name, weight in model.state_dict().items():
            if name == "proj_out.weight":
                continue  # the same tensor as the embeddings
            weight.copy_(torch.from_numpy(values(path, left.pop(ggml_name(name)))).reshape(weight.shape))
    if left:
        raise ValueError("the model has weights this doesn't know")
    return model


def write(original, changes, out):
    """A copy of the ggml file `original` with something added to some of its weights: `changes`
    has the PyTorch name of each and a function that gives what to add."""
    found = tensors(original)
    subprocess.run(["/bin/cp", "-c", original, out], check=True)
    with open(out, "r+b") as file:
        for name, change in changes.items():
            tensor = found[ggml_name(name)]
            offset, kind, shape = tensor
            new = values(original, tensor) + change().reshape(shape)
            file.seek(offset)
            file.write(new.astype(kind).tobytes())
        file.flush()
        os.fsync(file.fileno())


class Teacher:
    """Makes what the model reads and writes out of recordings and their text."""

    def __init__(self, folder, languages, automatic, device):
        from transformers import GenerationConfig, WhisperFeatureExtractor, WhisperTokenizerFast

        self.extractor = WhisperFeatureExtractor.from_pretrained(folder)
        self.tokenizer = WhisperTokenizerFast.from_pretrained(folder)
        config = GenerationConfig.from_pretrained(folder)
        self.languages = {language: config.lang_to_id[f"<|{language}|>"] for language in languages}
        self.start, self.end = config.decoder_start_token_id, self.tokenizer.convert_tokens_to_ids("<|endoftext|>")
        self.after = [config.task_to_id["transcribe"], config.no_timestamps_token_id]
        self.device = device

    def mel(self, audio):
        return self.extractor(audio, sampling_rate=RATE, return_tensors="pt").input_features.to(self.device, torch.bfloat16)

    def ready(self, model, data):
        """Whisper always writes down a language first. Where none was asked for it is the one the
        model hears, among those it is taught in, as it will when dictating."""
        model.eval()
        ids = list(self.languages.values())
        out = []
        with torch.no_grad():
            for audio, text, language in data:
                if language not in self.languages:
                    first = model(input_features=self.mel([audio]), decoder_input_ids=torch.tensor([[self.start]], device=self.device))
                    language = list(self.languages)[int(first.logits[0, -1, ids].argmax())]
                out.append((audio, text, language))
        return out

    def rows(self, part):
        """What the decoder is given and what it should answer: from the text on, to the end."""
        rows = [[self.start, self.languages[language], *self.after,
                 *self.tokenizer(" " + text, add_special_tokens=False).input_ids, self.end] for _, text, language in part]
        longest = max(map(len, rows))
        given = [r[:-1] + [self.end] * (longest - len(r)) for r in rows]
        wanted = [[-100] * 3 + r[4:] + [-100] * (longest - len(r)) for r in rows]
        return torch.tensor(given), torch.tensor(wanted)

    def loss(self, model, part):
        given, wanted = (t.to(self.device) for t in self.rows(part))
        logits = model(input_features=self.mel([audio for audio, _, _ in part]), decoder_input_ids=given).logits
        return torch.nn.functional.cross_entropy(logits.flatten(0, 1).float(), wanted.flatten(), ignore_index=-100)
