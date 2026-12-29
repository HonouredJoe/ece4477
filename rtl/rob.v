// =============================================================================
// File: rtl/rob.v
// Owner: Member 5 (Branch: feat/m5-ooo-rename-rob)
// Description:
//   Policy C Reorder Buffer (ROB_SIZE = 16 or 32, default 32).
//   - Circular FIFO supporting 2-wide in-order allocation at dispatch and
//     2-wide in-order retirement (commit) from head.
//   - Marks entries complete via CDB channels (NUM_CDB) and store-ready signal.
//   - Authorizes at most 1 store commit to DMEM per cycle (strictly at ROB head
//     so speculative stores NEVER corrupt DMEM!).
//   - Asserts halted_o when a HALT instruction reaches ROB head and retires.
//   - Supports 1-cycle branch misprediction tail rollback via recover_valid_i
//     + recover_rob_idx_i (sets tail = recover_rob_idx + 1).
//
// STATUS: LOCKED STUB — DO NOT MODIFY PORT LIST WITHOUT TEAM APPROVAL.
// =============================================================================

`include "cpu_defs.vh"

module rob #(
    parameter ROB_SIZE    = 32,
    parameter NUM_INT_ALU = 2,
    parameter NUM_CDB     = NUM_INT_ALU + 2
) (
    input  wire                      clk,
    input  wire                      rst,

    // Recovery / flush control
    input  wire                      flush_all_i,
    input  wire                      recover_valid_i,
    input  wire [`ROB_IDX_W-1:0]     recover_rob_idx_i,

    // 2-wide allocation at dispatch
    input  wire                      dispatch_ok_i,
    input  wire                      alloc0_valid_i,
    input  wire [31:0]               alloc0_pc_i,
    input  wire                      alloc0_rd_valid_i,
    input  wire [4:0]                alloc0_ard_i,
    input  wire [`PREG_W-1:0]        alloc0_pd_i,
    input  wire [`PREG_W-1:0]        alloc0_old_pd_i,
    input  wire                      alloc0_is_store_i,
    input  wire                      alloc0_is_branch_i,
    input  wire [`CKPT_IDX_W-1:0]    alloc0_ckpt_id_i,
    input  wire                      alloc0_is_halt_i,
    input  wire                      alloc0_ready_init_i, // 1 for NOP/HALT

    input  wire                      alloc1_valid_i,
    input  wire [31:0]               alloc1_pc_i,
    input  wire                      alloc1_rd_valid_i,
    input  wire [4:0]                alloc1_ard_i,
    input  wire [`PREG_W-1:0]        alloc1_pd_i,
    input  wire [`PREG_W-1:0]        alloc1_old_pd_i,
    input  wire                      alloc1_is_store_i,
    input  wire                      alloc1_is_branch_i,
    input  wire [`CKPT_IDX_W-1:0]    alloc1_ckpt_id_i,
    input  wire                      alloc1_is_halt_i,
    input  wire                      alloc1_ready_init_i,

    // Allocated ROB indices & head/full status
    output wire [`ROB_IDX_W-1:0]     alloc0_idx_o,
    output wire [`ROB_IDX_W-1:0]     alloc1_idx_o,
    output wire [`ROB_IDX_W-1:0]     rob_head_o,
    output wire                      rob_full_o,

    // Completion inputs (CDB channels + LSQ store-address/data ready)
    input  wire [NUM_CDB*`CDB_W-1:0] cdb_flat_i,
    input  wire                      store_done_valid_i,
    input  wire [`ROB_IDX_W-1:0]     store_done_rob_idx_i,

    // 2-wide in-order commit outputs (to rename_unit, lsq, perf_counters)
    output wire                      cmt0_valid_o,
    output wire                      cmt0_rd_valid_o,
    output wire [4:0]                cmt0_ard_o,
    output wire [`PREG_W-1:0]        cmt0_pd_o,
    output wire [`PREG_W-1:0]        cmt0_old_pd_o,
    output wire                      cmt0_is_store_o,
    output wire                      cmt0_is_branch_o,
    output wire [`CKPT_IDX_W-1:0]    cmt0_ckpt_id_o,
    output wire [`ROB_IDX_W-1:0]     cmt0_rob_idx_o,

    output wire                      cmt1_valid_o,
    output wire                      cmt1_rd_valid_o,
    output wire [4:0]                cmt1_ard_o,
    output wire [`PREG_W-1:0]        cmt1_pd_o,
    output wire [`PREG_W-1:0]        cmt1_old_pd_o,
    output wire                      cmt1_is_store_o,
    output wire                      cmt1_is_branch_o,
    output wire [`CKPT_IDX_W-1:0]    cmt1_ckpt_id_o,
    output wire [`ROB_IDX_W-1:0]     cmt1_rob_idx_o,

    output wire                      halted_o
);

    // -------------------------------------------------------------------------
    // STUB PLACEHOLDER (Member 5 replaces with full implementation)
    // -------------------------------------------------------------------------
    assign alloc0_idx_o     = {`ROB_IDX_W{1'b0}};
    assign alloc1_idx_o     = {`ROB_IDX_W{1'b0}};
    assign rob_head_o       = {`ROB_IDX_W{1'b0}};
    assign rob_full_o       = 1'b0;

    assign cmt0_valid_o     = 1'b0;
    assign cmt0_rd_valid_o  = 1'b0;
    assign cmt0_ard_o       = 5'd0;
    assign cmt0_pd_o        = {`PREG_W{1'b0}};
    assign cmt0_old_pd_o    = {`PREG_W{1'b0}};
    assign cmt0_is_store_o  = 1'b0;
    assign cmt0_is_branch_o = 1'b0;
    assign cmt0_ckpt_id_o   = {`CKPT_IDX_W{1'b0}};
    assign cmt0_rob_idx_o   = {`ROB_IDX_W{1'b0}};

    assign cmt1_valid_o     = 1'b0;
    assign cmt1_rd_valid_o  = 1'b0;
    assign cmt1_ard_o       = 5'd0;
    assign cmt1_pd_o        = {`PREG_W{1'b0}};
    assign cmt1_old_pd_o    = {`PREG_W{1'b0}};
    assign cmt1_is_store_o  = 1'b0;
    assign cmt1_is_branch_o = 1'b0;
    assign cmt1_ckpt_id_o   = {`CKPT_IDX_W{1'b0}};
    assign cmt1_rob_idx_o   = {`ROB_IDX_W{1'b0}};

    assign halted_o         = 1'b0;

endmodule
