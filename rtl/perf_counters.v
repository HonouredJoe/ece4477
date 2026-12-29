// =============================================================================
// File: rtl/perf_counters.v
// Owner: Member 1 (Branch: feat/m1-frontend)
// Description:
//   Hardware Performance Counter Bank.
//   Counts the 8 mandatory architectural metrics while !halted_i (freezes all
//   counters once halted_i == 1; synchronous active-high rst clears to 0):
//     1. total_cycles_o         - Total active execution cycles
//     2. committed_insts_o      - Total retired instructions (+0/+1/+2 per cycle)
//     3. stall_data_cycles_o    - Cycles stalled due to data hazards
//     4. stall_struct_cycles_o  - Cycles stalled due to structural hazards
//     5. stall_branch_cycles_o  - Cycles lost to branch mispredict / control
//     6. fu_int_active_cycles_o - Cycles with >=1 Integer ALU active
//     7. fu_fp_active_cycles_o  - Cycles with FP ALU active
//     8. fu_lsu_active_cycles_o - Cycles with LSU active
//
// STATUS: LOCKED STUB — DO NOT MODIFY PORT LIST WITHOUT TEAM APPROVAL.
// =============================================================================

`include "cpu_defs.vh"

module perf_counters (
    input  wire        clk,
    input  wire        rst,
    input  wire        halted_i,

    input  wire [1:0]  commit_cnt_i,
    input  wire        stall_data_i,
    input  wire        stall_struct_i,
    input  wire        stall_branch_i,
    input  wire        fu_int_active_i,
    input  wire        fu_fp_active_i,
    input  wire        fu_lsu_active_i,

    output wire [31:0] total_cycles_o,
    output wire [31:0] committed_insts_o,
    output wire [31:0] stall_data_cycles_o,
    output wire [31:0] stall_struct_cycles_o,
    output wire [31:0] stall_branch_cycles_o,
    output wire [31:0] fu_int_active_cycles_o,
    output wire [31:0] fu_fp_active_cycles_o,
    output wire [31:0] fu_lsu_active_cycles_o
);

    // -------------------------------------------------------------------------
    // STUB PLACEHOLDER (Member 1 replaces with full implementation)
    // -------------------------------------------------------------------------
    assign total_cycles_o         = 32'h0000_0000;
    assign committed_insts_o      = 32'h0000_0000;
    assign stall_data_cycles_o    = 32'h0000_0000;
    assign stall_struct_cycles_o  = 32'h0000_0000;
    assign stall_branch_cycles_o  = 32'h0000_0000;
    assign fu_int_active_cycles_o = 32'h0000_0000;
    assign fu_fp_active_cycles_o  = 32'h0000_0000;
    assign fu_lsu_active_cycles_o = 32'h0000_0000;

endmodule
