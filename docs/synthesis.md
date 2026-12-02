# Synthesis and Implementation Notes

Vendor-tool configuration, pre-bitstream checks, and resource trade-offs for the FNN accelerator on the **PYNQ-Z1 (Zynq-7020)**. Complements [pynq_z1_bringup.md](pynq_z1_bringup.md) and [architecture.md](architecture.md).

## 1. Vivado flow (PYNQ-Z1)

1. Add sources under `rtl/accel/` and `rtl/peripheral/`.
2. Add `rtl/include` as a Verilog include directory.
3. Provide `weights/generated/weights.mem` and `biases.mem`, ensure `fnn_top` `W_MEM_FILE` / `BIAS_MEM_FILE` resolve at synthesis.
4. Package `fpga_top` (`fnn_top` + `axis_fnn_adapter`) as IP with `s_axis` / `m_axis` AXI-Stream interfaces. In the block design, connect them to an AXI DMA (MM2S → `s_axis`, `m_axis` → S2MM).
5. Clock and reset come from the PS (`FCLK_CLK0`, `FCLK_RESET0_N`), not from a standalone board pin constraint file.

Full PS, DMA, bitstream/`.hwh` and PYNQ bring-up: [pynq_z1_bringup.md](pynq_z1_bringup.md).

## 2. Pre-bitstream checklist

1. **Simulation:**`make sim` (or `make ci-smoke`) passes with the ROMs to embed ([simulation.md](simulation.md)).
2. **Parameters:** `fnn_params.vh` matches the trained topology
3. **ROM paths:** `W_MEM_FILE` / `BIAS_MEM_FILE` resolve correctly.
4. **Block Design:** PS 100 MHz `FCLK_CLK0`, reset, AXI DMA (`M_AXI_GP0` control, `S_AXI_HP0` to DDR) and the two streams to `fpga_top` ([host.md](host.md)).
5. **On-board benchmark:** run `fnn_pynq_bench.py` on the PYNQ-Z1 ([pynq_z1_bringup.md](pynq_z1_bringup.md)).

## 3. Resource and performance knobs

| Parameter                   | Effect                                                                                 |
| --------------------------- | -------------------------------------------------------------------------------------- |
| `FNN_NUM_PE`              | More MAC lanes: higher DSP/LUT use, lower latency per tile                             |
| Layer widths (`--layers`) | BRAM depth, address width                                                              |
| `FNN_DATA_W`              | Keep 8 for the supported Q1.7 export path                                              |
| PL clock                    | Higher frequency lowers wall-clock latency. 100 MHz is the documented bring-up default |

Memories are sized exactly (`FNN_W_DEPTH`, `FNN_B_DEPTH`).

## 4. Post-implementation check

Timing closure is not a functional proof. Minimum test: stream golden sample 0 through the DMA (`fnn_pynq_bench.py --count 1`), compare the prediction to `sim/golden/expected.mem`, then scale the sample count. Pre-silicon gates remain `make lint` and `make sim`.
