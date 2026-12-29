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
// STATUS: IMPLEMENTED — LOCKED PORT LIST PRESERVED.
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

    localparam FP_MULTICYCLE = (FP_LATENCY > 1);
    localparam POLICY_B_MC   = (POLICY == `POLICY_B) && (FP_LATENCY > 1);

    // -------------------------------------------------------------------------
    // Core Control & Pipeline State Registers
    // -------------------------------------------------------------------------
    reg               halted_q;
    reg               halt_seen_q;

    // 1-slot skid buffer so Lane 1 is never dropped when Lane 0 issues alone
    reg               skid_valid_q;
    reg [`UOP_W-1:0]  skid_uop_q;

    // EX Stage Pipeline Registers (Lane 0 older, Lane 1 younger)
    reg               ex0_valid_q;
    reg [31:0]        ex0_pc_q;
    reg [`FU_W-1:0]   ex0_fu_q;
    reg [`ALU_OP_W-1:0] ex0_alu_op_q;
    reg [4:0]         ex0_rd_q;
    reg               ex0_rd_valid_q;
    reg               ex0_use_imm_q;
    reg [31:0]        ex0_op_a_q;
    reg [31:0]        ex0_op_b_q;
    reg [31:0]        ex0_imm_q;
    reg               ex0_is_load_q;
    reg               ex0_is_store_q;
    reg               ex0_is_branch_q;
    reg               ex0_is_jump_q;
    reg               ex0_is_fp_q;
    reg               ex0_pred_taken_q;
    reg [31:0]        ex0_pred_target_q;

    reg               ex1_valid_q;
    reg [31:0]        ex1_pc_q;
    reg [`FU_W-1:0]   ex1_fu_q;
    reg [`ALU_OP_W-1:0] ex1_alu_op_q;
    reg [4:0]         ex1_rd_q;
    reg               ex1_rd_valid_q;
    reg               ex1_use_imm_q;
    reg [31:0]        ex1_op_a_q;
    reg [31:0]        ex1_op_b_q;
    reg [31:0]        ex1_imm_q;
    reg               ex1_is_load_q;
    reg               ex1_is_store_q;
    reg               ex1_is_branch_q;
    reg               ex1_is_jump_q;
    reg               ex1_is_fp_q;
    reg               ex1_pred_taken_q;
    reg [31:0]        ex1_pred_target_q;

    // Dedicated FP Launch Stage (Policy B with FP_LATENCY > 1)
    reg               ex_fp_valid_q;
    reg [`ALU_OP_W-1:0] ex_fp_op_q;
    reg [4:0]         ex_fp_rd_q;
    reg               ex_fp_rd_valid_q;
    reg [31:0]        ex_fp_op_a_q;
    reg [31:0]        ex_fp_op_b_q;

    // Policy A multi-cycle FP launch flag + Policy B in-flight counter
    reg               ex_fp_launched_q;
    reg [3:0]         fp_pipe_cnt_q;

    // MEM Stage Pipeline Registers
    reg               mem0_valid_q;
    reg [4:0]         mem0_rd_q;
    reg               mem0_rd_valid_q;
    reg               mem0_is_load_q;
    reg               mem0_is_store_q;
    reg [31:0]        mem0_result_q;
    reg [31:0]        mem0_store_data_q;

    reg               mem1_valid_q;
    reg [4:0]         mem1_rd_q;
    reg               mem1_rd_valid_q;
    reg               mem1_is_load_q;
    reg               mem1_is_store_q;
    reg [31:0]        mem1_result_q;
    reg [31:0]        mem1_store_data_q;

    // WB Stage Pipeline Registers
    reg               wb0_valid_q;
    reg [4:0]         wb0_rd_q;
    reg               wb0_rd_valid_q;
    reg [31:0]        wb0_result_q;

    reg               wb1_valid_q;
    reg [4:0]         wb1_rd_q;
    reg               wb1_rd_valid_q;
    reg [31:0]        wb1_result_q;

    // -------------------------------------------------------------------------
    // Forward Declarations for Inter-Stage Wires
    // -------------------------------------------------------------------------
    wire        branch_mispred;
    wire        policy_a_fp_hold;
    wire        wb_conflict_stall;
    wire        core_hold_id;

    // -------------------------------------------------------------------------
    // ID Candidate Selection (1-slot skid buffer preserves exact program order)
    // -------------------------------------------------------------------------
    wire [`UOP_W-1:0] raw_cand0 = (halt_seen_q || halted_q) ? {`UOP_W{1'b0}} :
                                  skid_valid_q ? skid_uop_q : uop0_i;

    wire [`UOP_W-1:0] raw_cand1 = (halt_seen_q || halted_q) ? {`UOP_W{1'b0}} :
                                  (FETCH_WIDTH != 2) ? {`UOP_W{1'b0}} :
                                  skid_valid_q ? uop0_i : uop1_i;

    wire cand0_raw_valid = raw_cand0[`UOP_VALID_BIT];
    wire cand0_is_halt   = cand0_raw_valid && raw_cand0[`UOP_IS_HALT_BIT];

    // Mask candidate 1 if candidate 0 is HALT (never issue past HALT)
    wire [`UOP_W-1:0] cand0 = raw_cand0;
    wire [`UOP_W-1:0] cand1 = cand0_is_halt ? {`UOP_W{1'b0}} : raw_cand1;

    wire              cand0_valid    = cand0[`UOP_VALID_BIT];
    wire [`FU_W-1:0]  cand0_fu       = cand0[`UOP_FU_RNG];
    wire [`ALU_OP_W-1:0] cand0_aluop = cand0[`UOP_ALU_OP_RNG];
    wire [4:0]        cand0_rd       = cand0[`UOP_RD_RNG];
    wire [4:0]        cand0_rs1      = cand0[`UOP_RS1_RNG];
    wire [4:0]        cand0_rs2      = cand0[`UOP_RS2_RNG];
    wire              cand0_rd_v     = cand0[`UOP_RD_VALID_BIT];
    wire              cand0_rs1_v    = cand0[`UOP_RS1_VALID_BIT];
    wire              cand0_rs2_v    = cand0[`UOP_RS2_VALID_BIT];
    wire              cand0_use_imm  = cand0[`UOP_USE_IMM_BIT];
    wire [31:0]       cand0_imm      = cand0[`UOP_IMM_RNG];
    wire              cand0_is_ld    = cand0[`UOP_IS_LOAD_BIT];
    wire              cand0_is_st    = cand0[`UOP_IS_STORE_BIT];
    wire              cand0_is_br    = cand0[`UOP_IS_BRANCH_BIT];
    wire              cand0_is_jmp   = cand0[`UOP_IS_JUMP_BIT];
    wire              cand0_is_fp    = cand0[`UOP_IS_FP_BIT];
    wire              cand0_pred_t   = cand0[`UOP_PRED_TAKEN_BIT];
    wire [31:0]       cand0_pred_tgt = cand0[`UOP_PRED_TARGET_RNG];
    wire [31:0]       cand0_pc       = cand0[`UOP_PC_RNG];

    wire              cand1_valid    = cand1[`UOP_VALID_BIT];
    wire [`FU_W-1:0]  cand1_fu       = cand1[`UOP_FU_RNG];
    wire [`ALU_OP_W-1:0] cand1_aluop = cand1[`UOP_ALU_OP_RNG];
    wire [4:0]        cand1_rd       = cand1[`UOP_RD_RNG];
    wire [4:0]        cand1_rs1      = cand1[`UOP_RS1_RNG];
    wire [4:0]        cand1_rs2      = cand1[`UOP_RS2_RNG];
    wire              cand1_rd_v     = cand1[`UOP_RD_VALID_BIT];
    wire              cand1_rs1_v    = cand1[`UOP_RS1_VALID_BIT];
    wire              cand1_rs2_v    = cand1[`UOP_RS2_VALID_BIT];
    wire              cand1_use_imm  = cand1[`UOP_USE_IMM_BIT];
    wire [31:0]       cand1_imm      = cand1[`UOP_IMM_RNG];
    wire              cand1_is_ld    = cand1[`UOP_IS_LOAD_BIT];
    wire              cand1_is_st    = cand1[`UOP_IS_STORE_BIT];
    wire              cand1_is_br    = cand1[`UOP_IS_BRANCH_BIT];
    wire              cand1_is_jmp   = cand1[`UOP_IS_JUMP_BIT];
    wire              cand1_is_fp    = cand1[`UOP_IS_FP_BIT];
    wire              cand1_pred_t   = cand1[`UOP_PRED_TAKEN_BIT];
    wire [31:0]       cand1_pred_tgt = cand1[`UOP_PRED_TARGET_RNG];
    wire [31:0]       cand1_pc       = cand1[`UOP_PC_RNG];

    // -------------------------------------------------------------------------
    // Architectural Register File (32 unified writable regs, R0 writable!)
    // -------------------------------------------------------------------------
    wire [31:0] rf_rdata0, rf_rdata1, rf_rdata2, rf_rdata3;

    regfile_arch #(
        .REG_INIT_HEX (REG_INIT_HEX)
    ) u_regfile (
        .clk         (clk),
        .rst         (rst),
        .raddr0_i    (cand0_rs1),
        .rdata0_o    (rf_rdata0),
        .raddr1_i    (cand0_rs2),
        .rdata1_o    (rf_rdata1),
        .raddr2_i    (cand1_rs1),
        .rdata2_o    (rf_rdata2),
        .raddr3_i    (cand1_rs2),
        .rdata3_o    (rf_rdata3),
        .we0_i       (wb0_valid_q && wb0_rd_valid_q),
        .waddr0_i    (wb0_rd_q),
        .wdata0_i    (wb0_result_q),
        .we1_i       (wb1_valid_q && wb1_rd_valid_q),
        .waddr1_i    (wb1_rd_q),
        .wdata1_i    (wb1_result_q),
        .dbg_raddr_i (dbg_reg_addr_i),
        .dbg_rdata_o (dbg_reg_data_o)
    );

    // -------------------------------------------------------------------------
    // EX Stage Functional Units: NUM_INT_ALU x int_alu
    // -------------------------------------------------------------------------
    wire [NUM_INT_ALU*32-1:0] alu_result_flat;
    wire [NUM_INT_ALU-1:0]    alu_br_taken_vec;

    genvar g;
    generate
        for (g = 0; g < NUM_INT_ALU; g = g + 1) begin : gen_int_alu
            wire                 g_is_br;
            wire [`ALU_OP_W-1:0] g_op;
            wire [31:0]          g_a;
            wire [31:0]          g_b;

            if (g == 0) begin : gen_alu0
                if (NUM_INT_ALU == 1) begin : gen_alu0_shared
                    wire ex0_needs_int = ex0_valid_q &&
                                         ((ex0_fu_q == `FU_INT) || (ex0_fu_q == `FU_BR));
                    assign g_is_br = ex0_needs_int ? (ex0_is_branch_q || ex0_is_jump_q)
                                                   : (ex1_is_branch_q || ex1_is_jump_q);
                    assign g_op    = ex0_needs_int ? ex0_alu_op_q : ex1_alu_op_q;
                    assign g_a     = ex0_needs_int ? ex0_op_a_q   : ex1_op_a_q;
                    assign g_b     = ex0_needs_int ? (ex0_use_imm_q ? ex0_imm_q : ex0_op_b_q)
                                                   : (ex1_use_imm_q ? ex1_imm_q : ex1_op_b_q);
                end else begin : gen_alu0_ded
                    assign g_is_br = ex0_is_branch_q || ex0_is_jump_q;
                    assign g_op    = ex0_alu_op_q;
                    assign g_a     = ex0_op_a_q;
                    assign g_b     = ex0_use_imm_q ? ex0_imm_q : ex0_op_b_q;
                end
            end else if (g == 1) begin : gen_alu1
                assign g_is_br = ex1_is_branch_q || ex1_is_jump_q;
                assign g_op    = ex1_alu_op_q;
                assign g_a     = ex1_op_a_q;
                assign g_b     = ex1_use_imm_q ? ex1_imm_q : ex1_op_b_q;
            end else begin : gen_alu_extra
                assign g_is_br = 1'b0;
                assign g_op    = {`ALU_OP_W{1'b0}};
                assign g_a     = 32'h0000_0000;
                assign g_b     = 32'h0000_0000;
            end

            int_alu u_int_alu (
                .is_branch_i    (g_is_br),
                .alu_op_i       (g_op),
                .op_a_i         (g_a),
                .op_b_i         (g_b),
                .result_o       (alu_result_flat[g*32 +: 32]),
                .branch_taken_o (alu_br_taken_vec[g])
            );
        end
    endgenerate

    wire [31:0] alu0_result = alu_result_flat[31:0];
    wire        alu0_taken  = alu_br_taken_vec[0];

    wire [31:0] alu1_result;
    wire        alu1_taken;
    generate
        if (NUM_INT_ALU >= 2) begin : gen_alu1_tap
            assign alu1_result = alu_result_flat[63:32];
            assign alu1_taken  = alu_br_taken_vec[1];
        end else begin : gen_alu1_fallback
            assign alu1_result = alu0_result;
            assign alu1_taken  = alu0_taken;
        end
    endgenerate

    // -------------------------------------------------------------------------
    // EX Stage FP ALU (FP_LATENCY = 1 combinational or > 1 pipelined)
    //   Tag packing: [4:0] = rd, [5] = rd_valid, [15:6] = 0
    // -------------------------------------------------------------------------
    wire ex0_in_fp = ex0_valid_q && ex0_is_fp_q;
    wire ex1_in_fp = ex1_valid_q && ex1_is_fp_q;
    wire ex_has_fp = ex0_in_fp || ex1_in_fp;

    wire                 fp_in_valid;
    wire [`ALU_OP_W-1:0] fp_in_op;
    wire [31:0]          fp_in_a;
    wire [31:0]          fp_in_b;
    wire [`TAG_W-1:0]    fp_in_tag;

    generate
        if (POLICY_B_MC) begin : gen_fp_in_polb
            assign fp_in_valid = ex_fp_valid_q;
            assign fp_in_op    = ex_fp_op_q;
            assign fp_in_a     = ex_fp_op_a_q;
            assign fp_in_b     = ex_fp_op_b_q;
            assign fp_in_tag   = {10'd0, ex_fp_rd_valid_q, ex_fp_rd_q};
        end else if (FP_MULTICYCLE) begin : gen_fp_in_pola_mc
            assign fp_in_valid = ex_has_fp && !ex_fp_launched_q;
            assign fp_in_op    = ex0_in_fp ? ex0_alu_op_q   : ex1_alu_op_q;
            assign fp_in_a     = ex0_in_fp ? ex0_op_a_q     : ex1_op_a_q;
            assign fp_in_b     = ex0_in_fp ? ex0_op_b_q     : ex1_op_b_q;
            assign fp_in_tag   = ex0_in_fp ? {10'd0, ex0_rd_valid_q, ex0_rd_q}
                                           : {10'd0, ex1_rd_valid_q, ex1_rd_q};
        end else begin : gen_fp_in_comb
            assign fp_in_valid = ex_has_fp;
            assign fp_in_op    = ex0_in_fp ? ex0_alu_op_q   : ex1_alu_op_q;
            assign fp_in_a     = ex0_in_fp ? ex0_op_a_q     : ex1_op_a_q;
            assign fp_in_b     = ex0_in_fp ? ex0_op_b_q     : ex1_op_b_q;
            assign fp_in_tag   = ex0_in_fp ? {10'd0, ex0_rd_valid_q, ex0_rd_q}
                                           : {10'd0, ex1_rd_valid_q, ex1_rd_q};
        end
    endgenerate

    wire              fp_alu_valid_o;
    wire [31:0]       fp_alu_result_o;
    wire [`TAG_W-1:0] fp_alu_tag_o;

    fp_alu #(
        .FP_LATENCY (FP_LATENCY)
    ) u_fp_alu (
        .clk      (clk),
        .rst      (rst),
        .flush_i  (1'b0),   // In-order issue: in-flight FP ops are strictly older than EX branches
        .stall_i  (1'b0),
        .valid_i  (fp_in_valid),
        .fp_op_i  (fp_in_op),
        .op_a_i   (fp_in_a),
        .op_b_i   (fp_in_b),
        .tag_i    (fp_in_tag),
        .valid_o  (fp_alu_valid_o),
        .result_o (fp_alu_result_o),
        .tag_o    (fp_alu_tag_o)
    );

    wire       fp_out_rd_valid = fp_alu_tag_o[5];
    wire [4:0] fp_out_rd       = fp_alu_tag_o[4:0];

    // Hold EX while a Policy A multi-cycle FP op waits for fp_alu completion
    assign policy_a_fp_hold = (!POLICY_B_MC) && FP_MULTICYCLE && ex_has_fp && !fp_alu_valid_o;

    // Policy B WB port contention: stall MEM/EX/ID 1 cycle if MEM has 2 valid ops
    // on the same cycle a multi-cycle FP op exits fp_alu.
    assign wb_conflict_stall = POLICY_B_MC && mem0_valid_q && mem1_valid_q && fp_alu_valid_o;

    assign core_hold_id = policy_a_fp_hold || wb_conflict_stall;

    // Scoreboard clear notification to hazard unit
    wire       fp_wb_valid_to_hu = FP_MULTICYCLE && fp_alu_valid_o && fp_out_rd_valid;
    wire [4:0] fp_wb_rd_to_hu    = fp_out_rd;

    // EX execution results (effective address for LOAD/STORE, ALU/FP otherwise)
    wire [31:0] ex0_res = (ex0_is_load_q || ex0_is_store_q) ? (ex0_op_a_q + ex0_imm_q) :
                          ex0_is_fp_q                       ? fp_alu_result_o :
                          alu0_result;

    wire [31:0] ex1_res = (ex1_is_load_q || ex1_is_store_q) ? (ex1_op_a_q + ex1_imm_q) :
                          ex1_is_fp_q                       ? fp_alu_result_o :
                          alu1_result;

    // -------------------------------------------------------------------------
    // Branch & Jump Resolution (in EX, gated by holds)
    // -------------------------------------------------------------------------
    wire ex0_is_ctrl = ex0_valid_q && (ex0_is_branch_q || ex0_is_jump_q);
    wire ex1_is_ctrl = ex1_valid_q && (ex1_is_branch_q || ex1_is_jump_q);
    wire ex_has_ctrl = ex0_is_ctrl || ex1_is_ctrl;

    wire        ex_ctrl_taken    = ex0_is_ctrl ? alu0_taken       : alu1_taken;
    wire [31:0] ex_ctrl_pc       = ex0_is_ctrl ? ex0_pc_q         : ex1_pc_q;
    wire [31:0] ex_ctrl_imm      = ex0_is_ctrl ? ex0_imm_q        : ex1_imm_q;
    wire        ex_ctrl_pred_t   = ex0_is_ctrl ? ex0_pred_taken_q : ex1_pred_taken_q;
    wire [31:0] ex_ctrl_pred_tgt = ex0_is_ctrl ? ex0_pred_target_q : ex1_pred_target_q;

    wire [31:0] ex_ctrl_actual_tgt = ex_ctrl_taken ? ex_ctrl_imm : (ex_ctrl_pc + 32'd4);
    wire        ex_ctrl_eval_en    = ex_has_ctrl && !policy_a_fp_hold && !wb_conflict_stall;

    assign branch_mispred = ex_ctrl_eval_en &&
                            ((ex_ctrl_taken != ex_ctrl_pred_t) ||
                             (ex_ctrl_taken && (ex_ctrl_actual_tgt != ex_ctrl_pred_tgt)));

    assign redirect_valid_o = branch_mispred;
    assign redirect_pc_o    = ex_ctrl_actual_tgt;
    assign fetch_flush_o    = branch_mispred;

    assign bp_upd_valid_o   = ex_ctrl_eval_en;
    assign bp_upd_pc_o      = ex_ctrl_pc;
    assign bp_upd_taken_o   = ex_ctrl_taken;
    assign bp_upd_target_o  = ex_ctrl_actual_tgt;

    // -------------------------------------------------------------------------
    // MEM Stage Load/Store Unit (at most 1 LSU op in MEM per cycle)
    // -------------------------------------------------------------------------
    wire mem0_is_lsu  = mem0_valid_q && (mem0_is_load_q || mem0_is_store_q);
    wire mem1_is_lsu  = mem1_valid_q && (mem1_is_load_q || mem1_is_store_q);
    wire mem_has_lsu  = mem0_is_lsu || mem1_is_lsu;

    wire        mem_lsu_is_store = mem1_is_lsu ? mem1_is_store_q   : mem0_is_store_q;
    wire [31:0] mem_lsu_addr     = mem1_is_lsu ? mem1_result_q     : mem0_result_q;
    wire [31:0] mem_lsu_st_data  = mem1_is_lsu ? mem1_store_data_q : mem0_store_data_q;

    wire [31:0]       lsu_eff_addr_unused;
    wire              lsu_resp_valid_unused;
    wire [31:0]       lsu_load_data;
    wire [`TAG_W-1:0] lsu_tag_unused;

    lsu u_lsu (
        .clk          (clk),
        .rst          (rst),
        .valid_i      (mem_has_lsu && !wb_conflict_stall),
        .is_store_i   (mem_lsu_is_store),
        .base_val_i   (mem_lsu_addr),
        .offset_i     (32'd0),
        .store_data_i (mem_lsu_st_data),
        .tag_i        ({`TAG_W{1'b0}}),
        .eff_addr_o   (lsu_eff_addr_unused),
        .dmem_re_o    (dmem_re_o),
        .dmem_raddr_o (dmem_raddr_o),
        .dmem_rdata_i (dmem_rdata_i),
        .dmem_we_o    (dmem_we_o),
        .dmem_waddr_o (dmem_waddr_o),
        .dmem_wdata_o (dmem_wdata_o),
        .resp_valid_o (lsu_resp_valid_unused),
        .load_data_o  (lsu_load_data),
        .tag_o        (lsu_tag_unused)
    );

    wire [31:0] mem0_fwd_val = mem0_is_load_q ? lsu_load_data : mem0_result_q;
    wire [31:0] mem1_fwd_val = mem1_is_load_q ? lsu_load_data : mem1_result_q;

    // -------------------------------------------------------------------------
    // Hazard Unit & Scoreboard Instance
    //   Mask candidates to 0 during core_hold_id or when cand0 is HALT so the
    //   hazard unit never double-issues or double-counts FP scoreboard entries.
    // -------------------------------------------------------------------------
    wire cand0_halt_wait = cand0_is_halt && ex_has_ctrl;
    wire cand0_halt_take = cand0_is_halt && !ex_has_ctrl && !branch_mispred && !core_hold_id;

    wire [`UOP_W-1:0] hu_uop0 = (core_hold_id || cand0_is_halt) ? {`UOP_W{1'b0}} : cand0;
    wire [`UOP_W-1:0] hu_uop1 = (core_hold_id || cand0_is_halt) ? {`UOP_W{1'b0}} : cand1;

    wire       hu_issue0_ok;
    wire       hu_issue1_ok;
    wire       hu_stall_fetch_unused;
    wire       hu_stall_data;
    wire       hu_stall_struct;
    wire [2:0] hu_fwd_l0_rs1_unused, hu_fwd_l0_rs2_unused;
    wire [2:0] hu_fwd_l1_rs1_unused, hu_fwd_l1_rs2_unused;

    // Expose youngest MEM writer to hazard unit for standard port contract
    wire       hu_mem_valid    = mem1_valid_q ? 1'b1            : mem0_valid_q;
    wire       hu_mem_rd_valid = mem1_valid_q ? mem1_rd_valid_q : mem0_rd_valid_q;
    wire [4:0] hu_mem_rd       = mem1_valid_q ? mem1_rd_q       : mem0_rd_q;

    inorder_hazard_unit #(
        .FETCH_WIDTH (FETCH_WIDTH),
        .POLICY      (POLICY),
        .NUM_INT_ALU (NUM_INT_ALU),
        .FP_LATENCY  (FP_LATENCY)
    ) u_hazard (
        .clk            (clk),
        .rst            (rst),
        .flush_i        (branch_mispred),
        .id_uop0_i      (hu_uop0),
        .id_uop1_i      (hu_uop1),
        .ex0_valid_i    (ex0_valid_q),
        .ex0_rd_valid_i (ex0_rd_valid_q),
        .ex0_rd_i       (ex0_rd_q),
        .ex0_is_load_i  (ex0_is_load_q),
        .ex1_valid_i    (ex1_valid_q),
        .ex1_rd_valid_i (ex1_rd_valid_q),
        .ex1_rd_i       (ex1_rd_q),
        .ex1_is_load_i  (ex1_is_load_q),
        .mem_valid_i    (hu_mem_valid),
        .mem_rd_valid_i (hu_mem_rd_valid),
        .mem_rd_i       (hu_mem_rd),
        .wb0_valid_i    (wb0_valid_q && wb0_rd_valid_q),
        .wb0_rd_i       (wb0_rd_q),
        .wb1_valid_i    (wb1_valid_q && wb1_rd_valid_q),
        .wb1_rd_i       (wb1_rd_q),
        .fp_wb_valid_i  (fp_wb_valid_to_hu),
        .fp_wb_rd_i     (fp_wb_rd_to_hu),
        .issue0_ok_o    (hu_issue0_ok),
        .issue1_ok_o    (hu_issue1_ok),
        .stall_fetch_o  (hu_stall_fetch_unused),
        .stall_data_o   (hu_stall_data),
        .stall_struct_o (hu_stall_struct),
        .fwd_l0_rs1_o   (hu_fwd_l0_rs1_unused),
        .fwd_l0_rs2_o   (hu_fwd_l0_rs2_unused),
        .fwd_l1_rs1_o   (hu_fwd_l1_rs1_unused),
        .fwd_l1_rs2_o   (hu_fwd_l1_rs2_unused)
    );

    wire eff_issue0 = hu_issue0_ok && !core_hold_id && !branch_mispred && !cand0_is_halt;
    wire eff_issue1 = hu_issue1_ok && !core_hold_id && !branch_mispred && !cand0_is_halt;

    // -------------------------------------------------------------------------
    // Full 7-Way Forwarding Network (EX1 > EX0 > MEM1 > MEM0 > WB1 > WB0 > RF)
    //   Handles both dual-issue MEM slots cleanly; NEVER gates on reg != 0.
    // -------------------------------------------------------------------------
    wire ex0_fwd_ok = ex0_valid_q && ex0_rd_valid_q && !ex0_is_load_q &&
                      (!ex0_is_fp_q || !FP_MULTICYCLE || fp_alu_valid_o);
    wire ex1_fwd_ok = ex1_valid_q && ex1_rd_valid_q && !ex1_is_load_q &&
                      (!ex1_is_fp_q || !FP_MULTICYCLE || fp_alu_valid_o);
    wire m0_fwd_ok  = mem0_valid_q && mem0_rd_valid_q;
    wire m1_fwd_ok  = mem1_valid_q && mem1_rd_valid_q;
    wire w0_fwd_ok  = wb0_valid_q  && wb0_rd_valid_q;
    wire w1_fwd_ok  = wb1_valid_q  && wb1_rd_valid_q;

    function [31:0] fwd_val;
        input        rs_v;
        input [4:0]  rs;
        input [31:0] rf_v;
        input        e1_ok;
        input [4:0]  e1_rd;
        input [31:0] e1_v;
        input        e0_ok;
        input [4:0]  e0_rd;
        input [31:0] e0_v;
        input        m1_ok;
        input [4:0]  m1_rd;
        input [31:0] m1_v;
        input        m0_ok;
        input [4:0]  m0_rd;
        input [31:0] m0_v;
        input        w1_ok;
        input [4:0]  w1_rd;
        input [31:0] w1_v;
        input        w0_ok;
        input [4:0]  w0_rd;
        input [31:0] w0_v;
        begin
            if (!rs_v)
                fwd_val = rf_v;
            else if (e1_ok && (e1_rd == rs))
                fwd_val = e1_v;
            else if (e0_ok && (e0_rd == rs))
                fwd_val = e0_v;
            else if (m1_ok && (m1_rd == rs))
                fwd_val = m1_v;
            else if (m0_ok && (m0_rd == rs))
                fwd_val = m0_v;
            else if (w1_ok && (w1_rd == rs))
                fwd_val = w1_v;
            else if (w0_ok && (w0_rd == rs))
                fwd_val = w0_v;
            else
                fwd_val = rf_v;
        end
    endfunction

    wire [31:0] l0_op_a = fwd_val(
        cand0_rs1_v, cand0_rs1, rf_rdata0,
        ex1_fwd_ok, ex1_rd_q, ex1_res,
        ex0_fwd_ok, ex0_rd_q, ex0_res,
        m1_fwd_ok, mem1_rd_q, mem1_fwd_val,
        m0_fwd_ok, mem0_rd_q, mem0_fwd_val,
        w1_fwd_ok, wb1_rd_q, wb1_result_q,
        w0_fwd_ok, wb0_rd_q, wb0_result_q
    );

    wire [31:0] l0_op_b = fwd_val(
        cand0_rs2_v, cand0_rs2, rf_rdata1,
        ex1_fwd_ok, ex1_rd_q, ex1_res,
        ex0_fwd_ok, ex0_rd_q, ex0_res,
        m1_fwd_ok, mem1_rd_q, mem1_fwd_val,
        m0_fwd_ok, mem0_rd_q, mem0_fwd_val,
        w1_fwd_ok, wb1_rd_q, wb1_result_q,
        w0_fwd_ok, wb0_rd_q, wb0_result_q
    );

    wire [31:0] l1_op_a = fwd_val(
        cand1_rs1_v, cand1_rs1, rf_rdata2,
        ex1_fwd_ok, ex1_rd_q, ex1_res,
        ex0_fwd_ok, ex0_rd_q, ex0_res,
        m1_fwd_ok, mem1_rd_q, mem1_fwd_val,
        m0_fwd_ok, mem0_rd_q, mem0_fwd_val,
        w1_fwd_ok, wb1_rd_q, wb1_result_q,
        w0_fwd_ok, wb0_rd_q, wb0_result_q
    );

    wire [31:0] l1_op_b = fwd_val(
        cand1_rs2_v, cand1_rs2, rf_rdata3,
        ex1_fwd_ok, ex1_rd_q, ex1_res,
        ex0_fwd_ok, ex0_rd_q, ex0_res,
        m1_fwd_ok, mem1_rd_q, mem1_fwd_val,
        m0_fwd_ok, mem0_rd_q, mem0_fwd_val,
        w1_fwd_ok, wb1_rd_q, wb1_result_q,
        w0_fwd_ok, wb0_rd_q, wb0_result_q
    );

    // -------------------------------------------------------------------------
    // Fetch Flow-Control (stall & halt_fetch)
    // -------------------------------------------------------------------------
    reg fetch_stall_r;
    always @* begin
        fetch_stall_r = 1'b0;
        if (!branch_mispred && !halt_seen_q && !halted_q) begin
            if (core_hold_id) begin
                fetch_stall_r = 1'b1;
            end else if (cand0_is_halt) begin
                fetch_stall_r = cand0_halt_wait;
            end else if (!skid_valid_q) begin
                if (cand0_valid && !eff_issue0)
                    fetch_stall_r = 1'b1;
                else
                    fetch_stall_r = 1'b0; // If only lane 0 issued, lane 1 enters skid
            end else begin
                // Skid holds cand0; stall fetch if cand0 stalls or cand1 (uop0_i)
                // cannot issue yet (so fetch holds uop0_i/uop1_i for next cycle).
                if (!eff_issue0 || (cand1_valid && !eff_issue1))
                    fetch_stall_r = 1'b1;
                else
                    fetch_stall_r = 1'b0;
            end
        end
    end

    assign fetch_stall_o = fetch_stall_r;
    assign halt_fetch_o  = halt_seen_q || halted_q || cand0_halt_take;

    // -------------------------------------------------------------------------
    // Sequential Pipeline Registers (synchronous active-high rst)
    // -------------------------------------------------------------------------
    wire iss0_fp_polb = POLICY_B_MC && eff_issue0 && cand0_is_fp;
    wire iss1_fp_polb = POLICY_B_MC && eff_issue1 && cand1_is_fp;
    wire iss_fp_polb  = iss0_fp_polb || iss1_fp_polb;

    always @(posedge clk) begin
        if (rst) begin
            halted_q         <= 1'b0;
            halt_seen_q      <= 1'b0;
            skid_valid_q     <= 1'b0;
            skid_uop_q       <= {`UOP_W{1'b0}};

            ex0_valid_q      <= 1'b0;
            ex0_pc_q         <= 32'd0;
            ex0_fu_q         <= `FU_NONE;
            ex0_alu_op_q     <= 4'd0;
            ex0_rd_q         <= 5'd0;
            ex0_rd_valid_q   <= 1'b0;
            ex0_use_imm_q    <= 1'b0;
            ex0_op_a_q       <= 32'd0;
            ex0_op_b_q       <= 32'd0;
            ex0_imm_q        <= 32'd0;
            ex0_is_load_q    <= 1'b0;
            ex0_is_store_q   <= 1'b0;
            ex0_is_branch_q  <= 1'b0;
            ex0_is_jump_q    <= 1'b0;
            ex0_is_fp_q      <= 1'b0;
            ex0_pred_taken_q <= 1'b0;
            ex0_pred_target_q <= 32'd0;

            ex1_valid_q      <= 1'b0;
            ex1_pc_q         <= 32'd0;
            ex1_fu_q         <= `FU_NONE;
            ex1_alu_op_q     <= 4'd0;
            ex1_rd_q         <= 5'd0;
            ex1_rd_valid_q   <= 1'b0;
            ex1_use_imm_q    <= 1'b0;
            ex1_op_a_q       <= 32'd0;
            ex1_op_b_q       <= 32'd0;
            ex1_imm_q        <= 32'd0;
            ex1_is_load_q    <= 1'b0;
            ex1_is_store_q   <= 1'b0;
            ex1_is_branch_q  <= 1'b0;
            ex1_is_jump_q    <= 1'b0;
            ex1_is_fp_q      <= 1'b0;
            ex1_pred_taken_q <= 1'b0;
            ex1_pred_target_q <= 32'd0;

            ex_fp_valid_q    <= 1'b0;
            ex_fp_op_q       <= 4'd0;
            ex_fp_rd_q       <= 5'd0;
            ex_fp_rd_valid_q <= 1'b0;
            ex_fp_op_a_q     <= 32'd0;
            ex_fp_op_b_q     <= 32'd0;
            ex_fp_launched_q <= 1'b0;
            fp_pipe_cnt_q    <= 4'd0;

            mem0_valid_q      <= 1'b0;
            mem0_rd_q         <= 5'd0;
            mem0_rd_valid_q   <= 1'b0;
            mem0_is_load_q    <= 1'b0;
            mem0_is_store_q   <= 1'b0;
            mem0_result_q     <= 32'd0;
            mem0_store_data_q <= 32'd0;

            mem1_valid_q      <= 1'b0;
            mem1_rd_q         <= 5'd0;
            mem1_rd_valid_q   <= 1'b0;
            mem1_is_load_q    <= 1'b0;
            mem1_is_store_q   <= 1'b0;
            mem1_result_q     <= 32'd0;
            mem1_store_data_q <= 32'd0;

            wb0_valid_q      <= 1'b0;
            wb0_rd_q         <= 5'd0;
            wb0_rd_valid_q   <= 1'b0;
            wb0_result_q     <= 32'd0;

            wb1_valid_q      <= 1'b0;
            wb1_rd_q         <= 5'd0;
            wb1_rd_valid_q   <= 1'b0;
            wb1_result_q     <= 32'd0;
        end else if (!halted_q) begin
            // -----------------------------------------------------------------
            // 1. WB Stage Update (and Policy B OoO FP completion injection)
            // -----------------------------------------------------------------
            if (POLICY_B_MC && fp_alu_valid_o) begin
                if (mem0_valid_q && mem1_valid_q) begin
                    // WB conflict: commit older FP result now, hold MEM0/MEM1
                    wb0_valid_q    <= 1'b1;
                    wb0_rd_q       <= fp_out_rd;
                    wb0_rd_valid_q <= fp_out_rd_valid;
                    wb0_result_q   <= fp_alu_result_o;

                    wb1_valid_q    <= 1'b0;
                    wb1_rd_q       <= 5'd0;
                    wb1_rd_valid_q <= 1'b0;
                    wb1_result_q   <= 32'd0;
                end else if (mem0_valid_q) begin
                    // Place older FP in port 0, younger MEM0 in port 1
                    wb0_valid_q    <= 1'b1;
                    wb0_rd_q       <= fp_out_rd;
                    wb0_rd_valid_q <= fp_out_rd_valid;
                    wb0_result_q   <= fp_alu_result_o;

                    wb1_valid_q    <= 1'b1;
                    wb1_rd_q       <= mem0_rd_q;
                    wb1_rd_valid_q <= mem0_rd_valid_q;
                    wb1_result_q   <= mem0_fwd_val;
                end else if (mem1_valid_q) begin
                    wb0_valid_q    <= 1'b1;
                    wb0_rd_q       <= fp_out_rd;
                    wb0_rd_valid_q <= fp_out_rd_valid;
                    wb0_result_q   <= fp_alu_result_o;

                    wb1_valid_q    <= 1'b1;
                    wb1_rd_q       <= mem1_rd_q;
                    wb1_rd_valid_q <= mem1_rd_valid_q;
                    wb1_result_q   <= mem1_fwd_val;
                end else begin
                    wb0_valid_q    <= 1'b1;
                    wb0_rd_q       <= fp_out_rd;
                    wb0_rd_valid_q <= fp_out_rd_valid;
                    wb0_result_q   <= fp_alu_result_o;

                    wb1_valid_q    <= 1'b0;
                    wb1_rd_q       <= 5'd0;
                    wb1_rd_valid_q <= 1'b0;
                    wb1_result_q   <= 32'd0;
                end
            end else begin
                wb0_valid_q    <= mem0_valid_q;
                wb0_rd_q       <= mem0_rd_q;
                wb0_rd_valid_q <= mem0_rd_valid_q;
                wb0_result_q   <= mem0_fwd_val;

                wb1_valid_q    <= mem1_valid_q;
                wb1_rd_q       <= mem1_rd_q;
                wb1_rd_valid_q <= mem1_rd_valid_q;
                wb1_result_q   <= mem1_fwd_val;
            end

            // -----------------------------------------------------------------
            // 2. MEM Stage Update
            // -----------------------------------------------------------------
            if (!wb_conflict_stall) begin
                if (policy_a_fp_hold) begin
                    mem0_valid_q      <= 1'b0;
                    mem0_rd_valid_q   <= 1'b0;
                    mem0_is_load_q    <= 1'b0;
                    mem0_is_store_q   <= 1'b0;
                    mem1_valid_q      <= 1'b0;
                    mem1_rd_valid_q   <= 1'b0;
                    mem1_is_load_q    <= 1'b0;
                    mem1_is_store_q   <= 1'b0;
                end else begin
                    mem0_valid_q      <= ex0_valid_q;
                    mem0_rd_q         <= ex0_rd_q;
                    mem0_rd_valid_q   <= ex0_rd_valid_q;
                    mem0_is_load_q    <= ex0_is_load_q;
                    mem0_is_store_q   <= ex0_is_store_q;
                    mem0_result_q     <= ex0_res;
                    mem0_store_data_q <= ex0_op_b_q;

                    mem1_valid_q      <= ex1_valid_q;
                    mem1_rd_q         <= ex1_rd_q;
                    mem1_rd_valid_q   <= ex1_rd_valid_q;
                    mem1_is_load_q    <= ex1_is_load_q;
                    mem1_is_store_q   <= ex1_is_store_q;
                    mem1_result_q     <= ex1_res;
                    mem1_store_data_q <= ex1_op_b_q;
                end
            end

            // -----------------------------------------------------------------
            // 3. Policy A / Policy B FP Tracking
            // -----------------------------------------------------------------
            if (!POLICY_B_MC && FP_MULTICYCLE) begin
                if (policy_a_fp_hold)
                    ex_fp_launched_q <= 1'b1;
                else
                    ex_fp_launched_q <= 1'b0;
            end

            if (POLICY_B_MC) begin
                case ({iss_fp_polb, fp_alu_valid_o})
                    2'b10:   fp_pipe_cnt_q <= fp_pipe_cnt_q + 4'd1;
                    2'b01:   fp_pipe_cnt_q <= (fp_pipe_cnt_q != 4'd0)
                                              ? (fp_pipe_cnt_q - 4'd1) : 4'd0;
                    default: fp_pipe_cnt_q <= fp_pipe_cnt_q;
                endcase

                if (iss0_fp_polb) begin
                    ex_fp_valid_q    <= 1'b1;
                    ex_fp_op_q       <= cand0_aluop;
                    ex_fp_rd_q       <= cand0_rd;
                    ex_fp_rd_valid_q <= cand0_rd_v;
                    ex_fp_op_a_q     <= l0_op_a;
                    ex_fp_op_b_q     <= l0_op_b;
                end else if (iss1_fp_polb) begin
                    ex_fp_valid_q    <= 1'b1;
                    ex_fp_op_q       <= cand1_aluop;
                    ex_fp_rd_q       <= cand1_rd;
                    ex_fp_rd_valid_q <= cand1_rd_v;
                    ex_fp_op_a_q     <= l1_op_a;
                    ex_fp_op_b_q     <= l1_op_b;
                end else begin
                    ex_fp_valid_q    <= 1'b0;
                end
            end

            // -----------------------------------------------------------------
            // 4. EX Stage Update
            // -----------------------------------------------------------------
            if (branch_mispred) begin
                // Squash younger ID ops entering EX on branch misprediction
                ex0_valid_q     <= 1'b0;
                ex0_rd_valid_q  <= 1'b0;
                ex0_is_load_q   <= 1'b0;
                ex0_is_store_q  <= 1'b0;
                ex0_is_branch_q <= 1'b0;
                ex0_is_jump_q   <= 1'b0;
                ex0_is_fp_q     <= 1'b0;

                ex1_valid_q     <= 1'b0;
                ex1_rd_valid_q  <= 1'b0;
                ex1_is_load_q   <= 1'b0;
                ex1_is_store_q  <= 1'b0;
                ex1_is_branch_q <= 1'b0;
                ex1_is_jump_q   <= 1'b0;
                ex1_is_fp_q     <= 1'b0;
            end else if (!core_hold_id) begin
                // Lane 0 into EX0 (bubble if routed into Policy B FP lane)
                if (eff_issue0 && !iss0_fp_polb) begin
                    ex0_valid_q       <= 1'b1;
                    ex0_pc_q          <= cand0_pc;
                    ex0_fu_q          <= cand0_fu;
                    ex0_alu_op_q      <= cand0_aluop;
                    ex0_rd_q          <= cand0_rd;
                    ex0_rd_valid_q    <= cand0_rd_v;
                    ex0_use_imm_q     <= cand0_use_imm;
                    ex0_op_a_q        <= l0_op_a;
                    ex0_op_b_q        <= l0_op_b;
                    ex0_imm_q         <= cand0_imm;
                    ex0_is_load_q     <= cand0_is_ld;
                    ex0_is_store_q    <= cand0_is_st;
                    ex0_is_branch_q   <= cand0_is_br;
                    ex0_is_jump_q     <= cand0_is_jmp;
                    ex0_is_fp_q       <= cand0_is_fp;
                    ex0_pred_taken_q  <= cand0_pred_t;
                    ex0_pred_target_q <= cand0_pred_tgt;
                end else begin
                    ex0_valid_q     <= 1'b0;
                    ex0_fu_q        <= `FU_NONE;
                    ex0_rd_valid_q  <= 1'b0;
                    ex0_is_load_q   <= 1'b0;
                    ex0_is_store_q  <= 1'b0;
                    ex0_is_branch_q <= 1'b0;
                    ex0_is_jump_q   <= 1'b0;
                    ex0_is_fp_q     <= 1'b0;
                end

                // Lane 1 into EX1 (bubble if routed into Policy B FP lane)
                if (eff_issue1 && !iss1_fp_polb) begin
                    ex1_valid_q       <= 1'b1;
                    ex1_pc_q          <= cand1_pc;
                    ex1_fu_q          <= cand1_fu;
                    ex1_alu_op_q      <= cand1_aluop;
                    ex1_rd_q          <= cand1_rd;
                    ex1_rd_valid_q    <= cand1_rd_v;
                    ex1_use_imm_q     <= cand1_use_imm;
                    ex1_op_a_q        <= l1_op_a;
                    ex1_op_b_q        <= l1_op_b;
                    ex1_imm_q         <= cand1_imm;
                    ex1_is_load_q     <= cand1_is_ld;
                    ex1_is_store_q    <= cand1_is_st;
                    ex1_is_branch_q   <= cand1_is_br;
                    ex1_is_jump_q     <= cand1_is_jmp;
                    ex1_is_fp_q       <= cand1_is_fp;
                    ex1_pred_taken_q  <= cand1_pred_t;
                    ex1_pred_target_q <= cand1_pred_tgt;
                end else begin
                    ex1_valid_q     <= 1'b0;
                    ex1_fu_q        <= `FU_NONE;
                    ex1_rd_valid_q  <= 1'b0;
                    ex1_is_load_q   <= 1'b0;
                    ex1_is_store_q  <= 1'b0;
                    ex1_is_branch_q <= 1'b0;
                    ex1_is_jump_q   <= 1'b0;
                    ex1_is_fp_q     <= 1'b0;
                end
            end

            // -----------------------------------------------------------------
            // 5. Skid Buffer & HALT Control Update
            // -----------------------------------------------------------------
            if (branch_mispred) begin
                skid_valid_q <= 1'b0;
                halt_seen_q  <= 1'b0;
            end else if (!core_hold_id && !halt_seen_q) begin
                if (cand0_halt_take) begin
                    halt_seen_q  <= 1'b1;
                    skid_valid_q <= 1'b0;
                end else if (cand0_is_halt) begin
                    // Waiting for older branch in EX to resolve before halting
                    skid_valid_q <= skid_valid_q;
                end else if (!skid_valid_q) begin
                    if (cand0_valid && eff_issue0 && cand1_valid && !eff_issue1) begin
                        skid_valid_q <= 1'b1;
                        skid_uop_q   <= cand1;
                    end else begin
                        skid_valid_q <= 1'b0;
                    end
                end else begin
                    if (!eff_issue0) begin
                        skid_valid_q <= 1'b1;
                    end else if (cand1_valid && !eff_issue1) begin
                        // Fetch stalled and retains uop0_i/uop1_i for next cycle
                        skid_valid_q <= 1'b0;
                    end else if (cand1_valid && eff_issue1 && (FETCH_WIDTH == 2) && uop1_i[`UOP_VALID_BIT]) begin
                        // uop0_i issued as cand1; save uop1_i into skid buffer
                        skid_valid_q <= 1'b1;
                        skid_uop_q   <= uop1_i;
                    end else begin
                        skid_valid_q <= 1'b0;
                    end
                end
            end

            // -----------------------------------------------------------------
            // 6. HALT Drain Latch (WB writes & commit count finish on this edge)
            // -----------------------------------------------------------------
            if (halt_seen_q && !branch_mispred &&
                !ex0_valid_q && !ex1_valid_q &&
                !ex_fp_valid_q && (fp_pipe_cnt_q == 4'd0) &&
                !mem0_valid_q && !mem1_valid_q) begin
                halted_q <= 1'b1;
            end
        end
    end

    // -------------------------------------------------------------------------
    // Status & Performance Counter Event Pulses
    // -------------------------------------------------------------------------
    assign halted_o             = halted_q;
    assign perf_commit_cnt_o    = {1'b0, wb0_valid_q} + {1'b0, wb1_valid_q};

    assign perf_stall_branch_o  = branch_mispred;
    assign perf_stall_data_o    = !branch_mispred && !core_hold_id && hu_stall_data;
    assign perf_stall_struct_o  = !branch_mispred &&
                                  (wb_conflict_stall ||
                                   (policy_a_fp_hold && !hu_stall_data) ||
                                   (!core_hold_id && hu_stall_struct && !hu_stall_data));

    wire ex0_int_act = ex0_valid_q && ((ex0_fu_q == `FU_INT) || (ex0_fu_q == `FU_BR));
    wire ex1_int_act = ex1_valid_q && ((ex1_fu_q == `FU_INT) || (ex1_fu_q == `FU_BR));

    assign perf_fu_int_active_o = ex0_int_act || ex1_int_act;
    assign perf_fu_fp_active_o  = ex_has_fp || ex_fp_valid_q || (fp_pipe_cnt_q != 4'd0);
    assign perf_fu_lsu_active_o = mem_has_lsu && !wb_conflict_stall;

endmodule
