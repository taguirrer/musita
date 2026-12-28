"""What can be checked of the training without a model or its packages but NumPy and PyTorch:

    python -m unittest training/night/test_night.py
"""

import io
import json
import struct
import sys
import tempfile
import unittest
from pathlib import Path

import numpy

sys.path.insert(0, str(Path(__file__).parent))
import prepare  # noqa: E402
import train  # noqa: E402
import weights  # noqa: E402


def block(head, audio=b""):
    data = json.dumps(head).encode()
    return struct.pack("<I", len(data)) + data + audio


class Blocks(unittest.TestCase):
    def test_reads_what_the_app_writes(self):
        audio = numpy.array([0, 32767, -32767], "<i2").tobytes()
        got = list(train.blocks(io.BytesIO(block({"model": "m"}) + block({"text": "ñ", "samples": 3}, audio))))
        self.assertEqual([head for head, _ in got], [{"model": "m"}, {"text": "ñ", "samples": 3}])
        self.assertEqual(got[1][1].tolist(), [0, 1, -1])

    def test_never_trains_on_half_an_input(self):
        with self.assertRaises(EOFError):
            list(train.blocks(io.BytesIO(block({"samples": 3}, b"\0\0"))))


class Names(unittest.TestCase):
    def test_gguf_names(self):
        for name, there in {
            "model.encoder.layers.3.self_attn.q_proj.weight": "enc.blocks.3.attn.linear_q.weight",
            "model.encoder.layers.47.feed_forward2.down_proj.bias": "enc.blocks.47.ff2.down_proj.bias",
            "model.encoder.layers.0.conv.norm.running_var": "enc.blocks.0.conv.bn.running_var",
            "model.encoder.layers.0.conv.norm.num_batches_tracked": None,
            "model.encoder.subsampler.layers.2.weight": "enc.pre_encode.conv.2.weight",
            "model.decoder.layers.7.encoder_attn.o_proj.weight": "dec.blocks.7.cross_attn.out.weight",
            "model.decoder.layers.7.self_attn.k_norm.weight": "dec.blocks.7.self_attn.k_norm.weight",
            "model.decoder.layers.1.mlp.gate_proj.weight": "dec.blocks.1.ffn.gate_proj.weight",
            "model.decoder.layers.1.post_attention_layernorm.weight": "dec.blocks.1.norm_cross.weight",
            "alignment_head.projector.mel_projection.weight": None,
        }.items():
            self.assertEqual(weights.gguf_name(name), there, name)


class Sentences(unittest.TestCase):
    def wav(self, kind, bits, data):
        fmt = struct.pack("<HHIIHH", kind, 1, 16000, 0, 0, bits)
        return b"RIFF\0\0\0\0WAVE" + b"".join(n + struct.pack("<I", len(d)) + d for n, d in ((b"fmt ", fmt), (b"data", data)))

    def test_reads_both_kinds_of_wav(self):
        self.assertEqual(prepare.samples(self.wav(1, 16, struct.pack("<2h", 5, -5))).tolist(), [5, -5])
        self.assertEqual(prepare.samples(self.wav(3, 32, struct.pack("<3f", 0, 1, -2))).tolist(), [0, 32767, -32767])

    def test_only_some_are_studied(self):
        with tempfile.TemporaryDirectory() as folder:
            folder = Path(folder)
            listed = [{"file": f"{use}.pcm", "use": use, "language": "es", "text": use} for use in ("exam", "study")]
            for s in listed:
                (folder / s["file"]).write_bytes(struct.pack("<h", 32767))
            (folder / "sentences.json").write_text(json.dumps(listed))
            (audio, text, language), = train.study(folder, automatic=False)
            self.assertEqual((audio.tolist(), text, language), ([1], "study", "es"))
            self.assertIsNone(train.study(folder, automatic=True)[0][2])


if __name__ == "__main__":
    unittest.main()
