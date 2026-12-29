// =============================================================================
// File: rtl/lsq.v
// Owner: Member 6 (Branch: feat/m6-ooo-sched-lsq)
// Description:
//   Policy C In-Order Load/Store Queue & Store Buffer (LSQ_SIZE = 16).
//   - Allocates up to 2 memory ops (LOAD/STORE) in program order at dispatch.
//   - Receives effective addresses & store data from the LSU/AGU issue port.
//   - Memory disambiguation & ordering:
//       * A LOAD waits until all older STOREs in the LSQ have resolved their
//         addresses; if an older STORE matches the LOAD address, forward its
//         store data (or wait until it commits to DMEM).
//       * A STORE notifies ROB (`store_done_*`) once its address & data are
//         ready, and writes to DMEM ONLY when authorized by ROB head commit
//         (`rob_store_cmt_valid_i`).
//   - Broadcasts completed LOAD results on its dedicated CDB channel.
//   - Squashes younger entries on branch misprediction (`recover_valid_i`).
//
// STATUS: LOCKED STUB — DO NOT MODIFY PORT LIST WITHOUT TEAM APPROVAL.
// =============================================================================

`include "cpu_defs.vh"

module lsq #(
    parameter LSQ_SIZE = 16,
    parameter ROB_SIZE = 32
) (
    input  wire                   clk,
    input  wire                   rst,

    // Recovery / flush control
    input  wire                   flush_all_i,
    input  wire                   recover_valid_i,
    input  wire [`ROB_IDX_W-1:0]  recover_rob_idx_i,
    input  wire [`ROB_IDX_W-1:0]  rob_head_i,

    // 2-wide dispatch allocation (only for is_load or is_store ops)
    input  wire                   dispatch_ok_i,
    input  wire                   alloc0_valid_i,
    input  wire                   alloc0_is_store_i,
    input  wire [`PREG_W-1:0]     alloc0_pd_i,
    input  wire [`ROB_IDX_W-1:0]  alloc0_rob_idx_i,

    input  wire                   alloc1_valid_i,
    input  wire                   alloc1_is_store_i,
    input  wire [`PREG_W-1:0]     alloc1_pd_i,
    input  wire [`ROB_IDX_W-1:0]  alloc1_rob_idx_i,

    output wire [`LSQ_IDX_W-1:0]  alloc0_idx_o,
    output wire [`LSQ_IDX_W-1:0]  alloc1_idx_o,
    output wire                   lsq_full_o,

    // Address/data update from issued LSU/AGU execution
    input  wire                   exec_valid_i,
    input  wire [`LSQ_IDX_W-1:0]  exec_lsq_idx_i,
    input  wire [31:0]            exec_addr_i,
    input  wire [31:0]            exec_store_data_i,

    // Store ready notification to ROB
    output wire                   store_done_valid_o,
    output wire [`ROB_IDX_W-1:0]  store_done_rob_idx_o,

    // Strict ROB-head store commit authorization
    input  wire                   rob_store_cmt_valid_i,
    input  wire [`ROB_IDX_W-1:0]  rob_store_cmt_rob_idx_i,

    // Data Memory (dmem) interface
    output wire                   dmem_re_o,
    output wire [31:0]            dmem_raddr_o,
    input  wire [31:0]            dmem_rdata_i,
    output wire                   dmem_we_o,
    output wire [31:0]            dmem_waddr_o,
    output wire [31:0]            dmem_wdata_o,

    // Load completion CDB channel output & activity flag
    output wire [`CDB_W-1:0]      cdb_lsu_o,
    output wire                   lsu_active_o
);

    // -------------------------------------------------------------------------
    // STUB PLACEHOLDER (Member 6 replaces with full implementation)
    // -------------------------------------------------------------------------
    assign alloc0_idx_o         = {`LSQ_IDX_W{1'b0}};
    assign alloc1_idx_o         = {`LSQ_IDX_W{1'b0}};
    assign lsq_full_o           = 1'b0;

    assign store_done_valid_o   = 1'b0;
    assign store_done_rob_idx_o = {`ROB_IDX_W{1'b0}};

    assign dmem_re_o            = 1'b0;
    assign dmem_raddr_o         = 32'h0000_0000;
    assign dmem_we_o            = 1'b0;
    assign dmem_waddr_o         = 32'h0000_0000;
    assign dmem_wdata_o         = 32'h0000_0000;

    assign cdb_lsu_o            = {`CDB_W{1'b0}};
    assign lsu_active_o         = 1'b0;

endmodule
