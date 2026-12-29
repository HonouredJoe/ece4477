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
//       * If flush_i is asserted, flushes IF/ID bundle and holds PC.
//       * If stall_i is asserted (and no redirect/flush), holds PC and IF/ID.
//       * If halt_fetch_i is asserted, stops fetching and outputs bubbles.
//       * When FETCH_WIDTH == 1: slot 1 is always invalid; next PC is
//         pred_taken0 ? pred_target0 : pc + 4.
//       * When FETCH_WIDTH == 2: if slot 0 is predicted taken or OP_HALT,
//         slot 1 is squashed (valid1 = 0) and next PC = pred_taken0 ?
//         pred_target0 : pc + 4; else if slot 1 is predicted taken,
//         next PC = pred_target1; else next PC = pc + 8.
//
// STATUS: IMPLEMENTED — LOCKED PORT LIST PRESERVED.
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
    // Internal Registers: PC and IF/ID Pipeline Bundle
    // -------------------------------------------------------------------------
    reg [31:0] pc_q;

    reg        f0_valid_q;
    reg [31:0] f0_pc_q;
    reg [31:0] f0_inst_q;
    reg        f0_pred_taken_q;
    reg [31:0] f0_pred_target_q;

    reg        f1_valid_q;
    reg [31:0] f1_pc_q;
    reg [31:0] f1_inst_q;
    reg        f1_pred_taken_q;
    reg [31:0] f1_pred_target_q;

    wire [31:0] pc_plus4      = pc_q + 32'd4;
    wire [31:0] pc_plus8      = pc_q + 32'd8;
    wire        slot0_is_halt = (imem_rdata0_i[31:26] == `OP_HALT);

    // -------------------------------------------------------------------------
    // Combinational Outputs to IMEM and Branch Predictor
    // -------------------------------------------------------------------------
    assign imem_addr0_o = pc_q;
    assign imem_addr1_o = pc_plus4;

    assign bp_valid0_o  = !halt_fetch_i;
    assign bp_pc0_o     = pc_q;
    assign bp_inst0_o   = imem_rdata0_i;

    assign bp_valid1_o  = (FETCH_WIDTH == 2) && !halt_fetch_i;
    assign bp_pc1_o     = pc_plus4;
    assign bp_inst1_o   = imem_rdata1_i;

    // -------------------------------------------------------------------------
    // Sequential PC & IF/ID Pipeline Update (Strict Priority Order)
    //   1. rst
    //   2. redirect_valid_i (overrides stall_i and halt_fetch_i)
    //   3. flush_i
    //   4. stall_i
    //   5. halt_fetch_i
    //   6. Normal fetch (FETCH_WIDTH == 1 or 2)
    // -------------------------------------------------------------------------
    always @(posedge clk) begin
        if (rst) begin
            pc_q             <= 32'h0000_0000;
            f0_valid_q       <= 1'b0;
            f0_pc_q          <= 32'h0000_0000;
            f0_inst_q        <= `NOP_INST;
            f0_pred_taken_q  <= 1'b0;
            f0_pred_target_q <= 32'h0000_0000;
            f1_valid_q       <= 1'b0;
            f1_pc_q          <= 32'h0000_0000;
            f1_inst_q        <= `NOP_INST;
            f1_pred_taken_q  <= 1'b0;
            f1_pred_target_q <= 32'h0000_0000;
        end else if (redirect_valid_i) begin
            pc_q             <= redirect_pc_i;
            f0_valid_q       <= 1'b0;
            f0_pc_q          <= 32'h0000_0000;
            f0_inst_q        <= `NOP_INST;
            f0_pred_taken_q  <= 1'b0;
            f0_pred_target_q <= 32'h0000_0000;
            f1_valid_q       <= 1'b0;
            f1_pc_q          <= 32'h0000_0000;
            f1_inst_q        <= `NOP_INST;
            f1_pred_taken_q  <= 1'b0;
            f1_pred_target_q <= 32'h0000_0000;
        end else if (flush_i) begin
            // Hold pc_q, invalidate IF/ID bundle
            f0_valid_q       <= 1'b0;
            f0_pc_q          <= 32'h0000_0000;
            f0_inst_q        <= `NOP_INST;
            f0_pred_taken_q  <= 1'b0;
            f0_pred_target_q <= 32'h0000_0000;
            f1_valid_q       <= 1'b0;
            f1_pc_q          <= 32'h0000_0000;
            f1_inst_q        <= `NOP_INST;
            f1_pred_taken_q  <= 1'b0;
            f1_pred_target_q <= 32'h0000_0000;
        end else if (stall_i) begin
            // Hold pc_q and IF/ID outputs unchanged
            pc_q             <= pc_q;
            f0_valid_q       <= f0_valid_q;
            f0_pc_q          <= f0_pc_q;
            f0_inst_q        <= f0_inst_q;
            f0_pred_taken_q  <= f0_pred_taken_q;
            f0_pred_target_q <= f0_pred_target_q;
            f1_valid_q       <= f1_valid_q;
            f1_pc_q          <= f1_pc_q;
            f1_inst_q        <= f1_inst_q;
            f1_pred_taken_q  <= f1_pred_taken_q;
            f1_pred_target_q <= f1_pred_target_q;
        end else if (halt_fetch_i) begin
            // Stop fetching new instructions; output bubbles, hold pc_q
            f0_valid_q       <= 1'b0;
            f0_pc_q          <= 32'h0000_0000;
            f0_inst_q        <= `NOP_INST;
            f0_pred_taken_q  <= 1'b0;
            f0_pred_target_q <= 32'h0000_0000;
            f1_valid_q       <= 1'b0;
            f1_pc_q          <= 32'h0000_0000;
            f1_inst_q        <= `NOP_INST;
            f1_pred_taken_q  <= 1'b0;
            f1_pred_target_q <= 32'h0000_0000;
        end else begin
            // Normal fetch: always latch slot 0
            f0_valid_q       <= 1'b1;
            f0_pc_q          <= pc_q;
            f0_inst_q        <= imem_rdata0_i;
            f0_pred_taken_q  <= bp_pred_taken0_i;
            f0_pred_target_q <= bp_pred_target0_i;

            if (FETCH_WIDTH == 1) begin
                f1_valid_q       <= 1'b0;
                f1_pc_q          <= 32'h0000_0000;
                f1_inst_q        <= `NOP_INST;
                f1_pred_taken_q  <= 1'b0;
                f1_pred_target_q <= 32'h0000_0000;
                pc_q             <= bp_pred_taken0_i ? bp_pred_target0_i : pc_plus4;
            end else begin
                if (bp_pred_taken0_i || slot0_is_halt) begin
                    // Squash slot 1 when slot 0 redirects or is HALT
                    f1_valid_q       <= 1'b0;
                    f1_pc_q          <= 32'h0000_0000;
                    f1_inst_q        <= `NOP_INST;
                    f1_pred_taken_q  <= 1'b0;
                    f1_pred_target_q <= 32'h0000_0000;
                    pc_q             <= bp_pred_taken0_i ? bp_pred_target0_i : pc_plus4;
                end else begin
                    f1_valid_q       <= 1'b1;
                    f1_pc_q          <= pc_plus4;
                    f1_inst_q        <= imem_rdata1_i;
                    f1_pred_taken_q  <= bp_pred_taken1_i;
                    f1_pred_target_q <= bp_pred_target1_i;
                    pc_q             <= bp_pred_taken1_i ? bp_pred_target1_i : pc_plus8;
                end
            end
        end
    end

    // -------------------------------------------------------------------------
    // Registered IF/ID Outputs
    // -------------------------------------------------------------------------
    assign f0_valid_o       = f0_valid_q;
    assign f0_pc_o          = f0_pc_q;
    assign f0_inst_o        = f0_inst_q;
    assign f0_pred_taken_o  = f0_pred_taken_q;
    assign f0_pred_target_o = f0_pred_target_q;

    assign f1_valid_o       = f1_valid_q;
    assign f1_pc_o          = f1_pc_q;
    assign f1_inst_o        = f1_inst_q;
    assign f1_pred_taken_o  = f1_pred_taken_q;
    assign f1_pred_target_o = f1_pred_target_q;

endmodule
