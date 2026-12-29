// =============================================================================
// File: rtl/branch_pred.v
// Owner: Member 1 (Branch: feat/m1-frontend)
// Description:
//   Branch predictor for 1-way / 2-way superscalar fetch frontend.
//   Supports BP_MODE:
//     0 (`BP_ALWAYS_NT):   Always predict not-taken for conditional branches;
//                          unconditional JMP is always predicted taken.
//     1 (`BP_STATIC_BTFN): Backward conditional branches (imm16 < 0) predicted
//                          taken; forward conditional branches predicted
//                          not-taken; unconditional JMP always predicted taken.
//
// STATUS: LOCKED STUB — DO NOT MODIFY PORT LIST WITHOUT TEAM APPROVAL.
// =============================================================================

`include "cpu_defs.vh"

module branch_pred #(
    parameter BP_MODE = `BP_STATIC_BTFN
) (
    input  wire        clk,
    input  wire        rst,

    // Slot 0 prediction query (combinational from fetched instruction + PC)
    input  wire        valid0_i,
    input  wire [31:0] pc0_i,
    input  wire [31:0] inst0_i,
    output wire        pred_taken0_o,
    output wire [31:0] pred_target0_o,
    output wire        is_ctrl0_o,

    // Slot 1 prediction query (combinational from fetched instruction + PC)
    input  wire        valid1_i,
    input  wire [31:0] pc1_i,
    input  wire [31:0] inst1_i,
    output wire        pred_taken1_o,
    output wire [31:0] pred_target1_o,
    output wire        is_ctrl1_o,

    // Optional branch resolution feedback (for dynamic extensions / stats)
    input  wire        upd_valid_i,
    input  wire [31:0] upd_pc_i,
    input  wire        upd_taken_i,
    input  wire [31:0] upd_target_i
);

    // -------------------------------------------------------------------------
    // STUB PLACEHOLDER (Member 1 replaces with full implementation)
    // -------------------------------------------------------------------------
    assign pred_taken0_o  = 1'b0;
    assign pred_target0_o = 32'h0000_0000;
    assign is_ctrl0_o     = 1'b0;

    assign pred_taken1_o  = 1'b0;
    assign pred_target1_o = 32'h0000_0000;
    assign is_ctrl1_o     = 1'b0;

endmodule
