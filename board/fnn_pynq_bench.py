#!/usr/bin/env python3
# Only run this code on PYNQ environment
from __future__ import annotations

import argparse
import sys
import time
import numpy as np

from pynq import Overlay, allocate

INPUT_DIM = 10
BEATS = (INPUT_DIM + 3) // 4
IN_BYTES = BEATS * 4  # bytes per sample on the input stream


def pack_features(feat: np.ndarray) -> np.ndarray:
    """(N, INPUT_DIM) uint8 -> (N * IN_BYTES / 4,) uint32 stream words."""
    n = feat.shape[0]
    padded = np.zeros((n, IN_BYTES), dtype=np.uint8)
    padded[:, :INPUT_DIM] = feat
    return padded.reshape(-1).view("<u4")


def main() -> int:
    ap = argparse.ArgumentParser(description=__doc__, formatter_class=argparse.RawTextHelpFormatter)
    ap.add_argument("--bit", default="fnn.bit", help="bitstream")
    ap.add_argument("--features", required=True, help="features.bin (10 B/sample)")
    ap.add_argument("--expected", required=True, help="expected.bin (1 B/sample)")
    ap.add_argument("--clk-mhz", type=float, default=100.0, help="PL clock (fpga_top)")
    ap.add_argument("--start", type=int, default=0)
    ap.add_argument("--count", type=int, default=0, help="0 = all from --start")
    ap.add_argument(
        "--batch", type=int, default=0, help="samples per DMA transfer (0 = whole range)"
    )
    ap.add_argument("--no-download", action="store_true", help="overlay already loaded")
    args = ap.parse_args()

    feat = np.fromfile(args.features, dtype=np.uint8)
    exp = np.fromfile(args.expected, dtype=np.uint8)
    n = exp.size
    if feat.size != n * INPUT_DIM:
        print(f"size mismatch feat={feat.size} exp={n}", file=sys.stderr)
        return 2
    feat = feat.reshape(n, INPUT_DIM)
    start = max(0, args.start)
    end = n if args.count <= 0 else min(n, start + args.count)
    total = end - start
    if total <= 0:
        print("empty range", file=sys.stderr)
        return 2

    ol = Overlay(args.bit, download=not args.no_download)
    dma = ol.axi_dma_0

    # DMA length register is c_sg_length_width bits (26 → 64 MiB per transfer)
    max_samples = ((1 << 26) - 1) // IN_BYTES
    batch = total if args.batch <= 0 else args.batch
    batch = min(batch, total, max_samples)

    in_buf = allocate(shape=(batch * IN_BYTES // 4,), dtype=np.uint32)
    out_buf = allocate(shape=(batch,), dtype=np.uint32)

    print(
        f"FNN PYNQ DMA benchmarking  bit={args.bit}  clk={args.clk_mhz:g} MHz  "
        f"samples [{start},{end}) of {n}  batch={batch}"
    )

    preds = np.empty(total, dtype=np.uint8)
    cycles = np.empty(total, dtype=np.uint32)
    dma_time = 0.0
    host_time = 0.0
    try:
        s = start
        while s < end:
            e = min(end, s + batch)
            m = e - s
            t0 = time.perf_counter()
            words = pack_features(feat[s:e])
            in_buf[: words.size] = words
            in_buf.flush()
            t1 = time.perf_counter()
            dma.recvchannel.transfer(out_buf, nbytes=m * 4)
            dma.sendchannel.transfer(in_buf, nbytes=m * IN_BYTES)
            dma.sendchannel.wait()
            dma.recvchannel.wait()
            t2 = time.perf_counter()
            out_buf.invalidate()
            res = np.array(out_buf[:m])
            preds[s - start : e - start] = res & 0xFF
            cycles[s - start : e - start] = res >> 8
            t3 = time.perf_counter()
            dma_time += t2 - t1
            host_time += (t1 - t0) + (t3 - t2)
            print(f"... {e - start}/{total}  batch DMA {(t2 - t1) * 1e3:.2f} ms")
            s = e
    finally:
        in_buf.freebuffer()
        out_buf.freebuffer()

    ref = exp[start:end]
    bad = np.nonzero(preds != ref)[0]
    fails = int(bad.size)
    ok = total - fails
    for i in bad[:20]:
        print(f"sample {start + i}: FAIL pred={preds[i]} expected={ref[i]} cycles={cycles[i]}")

    avg_cyc = float(cycles.mean())
    print()
    print("=== Accuracy (HW vs Software INT8) ===")
    print(f"  correct     : {ok}/{total}")
    print(f"  mismatches  : {fails}")
    print(f"  accuracy    : {100.0 * ok / total:.4f} %")
    print("=== Latency (HW cycle counter @ PL clock) ===")
    print(f"  cycles avg  : {avg_cyc:.1f}  (min {cycles.min()}, max {cycles.max()})")
    print(f"  latency avg : {avg_cyc / args.clk_mhz:.3f} µs  ({args.clk_mhz:g} MHz)")
    print("=== Throughput (AXI DMA, wall clock) ===")
    print(f"  DMA time    : {dma_time:.4f} s  -> {total / dma_time:.1f} samples/s")
    print(f"  host time   : {host_time:.4f} s")
    print(f"  core bound  : {args.clk_mhz * 1e6 / avg_cyc:.1f} samples/s")

    if fails:
        print(f"FAIL ({fails}/{total})")
        return 1
    print(f"PASS ({total}/{total})")
    return 0


if __name__ == "__main__":
    sys.exit(main())
