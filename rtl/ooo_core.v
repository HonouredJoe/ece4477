// =============================================================================
// File: rtl/ooo_core.v
// Owner: Member 6 (Branch: feat/m6-ooo-sched-lsq)
// Description:
//   Policy C Out-of-Order Superscalar Backend (POLICY == `POLICY_C = 2):
//     - Instantiates Member 5's rename_unit (RAT + RRAT + 4-entry Branch
//       Checkpoints + Free List), prf (NUM_PREGS x 32 + ready bits), and rob
//       (ROB_SIZE, 2-wide commit).
//     - Instantiates Member 6's issue_queue (IQ_SIZE) and lsq (in-order store
//       buffer & load disambiguation).
//     - Instantiates Member 2's NUM_INT_ALU x int_alu, fp_alu (FP_LATENCY),
//       and lsu (AGU).
//     - Handles out-of-order FP completion safety during younger branch
//       mispredictions without flushing fp_alu: tracks per-ROB-entry active bit
//       (rob_active_q) and 5-bit generation counter (rob_gen_q) carried in
//       fp_alu's 16-bit tag so older in-flight FP ops always finish while
//       squashed FP ops are cleanly suppressed even if the ROB slot is reused.
//     - Guards speculative HALT: latches halt_fetch_q on HALT dispatch and
//       clears it on branch misprediction recovery.
//     - Debug register read (`dbg_reg_addr_i -> dbg_reg_data_o`) reads
//       `prf[rrat[dbg_reg_addr_i]]` so verification sees exact committed state.
//
// STATUS: IMPLEMENTED — LOCKED PORT LIST PRESERVED.
// =============================================================================

