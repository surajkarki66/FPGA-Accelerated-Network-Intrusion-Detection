#!/usr/bin/env python3
"""Classify one flow on the PYNQ-Z1 FNN accelerator from its 10 raw feature values.
"""

from __future__ import annotations

import argparse
import json
import sys

from pathlib import Path

import numpy as np

INPUT_DIM = 10
BEATS = (INPUT_DIM + 3) // 4
IN_BYTES = BEATS * 4  # bytes per sample on the input stream


class Preprocessor:
    """Raw UNSW-NB15 feature values -> Q1.7 INT8."""

    def __init__(self, path: str | Path) -> None:
        cfg = json.loads(Path(path).read_text(encoding="utf-8"))
        self.features: list[str] = cfg["features"]
        self.mean = np.asarray(cfg["mean"], dtype=np.float64)
        self.scale = np.asarray(cfg["scale"], dtype=np.float64)
        self.clip = float(cfg["clip"])
        self.frac_bits = int(cfg["frac_bits"])
        self.classes: list[str] = cfg.get("classes") or []
        if len(self.features) != INPUT_DIM:
            raise ValueError(f"expected {INPUT_DIM} features, got {len(self.features)}")

    def to_q17(self, raw) -> np.ndarray:
        """(N, 10) or (10,) raw values -> (N, 10) int8 Q1.7."""
        x = np.asarray(raw, dtype=np.float64).reshape(-1, INPUT_DIM)
        z = ((x - self.mean) / self.scale).astype(np.float32)  # StandardScaler
        v = (np.clip(z, -self.clip, self.clip) / self.clip).astype(np.float32)  # hw_normalize
        q = np.round(np.clip(v, -1.0, 1.0) / 2.0 ** (-self.frac_bits)).astype(np.int32)
        return np.clip(q, -128, 127).astype(np.int8)

    def class_name(self, cls: int) -> str:
        return self.classes[cls] if cls < len(self.classes) else str(cls)


def pack_features(q: np.ndarray) -> np.ndarray:
    """(N, 10) int8 -> (N * 3,) uint32 stream words (12 bytes/sample, 2 padding)."""
    n = q.shape[0]
    padded = np.zeros((n, IN_BYTES), dtype=np.uint8)
    padded[:, :INPUT_DIM] = q.view(np.uint8)
    return padded.reshape(-1).view("<u4")


class FnnAccelerator:
    """Loads the overlay once; predict() runs samples through the AXI DMA."""

    def __init__(
        self,
        bit: str = "fnn.bit",
        preprocess: str = "preprocess.json",
        download: bool = True,
        max_batch: int = 4096,
    ) -> None:
        from pynq import Overlay, allocate  # only available on the board

        self.pre = Preprocessor(preprocess)
        self.overlay = Overlay(bit, download=download)
        self.dma = self.overlay.axi_dma_0
        self.max_batch = max_batch
        self.in_buf = allocate(shape=(max_batch * IN_BYTES // 4,), dtype=np.uint32)
        self.out_buf = allocate(shape=(max_batch,), dtype=np.uint32)

    def run_q17(self, q: np.ndarray) -> tuple[np.ndarray, np.ndarray]:
        """(N, 10) int8 Q1.7 -> (class ids, cycle counts)."""
        preds, cycles = [], []
        for s in range(0, q.shape[0], self.max_batch):
            chunk = q[s : s + self.max_batch]
            m = chunk.shape[0]
            words = pack_features(chunk)
            self.in_buf[: words.size] = words
            self.in_buf.flush()
            self.dma.recvchannel.transfer(self.out_buf, nbytes=m * 4)
            self.dma.sendchannel.transfer(self.in_buf, nbytes=m * IN_BYTES)
            self.dma.sendchannel.wait()
            self.dma.recvchannel.wait()
            self.out_buf.invalidate()
            res = np.array(self.out_buf[:m])
            preds.append(res & 0xFF)
            cycles.append(res >> 8)
        return np.concatenate(preds).astype(np.uint8), np.concatenate(cycles)

    def predict_batch(self, raw) -> np.ndarray:
        """(N, 10) raw feature values -> (N,) class ids."""
        preds, _ = self.run_q17(self.pre.to_q17(raw))
        return preds

    def predict(self, raw) -> dict:
        """10 raw feature values -> {'class', 'label', 'cycles', 'q17'}."""
        q = self.pre.to_q17(raw)
        preds, cycles = self.run_q17(q)
        cls = int(preds[0])
        return {
            "class": cls,
            "label": self.pre.class_name(cls),
            "cycles": int(cycles[0]),
            "q17": q[0].tolist(),
        }

    def close(self) -> None:
        self.in_buf.freebuffer()
        self.out_buf.freebuffer()


def parse_values(items: list[str], features: list[str]) -> list[float]:
    """Positional values in feature order, or name=value pairs in any order."""
    if items and all("=" in it for it in items):
        named = {}
        for it in items:
            k, v = it.split("=", 1)
            if k not in features:
                raise SystemExit(f"unknown feature '{k}' (expected: {', '.join(features)})")
            named[k] = float(v)
        missing = [f for f in features if f not in named]
        if missing:
            raise SystemExit(f"missing features: {', '.join(missing)}")
        return [named[f] for f in features]
    if len(items) != len(features):
        raise SystemExit(
            f"need {len(features)} values in this order: {', '.join(features)} (got {len(items)})"
        )
    return [float(v) for v in items]


def main() -> int:
    ap = argparse.ArgumentParser(
        description=__doc__, formatter_class=argparse.RawDescriptionHelpFormatter
    )
    ap.add_argument("values", nargs="*", help="10 raw feature values, or name=value pairs")
    ap.add_argument("--bit", default="fnn.bit", help="overlay bitstream (.hwh alongside)")
    ap.add_argument("--pre", default="preprocess.json", help="preprocessing parameters")
    ap.add_argument("--no-download", action="store_true", help="overlay already loaded")
    ap.add_argument("--clk-mhz", type=float, default=100.0, help="PL clock, for latency")
    args = ap.parse_args()

    pre = Preprocessor(args.pre)
    if not args.values:
        print("Feature order:", ", ".join(pre.features))
        return 2
    raw = parse_values(args.values, pre.features)

    acc = FnnAccelerator(args.bit, args.pre, download=not args.no_download, max_batch=1)
    try:
        r = acc.predict(raw)
    finally:
        acc.close()

    print(f"{'feature':<14}{'raw':>16}{'Q1.7':>8}")
    for name, x, q in zip(pre.features, raw, r["q17"]):
        print(f"{name:<14}{x:>16g}{q:>8d}")
    print()
    print(f"class   : {r['class']} ({r['label']})")
    print(f"latency : {r['cycles']} cycles = {r['cycles'] / args.clk_mhz:.2f} µs @ {args.clk_mhz:g} MHz")
    return 0


if __name__ == "__main__":
    sys.exit(main())
