// =============================================================================
// File: rtl/fetch_unit.v
// Owner: Member 1 (Branch: feat/m1-frontend)
// Description:
//   1-way / 2-way Superscalar Instruction Fetch Unit & IF/ID Pipeline Register.
//   - Owns the PC register (reset to 32'h0000_0000, synchronous active-high rst).
//   - Drives dual combinational read addresses (pc, pc+4) to imem.
//   - Uses branch_pred outputs to compute next PC:
//       * Redirect from backend (misprediction) has highest priority and flushes
//         the IF/ID bundle.
//       * If halt_fetch_i is asserted, stops fetching new instructions.
//       * If stall_i is asserted (and no redirect), holds PC and IF/ID outputs.
//       * When FETCH_WIDTH == 1: slot 1 is always invalid; next PC is
//         pred_taken0 ? pred_target0 : pc + 4.
//       * When FETCH_WIDTH == 2: if slot 0 is predicted taken, slot 1 is
//         squashed (valid1 = 0) and next PC = pred_target0; else if slot 1 is
//         predicted taken, next PC = pred_target1; else next PC = pc + 8.
//
// STATUS: LOCKED STUB — DO NOT MODIFY PORT LIST WITHOUT TEAM APPROVAL.
// =============================================================================

`include "cpu_defs.vh"

module fetch_unit #(
    parameter FETCH_WIDTH = 2
) (
    input  wire        clk,
    input  wire        rst,

    // Backend control signals
    input  wire        stall_i,          // Backpressure from decode/issue/core
    input  wire        flush_i,          // Flush IF/ID bundle (e.g. mispredict)
    input  wire        redirect_valid_i, // Branch misprediction redirect
    input  wire [31:0] redirect_pc_i,    // Corrected PC on redirect
    input  wire        halt_fetch_i,     // Stop fetching after HALT encountered

    // Instruction memory interface (dual combinational read)
    output wire [31:0] imem_addr0_o,
    output wire [31:0] imem_addr1_o,
    input  wire [31:0] imem_rdata0_i,
    input  wire [31:0] imem_rdata1_i,

    // Branch predictor interface (combinational query in IF stage)
    output wire        bp_valid0_o,
    output wire [31:0] bp_pc0_o,
    output wire [31:0] bp_inst0_o,
    input  wire        bp_pred_taken0_i,
    input  wire [31:0] bp_pred_target0_i,

    output wire        bp_valid1_o,
    output wire [31:0] bp_pc1_o,
    output wire [31:0] bp_inst1_o,
    input  wire        bp_pred_taken1_i,
    input  wire [31:0] bp_pred_target1_i,

    // Registered IF/ID fetch bundle outputs to Decoder (2 slots)
    output wire        f0_valid_o,
    output wire [31:0] f0_pc_o,
    output wire [31:0] f0_inst_o,
    output wire        f0_pred_taken_o,
    output wire [31:0] f0_pred_target_o,

    output wire        f1_valid_o,
    output wire [31:0] f1_pc_o,
    output wire [31:0] f1_inst_o,
    output wire        f1_pred_taken_o,
    output wire [31:0] f1_pred_target_o
);

    // -------------------------------------------------------------------------
    // STUB PLACEHOLDER (Member 1 replaces with full implementation)
    // -------------------------------------------------------------------------
    reg [31:0] pc_q;

    always @(posedge clk) begin
        if (rst) begin
            pc_q <= 32'h0000_0000;
        end else if (redirect_valid_i) begin
            pc_q <= redirect_pc_i;
        end
    end

    assign imem_addr0_o     = pc_q;
    assign imem_addr1_o     = pc_q + 32'd4;

    assign bp_valid0_o      = 1'b0;
    assign bp_pc0_o         = pc_q;
    assign bp_inst0_o       = imem_rdata0_i;

    assign bp_valid1_o      = 1'b0;
    assign bp_pc1_o         = pc_q + 32'd4;
    assign bp_inst1_o       = imem_rdata1_i;

    assign f0_valid_o       = 1'b0;
    assign f0_pc_o          = 32'h0000_0000;
    assign f0_inst_o        = `NOP_INST;
    assign f0_pred_taken_o  = 1'b0;
    assign f0_pred_target_o = 32'h0000_0000;

    assign f1_valid_o       = 1'b0;
    assign f1_pc_o          = 32'h0000_0000;
    assign f1_inst_o        = `NOP_INST;
    assign f1_pred_taken_o  = 1'b0;
    assign f1_pred_target_o = 32'h0000_0000;

endmodule
