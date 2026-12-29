# Training spike

Can Musita fine-tune its own speech models overnight, on the user's Mac? This folder measures
it before the feature is built: hours, memory, whether the error rate drops, and whether the
result still loads in the app's engines. Not part of the app; nothing here ships.

Everything heavy lives outside the repository, in `~/Library/Caches/Musita/training-spike`:

```
venv/                          Python 3.12: torch, transformers, peft, datasets, jiwer, gguf
data/fleurs/                   FLEURS es_419 train/test/validation and en_us test (parquet)
models/whisper-large-v3-turbo  config and tokenizer (the weights come from the app's ggml file)
models/cohere-transcribe-2.0   CohereLabs/cohere-transcribe-2.0, the original weights
adapters/, results/            what the runs write
```

| Script | What it does |
|---|---|
| `whisper_spike.py` | eval, LoRA train and ggml export for Whisper large-v3-turbo |
| `ggml_whisper.py` | reads the app's ggml file into Transformers and writes a tuned model back |
| `cohere_spike.py` | eval and LoRA train for Cohere Transcribe 2.0 |
| `cohere_gguf.py` | writes a tuned Cohere into a copy of the installed Q8_0 GGUF, in place |
| `voice.py` | reads the user's own dictations kept by the app (`voice.py stats`) |
| `user_spike.py` | cross-validated: does training on the user's dictations help? Writes numbers only |
| `lab.py`, `lab_import.py`, `lab_run.py` | does reading sentences with the missed words teach them? Pages to record and to judge blind, and the run |
| `lab_checks.py` | on the same data: training from the installed model, in batches as audio is deleted, and Whisper |
| `whisper_recipes.py` | which gentler recipe teaches Whisper the voice without making it worse at Spanish, English and Catalan |
| `when_idle.sh` | runs a command once the Mac is idle and plugged in, and stops it when someone comes back |
| `pieces.py` | cuts dictations over 30 s into pieces to train on, each with its part of the text |
| `long_spike.py` | compares training with and without the dictations over 30 s; goes on after a stop |
| `long_night.sh` | runs `long_spike.py` unattended, waiting for free memory |
| `night.sh` | the unattended run: trains and measures both engines, checks the result in `musita-cli` |

Run from this folder with `~/Library/Caches/Musita/training-spike/venv/bin/python`.

FLEURS is read speech from many speakers, not the user's voice: it shows whether the pipeline
works and what it costs, not how much one person's accent gains. The user's own voice comes from
the app's *Keep my voice for training* setting: `voice.py` decrypts those dictations in memory,
with the key from the Keychain, and holds a fixed fifth of them out to measure. The words the
app noted in `Learned.json` (what the engine writes when the user says them, and what they mean)
correct the text of every recording that has them. Recordings whose text has a word drawn out
("siiiii"), or with a fix typed without its accent ("sesion"), are left out.

Training takes up to 30 s of audio at a time, and longer dictations are left out of it. In pieces
they made it 40 % longer and the model no better (`long_spike.py`, 27 Dec 2026, 270 dictations, 27
of them long: 3.55 % of words wrong with them, 3.40 % without; 95 % interval of the difference,
-0.12 to +0.45 points). For that comparison `pieces.py` cuts longer dictations at pauses, has the
untrained model write down each piece, and matches that with the text of the dictation to know
which part of it, fixes included, was said in each. Pieces where that isn't certain are left out.
Its tests need no model: `python -m unittest test_pieces`.
