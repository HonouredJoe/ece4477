// =============================================================================
// File: rtl/cpu_top.v
// Owner: Member 1 (Branch: feat/m1-frontend)
// Description:
//   Top-level 2-Way Superscalar 32-bit RISC Processor Integration Wrapper.
//   Supports ALL locked architectural parameters:
//     - FETCH_WIDTH   : 1 (Milestone 1 scalar) or 2 (2-way superscalar)
//     - POLICY        : 0 (Policy A), 1 (Policy B), 2 (Policy C OoO+Rename+ROB)
//     - NUM_INT_ALU   : 1, 2 (default), or 4
//     - FP_LATENCY    : 1 (sheet tables) or 3 (pipelined default)
//     - IQ_SIZE       : 8 or 16 (default)
//     - ROB_SIZE      : 16 or 32 (default)
//     - NUM_PREGS     : 64 (default)
//     - BP_MODE       : 0 (always not-taken) or 1 (static BTFN default)
//     - IMEM_DEPTH    : 1024 words (default)
//     - DMEM_DEPTH    : 1024 words (default)
//     - IMEM_INIT_HEX : optional $readmemh path for instruction memory
//     - DMEM_INIT_HEX : optional $readmemh path for data memory
//     - REG_INIT_HEX  : optional $readmemh path for initial R0..R31 state
//
// STATUS: LOCKED TOP-LEVEL CONTRACT & STRUCTURAL SKELETON.
//         Member 1 owns final integration, illegal-inst handling, and top-level wiring.
// =============================================================================

