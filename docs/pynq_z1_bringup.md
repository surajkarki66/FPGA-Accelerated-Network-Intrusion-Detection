# PYNQ-Z1 Implementation

This guide describes how to build and run the Feedforward Neural Network (FNN)
accelerator on the **PYNQ-Z1** (Zynq-7020) under **PYNQ**, starting after
successful RTL simulation. It covers Vivado IP packaging, the block design,
bitstream and `.hwh` generation, and on-board verification.

The PS moves data with an
**AXI DMA**: features stream into the accelerator over AXI-Stream, and the
results stream back to DDR (see [host.md](host.md)). PYNQ loads the overlay
(`fnn.bit` + `fnn.hwh`) at runtime, so no custom boot image is needed.


## 1. Hardware and Software Configuration

| Item | Configuration |
|---|---|
| Development board | PYNQ-Z1 |
| FPGA device | `xc7z020clg400-1`  |
| Vivado version | 2024.2 |
| Board OS | PYNQ image for PYNQ-Z1 |
| PL clock | 100 MHz (`FCLK_CLK0`) |
| PS ↔ PL data path | AXI DMA (simple mode) + AXI-Stream |
| DMA control port | `M_AXI_GP0` (auto-assigned, `0x4040_0000`) |
| DMA memory port | `S_AXI_HP0` (64-bit) |
| Overlay files | `fnn.bit` + `fnn.hwh` |

Resource use with the default model: about 4.6 k
LUTs (8.6 %), 12 DSPs (5.5 %) and 3 BRAM tiles, including the DMA and
interconnect.

## 2. Implementation Workflow

1. Package the accelerator RTL and generated memory files as Vivado IP.
2. Create the Vivado project and block design (PS + AXI DMA + accelerator).
3. Synthesize, implement and generate the bitstream and `.hwh`.
4. Boot the PYNQ-Z1 from a PYNQ SD card.
5. Copy the overlay and golden data to the board and run the benchmark.

## 3. Setup

### 3.1 Vivado

```bash
source /tools/Xilinx/Vivado/2024.2/settings64.sh
```

The development PC also needs the Python dependencies in `requirements.txt`
(for `board/pack_golden.py`).

### 3.2 Board configuration file

```bash
cp board/config.env.example board/config.env
```

| Variable | Description |
|---|---|
| `VIVADO_PROJ` | Vivado project directory |
| `VIVADO_XPR` | Vivado project file |
| `FPGA_PART` | `xc7z020clg400-1` |
| `IP_REPO` | Packaged accelerator IP location |
| `BITSTREAM` | Output overlay bitstream; `<name>.hwh` is written next to it |

## 4. Package the Accelerator as Vivado IP

```bash
make board-package
```

The script copies the RTL from `rtl/accel/` and `rtl/peripheral/`,
`fnn_params.vh` and the weight/bias `.mem` files, points the ROM paths at the
packaged copies, and packages `fpga_top` as `user.org:user:fpga_top:1.0`.

| Interface | Description |
|---|---|
| `s_axis` | AXI-Stream slave: packed INT8 features in |
| `m_axis` | AXI-Stream master: `{cycles, pred}` per sample out |
| `clk` | Accelerator clock (associated with both streams) |
| `rst_n` | Active-low reset |

## 5. Create the Vivado Project and Block Design

```bash
make board-bd                 # repackages the IP first
SKIP_PACKAGE=1 make board-bd  # reuse the existing packaged IP
```

The script used is `board/create_bd.tcl`.

| Component | Connection |
|---|---|
| `processing_system7_0` | `FCLK_CLK0` = 100 MHz, `M_AXI_GP0` and `S_AXI_HP0` enabled |
| `axi_dma_0` | Simple mode (no scatter-gather), 32-bit streams, 26-bit length register |
| `M_AXI_GP0` → SmartConnect → `axi_dma_0/S_AXI_LITE` | DMA control registers |
| `axi_dma_0/M_AXI_MM2S`, `M_AXI_S2MM` → SmartConnect → `S_AXI_HP0` | DMA access to DDR |
| `axi_dma_0/M_AXIS_MM2S` → `fpga_top_0/s_axis` | Features in |
| `fpga_top_0/m_axis` → `axi_dma_0/S_AXIS_S2MM` | Results out |
| `FCLK_CLK0`, `proc_sys_reset/peripheral_aresetn` | All PL logic |

The PS is configured manually. That is enough for an
overlay, because the PYNQ image's boot firmware has already set up DDR and
MIO, and the bitstream only programs the PL. Addresses are assigned
automatically, and PYNQ reads them from the `.hwh`.

### 5.1 Timing

At 100 MHz the MAC unit's multiply-accumulate needs DSP48 slices.
`mac_unit.v` carries a `use_dsp` attribute for this. Built from LUTs, the path
misses timing on the -1 speed grade by about 0.5 ns. If a larger network
fails timing, lower the PL clock or `FNN_NUM_PE` and regenerate the
parameters before repackaging. See [synthesis.md](synthesis.md).

## 6. Generate the Bitstream and Hardware Handoff

```bash
make board-bitstream
```

