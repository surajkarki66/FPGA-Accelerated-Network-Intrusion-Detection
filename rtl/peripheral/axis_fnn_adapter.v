// AXI-Stream front end for fnn_top
//
// Input stream (s_axis, 32-bit beats, from DMA MM2S):
// Output stream (m_axis, 32-bit beats, to DMA S2MM): one beat per sample

`timescale 1ns / 1ps
`include "fnn_params.vh"

module axis_fnn_adapter #(
    parameter DATA_W = `FNN_DATA_W,
    parameter ACT_AW = `FNN_ACT_ADDR_W,
    parameter IN_DIM = `FNN_INPUT_DIM
) (
    input  wire                     clk,
    input  wire                     rst_n,

    // AXI-Stream slave (features in)
    input  wire [31:0]              s_axis_tdata,
    input  wire                     s_axis_tvalid,
    output wire                     s_axis_tready,
    input  wire                     s_axis_tlast,

    // AXI-Stream master (results out)
    output reg  [31:0]              m_axis_tdata,
    output reg                      m_axis_tvalid,
    input  wire                     m_axis_tready,
    output reg                      m_axis_tlast,

    // fnn_top control / feature load
    output reg                      fnn_start,
    input  wire                     fnn_done,
    input  wire [31:0]              fnn_cycles,
    input  wire [7:0]               fnn_pred,
    output reg                      feat_we,
    output reg  [ACT_AW-1:0]        feat_addr,
    output reg  signed [DATA_W-1:0] feat_wdata
);

    localparam S_RECV  = 3'd0; // wait for an input beat
    localparam S_WRITE = 3'd1; // write the beat's bytes into activation memory
    localparam S_START = 3'd2; // pulse fnn start
    localparam S_RUN   = 3'd3; // wait for fnn done
    localparam S_SEND  = 3'd4; // hold result on m_axis until accepted

    reg [2:0]  state;
    reg [31:0] word;      // current input beat
    reg [1:0]  byte_i;    // byte lane within word
    reg [7:0]  feat_i;    // feature index within the sample
    reg        last_seen; // TLAST seen on this sample's input beats

    assign s_axis_tready = (state == S_RECV);

    wire       beat_ok   = s_axis_tvalid && s_axis_tready;
    wire       last_feat = (feat_i == IN_DIM - 1);
    wire [7:0] cur_byte  = word[byte_i*8 +: 8];

    always @(posedge clk or negedge rst_n) begin
        if (!rst_n) begin
            state         <= S_RECV;
            word          <= 32'd0;
            byte_i        <= 2'd0;
            feat_i        <= 8'd0;
            last_seen     <= 1'b0;
            fnn_start     <= 1'b0;
            feat_we       <= 1'b0;
            feat_addr     <= {ACT_AW{1'b0}};
            feat_wdata    <= {DATA_W{1'b0}};
            m_axis_tdata  <= 32'd0;
            m_axis_tvalid <= 1'b0;
            m_axis_tlast  <= 1'b0;
        end else begin
            fnn_start <= 1'b0;
            feat_we   <= 1'b0;

            case (state)
                S_RECV: begin
                    if (beat_ok) begin
                        word      <= s_axis_tdata;
                        byte_i    <= 2'd0;
                        last_seen <= last_seen | s_axis_tlast;
                        state     <= S_WRITE;
                    end
                end

                S_WRITE: begin
                    feat_we    <= 1'b1;
                    feat_addr  <= feat_i[ACT_AW-1:0];
                    feat_wdata <= cur_byte[DATA_W-1:0];
                    if (last_feat) begin
                        // Remaining bytes of this beat are padding.
                        feat_i <= 8'd0;
                        state  <= S_START;
                    end else begin
                        feat_i <= feat_i + 8'd1;
                        byte_i <= byte_i + 2'd1;
                        if (byte_i == 2'd3)
                            state <= S_RECV;
                    end
                end

                S_START: begin
                    // feat_we for the last feature was registered last cycle and
                    // reaches act_mem this cycle, before the controller reads it.
                    fnn_start <= 1'b1;
                    state     <= S_RUN;
                end

                S_RUN: begin
                    if (fnn_done) begin
                        m_axis_tdata  <= {(|fnn_cycles[31:24]) ? 24'hFF_FFFF : fnn_cycles[23:0],
                                          fnn_pred};
                        m_axis_tlast  <= last_seen;
                        m_axis_tvalid <= 1'b1;
                        last_seen     <= 1'b0;
                        state         <= S_SEND;
                    end
                end

                S_SEND: begin
                    if (m_axis_tready) begin
                        m_axis_tvalid <= 1'b0;
                        m_axis_tlast  <= 1'b0;
                        state         <= S_RECV;
                    end
                end

                default: state <= S_RECV;
            endcase
        end
    end

endmodule
