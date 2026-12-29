// =============================================================================
// File: rtl/issue_queue.v
// Owner: Member 6 (Branch: feat/m6-ooo-sched-lsq)
// Description:
//   Policy C Out-of-Order Issue Queue (IQ_SIZE = 8 or 16, default 16).
//   - 2-wide dispatch from Rename stage (accepts uop + ps1/ps2/pd + rob_idx +
//     lsq_idx + ckpt_id + initial ready bits).
//   - Wakeup: snoops all NUM_CDB CDB channels every cycle to mark waiting
//     source physical registers ready.
//   - Select (Oldest-First): selects up to:
//       * NUM_INT_ALU ready Integer/Branch ops (flattened output buses),
//       * 1 ready FP op,
//       * 1 ready LSU op (address generation / store data readiness).
//   - Recovery: on recover_valid_i, squashes all entries younger than
//     recover_rob_idx_i (relative to rob_head_i); flush_all_i clears all.
//
// STATUS: LOCKED STUB — DO NOT MODIFY PORT LIST WITHOUT TEAM APPROVAL.
// =============================================================================

`include "cpu_defs.vh"

module issue_queue #(
    parameter IQ_SIZE     = 16,
    parameter ROB_SIZE    = 32,
    parameter NUM_INT_ALU = 2,
    parameter NUM_PREGS   = `MAX_PREGS,
    parameter NUM_CDB     = NUM_INT_ALU + 2
) (
    input  wire                             clk,
    input  wire                             rst,

    // Recovery / flush control
    input  wire                             flush_all_i,
    input  wire                             recover_valid_i,
    input  wire [`ROB_IDX_W-1:0]            recover_rob_idx_i,
    input  wire [`ROB_IDX_W-1:0]            rob_head_i,

    // Ready vector from PRF (for initial operand readiness at dispatch)
    input  wire [NUM_PREGS-1:0]             prf_ready_vec_i,

    // CDB wakeup broadcast bus
    input  wire [NUM_CDB*`CDB_W-1:0]        cdb_flat_i,

    // 2-wide dispatch inputs (committed when dispatch_ok_i == 1)
    input  wire                             dispatch_ok_i,
    input  wire [`UOP_W-1:0]                disp0_uop_i,
    input  wire [`PREG_W-1:0]               disp0_ps1_i,
    input  wire [`PREG_W-1:0]               disp0_ps2_i,
    input  wire [`PREG_W-1:0]               disp0_pd_i,
    input  wire [`ROB_IDX_W-1:0]            disp0_rob_idx_i,
    input  wire [`LSQ_IDX_W-1:0]            disp0_lsq_idx_i,
    input  wire [`CKPT_IDX_W-1:0]           disp0_ckpt_id_i,

    input  wire [`UOP_W-1:0]                disp1_uop_i,
    input  wire [`PREG_W-1:0]               disp1_ps1_i,
    input  wire [`PREG_W-1:0]               disp1_ps2_i,
    input  wire [`PREG_W-1:0]               disp1_pd_i,
    input  wire [`ROB_IDX_W-1:0]            disp1_rob_idx_i,
    input  wire [`LSQ_IDX_W-1:0]            disp1_lsq_idx_i,
    input  wire [`CKPT_IDX_W-1:0]           disp1_ckpt_id_i,

    // Structural stall (cannot fit incoming bundle)
    output wire                             iq_full_o,

    // Issued Integer / Branch ops (up to NUM_INT_ALU, flattened)
    output wire [NUM_INT_ALU-1:0]           iss_int_valid_o,
    output wire [NUM_INT_ALU*`UOP_W-1:0]    iss_int_uop_flat_o,
    output wire [NUM_INT_ALU*`PREG_W-1:0]   iss_int_ps1_flat_o,
    output wire [NUM_INT_ALU*`PREG_W-1:0]   iss_int_ps2_flat_o,
    output wire [NUM_INT_ALU*`PREG_W-1:0]   iss_int_pd_flat_o,
    output wire [NUM_INT_ALU*`ROB_IDX_W-1:0] iss_int_rob_flat_o,
    output wire [NUM_INT_ALU*`CKPT_IDX_W-1:0] iss_int_ckpt_flat_o,

    // Issued FP op (up to 1)
    output wire                             iss_fp_valid_o,
    output wire [`UOP_W-1:0]                iss_fp_uop_o,
    output wire [`PREG_W-1:0]               iss_fp_ps1_o,
    output wire [`PREG_W-1:0]               iss_fp_ps2_o,
    output wire [`PREG_W-1:0]               iss_fp_pd_o,
    output wire [`ROB_IDX_W-1:0]            iss_fp_rob_idx_o,

    // Issued LSU op (up to 1)
    output wire                             iss_lsu_valid_o,
    output wire [`UOP_W-1:0]                iss_lsu_uop_o,
    output wire [`PREG_W-1:0]               iss_lsu_ps1_o,
    output wire [`PREG_W-1:0]               iss_lsu_ps2_o,
    output wire [`PREG_W-1:0]               iss_lsu_pd_o,
    output wire [`ROB_IDX_W-1:0]            iss_lsu_rob_idx_o,
    output wire [`LSQ_IDX_W-1:0]            iss_lsu_lsq_idx_o
);

    // -------------------------------------------------------------------------
    // STUB PLACEHOLDER (Member 6 replaces with full implementation)
    // -------------------------------------------------------------------------
    assign iq_full_o           = 1'b0;

    assign iss_int_valid_o     = {NUM_INT_ALU{1'b0}};
    assign iss_int_uop_flat_o  = {(NUM_INT_ALU*`UOP_W){1'b0}};
    assign iss_int_ps1_flat_o  = {(NUM_INT_ALU*`PREG_W){1'b0}};
    assign iss_int_ps2_flat_o  = {(NUM_INT_ALU*`PREG_W){1'b0}};
    assign iss_int_pd_flat_o   = {(NUM_INT_ALU*`PREG_W){1'b0}};
    assign iss_int_rob_flat_o  = {(NUM_INT_ALU*`ROB_IDX_W){1'b0}};
    assign iss_int_ckpt_flat_o = {(NUM_INT_ALU*`CKPT_IDX_W){1'b0}};

    assign iss_fp_valid_o      = 1'b0;
    assign iss_fp_uop_o        = {`UOP_W{1'b0}};
    assign iss_fp_ps1_o        = {`PREG_W{1'b0}};
    assign iss_fp_ps2_o        = {`PREG_W{1'b0}};
    assign iss_fp_pd_o         = {`PREG_W{1'b0}};
    assign iss_fp_rob_idx_o    = {`ROB_IDX_W{1'b0}};

    assign iss_lsu_valid_o     = 1'b0;
    assign iss_lsu_uop_o       = {`UOP_W{1'b0}};
    assign iss_lsu_ps1_o       = {`PREG_W{1'b0}};
    assign iss_lsu_ps2_o       = {`PREG_W{1'b0}};
    assign iss_lsu_pd_o        = {`PREG_W{1'b0}};
    assign iss_lsu_rob_idx_o   = {`ROB_IDX_W{1'b0}};
    assign iss_lsu_lsq_idx_o   = {`LSQ_IDX_W{1'b0}};

endmodule