`board/build_bitstream.sh` runs synthesis, implementation and bitstream
generation. It refreshes the packaged RTL copies from `rtl/` and clears the IP
cache, so the latest RTL is used. It writes:

```text
$BITSTREAM               e.g. .../fnn.bit
${BITSTREAM%.bit}.hwh    e.g. .../fnn.hwh   (PYNQ needs both, same base name)
```

After an RTL change that adds files or changes ports, repackage first:

```bash
make board-bd
make board-bitstream
```

## 7. Prepare the PYNQ-Z1

1. Download the PYNQ SD-card image for PYNQ-Z1 from the PYNQ boards page
   (<https://www.pynq.io/boards.html>). Write it to a microSD card with `dd` or
   balenaEtcher.
2. Set the boot jumper (JP4) to **SD** and the power jumper (JP5) to match your
   supply (USB or REG).
3. Connect Ethernet and power on.

PYNQ images are built with an older Vivado release than 2024.2. Overlays built
with newer tools usually load. If `Overlay()` fails to parse the `.hwh`, build
the overlay with the Vivado version that matches the PYNQ release.

## 8. On-Board Verification

Pack the golden vectors on the development PC:

```bash
make board-pack   # → board/out/golden/features.bin, expected.bin
```

Copy these files into one directory on the board:

- `fnn.bit` and `fnn.hwh` (same base name)
- `board/fnn_pynq_bench.py`
- `features.bin` and `expected.bin`

Then run the bench on the board (as root, in the PYNQ environment):

```bash
python3 fnn_pynq_bench.py --bit fnn.bit --features features.bin --expected expected.bin
```

Use `--batch N` to set the samples per DMA transfer, and `--count N` to test
a subset.

### 8.1 What the bench does

1. Loads the overlay (`Overlay("fnn.bit")`), which programs the PL and sets `FCLK_CLK0`.
2. Allocates contiguous DMA buffers (`pynq.allocate`).
3. Packs each batch as 12 bytes/sample and flushes the cache.
4. Arms S2MM, starts MM2S, and waits for both channels.
5. Invalidates the output buffer and decodes `pred` and `cycles`.
6. Compares every prediction against `expected.bin` (the software INT8
   reference, not the dataset labels).

### 8.2 Expected output

```text
=== Accuracy (HW vs software INT8) ===
  correct     : 82332/82332
=== Latency (HW cycle counter @ PL clock) ===
  cycles avg  : 484.0
  latency avg : 4.840 µs  (100 MHz)
=== Throughput (AXI DMA, wall clock) ===
  DMA time    : ...  -> ... samples/s
  core bound  : ...  samples/s (compute cycles only)
PASS (82332/82332)
```

Latency per inference is

$$
T = \frac{N_{\mathrm{cycles}}}{f_{\mathrm{clock}}} = \frac{484}{100\,\mathrm{MHz}} \approx 4.84\,\mu\mathrm{s}
$$

DMA throughput should be close to the core bound,
`f_clk / (cycles + load overhead)`.

### 8.3 Classify a single flow from raw feature values

`board/fnn_pynq_infer.py` takes the 10 raw UNSW-NB15 feature values of one
flow. It applies the same preprocessing as training, runs the sample on the
accelerator, and prints the class. Put it in the same directory on the board as:

- `fnn.bit` and `fnn.hwh`
- `preprocess.json`, from `weights/generated/` (written by `make deploy`):
  the feature order, the StandardScaler mean and scale, the ±3 clip and the
  Q1.7 format

```bash
# raw values in this order: sbytes rate sttl dload dinpkt synack smean dmean ct_state_ttl ct_srv_dst
python3 fnn_pynq_infer.py 1280 20.6077 254 0 0 0 64 0 2 1
# or by name, in any order
python3 fnn_pynq_infer.py sbytes=1280 rate=20.6077 sttl=254 dload=0 dinpkt=0 \
    synack=0 smean=64 dmean=0 ct_state_ttl=2 ct_srv_dst=1
```

It prints each raw value with its Q1.7 code, then the class
(`0 = normal`, `1 = attack`) and the latency in cycles. From Python:

```python
from fnn_pynq_infer import FnnAccelerator
acc = FnnAccelerator("fnn.bit", "preprocess.json")
acc.predict([1280, 20.6077, 254, 0, 0, 0, 64, 0, 2, 1])   # {'class': 1, 'label': 'attack', ...}
acc.predict_batch(rows)                                    # (N, 10) raw values -> (N,) classes
```

The transform is `z = (x − mean) / scale`, then clip to ±3 and divide by 3,
then `round(z · 2^7)` saturated to INT8. It reproduces the golden accelerator
inputs exactly for all 82,332 test rows. After retraining, run `make deploy`
again and copy the new `preprocess.json` together with the new overlay.

## 9. Future Improvements

1. **Faster controller:** overlap memory reads with MAC operations to cut the
   484-cycle latency.
2. **Interrupts:** connect the DMA `introut` pins to `IRQ_F2P` and wait on
   interrupts instead of polling.
3. **Live traffic:** generate the ten Q1.7 features from captured packets on
   the PS and stream them through the same DMA path.
4. **Performance tuning:** sweep MAC lanes and PL clock frequency.
