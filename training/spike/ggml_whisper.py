"""Reads and writes whisper.cpp's ggml model files (the legacy, unquantized f16/f32 layout).

Two uses in the spike:
- `to_hf`: build a Transformers Whisper model from the ggml file the app already has, so the
  Hugging Face copy (another 1.6 GB) need not be kept on disk to train.
- `write_like`: write a fine-tuned model back as ggml, copying the original's header, mel
  filters and vocabulary byte for byte, so whisper.cpp loads it exactly like the original.

Layout (models/convert-h5-to-ggml.py in whisper.cpp): magic and 11 int32 hparams; mel filters
(n_mel, n_fft, floats); vocabulary (count, then length + bytes each); then tensors to the end:
n_dims, name length, ftype (int32 each), dims innermost first, name, data.
"""

import struct
from pathlib import Path

import numpy as np

MAGIC = 0x67676D6C
HPARAMS = ["n_vocab", "n_audio_ctx", "n_audio_state", "n_audio_head", "n_audio_layer",
           "n_text_ctx", "n_text_state", "n_text_head", "n_text_layer", "n_mels", "ftype"]

_layer_names = {
    "self_attn.k_proj": "attn.key", "self_attn.q_proj": "attn.query", "self_attn.v_proj": "attn.value",
    "self_attn.out_proj": "attn.out", "self_attn_layer_norm": "attn_ln",
    "encoder_attn.q_proj": "cross_attn.query", "encoder_attn.k_proj": "cross_attn.key",
    "encoder_attn.v_proj": "cross_attn.value", "encoder_attn.out_proj": "cross_attn.out",
    "encoder_attn_layer_norm": "cross_attn_ln", "fc1": "mlp.0", "fc2": "mlp.2", "final_layer_norm": "mlp_ln",
}
_other_names = {
    "encoder.layer_norm.bias": "encoder.ln_post.bias", "encoder.layer_norm.weight": "encoder.ln_post.weight",
    "encoder.embed_positions.weight": "encoder.positional_embedding",
    "decoder.layer_norm.bias": "decoder.ln.bias", "decoder.layer_norm.weight": "decoder.ln.weight",
    "decoder.embed_positions.weight": "decoder.positional_embedding",
    "decoder.embed_tokens.weight": "decoder.token_embedding.weight",
}


def ggml_name(hf_name):
    """`model.encoder.layers.3.fc1.weight` -> `encoder.blocks.3.mlp.0.weight`; None to skip."""
    if hf_name == "proj_out.weight":  # tied to the token embedding
        return None
    parts = hf_name.split(".")[1:]  # drop "model."
    if parts[1] == "layers":
        return ".".join([parts[0], "blocks", parts[2], _layer_names[".".join(parts[3:-1])], parts[-1]])
    name = ".".join(parts)
    return _other_names.get(name, name)


class Model:
    def __init__(self, hparams, header, tensors):
        self.hparams = hparams    # dict of HPARAMS
        self.header = header      # bytes: everything before the first tensor, from after the hparams
        self.tensors = tensors    # list of (name, ftype, array in numpy's row-major shape)


def read(path):
    data = Path(path).read_bytes()
    values = struct.unpack_from("12i", data, 0)
    assert values[0] == MAGIC, "not a ggml whisper model"
    hparams = dict(zip(HPARAMS, values[1:]))
    assert hparams["ftype"] in (0, 1), f"quantized models (ftype {hparams['ftype']}) are not read here"
    offset = 48
    n_mel, n_fft = struct.unpack_from("2i", data, offset)
    offset += 8 + 4 * n_mel * n_fft
    (n_vocab,) = struct.unpack_from("i", data, offset)
    offset += 4
    for _ in range(n_vocab):
        (length,) = struct.unpack_from("i", data, offset)
        offset += 4 + length
    header = data[48:offset]
    tensors = []
    while offset < len(data):
        n_dims, name_length, ftype = struct.unpack_from("3i", data, offset)
        offset += 12
        dims = struct.unpack_from(f"{n_dims}i", data, offset)
        offset += 4 * n_dims
        name = data[offset:offset + name_length].decode()
        offset += name_length
        dtype = np.float16 if ftype == 1 else np.float32
        count = int(np.prod(dims))
        array = np.frombuffer(data, dtype=dtype, count=count, offset=offset).reshape(tuple(reversed(dims)))
        offset += count * np.dtype(dtype).itemsize
        tensors.append((name, ftype, array))
    return Model(hparams, header, tensors)


def to_hf(model, config_dir, dtype=None):
    """A Transformers WhisperForConditionalGeneration with the ggml model's weights.

    `config_dir` holds config.json (and the tokenizer files) for the same architecture.
    """
    import torch
    from transformers import WhisperConfig, WhisperForConditionalGeneration

    config = WhisperConfig.from_pretrained(config_dir)
    with torch.device("meta"):
        hf = WhisperForConditionalGeneration(config)
    by_name = {name: array for name, _, array in model.tensors}
    state = {}
    for key, parameter in hf.state_dict().items():
        name = ggml_name(key)
        source = by_name["decoder.token_embedding.weight"] if name is None else by_name[name]
        tensor = torch.from_numpy(np.array(source, dtype=np.float32)).reshape(parameter.shape)
        state[key] = tensor.to(dtype) if dtype is not None else tensor
    hf.load_state_dict(state, assign=True, strict=True)
    hf.tie_weights()
    return hf


def write_like(original, hf_state, path):
    """Writes `hf_state` (a Transformers state dict) in the layout and tensor order of `original`."""
    by_name = {}
    for key, tensor in hf_state.items():
        name = ggml_name(key)
        if name is not None:
            by_name[name] = tensor.detach().float().cpu().numpy()
    with open(path, "wb") as out:
        out.write(struct.pack("12i", MAGIC, *[original.hparams[k] for k in HPARAMS]))
        out.write(original.header)
        for name, ftype, array in original.tensors:
            new = by_name.pop(name).reshape(array.shape).astype(np.float16 if ftype == 1 else np.float32)
            encoded = name.encode()
            out.write(struct.pack("3i", new.ndim, len(encoded), ftype))
            out.write(struct.pack(f"{new.ndim}i", *reversed(new.shape)))
            out.write(encoded)
            out.write(new.tobytes())
    assert not by_name, f"tensors not in the original: {sorted(by_name)[:5]}"
