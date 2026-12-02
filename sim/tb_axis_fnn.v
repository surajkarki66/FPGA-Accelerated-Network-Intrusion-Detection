// fpga_top AXI-Stream path: stream all golden samples in batches (one batch =
// one DMA transfer), with random valid gaps on the input and random
// back-pressure on the output. Checks every pred against software INT8 and
// TLAST placement at the end of each batch.
`timescale 1ns / 1ps
`include "fnn_params.vh"
`include "sim/golden/golden_params.vh"

module tb_axis_fnn;
    localparam IN_DIM     = `FNN_INPUT_DIM;
    localparam BEATS      = (IN_DIM + 3) / 4;   // 32-bit beats per sample
    localparam N_SAMPLES  = `GOLDEN_N_SAMPLES;
    localparam FEAT_WORDS = `GOLDEN_FEAT_WORDS;
    localparam BATCH      = 7;                  // samples per "DMA transfer"

    reg clk = 0;
    reg rst_n = 0;
    always #5 clk = ~clk;

    // Streams
    reg  [31:0] s_tdata = 0;
    reg         s_tvalid = 0;
    wire        s_tready;
    reg         s_tlast = 0;
    wire [31:0] m_tdata;
    wire        m_tvalid;
    reg         m_tready = 0;
    wire        m_tlast;

    fpga_top dut (
        .clk(clk), .rst_n(rst_n),
        .s_axis_tdata(s_tdata), .s_axis_tvalid(s_tvalid),
        .s_axis_tready(s_tready), .s_axis_tlast(s_tlast),
        .m_axis_tdata(m_tdata), .m_axis_tvalid(m_tvalid),
        .m_axis_tready(m_tready), .m_axis_tlast(m_tlast)
    );
    defparam dut.u_fnn.W_MEM_FILE    = "weights/generated/weights.mem";
    defparam dut.u_fnn.BIAS_MEM_FILE = "weights/generated/biases.mem";

    reg [7:0] features [0:FEAT_WORDS-1];
    reg [7:0] expected [0:N_SAMPLES-1];

    integer seed = 1;

    // ---------------- producer (DMA MM2S model) ----------------
    integer ps, pb, k, fi;
    reg [31:0] beat;
    initial begin : producer
        $readmemh("sim/golden/features.mem", features);
        @(posedge rst_n);
        @(posedge clk);
        for (ps = 0; ps < N_SAMPLES; ps = ps + 1) begin
            for (pb = 0; pb < BEATS; pb = pb + 1) begin
                beat = 32'd0;
                for (k = 0; k < 4; k = k + 1) begin
                    fi = pb * 4 + k;
                    if (fi < IN_DIM)
                        beat[k*8 +: 8] = features[ps*IN_DIM + fi];
                    else
                        beat[k*8 +: 8] = 8'hA5; // padding must be ignored
                end
                // random idle cycles between beats
                while ($urandom(seed) % 4 == 0) begin
                    s_tvalid <= 1'b0;
                    @(posedge clk);
                end
                s_tdata  <= beat;
                s_tlast  <= (pb == BEATS - 1) &&
                            ((ps % BATCH == BATCH - 1) || (ps == N_SAMPLES - 1));
                s_tvalid <= 1'b1;
                // handshake on the first rising edge where tready is high
                @(negedge clk);
                while (!s_tready) @(negedge clk);
                @(posedge clk);
            end
        end
        s_tvalid <= 1'b0;
        s_tlast  <= 1'b0;
    end

    // ---------------- consumer (DMA S2MM model) ----------------
    always @(posedge clk) m_tready <= ($urandom(seed) % 3 != 0);

    integer got = 0;
    integer fails = 0;
    integer cyc, cyc_min, cyc_max;
    real    cyc_sum = 0.0;
    reg     want_last;
    always @(posedge clk) begin
        if (rst_n && m_tvalid && m_tready) begin
            want_last = (got % BATCH == BATCH - 1) || (got == N_SAMPLES - 1);
            cyc = m_tdata[31:8];
            if (got == 0) begin cyc_min = cyc; cyc_max = cyc; end
            if (cyc < cyc_min) cyc_min = cyc;
            if (cyc > cyc_max) cyc_max = cyc;
            cyc_sum = cyc_sum + cyc;
            if (m_tdata[7:0] !== expected[got] || m_tlast !== want_last) begin
                $display("FAIL result %0d: pred=%0d expected=%0d tlast=%0b want=%0b",
                         got, m_tdata[7:0], expected[got], m_tlast, want_last);
                fails = fails + 1;
                if (fails >= 10) $fatal(1, "Too many failures");
            end
            got = got + 1;
        end
    end

    initial begin
        $readmemh("sim/golden/expected.mem", expected);
        repeat (5) @(posedge clk);
        rst_n = 1;

        wait (got == N_SAMPLES);
        repeat (5) @(posedge clk);
        if (m_tvalid) $fatal(1, "extra result beat after %0d samples", N_SAMPLES);

        $display("---- AXI-Stream path ----");
        $display("  results: %0d / %0d  fails=%0d", got, N_SAMPLES, fails);
        $display("  cycles/sample (core): min=%0d avg=%.1f max=%0d",
                 cyc_min, cyc_sum / N_SAMPLES, cyc_max);
        if (fails != 0) $fatal(1, "FAIL");
        $display("PASS: stream path matches software INT8 for all %0d samples", N_SAMPLES);
        $finish;
    end

    initial begin
        #(64'd2_000_000_000_000);
        $fatal(1, "TIMEOUT after %0d results", got);
    end
endmodule