`include "cpu_defs.vh"

module ooo_core #(
    parameter FETCH_WIDTH  = 2,
    parameter NUM_INT_ALU  = 2,
    parameter FP_LATENCY   = 3,
    parameter IQ_SIZE      = 16,
    parameter ROB_SIZE     = 32,
    parameter NUM_PREGS    = `MAX_PREGS,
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

    // Architectural register debug inspection port (via RRAT -> PRF)
    input  wire [4:0]          dbg_reg_addr_i,
    output wire [31:0]         dbg_reg_data_o
);

    // -------------------------------------------------------------------------
    // Local Parameters
    // -------------------------------------------------------------------------
    localparam NUM_CDB        = NUM_INT_ALU + 2;
    localparam NUM_READ_PORTS = 2 * (NUM_INT_ALU + 2);
    localparam LSQ_SIZE       = 16;
    localparam UOP_W          = `UOP_W;
    localparam PREG_W         = `PREG_W;
    localparam ROB_IDX_W      = `ROB_IDX_W;
    localparam LSQ_IDX_W      = `LSQ_IDX_W;
    localparam CKPT_IDX_W     = `CKPT_IDX_W;
    localparam CDB_W          = `CDB_W;
    localparam TAG_W          = `TAG_W;
    localparam GEN_W          = TAG_W - PREG_W - ROB_IDX_W; // 5 bits

    localparam [ROB_IDX_W-1:0] ROB_MASK = ROB_SIZE - 1;

    // -------------------------------------------------------------------------
    // Internal Interconnect Wires
    // -------------------------------------------------------------------------
    // Speculative HALT latch (cleared on branch misprediction recovery)
    reg halt_fetch_q;

    // Per-ROB-entry active mask & generation tag for safe pipelined FP exits
    reg [ROB_SIZE-1:0]       rob_active_q;
    reg [ROB_SIZE*GEN_W-1:0] rob_gen_q;

    // Recovery control (driven by oldest mispredicting Int/Branch channel)
    wire                  recover_valid;
    wire [ROB_IDX_W-1:0]  recover_rob_idx;
    wire [CKPT_IDX_W-1:0] recover_ckpt_id;
    wire [31:0]           redirect_pc_w;
    wire [31:0]           bp_upd_pc_w;
    wire                  bp_upd_taken_w;
    wire [31:0]           bp_upd_target_w;
    wire                  flush_all = 1'b0;

    // Rename unit signals
    wire [PREG_W-1:0]     ren_ps1_0, ren_ps2_0, ren_pd_0, ren_old_pd_0;
    wire [CKPT_IDX_W-1:0] ren_ckpt_id_0;
    wire [PREG_W-1:0]     ren_ps1_1, ren_ps2_1, ren_pd_1, ren_old_pd_1;
    wire [CKPT_IDX_W-1:0] ren_ckpt_id_1;
    wire                  stall_freelist, stall_ckpt;
    wire [PREG_W-1:0]     dbg_preg;

    // PRF signals
    wire [NUM_PREGS-1:0]        prf_ready_vec;
    wire [NUM_READ_PORTS*PREG_W-1:0] prf_raddr_flat;
    wire [NUM_READ_PORTS*32-1:0]     prf_rdata_flat;

    // ROB signals
    wire [ROB_IDX_W-1:0]  rob_alloc0_idx, rob_alloc1_idx, rob_head;
    wire                  rob_full;
    wire                  cmt0_valid, cmt0_rd_valid, cmt0_is_store, cmt0_is_branch;
    wire [4:0]            cmt0_ard;
    wire [PREG_W-1:0]     cmt0_pd, cmt0_old_pd;
    wire [CKPT_IDX_W-1:0] cmt0_ckpt_id;
    wire [ROB_IDX_W-1:0]  cmt0_rob_idx;
    wire                  cmt1_valid, cmt1_rd_valid, cmt1_is_store, cmt1_is_branch;
    wire [4:0]            cmt1_ard;
    wire [PREG_W-1:0]     cmt1_pd, cmt1_old_pd;
    wire [CKPT_IDX_W-1:0] cmt1_ckpt_id;
    wire [ROB_IDX_W-1:0]  cmt1_rob_idx;

    // Issue Queue signals
    wire                             iq_full;
    wire [NUM_INT_ALU-1:0]           iss_int_valid;
    wire [NUM_INT_ALU*UOP_W-1:0]     iss_int_uop_flat;
    wire [NUM_INT_ALU*PREG_W-1:0]    iss_int_ps1_flat;
    wire [NUM_INT_ALU*PREG_W-1:0]    iss_int_ps2_flat;
    wire [NUM_INT_ALU*PREG_W-1:0]    iss_int_pd_flat;
    wire [NUM_INT_ALU*ROB_IDX_W-1:0] iss_int_rob_flat;
    wire [NUM_INT_ALU*CKPT_IDX_W-1:0] iss_int_ckpt_flat;

    wire                 iss_fp_valid;
    wire [UOP_W-1:0]     iss_fp_uop;
    wire [PREG_W-1:0]    iss_fp_ps1, iss_fp_ps2, iss_fp_pd;
    wire [ROB_IDX_W-1:0] iss_fp_rob_idx;

    wire                 iss_lsu_valid;
    wire [UOP_W-1:0]     iss_lsu_uop;
    wire [PREG_W-1:0]    iss_lsu_ps1, iss_lsu_ps2, iss_lsu_pd;
    wire [ROB_IDX_W-1:0] iss_lsu_rob_idx;
    wire [LSQ_IDX_W-1:0] iss_lsu_lsq_idx;

    // LSQ signals
    wire [LSQ_IDX_W-1:0] lsq_alloc0_idx, lsq_alloc1_idx;
    wire                 lsq_full;
    wire                 store_done_valid;
    wire [ROB_IDX_W-1:0] store_done_rob_idx;
    wire [CDB_W-1:0]     cdb_lsu;
    wire                 lsu_active;

    // Assembled CDB bus (0..NUM_INT_ALU-1: Int/Br, NUM_INT_ALU: FP, +1: LSU)
    wire [NUM_CDB*CDB_W-1:0] cdb_flat;

    // -------------------------------------------------------------------------
    // Dispatch Eligibility & Structural Stall Gate
    // -------------------------------------------------------------------------
    wire u0_raw_valid = uop0_i[`UOP_VALID_BIT];
    wire u1_raw_valid = uop1_i[`UOP_VALID_BIT];
    wire u0_is_halt   = uop0_i[`UOP_IS_HALT_BIT];
    wire u1_is_halt   = uop1_i[`UOP_IS_HALT_BIT];

    wire u0_valid_eff = u0_raw_valid && !halted_o && !halt_fetch_q;
    wire u1_valid_eff = u1_raw_valid && !halted_o && !halt_fetch_q &&
                        !(u0_valid_eff && u0_is_halt);

    wire u0_is_load   = u0_valid_eff && uop0_i[`UOP_IS_LOAD_BIT];
    wire u0_is_store  = u0_valid_eff && uop0_i[`UOP_IS_STORE_BIT];
    wire u0_is_mem    = u0_is_load || u0_is_store;
    wire u0_is_branch = u0_valid_eff && uop0_i[`UOP_IS_BRANCH_BIT];
    wire u0_rd_valid  = u0_valid_eff && uop0_i[`UOP_RD_VALID_BIT];
    wire u0_ready_init = u0_valid_eff && (u0_is_halt || (uop0_i[`UOP_FU_RNG] == `FU_NONE));

    wire u1_is_load   = u1_valid_eff && uop1_i[`UOP_IS_LOAD_BIT];
    wire u1_is_store  = u1_valid_eff && uop1_i[`UOP_IS_STORE_BIT];
    wire u1_is_mem    = u1_is_load || u1_is_store;
    wire u1_is_branch = u1_valid_eff && uop1_i[`UOP_IS_BRANCH_BIT];
    wire u1_rd_valid  = u1_valid_eff && uop1_i[`UOP_RD_VALID_BIT];
    wire u1_ready_init = u1_valid_eff && (u1_is_halt || (uop1_i[`UOP_FU_RNG] == `FU_NONE));

    // Zero out uop valid bit if gated (e.g., lane 1 after lane 0 HALT or halt_fetch_q)
    wire [UOP_W-1:0] disp0_uop = u0_valid_eff ? uop0_i : {UOP_W{1'b0}};
    wire [UOP_W-1:0] disp1_uop = u1_valid_eff ? uop1_i : {UOP_W{1'b0}};

    wire any_disp_valid = u0_valid_eff || u1_valid_eff;
    wire struct_stall   = rob_full || iq_full || lsq_full || stall_freelist || stall_ckpt;

    wire dispatch_ok    = any_disp_valid && !struct_stall && !recover_valid &&
                          !halted_o && !halt_fetch_q;
    wire stall_out      = any_disp_valid && struct_stall && !recover_valid &&
                          !halted_o && !halt_fetch_q;

    assign fetch_stall_o       = stall_out;
    assign fetch_flush_o       = recover_valid;
    assign redirect_valid_o    = recover_valid;
    assign redirect_pc_o       = redirect_pc_w;
    assign halt_fetch_o        = halt_fetch_q || halted_o;

    assign bp_upd_valid_o      = recover_valid;
    assign bp_upd_pc_o         = bp_upd_pc_w;
    assign bp_upd_taken_o      = bp_upd_taken_w;
    assign bp_upd_target_o     = bp_upd_target_w;

    // -------------------------------------------------------------------------
    // Member 5: Register Renaming Unit (RAT + RRAT + Free List + Checkpoints)
    // -------------------------------------------------------------------------
    rename_unit #(
        .NUM_PREGS (NUM_PREGS)
    ) u_rename (
        .clk               (clk),
        .rst               (rst),
        .dispatch_ok_i     (dispatch_ok),
        .v0_i              (u0_valid_eff),
        .rs1_0_i           (uop0_i[`UOP_RS1_RNG]),
        .rs2_0_i           (uop0_i[`UOP_RS2_RNG]),
        .rd_0_i            (uop0_i[`UOP_RD_RNG]),
        .rd_valid_0_i      (u0_rd_valid),
        .is_branch_0_i     (u0_is_branch),
        .v1_i              (u1_valid_eff),
        .rs1_1_i           (uop1_i[`UOP_RS1_RNG]),
        .rs2_1_i           (uop1_i[`UOP_RS2_RNG]),
        .rd_1_i            (uop1_i[`UOP_RD_RNG]),
        .rd_valid_1_i      (u1_rd_valid),
        .is_branch_1_i     (u1_is_branch),
        .ps1_0_o           (ren_ps1_0),
        .ps2_0_o           (ren_ps2_0),
        .pd_0_o            (ren_pd_0),
        .old_pd_0_o        (ren_old_pd_0),
        .ckpt_id_0_o       (ren_ckpt_id_0),
        .ps1_1_o           (ren_ps1_1),
        .ps2_1_o           (ren_ps2_1),
        .pd_1_o            (ren_pd_1),
        .old_pd_1_o        (ren_old_pd_1),
        .ckpt_id_1_o       (ren_ckpt_id_1),
        .stall_freelist_o  (stall_freelist),
        .stall_ckpt_o      (stall_ckpt),
        .cmt0_valid_i      (cmt0_valid),
        .cmt0_rd_valid_i   (cmt0_rd_valid),
        .cmt0_ard_i        (cmt0_ard),
        .cmt0_pd_i         (cmt0_pd),
        .cmt0_old_pd_i     (cmt0_old_pd),
        .cmt0_is_branch_i  (cmt0_is_branch),
        .cmt0_ckpt_id_i    (cmt0_ckpt_id),
        .cmt1_valid_i      (cmt1_valid),
        .cmt1_rd_valid_i   (cmt1_rd_valid),
        .cmt1_ard_i        (cmt1_ard),
        .cmt1_pd_i         (cmt1_pd),
        .cmt1_old_pd_i     (cmt1_old_pd),
        .cmt1_is_branch_i  (cmt1_is_branch),
        .cmt1_ckpt_id_i    (cmt1_ckpt_id),
        .recover_valid_i   (recover_valid),
        .recover_ckpt_id_i (recover_ckpt_id),
        .flush_all_i       (flush_all),
        .dbg_areg_i        (dbg_reg_addr_i),
        .dbg_preg_o        (dbg_preg)
    );

    // -------------------------------------------------------------------------
    // Member 5: Physical Register File (NUM_PREGS x 32 + Ready Vector)
    // -------------------------------------------------------------------------
    prf #(
        .NUM_PREGS      (NUM_PREGS),
        .NUM_INT_ALU    (NUM_INT_ALU),
        .NUM_READ_PORTS (NUM_READ_PORTS),
        .NUM_CDB        (NUM_CDB),
        .REG_INIT_HEX   (REG_INIT_HEX)
    ) u_prf (
        .clk            (clk),
        .rst            (rst),
        .alloc0_valid_i (dispatch_ok && u0_rd_valid),
        .alloc0_pd_i    (ren_pd_0),
        .alloc1_valid_i (dispatch_ok && u1_rd_valid),
        .alloc1_pd_i    (ren_pd_1),
        .cdb_flat_i     (cdb_flat),
        .raddr_flat_i   (prf_raddr_flat),
        .rdata_flat_o   (prf_rdata_flat),
        .ready_vec_o    (prf_ready_vec),
        .dbg_paddr_i    (dbg_preg),
        .dbg_pdata_o    (dbg_reg_data_o)
    );

    // -------------------------------------------------------------------------
    // Member 5: Reorder Buffer (2-wide alloc / commit, store exclusivity)
    // -------------------------------------------------------------------------
    rob #(
        .ROB_SIZE    (ROB_SIZE),
        .NUM_INT_ALU (NUM_INT_ALU),
        .NUM_CDB     (NUM_CDB)
    ) u_rob (
        .clk                  (clk),
        .rst                  (rst),
        .flush_all_i          (flush_all),
        .recover_valid_i      (recover_valid),
        .recover_rob_idx_i    (recover_rob_idx),
        .dispatch_ok_i        (dispatch_ok),
        .alloc0_valid_i       (u0_valid_eff),
        .alloc0_pc_i          (uop0_i[`UOP_PC_RNG]),
        .alloc0_rd_valid_i    (u0_rd_valid),
        .alloc0_ard_i         (uop0_i[`UOP_RD_RNG]),
        .alloc0_pd_i          (ren_pd_0),
        .alloc0_old_pd_i      (ren_old_pd_0),
        .alloc0_is_store_i    (u0_is_store),
        .alloc0_is_branch_i   (u0_is_branch),
        .alloc0_ckpt_id_i     (ren_ckpt_id_0),
        .alloc0_is_halt_i     (u0_valid_eff && u0_is_halt),
        .alloc0_ready_init_i  (u0_ready_init),
        .alloc1_valid_i       (u1_valid_eff),
        .alloc1_pc_i          (uop1_i[`UOP_PC_RNG]),
        .alloc1_rd_valid_i    (u1_rd_valid),
        .alloc1_ard_i         (uop1_i[`UOP_RD_RNG]),
        .alloc1_pd_i          (ren_pd_1),
        .alloc1_old_pd_i      (ren_old_pd_1),
        .alloc1_is_store_i    (u1_is_store),
        .alloc1_is_branch_i   (u1_is_branch),
        .alloc1_ckpt_id_i     (ren_ckpt_id_1),
        .alloc1_is_halt_i     (u1_valid_eff && u1_is_halt),
        .alloc1_ready_init_i  (u1_ready_init),
        .alloc0_idx_o         (rob_alloc0_idx),
        .alloc1_idx_o         (rob_alloc1_idx),
        .rob_head_o           (rob_head),
        .rob_full_o           (rob_full),
        .cdb_flat_i           (cdb_flat),
        .store_done_valid_i   (store_done_valid),
        .store_done_rob_idx_i (store_done_rob_idx),
        .cmt0_valid_o         (cmt0_valid),
        .cmt0_rd_valid_o      (cmt0_rd_valid),
        .cmt0_ard_o           (cmt0_ard),
        .cmt0_pd_o            (cmt0_pd),
        .cmt0_old_pd_o        (cmt0_old_pd),
        .cmt0_is_store_o      (cmt0_is_store),
        .cmt0_is_branch_o     (cmt0_is_branch),
        .cmt0_ckpt_id_o       (cmt0_ckpt_id),
        .cmt0_rob_idx_o       (cmt0_rob_idx),
        .cmt1_valid_o         (cmt1_valid),
        .cmt1_rd_valid_o      (cmt1_rd_valid),
        .cmt1_ard_o           (cmt1_ard),
        .cmt1_pd_o            (cmt1_pd),
        .cmt1_old_pd_o        (cmt1_old_pd),
        .cmt1_is_store_o      (cmt1_is_store),
        .cmt1_is_branch_o     (cmt1_is_branch),
        .cmt1_ckpt_id_o       (cmt1_ckpt_id),
        .cmt1_rob_idx_o       (cmt1_rob_idx),
        .halted_o             (halted_o)
    );

    // -------------------------------------------------------------------------
    // Member 6: Out-of-Order Issue Queue
    // -------------------------------------------------------------------------
    issue_queue #(
        .IQ_SIZE     (IQ_SIZE),
        .ROB_SIZE    (ROB_SIZE),
        .NUM_INT_ALU (NUM_INT_ALU),
        .NUM_PREGS   (NUM_PREGS),
        .NUM_CDB     (NUM_CDB)
    ) u_iq (
        .clk                 (clk),
        .rst                 (rst),
        .flush_all_i         (flush_all),
        .recover_valid_i     (recover_valid),
        .recover_rob_idx_i   (recover_rob_idx),
        .rob_head_i          (rob_head),
        .prf_ready_vec_i     (prf_ready_vec),
        .cdb_flat_i          (cdb_flat),
        .dispatch_ok_i       (dispatch_ok),
        .disp0_uop_i         (disp0_uop),
        .disp0_ps1_i         (ren_ps1_0),
        .disp0_ps2_i         (ren_ps2_0),
        .disp0_pd_i          (ren_pd_0),
        .disp0_rob_idx_i     (rob_alloc0_idx),
        .disp0_lsq_idx_i     (lsq_alloc0_idx),
        .disp0_ckpt_id_i     (ren_ckpt_id_0),
        .disp1_uop_i         (disp1_uop),
        .disp1_ps1_i         (ren_ps1_1),
        .disp1_ps2_i         (ren_ps2_1),
        .disp1_pd_i          (ren_pd_1),
        .disp1_rob_idx_i     (rob_alloc1_idx),
        .disp1_lsq_idx_i     (lsq_alloc1_idx),
        .disp1_ckpt_id_i     (ren_ckpt_id_1),
        .iq_full_o           (iq_full),
        .iss_int_valid_o     (iss_int_valid),
        .iss_int_uop_flat_o  (iss_int_uop_flat),
        .iss_int_ps1_flat_o  (iss_int_ps1_flat),
        .iss_int_ps2_flat_o  (iss_int_ps2_flat),
        .iss_int_pd_flat_o   (iss_int_pd_flat),
        .iss_int_rob_flat_o  (iss_int_rob_flat),
        .iss_int_ckpt_flat_o (iss_int_ckpt_flat),
        .iss_fp_valid_o      (iss_fp_valid),
        .iss_fp_uop_o        (iss_fp_uop),
        .iss_fp_ps1_o        (iss_fp_ps1),
        .iss_fp_ps2_o        (iss_fp_ps2),
        .iss_fp_pd_o         (iss_fp_pd),
        .iss_fp_rob_idx_o    (iss_fp_rob_idx),
        .iss_lsu_valid_o     (iss_lsu_valid),
        .iss_lsu_uop_o       (iss_lsu_uop),
        .iss_lsu_ps1_o       (iss_lsu_ps1),
        .iss_lsu_ps2_o       (iss_lsu_ps2),
        .iss_lsu_pd_o        (iss_lsu_pd),
        .iss_lsu_rob_idx_o   (iss_lsu_rob_idx),
        .iss_lsu_lsq_idx_o   (iss_lsu_lsq_idx)
    );

    // -------------------------------------------------------------------------
    // Member 6: In-Order Load/Store Queue & Store Buffer
    // -------------------------------------------------------------------------
    wire                 rob_store_cmt_valid   = cmt0_is_store || cmt1_is_store;
    wire [ROB_IDX_W-1:0] rob_store_cmt_rob_idx = cmt0_is_store ? cmt0_rob_idx : cmt1_rob_idx;

    wire                 agu_valid;
    wire [31:0]          agu_eff_addr;
    wire [31:0]          lsu_rs2_val;

    lsq #(
        .LSQ_SIZE (LSQ_SIZE),
        .ROB_SIZE (ROB_SIZE)
    ) u_lsq (
        .clk                     (clk),
        .rst                     (rst),
        .flush_all_i             (flush_all),
        .recover_valid_i         (recover_valid),
        .recover_rob_idx_i       (recover_rob_idx),
        .rob_head_i              (rob_head),
        .dispatch_ok_i           (dispatch_ok),
        .alloc0_valid_i          (u0_is_mem),
        .alloc0_is_store_i       (u0_is_store),
        .alloc0_pd_i             (ren_pd_0),
        .alloc0_rob_idx_i        (rob_alloc0_idx),
        .alloc1_valid_i          (u1_is_mem),
        .alloc1_is_store_i       (u1_is_store),
        .alloc1_pd_i             (ren_pd_1),
        .alloc1_rob_idx_i        (rob_alloc1_idx),
        .alloc0_idx_o            (lsq_alloc0_idx),
        .alloc1_idx_o            (lsq_alloc1_idx),
        .lsq_full_o              (lsq_full),
        .exec_valid_i            (agu_valid),
        .exec_lsq_idx_i          (iss_lsu_lsq_idx),
        .exec_addr_i             (agu_eff_addr),
        .exec_store_data_i       (lsu_rs2_val),
        .store_done_valid_o      (store_done_valid),
        .store_done_rob_idx_o    (store_done_rob_idx),
        .rob_store_cmt_valid_i   (rob_store_cmt_valid),
        .rob_store_cmt_rob_idx_i (rob_store_cmt_rob_idx),
        .dmem_re_o               (dmem_re_o),
        .dmem_raddr_o            (dmem_raddr_o),
        .dmem_rdata_i            (dmem_rdata_i),
        .dmem_we_o               (dmem_we_o),
        .dmem_waddr_o            (dmem_waddr_o),
        .dmem_wdata_o            (dmem_wdata_o),
        .cdb_lsu_o               (cdb_lsu),
        .lsu_active_o            (lsu_active)
    );

    // -------------------------------------------------------------------------
    // PRF Read Port Packing & Execution Units (NUM_INT_ALU x int_alu, fp_alu, lsu)
    // -------------------------------------------------------------------------
    // Int/Branch lanes (0 .. NUM_INT_ALU-1)
    wire [NUM_INT_ALU-1:0]      int_mispred_vec;
    wire [NUM_INT_ALU-1:0]      int_br_taken_vec;
    wire [NUM_INT_ALU*32-1:0]   int_redirect_pc_flat;
    wire [NUM_INT_ALU*32-1:0]   int_br_pc_flat;
    wire [NUM_INT_ALU*32-1:0]   int_br_target_flat;

    genvar gi;
    generate
        for (gi = 0; gi < NUM_INT_ALU; gi = gi + 1) begin : gen_int_alu
            wire [UOP_W-1:0]      u_i     = iss_int_uop_flat[gi*UOP_W +: UOP_W];
            wire [PREG_W-1:0]     ps1_i   = iss_int_ps1_flat[gi*PREG_W +: PREG_W];
            wire [PREG_W-1:0]     ps2_i   = iss_int_ps2_flat[gi*PREG_W +: PREG_W];
            wire [PREG_W-1:0]     pd_i    = iss_int_pd_flat[gi*PREG_W +: PREG_W];
            wire [ROB_IDX_W-1:0]  rob_i   = iss_int_rob_flat[gi*ROB_IDX_W +: ROB_IDX_W];
            wire [CKPT_IDX_W-1:0] ckpt_i  = iss_int_ckpt_flat[gi*CKPT_IDX_W +: CKPT_IDX_W];

            assign prf_raddr_flat[(2*gi)*PREG_W +: PREG_W]     = ps1_i;
            assign prf_raddr_flat[(2*gi + 1)*PREG_W +: PREG_W] = ps2_i;

            wire [31:0] op_a = prf_rdata_flat[(2*gi)*32 +: 32];
            wire [31:0] rs2v = prf_rdata_flat[(2*gi + 1)*32 +: 32];
            wire [31:0] op_b = u_i[`UOP_USE_IMM_BIT] ? u_i[`UOP_IMM_RNG] : rs2v;
            wire        is_br_fu = (u_i[`UOP_FU_RNG] == `FU_BR);

            wire [31:0] alu_res;
            wire        br_taken;

            int_alu u_int_alu (
                .is_branch_i    (is_br_fu),
                .alu_op_i       (u_i[`UOP_ALU_OP_RNG]),
                .op_a_i         (op_a),
                .op_b_i         (op_b),
                .result_o       (alu_res),
                .branch_taken_o (br_taken)
            );

            wire        is_cond_br   = u_i[`UOP_IS_BRANCH_BIT];
            wire        pred_taken   = u_i[`UOP_PRED_TAKEN_BIT];
            wire [31:0] pred_target  = u_i[`UOP_PRED_TARGET_RNG];
            wire [31:0] br_target    = u_i[`UOP_IMM_RNG];
            wire [31:0] fall_through = u_i[`UOP_PC_RNG] + 32'd4;
            wire        mispred      = iss_int_valid[gi] && is_cond_br &&
                                       ((br_taken != pred_taken) ||
                                        (br_taken && (br_target != pred_target)));
            wire [31:0] redir_pc     = br_taken ? br_target : fall_through;

            assign int_mispred_vec[gi]                 = mispred;
            assign int_br_taken_vec[gi]                = br_taken;
            assign int_redirect_pc_flat[gi*32 +: 32]   = redir_pc;
            assign int_br_pc_flat[gi*32 +: 32]         = u_i[`UOP_PC_RNG];
            assign int_br_target_flat[gi*32 +: 32]     = br_target;

            wire [CDB_W-1:0] int_cdb_pkt;
            assign int_cdb_pkt[`CDB_VALID_BIT]       = iss_int_valid[gi];
            assign int_cdb_pkt[`CDB_PD_RNG]          = pd_i;
            assign int_cdb_pkt[`CDB_RD_VALID_BIT]    = iss_int_valid[gi] && u_i[`UOP_RD_VALID_BIT];
            assign int_cdb_pkt[`CDB_ROB_IDX_RNG]     = rob_i;
            assign int_cdb_pkt[`CDB_VALUE_RNG]       = alu_res;
            assign int_cdb_pkt[`CDB_MISPRED_BIT]     = mispred;
            assign int_cdb_pkt[`CDB_REDIRECT_PC_RNG] = redir_pc;
            assign int_cdb_pkt[`CDB_CKPT_ID_RNG]     = ckpt_i;

            assign cdb_flat[gi*CDB_W +: CDB_W] = int_cdb_pkt;
        end
    endgenerate

    // FP ALU channel (CDB index = NUM_INT_ALU)
    assign prf_raddr_flat[(2*NUM_INT_ALU)*PREG_W +: PREG_W]     = iss_fp_ps1;
    assign prf_raddr_flat[(2*NUM_INT_ALU + 1)*PREG_W +: PREG_W] = iss_fp_ps2;

    wire [31:0]      fp_rs1_val   = prf_rdata_flat[(2*NUM_INT_ALU)*32 +: 32];
    wire [31:0]      fp_rs2_val   = prf_rdata_flat[(2*NUM_INT_ALU + 1)*32 +: 32];
    wire [GEN_W-1:0] fp_in_gen    = rob_gen_q[(iss_fp_rob_idx & ROB_MASK)*GEN_W +: GEN_W];
    wire [TAG_W-1:0] fp_tag_in    = {fp_in_gen, iss_fp_pd, iss_fp_rob_idx};

    wire             fp_out_valid;
    wire [31:0]      fp_out_res;
    wire [TAG_W-1:0] fp_tag_out;

    // Never assert fp_alu.flush_i on branch mispredict so older in-flight FP ops
    // complete cleanly; gate exiting CDB valid with rob_active_q + generation.
    fp_alu #(
        .FP_LATENCY (FP_LATENCY)
    ) u_fp_alu (
        .clk      (clk),
        .rst      (rst),
        .flush_i  (flush_all),
        .stall_i  (1'b0),
        .valid_i  (iss_fp_valid),
        .fp_op_i  (iss_fp_uop[`UOP_ALU_OP_RNG]),
        .op_a_i   (fp_rs1_val),
        .op_b_i   (fp_rs2_val),
        .tag_i    (fp_tag_in),
        .valid_o  (fp_out_valid),
        .result_o (fp_out_res),
        .tag_o    (fp_tag_out)
    );

    wire [ROB_IDX_W-1:0] fp_out_rob_idx = fp_tag_out[ROB_IDX_W-1:0] & ROB_MASK;
    wire [PREG_W-1:0]    fp_out_pd      = fp_tag_out[ROB_IDX_W +: PREG_W];
    wire [GEN_W-1:0]     fp_out_gen     = fp_tag_out[ROB_IDX_W+PREG_W +: GEN_W];
    wire [GEN_W-1:0]     fp_cur_gen     = rob_gen_q[fp_out_rob_idx*GEN_W +: GEN_W];
    wire                 fp_cdb_valid   = fp_out_valid &&
                                          rob_active_q[fp_out_rob_idx] &&
                                          (fp_out_gen == fp_cur_gen);

    wire [CDB_W-1:0] fp_cdb_pkt;
    assign fp_cdb_pkt[`CDB_VALID_BIT]       = fp_cdb_valid;
    assign fp_cdb_pkt[`CDB_PD_RNG]          = fp_out_pd;
    assign fp_cdb_pkt[`CDB_RD_VALID_BIT]    = fp_cdb_valid;
    assign fp_cdb_pkt[`CDB_ROB_IDX_RNG]     = fp_out_rob_idx;
    assign fp_cdb_pkt[`CDB_VALUE_RNG]       = fp_out_res;
    assign fp_cdb_pkt[`CDB_MISPRED_BIT]     = 1'b0;
    assign fp_cdb_pkt[`CDB_REDIRECT_PC_RNG] = 32'h0000_0000;
    assign fp_cdb_pkt[`CDB_CKPT_ID_RNG]     = 2'd0;

    assign cdb_flat[NUM_INT_ALU*CDB_W +: CDB_W] = fp_cdb_pkt;

    // LSU / AGU channel (CDB index = NUM_INT_ALU + 1 driven by u_lsq)
    assign prf_raddr_flat[(2*NUM_INT_ALU + 2)*PREG_W +: PREG_W] = iss_lsu_ps1;
    assign prf_raddr_flat[(2*NUM_INT_ALU + 3)*PREG_W +: PREG_W] = iss_lsu_ps2;

    wire [31:0] lsu_rs1_val = prf_rdata_flat[(2*NUM_INT_ALU + 2)*32 +: 32];
    assign      lsu_rs2_val = prf_rdata_flat[(2*NUM_INT_ALU + 3)*32 +: 32];

    wire        agu_unused_re;
    wire [31:0] agu_unused_raddr;
    wire        agu_unused_we;
    wire [31:0] agu_unused_waddr;
    wire [31:0] agu_unused_wdata;
    wire [31:0] agu_unused_ldata;
    wire [TAG_W-1:0] agu_unused_tag;

    lsu u_lsu_agu (
        .clk          (clk),
        .rst          (rst),
        .valid_i      (iss_lsu_valid),
        .is_store_i   (iss_lsu_uop[`UOP_IS_STORE_BIT]),
        .base_val_i   (lsu_rs1_val),
        .offset_i     (iss_lsu_uop[`UOP_IMM_RNG]),
        .store_data_i (lsu_rs2_val),
        .tag_i        ({TAG_W{1'b0}}),
        .eff_addr_o   (agu_eff_addr),
        .dmem_re_o    (agu_unused_re),
        .dmem_raddr_o (agu_unused_raddr),
        .dmem_rdata_i (32'h0000_0000),
        .dmem_we_o    (agu_unused_we),
        .dmem_waddr_o (agu_unused_waddr),
        .dmem_wdata_o (agu_unused_wdata),
        .resp_valid_o (agu_valid),
        .load_data_o  (agu_unused_ldata),
        .tag_o        (agu_unused_tag)
    );

    assign cdb_flat[(NUM_INT_ALU + 1)*CDB_W +: CDB_W] = cdb_lsu;

    // -------------------------------------------------------------------------
    // Oldest Branch Misprediction Resolution across Int/Branch Channels
    // -------------------------------------------------------------------------
    reg                  mispred_found_r;
    reg [ROB_IDX_W:0]    mispred_best_age_r;
    reg [ROB_IDX_W-1:0]  mispred_rob_r;
    reg [CKPT_IDX_W-1:0] mispred_ckpt_r;
    reg [31:0]           mispred_redir_pc_r;
    reg [31:0]           mispred_br_pc_r;
    reg                  mispred_taken_r;
    reg [31:0]           mispred_target_r;

    integer             m;
    reg [ROB_IDX_W-1:0] m_rob;
    reg [ROB_IDX_W-1:0] m_age;

    always @* begin
        mispred_found_r    = 1'b0;
        mispred_best_age_r = {(ROB_IDX_W+1){1'b1}};
        mispred_rob_r      = {ROB_IDX_W{1'b0}};
        mispred_ckpt_r     = {CKPT_IDX_W{1'b0}};
        mispred_redir_pc_r = 32'h0000_0000;
        mispred_br_pc_r    = 32'h0000_0000;
        mispred_taken_r    = 1'b0;
        mispred_target_r   = 32'h0000_0000;
        m_rob              = {ROB_IDX_W{1'b0}};
        m_age              = {ROB_IDX_W{1'b0}};

        for (m = 0; m < NUM_INT_ALU; m = m + 1) begin
            if (int_mispred_vec[m]) begin
                m_rob = iss_int_rob_flat[m*ROB_IDX_W +: ROB_IDX_W];
                m_age = (m_rob - rob_head) & ROB_MASK;
                if (!mispred_found_r || ({1'b0, m_age} < mispred_best_age_r)) begin
                    mispred_found_r    = 1'b1;
                    mispred_best_age_r = {1'b0, m_age};
                    mispred_rob_r      = m_rob;
                    mispred_ckpt_r     = iss_int_ckpt_flat[m*CKPT_IDX_W +: CKPT_IDX_W];
                    mispred_redir_pc_r = int_redirect_pc_flat[m*32 +: 32];
                    mispred_br_pc_r    = int_br_pc_flat[m*32 +: 32];
                    mispred_taken_r    = int_br_taken_vec[m];
                    mispred_target_r   = int_br_target_flat[m*32 +: 32];
                end
            end
        end
    end

    assign recover_valid   = mispred_found_r;
    assign recover_rob_idx = mispred_rob_r;
    assign recover_ckpt_id = mispred_ckpt_r;
    assign redirect_pc_w   = mispred_redir_pc_r;
    assign bp_upd_pc_w     = mispred_br_pc_r;
    assign bp_upd_taken_w  = mispred_taken_r;
    assign bp_upd_target_w = mispred_target_r;

    // -------------------------------------------------------------------------
    // Sequential State: Speculative HALT Latch, ROB Active Mask & Gen Counters
    // -------------------------------------------------------------------------
    wire [ROB_IDX_W-1:0] rec_age = (recover_rob_idx - rob_head) & ROB_MASK;

    integer             ri;
    reg [ROB_IDX_W-1:0] ri_age;

    always @(posedge clk) begin
        if (rst || flush_all) begin
            halt_fetch_q <= 1'b0;
            rob_active_q <= {ROB_SIZE{1'b0}};
            rob_gen_q    <= {(ROB_SIZE*GEN_W){1'b0}};
        end else begin
            // Speculative HALT fetch gate: set on HALT dispatch, clear on recovery
            if (recover_valid) begin
                halt_fetch_q <= 1'b0;
            end else if (dispatch_ok &&
                         ((u0_valid_eff && u0_is_halt) || (u1_valid_eff && u1_is_halt))) begin
                halt_fetch_q <= 1'b1;
            end

            // Commit clears ROB active bits
            if (cmt0_valid)
                rob_active_q[cmt0_rob_idx & ROB_MASK] <= 1'b0;
            if (cmt1_valid)
                rob_active_q[cmt1_rob_idx & ROB_MASK] <= 1'b0;

            // Recovery clears active bits & bumps generation for squashed entries
            // (older entries keep active=1 and unchanged generation so in-flight
            //  FP ops inside fp_alu complete accurately).
            if (recover_valid) begin
                for (ri = 0; ri < ROB_SIZE; ri = ri + 1) begin
                    ri_age = (ri[ROB_IDX_W-1:0] - rob_head) & ROB_MASK;
                    if (ri_age > rec_age) begin
                        if (rob_active_q[ri]) begin
                            rob_active_q[ri]            <= 1'b0;
                            rob_gen_q[ri*GEN_W +: GEN_W] <= rob_gen_q[ri*GEN_W +: GEN_W] + {{(GEN_W-1){1'b0}}, 1'b1};
                        end
                    end
                end
            end else if (dispatch_ok) begin
                if (u0_valid_eff)
                    rob_active_q[rob_alloc0_idx & ROB_MASK] <= 1'b1;
                if (u1_valid_eff)
                    rob_active_q[rob_alloc1_idx & ROB_MASK] <= 1'b1;
            end
        end
    end

    // -------------------------------------------------------------------------
    // Performance Counter Event Outputs
    // -------------------------------------------------------------------------
    wire any_int_issued = |iss_int_valid;
    wire any_fu_active  = any_int_issued || iss_fp_valid || lsu_active;

    assign perf_commit_cnt_o    = {1'b0, cmt0_valid} + {1'b0, cmt1_valid};
    assign perf_stall_struct_o  = stall_out;
    assign perf_stall_branch_o  = recover_valid;
    assign perf_stall_data_o    = !stall_out && !recover_valid && !halted_o &&
                                  (|rob_active_q) && !any_fu_active;
    assign perf_fu_int_active_o = any_int_issued;
    assign perf_fu_fp_active_o  = iss_fp_valid;
    assign perf_fu_lsu_active_o = lsu_active;

endmodule