`include "cpu_defs.vh"

module cpu_top #(
    parameter FETCH_WIDTH   = 2,
    parameter POLICY        = `POLICY_C,
    parameter NUM_INT_ALU   = 2,
    parameter FP_LATENCY    = 3,
    parameter IQ_SIZE       = 16,
    parameter ROB_SIZE      = 32,
    parameter NUM_PREGS     = `MAX_PREGS,
    parameter BP_MODE       = `BP_STATIC_BTFN,
    parameter IMEM_DEPTH    = 1024,
    parameter DMEM_DEPTH    = 1024,
    parameter IMEM_INIT_HEX = "",
    parameter DMEM_INIT_HEX = "",
    parameter REG_INIT_HEX  = ""
) (
    input  wire        clk,
    input  wire        rst,

    // Completion status
    output wire        halted_o,

    // Performance counter outputs (8 mandatory counters)
    output wire [31:0] total_cycles_o,
    output wire [31:0] committed_insts_o,
    output wire [31:0] stall_data_cycles_o,
    output wire [31:0] stall_struct_cycles_o,
    output wire [31:0] stall_branch_cycles_o,
    output wire [31:0] fu_int_active_cycles_o,
    output wire [31:0] fu_fp_active_cycles_o,
    output wire [31:0] fu_lsu_active_cycles_o,

    // Verification / Debug read ports (policy-agnostic for tb_cpu_top.v)
    input  wire [4:0]  dbg_reg_addr_i,
    output wire [31:0] dbg_reg_data_o,
    input  wire [31:0] dbg_dmem_addr_i,
    output wire [31:0] dbg_dmem_data_o
);

    // -------------------------------------------------------------------------
    // Internal Interconnect Wires (LOCKED structural skeleton)
    // -------------------------------------------------------------------------
    // IMEM <-> Fetch
    wire [31:0] imem_addr0, imem_addr1;
    wire [31:0] imem_rdata0, imem_rdata1;

    // Fetch <-> Branch Predictor
    wire        bp_valid0, bp_valid1;
    wire [31:0] bp_pc0, bp_pc1;
    wire [31:0] bp_inst0, bp_inst1;
    wire        bp_pred_taken0, bp_pred_taken1;
    wire [31:0] bp_pred_target0, bp_pred_target1;
    wire        bp_is_ctrl0, bp_is_ctrl1;

    // Fetch -> Decoders
    wire        f0_valid, f1_valid;
    wire [31:0] f0_pc, f1_pc;
    wire [31:0] f0_inst, f1_inst;
    wire        f0_pred_taken, f1_pred_taken;
    wire [31:0] f0_pred_target, f1_pred_target;

    // Decoders -> Core
    wire [`UOP_W-1:0] uop0, uop1;
    wire              illegal0, illegal1;

    // Core -> Fetch / BP control
    wire        fetch_stall;
    wire        fetch_flush;
    wire        redirect_valid;
    wire [31:0] redirect_pc;
    wire        halt_fetch;
    wire        bp_upd_valid;
    wire [31:0] bp_upd_pc;
    wire        bp_upd_taken;
    wire [31:0] bp_upd_target;

    // Core <-> DMEM
    wire        dmem_re;
    wire [31:0] dmem_raddr;
    wire [31:0] dmem_rdata;
    wire        dmem_we;
    wire [31:0] dmem_waddr;
    wire [31:0] dmem_wdata;

    // Core -> Perf Counters
    wire [1:0]  perf_commit_cnt;
    wire        perf_stall_data;
    wire        perf_stall_struct;
    wire        perf_stall_branch;
    wire        perf_fu_int_active;
    wire        perf_fu_fp_active;
    wire        perf_fu_lsu_active;

    // -------------------------------------------------------------------------
    // Instruction & Data Memories (Member 2)
    // -------------------------------------------------------------------------
    imem #(
        .DEPTH    (IMEM_DEPTH),
        .INIT_HEX (IMEM_INIT_HEX)
    ) u_imem (
        .addr0_i  (imem_addr0),
        .addr1_i  (imem_addr1),
        .rdata0_o (imem_rdata0),
        .rdata1_o (imem_rdata1)
    );

    dmem #(
        .DEPTH    (DMEM_DEPTH),
        .INIT_HEX (DMEM_INIT_HEX)
    ) u_dmem (
        .clk         (clk),
        .rst         (rst),
        .re_i        (dmem_re),
        .raddr_i     (dmem_raddr),
        .rdata_o     (dmem_rdata),
        .we_i        (dmem_we),
        .waddr_i     (dmem_waddr),
        .wdata_i     (dmem_wdata),
        .dbg_addr_i  (dbg_dmem_addr_i),
        .dbg_rdata_o (dbg_dmem_data_o)
    );

    // -------------------------------------------------------------------------
    // Frontend: Branch Predictor, Fetch Unit, and 2-Way Decoders (Member 1)
    // -------------------------------------------------------------------------
    branch_pred #(
        .BP_MODE (BP_MODE)
    ) u_branch_pred (
        .clk           (clk),
        .rst           (rst),
        .valid0_i      (bp_valid0),
        .pc0_i         (bp_pc0),
        .inst0_i       (bp_inst0),
        .pred_taken0_o (bp_pred_taken0),
        .pred_target0_o(bp_pred_target0),
        .is_ctrl0_o    (bp_is_ctrl0),
        .valid1_i      (bp_valid1),
        .pc1_i         (bp_pc1),
        .inst1_i       (bp_inst1),
        .pred_taken1_o (bp_pred_taken1),
        .pred_target1_o(bp_pred_target1),
        .is_ctrl1_o    (bp_is_ctrl1),
        .upd_valid_i   (bp_upd_valid),
        .upd_pc_i      (bp_upd_pc),
        .upd_taken_i   (bp_upd_taken),
        .upd_target_i  (bp_upd_target)
    );

    fetch_unit #(
        .FETCH_WIDTH (FETCH_WIDTH)
    ) u_fetch_unit (
        .clk               (clk),
        .rst               (rst),
        .stall_i           (fetch_stall),
        .flush_i           (fetch_flush),
        .redirect_valid_i  (redirect_valid),
        .redirect_pc_i     (redirect_pc),
        .halt_fetch_i      (halt_fetch),
        .imem_addr0_o      (imem_addr0),
        .imem_addr1_o      (imem_addr1),
        .imem_rdata0_i     (imem_rdata0),
        .imem_rdata1_i     (imem_rdata1),
        .bp_valid0_o       (bp_valid0),
        .bp_pc0_o          (bp_pc0),
        .bp_inst0_o        (bp_inst0),
        .bp_pred_taken0_i  (bp_pred_taken0),
        .bp_pred_target0_i (bp_pred_target0),
        .bp_valid1_o       (bp_valid1),
        .bp_pc1_o          (bp_pc1),
        .bp_inst1_o        (bp_inst1),
        .bp_pred_taken1_i  (bp_pred_taken1),
        .bp_pred_target1_i (bp_pred_target1),
        .f0_valid_o        (f0_valid),
        .f0_pc_o           (f0_pc),
        .f0_inst_o         (f0_inst),
        .f0_pred_taken_o   (f0_pred_taken),
        .f0_pred_target_o  (f0_pred_target),
        .f1_valid_o        (f1_valid),
        .f1_pc_o           (f1_pc),
        .f1_inst_o         (f1_inst),
        .f1_pred_taken_o   (f1_pred_taken),
        .f1_pred_target_o  (f1_pred_target)
    );

    decoder u_decoder0 (
        .valid_i        (f0_valid),
        .pc_i           (f0_pc),
        .inst_i         (f0_inst),
        .pred_taken_i   (f0_pred_taken),
        .pred_target_i  (f0_pred_target),
        .uop_o          (uop0),
        .illegal_inst_o (illegal0)
    );

    decoder u_decoder1 (
        .valid_i        (f1_valid),
        .pc_i           (f1_pc),
        .inst_i         (f1_inst),
        .pred_taken_i   (f1_pred_taken),
        .pred_target_i  (f1_pred_target),
        .uop_o          (uop1),
        .illegal_inst_o (illegal1)
    );

    // -------------------------------------------------------------------------
    // Backend Core Selection: Policy A/B (Member 4) vs Policy C (Members 5 & 6)
    // -------------------------------------------------------------------------
    generate
        if (POLICY == `POLICY_C) begin : gen_ooo_core
            ooo_core #(
                .FETCH_WIDTH  (FETCH_WIDTH),
                .NUM_INT_ALU  (NUM_INT_ALU),
                .FP_LATENCY   (FP_LATENCY),
                .IQ_SIZE      (IQ_SIZE),
                .ROB_SIZE     (ROB_SIZE),
                .NUM_PREGS    (NUM_PREGS),
                .REG_INIT_HEX (REG_INIT_HEX)
            ) u_ooo_core (
                .clk                  (clk),
                .rst                  (rst),
                .uop0_i               (uop0),
                .uop1_i               (uop1),
                .fetch_stall_o        (fetch_stall),
                .fetch_flush_o        (fetch_flush),
                .redirect_valid_o     (redirect_valid),
                .redirect_pc_o        (redirect_pc),
                .halt_fetch_o         (halt_fetch),
                .bp_upd_valid_o       (bp_upd_valid),
                .bp_upd_pc_o          (bp_upd_pc),
                .bp_upd_taken_o       (bp_upd_taken),
                .bp_upd_target_o      (bp_upd_target),
                .dmem_re_o            (dmem_re),
                .dmem_raddr_o         (dmem_raddr),
                .dmem_rdata_i         (dmem_rdata),
                .dmem_we_o            (dmem_we),
                .dmem_waddr_o         (dmem_waddr),
                .dmem_wdata_o         (dmem_wdata),
                .halted_o             (halted_o),
                .perf_commit_cnt_o    (perf_commit_cnt),
                .perf_stall_data_o    (perf_stall_data),
                .perf_stall_struct_o  (perf_stall_struct),
                .perf_stall_branch_o  (perf_stall_branch),
                .perf_fu_int_active_o (perf_fu_int_active),
                .perf_fu_fp_active_o  (perf_fu_fp_active),
                .perf_fu_lsu_active_o (perf_fu_lsu_active),
                .dbg_reg_addr_i       (dbg_reg_addr_i),
                .dbg_reg_data_o       (dbg_reg_data_o)
            );
        end else begin : gen_inorder_core
            inorder_core #(
                .FETCH_WIDTH  (FETCH_WIDTH),
                .POLICY       (POLICY),
                .NUM_INT_ALU  (NUM_INT_ALU),
                .FP_LATENCY   (FP_LATENCY),
                .REG_INIT_HEX (REG_INIT_HEX)
            ) u_inorder_core (
                .clk                  (clk),
                .rst                  (rst),
                .uop0_i               (uop0),
                .uop1_i               (uop1),
                .fetch_stall_o        (fetch_stall),
                .fetch_flush_o        (fetch_flush),
                .redirect_valid_o     (redirect_valid),
                .redirect_pc_o        (redirect_pc),
                .halt_fetch_o         (halt_fetch),
                .bp_upd_valid_o       (bp_upd_valid),
                .bp_upd_pc_o          (bp_upd_pc),
                .bp_upd_taken_o       (bp_upd_taken),
                .bp_upd_target_o      (bp_upd_target),
                .dmem_re_o            (dmem_re),
                .dmem_raddr_o         (dmem_raddr),
                .dmem_rdata_i         (dmem_rdata),
                .dmem_we_o            (dmem_we),
                .dmem_waddr_o         (dmem_waddr),
                .dmem_wdata_o         (dmem_wdata),
                .halted_o             (halted_o),
                .perf_commit_cnt_o    (perf_commit_cnt),
                .perf_stall_data_o    (perf_stall_data),
                .perf_stall_struct_o  (perf_stall_struct),
                .perf_stall_branch_o  (perf_stall_branch),
                .perf_fu_int_active_o (perf_fu_int_active),
                .perf_fu_fp_active_o  (perf_fu_fp_active),
                .perf_fu_lsu_active_o (perf_fu_lsu_active),
                .dbg_reg_addr_i       (dbg_reg_addr_i),
                .dbg_reg_data_o       (dbg_reg_data_o)
            );
        end
    endgenerate

    // -------------------------------------------------------------------------
    // Performance Counters (Member 1)
    // -------------------------------------------------------------------------
    perf_counters u_perf_counters (
        .clk                    (clk),
        .rst                    (rst),
        .halted_i               (halted_o),
        .commit_cnt_i           (perf_commit_cnt),
        .stall_data_i           (perf_stall_data),
        .stall_struct_i         (perf_stall_struct),
        .stall_branch_i         (perf_stall_branch),
        .fu_int_active_i        (perf_fu_int_active),
        .fu_fp_active_i         (perf_fu_fp_active),
        .fu_lsu_active_i        (perf_fu_lsu_active),
        .total_cycles_o         (total_cycles_o),
        .committed_insts_o      (committed_insts_o),
        .stall_data_cycles_o    (stall_data_cycles_o),
        .stall_struct_cycles_o  (stall_struct_cycles_o),
        .stall_branch_cycles_o  (stall_branch_cycles_o),
        .fu_int_active_cycles_o (fu_int_active_cycles_o),
        .fu_fp_active_cycles_o  (fu_fp_active_cycles_o),
        .fu_lsu_active_cycles_o (fu_lsu_active_cycles_o)
    );

    // -------------------------------------------------------------------------
    // Simulation-Only Illegal Instruction Monitor
    // -------------------------------------------------------------------------
    // synthesis translate_off
    always @(posedge clk) begin
        if (!rst && !halted_o) begin
            if (illegal0) begin
                $display("[WARN][cpu_top] Illegal instruction in slot 0 at PC=0x%08h inst=0x%08h",
                         f0_pc, f0_inst);
            end
            if (illegal1) begin
                $display("[WARN][cpu_top] Illegal instruction in slot 1 at PC=0x%08h inst=0x%08h",
                         f1_pc, f1_inst);
            end
        end
    end
    // synthesis translate_on

endmodule
