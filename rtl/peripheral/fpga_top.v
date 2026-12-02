// Board-agnostic top: FNN core behind an AXI-Stream interface.
// Connect s_axis to an AXI DMA MM2S channel and m_axis to its S2MM channel

`timescale 1ns / 1ps
`include "fnn_params.vh"

module fpga_top (
    input  wire        clk,
    input  wire        rst_n,

    // AXI-Stream in: packed int8 features (from AXI DMA MM2S)
    input  wire [31:0] s_axis_tdata,
    input  wire        s_axis_tvalid,
    output wire        s_axis_tready,
    input  wire        s_axis_tlast,

    // AXI-Stream out: {cycles[23:0], pred[7:0]} per sample (to AXI DMA S2MM)
    output wire [31:0] m_axis_tdata,
    output wire        m_axis_tvalid,
    input  wire        m_axis_tready,
    output wire        m_axis_tlast
);

    wire        start, done;
    wire        busy;                                    // not used by the stream path
    wire signed [`FNN_OUTPUT_DIM*`FNN_DATA_W-1:0] scores; // raw scores, not exported
    wire [31:0] cycles;
    wire        feat_we;
    wire [`FNN_ACT_ADDR_W-1:0] feat_addr;
    wire signed [`FNN_DATA_W-1:0] feat_wdata;
    wire [7:0]  pred;

    fnn_top u_fnn (
        .clk(clk), .rst_n(rst_n),
        .start(start), .busy(busy), .done(done), .cycle_count(cycles),
        .feat_we(feat_we), .feat_addr(feat_addr), .feat_wdata(feat_wdata),
        .pred(pred), .scores_flat(scores)
    );

    axis_fnn_adapter u_axis (
        .clk(clk), .rst_n(rst_n),
        .s_axis_tdata(s_axis_tdata), .s_axis_tvalid(s_axis_tvalid),
        .s_axis_tready(s_axis_tready), .s_axis_tlast(s_axis_tlast),
        .m_axis_tdata(m_axis_tdata), .m_axis_tvalid(m_axis_tvalid),
        .m_axis_tready(m_axis_tready), .m_axis_tlast(m_axis_tlast),
        .fnn_start(start), .fnn_done(done),
        .fnn_cycles(cycles), .fnn_pred(pred),
        .feat_we(feat_we), .feat_addr(feat_addr), .feat_wdata(feat_wdata)
    );

endmodule
