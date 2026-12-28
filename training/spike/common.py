"""Shared pieces of the training spike: data, word error rate, memory and time.

The spike answers whether nightly fine-tuning can run on a 16 GB Mac: how long it takes, how
much memory it needs, and whether the result is better and still loads in the app's engines.
Data lives in ~/Library/Caches/Musita/training-spike (see README.md next to this file).
"""

import io
import json
import os
import re
import threading
import time
import unicodedata
from pathlib import Path

import numpy as np

SPIKE = Path(os.path.expanduser("~/Library/Caches/Musita/training-spike"))
DATA = SPIKE / "data" / "fleurs"
RESULTS = SPIKE / "results"
SAMPLE_RATE = 16000


def load_fleurs(name, count, seed=0, skip=0):
    """`count` utterances of FLEURS split `name` (e.g. "es_419-test"), as (samples, text).

    The order is a fixed shuffle, so the same seed and skip give the same utterances.
    """
    import pyarrow
    import pyarrow.parquet as pq
    import soundfile

    # A few rows at a time, keeping only the chosen ones: read whole, the files take 6 GB of
    # memory that isn't given back, and training needs it.
    with pq.ParquetFile(DATA / f"{name}.parquet", memory_map=True, pre_buffer=False) as file:
        order = np.random.default_rng(seed).permutation(file.metadata.num_rows)[skip:skip + count]
        wanted, rows, start = set(order.tolist()), {}, 0
        for batch in file.iter_batches(batch_size=16, columns=["audio", "raw_transcription"]):
            for i in range(batch.num_rows):
                if start + i in wanted:
                    rows[start + i] = batch.slice(i, 1).to_pylist()[0]
            start += batch.num_rows
    pyarrow.default_memory_pool().release_unused()
    out = []
    for row in (rows[i] for i in order.tolist()):
        samples, rate = soundfile.read(io.BytesIO(row["audio"]["bytes"]), dtype="float32")
        if samples.ndim > 1:
            samples = samples.mean(axis=1)
        assert rate == SAMPLE_RATE, rate
        out.append((samples, row["raw_transcription"]))
    return out


def normalize(text):
    """Lower case, no punctuation, single spaces. Accents stay: in Spanish they change words."""
    text = unicodedata.normalize("NFC", text.lower())
    text = re.sub(r"[^\w\s']", " ", text)
    return " ".join(text.split())


def wer(references, hypotheses):
    import jiwer

    refs = [normalize(r) for r in references]
    hyps = [normalize(h) for h in hypotheses]
    return jiwer.wer(refs, hyps)


class Meter:
    """Wall time and peak memory (process RSS, and what Metal has allocated) while it is open."""

    def __enter__(self):
        import psutil

        self.process = psutil.Process()
        self.peak_rss = self.process.memory_info().rss
        self.peak_mps = 0
        self.running = True
        self.start = time.time()
        self.thread = threading.Thread(target=self._watch, daemon=True)
        self.thread.start()
        return self

    def _watch(self):
        import torch

        while self.running:
            self.peak_rss = max(self.peak_rss, self.process.memory_info().rss)
            if torch.backends.mps.is_available():
                self.peak_mps = max(self.peak_mps, torch.mps.driver_allocated_memory())
            time.sleep(0.5)

    def __exit__(self, *_):
        self.running = False
        self.thread.join()
        self.seconds = time.time() - self.start

    def report(self):
        return {
            "seconds": round(self.seconds, 1),
            "peak_rss_gb": round(self.peak_rss / 1e9, 2),
            "peak_metal_gb": round(self.peak_mps / 1e9, 2),
        }


def save_result(name, result):
    RESULTS.mkdir(parents=True, exist_ok=True)
    path = RESULTS / f"{name}.json"
    path.write_text(json.dumps(result, indent=2, ensure_ascii=False))
    print(json.dumps(result, indent=2, ensure_ascii=False), flush=True)
    return path
