# Host Software Interface

This section describes how software on the Processing System (PS) sends input samples to the FNN accelerator and reads back the predictions.

All data moves through an **AXI DMA** in simple (direct register) mode:

```mermaid
flowchart LR
    DDR["DDR"]
    
    subgraph FPGA ["fpga_top"]
        direction LR
        S_AXIS(["s_axis"])
        ADAPTER["axis_fnn_adapter"]
        FNN["fnn_top"]
        M_AXIS(["m_axis"])
    end

    DDR -- "DMA MM2S" --> S_AXIS
    S_AXIS --> ADAPTER
    ADAPTER --> FNN
    FNN --> M_AXIS
    M_AXIS -- "DMA S2MM" --> DDR
```

The only memory-mapped block the PS talks to is the DMA controller itself. On PYNQ the DMA is driven by `pynq.lib dma.DMA` (`ol.axi_dma_0`), and its address comes from the `.hwh` file, so no addresses are hard-coded.

**Verification:** `sim/tb_axis_fnn.v` drives `fpga_top` through its AXI-Stream ports and checks every golden sample (see [simulation.md](simulation.md)). On the board, [`board/fnn_pynq_bench.py`](../board/fnn_pynq_bench.py) runs the
same golden set through the real DMA.

## 1. Stream Formats

| Item | Value |
| --- | --- |
| Stream data width | 32 bits (`TDATA`) |
| Input bytes per sample | `4 × ceil(INPUT_DIM / 4)` = **12** for 10 features |
| Output bytes per sample | **4** |
| Max transfer per DMA call | 2^26 − 1 bytes (`c_sg_length_width = 26`) |

**Input (MM2S → `s_axis`).** Samples are back to back. Each sample is 10 INT8 Q1.7 features followed by 2 padding bytes:

```text
byte:  0   1   2   3 | 4   5   6   7 | 8   9   10  11
       f0  f1  f2  f3| f4  f5  f6  f7| f8  f9  pad pad
       ---- beat 0 --|---- beat 1 ---|---- beat 2 ----
```

**Output (`m_axis` → S2MM).** One little-endian 32-bit word per sample:

| Bits | Field |
| --- | --- |
| `[7:0]` | Predicted class (0/1 in the default binary model) |
| `[31:8]` | Inference cycle count at the PL clock (saturates at 2^24 − 1) |

**TLAST.** The DMA raises `TLAST` on the last input beat of a transfer. The
accelerator forwards it to the result of that sample, which completes the S2MM
transfer. So **one MM2S transfer of N samples ↔ one S2MM transfer of N words**.
The receive length must be at least `4 × N` bytes.

## 2. Running a Batch (PYNQ)

```python
import numpy as np
from pynq import Overlay, allocate

ol  = Overlay("fnn.bit")          # loads fnn.bit + fnn.hwh, sets FCLK_CLK0
dma = ol.axi_dma_0

feat = np.fromfile("features.bin", dtype=np.uint8).reshape(-1, 10)
n = feat.shape[0]

padded = np.zeros((n, 12), dtype=np.uint8)
padded[:, :10] = feat

in_buf  = allocate(shape=(n * 3,), dtype=np.uint32)   # physically contiguous
out_buf = allocate(shape=(n,),     dtype=np.uint32)
in_buf[:] = padded.reshape(-1).view("<u4")
in_buf.flush()

dma.recvchannel.transfer(out_buf)  # arm receive first
dma.sendchannel.transfer(in_buf)
dma.sendchannel.wait()
dma.recvchannel.wait()
out_buf.invalidate()

pred   = out_buf & 0xFF
cycles = out_buf >> 8
```

`fnn_pynq_bench.py` does the same in batches (`--batch`) and reports
accuracy, cycle latency and DMA throughput.

