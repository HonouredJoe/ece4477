// =============================================================================
// File: rtl/rename_unit.v
// Owner: Member 5 (Branch: feat/m5-ooo-rename-rob)
// Description:
//   Policy C Register Renaming Unit (2-wide):
//     - Speculative RAT (32 x 6-bit): maps R0..R31 -> P0..P63 (reset R[i]=P[i]).
//     - Committed RRAT  (32 x 6-bit): updated strictly at ROB commit.
//     - Free List (NUM_PREGS - 32 = 32 free regs initially: P32..P63):
//         * Allocates up to 2 physical regs/cycle at rename.
//         * Reclaims up to 2 old_pd physical regs/cycle at ROB commit.
//     - 4-Entry Branch Checkpoint Table:
//         * Snapshots Speculative RAT + Free List head when a branch renames.
//         * Enables 1-cycle recovery on branch misprediction via recover_ckpt_i.
//         * Frees checkpoint slot when branch commits or is squashed.
//     - Intra-bundle bypass: if lane 0 writes rd and lane 1 reads that same
//       architectural reg (or also writes it), lane 1 sees lane 0's new pd0
//       (and lane 1's old_pd1 = pd0!).
//     - CRITICAL: R0 IS WRITABLE — always check rd_valid, NEVER rd != 0.
//
// STATUS: LOCKED STUB — DO NOT MODIFY PORT LIST WITHOUT TEAM APPROVAL.
// =============================================================================

`include "cpu_defs.vh"

module rename_unit #(
    parameter NUM_PREGS = `MAX_PREGS
) (
    input  wire                   clk,
    input  wire                   rst,

    // Rename request (2 lanes from Decode; dispatch_ok_i commits the rename)
    input  wire                   dispatch_ok_i,
    input  wire                   v0_i,
    input  wire [4:0]             rs1_0_i,
    input  wire [4:0]             rs2_0_i,
    input  wire [4:0]             rd_0_i,
    input  wire                   rd_valid_0_i,
    input  wire                   is_branch_0_i,

    input  wire                   v1_i,
    input  wire [4:0]             rs1_1_i,
    input  wire [4:0]             rs2_1_i,
    input  wire [4:0]             rd_1_i,
    input  wire                   rd_valid_1_i,
    input  wire                   is_branch_1_i,

    // Renamed physical register outputs (combinational for current bundle)
    output wire [`PREG_W-1:0]     ps1_0_o,
    output wire [`PREG_W-1:0]     ps2_0_o,
    output wire [`PREG_W-1:0]     pd_0_o,
    output wire [`PREG_W-1:0]     old_pd_0_o,
    output wire [`CKPT_IDX_W-1:0] ckpt_id_0_o,

    output wire [`PREG_W-1:0]     ps1_1_o,
    output wire [`PREG_W-1:0]     ps2_1_o,
    output wire [`PREG_W-1:0]     pd_1_o,
    output wire [`PREG_W-1:0]     old_pd_1_o,
    output wire [`CKPT_IDX_W-1:0] ckpt_id_1_o,

    // Resource stall indicators
    output wire                   stall_freelist_o,
    output wire                   stall_ckpt_o,

    // ROB commit updates (2-wide in-order retirement)
    input  wire                   cmt0_valid_i,
    input  wire                   cmt0_rd_valid_i,
    input  wire [4:0]             cmt0_ard_i,
    input  wire [`PREG_W-1:0]     cmt0_pd_i,
    input  wire [`PREG_W-1:0]     cmt0_old_pd_i,
    input  wire                   cmt0_is_branch_i,
    input  wire [`CKPT_IDX_W-1:0] cmt0_ckpt_id_i,

    input  wire                   cmt1_valid_i,
    input  wire                   cmt1_rd_valid_i,
    input  wire [4:0]             cmt1_ard_i,
    input  wire [`PREG_W-1:0]     cmt1_pd_i,
    input  wire [`PREG_W-1:0]     cmt1_old_pd_i,
    input  wire                   cmt1_is_branch_i,
    input  wire [`CKPT_IDX_W-1:0] cmt1_ckpt_id_i,

    // 1-cycle branch misprediction recovery (restore from checkpoint)
    input  wire                   recover_valid_i,
    input  wire [`CKPT_IDX_W-1:0] recover_ckpt_id_i,
    input  wire                   flush_all_i,        // Fallback: restore RAT from RRAT

    // Debug read: translate architectural reg -> committed physical reg (RRAT)
    input  wire [4:0]             dbg_areg_i,
    output wire [`PREG_W-1:0]     dbg_preg_o
);

    // -------------------------------------------------------------------------
    // STUB PLACEHOLDER (Member 5 replaces with full implementation)
    // -------------------------------------------------------------------------
    assign ps1_0_o          = {`PREG_W{1'b0}};
    assign ps2_0_o          = {`PREG_W{1'b0}};
    assign pd_0_o           = {`PREG_W{1'b0}};
    assign old_pd_0_o       = {`PREG_W{1'b0}};
    assign ckpt_id_0_o      = {`CKPT_IDX_W{1'b0}};

    assign ps1_1_o          = {`PREG_W{1'b0}};
    assign ps2_1_o          = {`PREG_W{1'b0}};
    assign pd_1_o           = {`PREG_W{1'b0}};
    assign old_pd_1_o       = {`PREG_W{1'b0}};
    assign ckpt_id_1_o      = {`CKPT_IDX_W{1'b0}};

    assign stall_freelist_o = 1'b0;
    assign stall_ckpt_o     = 1'b0;
    assign dbg_preg_o       = {1'b0, dbg_areg_i};

endmodule
