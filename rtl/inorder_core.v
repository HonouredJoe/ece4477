// =============================================================================
// File: rtl/inorder_core.v
// Owner: Member 4 (Branch: feat/m4-inorder-core)
// Description:
//   Execution & Writeback Backend for:
//     - Milestone 1: FETCH_WIDTH=1, POLICY=`POLICY_A (5-stage scalar baseline)
//     - Milestone 2: FETCH_WIDTH=2, POLICY=`POLICY_A (2-way in-order issue/commit)
//     - Milestone 3: FETCH_WIDTH=2, POLICY=`POLICY_B (2-way in-order issue,
//                    OoO completion with WAW/WAR scoreboard)
//   Instantiates regfile_arch, inorder_hazard_unit, NUM_INT_ALU x int_alu,
//   fp_alu (FP_LATENCY), and lsu.
//   Shares the EXACT external port contract with ooo_core.v so cpu_top.v can
//   select between them via `POLICY`.
//
// STATUS: LOCKED STUB — DO NOT MODIFY PORT LIST WITHOUT TEAM APPROVAL.
// =============================================================================

`include "cpu_defs.vh"

module inorder_core #(
    parameter FETCH_WIDTH  = 2,
    parameter POLICY       = `POLICY_A,
    parameter NUM_INT_ALU  = 2,
    parameter FP_LATENCY   = 3,
    parameter REG_INIT_HEX = ""
) (
    input  wire                clk,
    input  wire                rst,

    // Decoded micro-ops from Frontend (2 lanes)
    input  wire [`UOP_W-1:0]   uop0_i,
    input  wire [`UOP_W-1:0]   uop1_i,

    // Frontend flow-control & branch redirect
    output wire                fetch_stall_o,
    output wire                fetch_flush_o,
    output wire                redirect_valid_o,
    output wire [31:0]         redirect_pc_o,
    output wire                halt_fetch_o,

    // Branch predictor update feedback
    output wire                bp_upd_valid_o,
    output wire [31:0]         bp_upd_pc_o,
    output wire                bp_upd_taken_o,
    output wire [31:0]         bp_upd_target_o,

    // Data Memory interface
    output wire                dmem_re_o,
    output wire [31:0]         dmem_raddr_o,
    input  wire [31:0]         dmem_rdata_i,
    output wire                dmem_we_o,
    output wire [31:0]         dmem_waddr_o,
    output wire [31:0]         dmem_wdata_o,

    // Execution status & performance counter event pulses
    output wire                halted_o,
    output wire [1:0]          perf_commit_cnt_o,
    output wire                perf_stall_data_o,
    output wire                perf_stall_struct_o,
    output wire                perf_stall_branch_o,
    output wire                perf_fu_int_active_o,
    output wire                perf_fu_fp_active_o,
    output wire                perf_fu_lsu_active_o,

    // Architectural register debug inspection port
    input  wire [4:0]          dbg_reg_addr_i,
    output wire [31:0]         dbg_reg_data_o
);

    // -------------------------------------------------------------------------
    // STUB PLACEHOLDER (Member 4 replaces with full implementation)
    // -------------------------------------------------------------------------
    assign fetch_stall_o        = 1'b0;
    assign fetch_flush_o        = 1'b0;
    assign redirect_valid_o     = 1'b0;
    assign redirect_pc_o        = 32'h0000_0000;
    assign halt_fetch_o         = 1'b0;

    assign bp_upd_valid_o       = 1'b0;
    assign bp_upd_pc_o          = 32'h0000_0000;
    assign bp_upd_taken_o       = 1'b0;
    assign bp_upd_target_o      = 32'h0000_0000;

    assign dmem_re_o            = 1'b0;
    assign dmem_raddr_o         = 32'h0000_0000;
    assign dmem_we_o            = 1'b0;
    assign dmem_waddr_o         = 32'h0000_0000;
    assign dmem_wdata_o         = 32'h0000_0000;

    assign halted_o             = 1'b0;
    assign perf_commit_cnt_o    = 2'd0;
    assign perf_stall_data_o    = 1'b0;
    assign perf_stall_struct_o  = 1'b0;
    assign perf_stall_branch_o  = 1'b0;
    assign perf_fu_int_active_o = 1'b0;
    assign perf_fu_fp_active_o  = 1'b0;
    assign perf_fu_lsu_active_o = 1'b0;

    assign dbg_reg_data_o       = 32'h0000_0000;

endmodule
