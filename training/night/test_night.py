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
import cohere  # noqa: E402
import prepare  # noqa: E402
import train  # noqa: E402
import whisper  # noqa: E402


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
            self.assertEqual(cohere.gguf_name(name), there, name)

    def test_ggml_names(self):
        for name, there in {
            "model.encoder.layers.3.self_attn.q_proj.weight": "encoder.blocks.3.attn.query.weight",
            "model.encoder.layers.31.fc2.bias": "encoder.blocks.31.mlp.2.bias",
            "model.encoder.conv1.weight": "encoder.conv1.weight",
            "model.encoder.embed_positions.weight": "encoder.positional_embedding",
            "model.decoder.layers.2.encoder_attn.out_proj.weight": "decoder.blocks.2.cross_attn.out.weight",
            "model.decoder.layers.2.encoder_attn_layer_norm.weight": "decoder.blocks.2.cross_attn_ln.weight",
            "model.decoder.embed_tokens.weight": "decoder.token_embedding.weight",
            "model.decoder.layers.2.something.weight": None,
            "proj_out.weight": None,
        }.items():
            self.assertEqual(whisper.ggml_name(name), there, name)


class Ggml(unittest.TestCase):
    """A file with whisper.cpp's layout and next to nothing in it."""

    def write(self, path, kind=1, magic=whisper.MAGIC, cut=0):
        numbers = lambda *n: struct.pack(f"<{len(n)}i", *n)
        data = numbers(magic, *[0] * 10, kind) + numbers(2, 3) + b"\0" * 24 + numbers(2, 1) + b"a" + numbers(3) + b"b c"
        for name, kind, array in self.weights:
            data += numbers(array.ndim, len(name), kind, *reversed(array.shape)) + name.encode() + array.tobytes()
        path.write_bytes(data[:len(data) - cut])

    weights = [("encoder.ln_post.bias", 0, numpy.array([1, 2], "<f4")),
               ("encoder.blocks.0.mlp.0.weight", 1, numpy.array([[1, 2, 3], [4, 5, 6]], "<f2")),
               ("decoder.ln.bias", 0, numpy.array([7, 8], "<f4"))]

    def test_changes_only_what_it_is_told(self):
        with tempfile.TemporaryDirectory() as folder:
            original, out = Path(folder) / "a.bin", Path(folder) / "b.bin"
            self.write(original)
            before = original.read_bytes()
            whisper.write(original, {"model.encoder.layers.0.fc1.weight": lambda: numpy.array([[0, 0, 0.5], [0, -1, 0]])}, out)
            self.assertEqual(original.read_bytes(), before)
            found = whisper.tensors(out)
            self.assertEqual(whisper.values(out, found["encoder.blocks.0.mlp.0.weight"]).tolist(), [[1, 2, 3.5], [4, 4, 6]])
            for name in ("encoder.ln_post.bias", "decoder.ln.bias"):
                self.assertEqual(whisper.values(out, found[name]).tolist(), whisper.values(original, found[name]).tolist())
            self.assertEqual(sum(a != b for a, b in zip(before, out.read_bytes())) > 0, True)
            self.assertEqual(len(before), out.stat().st_size)

    def test_refuses_what_it_doesnt_know(self):
        with tempfile.TemporaryDirectory() as folder:
            for wrong in ({"kind": 7}, {"magic": 1}, {"cut": 3}):
                self.write(Path(folder) / "a.bin", **wrong)
                with self.assertRaises(ValueError):
                    whisper.tensors(Path(folder) / "a.bin")


class WhisperText(unittest.TestCase):
    def test_answers_from_the_text_on(self):
        teacher = whisper.Teacher.__new__(whisper.Teacher)
        teacher.languages, teacher.start, teacher.end, teacher.after = {"ca": 90, "es": 91}, 1, 2, [3, 4]
        teacher.tokenizer = lambda text, add_special_tokens: type("Ids", (), {"input_ids": [ord(c) for c in text]})
        given, wanted = teacher.rows([(None, "ab", "ca"), (None, "c", "es")])
        self.assertEqual(given.tolist(), [[1, 90, 3, 4, 32, 97, 98], [1, 91, 3, 4, 32, 99, 2]])
        self.assertEqual(wanted.tolist(), [[-100, -100, -100, 32, 97, 98, 2], [-100, -100, -100, 32, 99, 2, -100]])


class CohereLanguage(unittest.TestCase):
    def test_is_only_asked_for_if_the_user_chose_one(self):
        teacher, data = cohere.Teacher.__new__(cohere.Teacher), [("audio", "text", "es")]
        for teacher.automatic, asked in ((True, None), (False, "es")):
            self.assertEqual(teacher.ready(None, data), [("audio", "text", asked)])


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
            listed = [{"file": f"{use}-{language}.pcm", "use": use, "language": language, "text": use}
                      for use in ("exam", "study") for language in ("es", "ca")]
            for s in listed:
                (folder / s["file"]).write_bytes(struct.pack("<h", 32767))
            (folder / "sentences.json").write_text(json.dumps(listed))
            (audio, text, language), = train.study(folder, ["es", "en"])
            self.assertEqual((audio.tolist(), text, language), ([1], "study", "es"))


if __name__ == "__main__":
    unittest.main()
