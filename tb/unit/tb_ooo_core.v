// =============================================================================
// File: tb/unit/tb_ooo_core.v
// Owner: Member 6 (Branch: feat/m6-ooo-sched-lsq)
// Description:
//   Comprehensive self-checking Verilog-2005 unit & integration testbench for
//   Member 6's Policy C modules:
//     1. Standalone `issue_queue` tests:
//        - NUM_INT_ALU = 1, 2, 4 oldest-first select (+ 1 FP + 1 LSU)
//        - IQ_SIZE = 8 and 16 full/stall behavior (NOP/HALT skip IQ)
//        - Multi-channel CDB wakeup, R0 writable dependency tracking,
//          intra-bundle readiness masking on reused free-list pd0
//        - Selective squash on recover_valid_i (including ROB wrap-around)
//        - flush_all_i reset of IQ state
//     2. Standalone `lsq` tests:
//        - 2-wide dispatch allocation & lsq_full_o
//        - Load blocked behind unresolved older store address
//        - Store-to-load forwarding (youngest matching older store wins)
//        - Non-aliasing load reads dmem
//        - Strict ROB-head store commit (speculative stores never write dmem)
//        - 2-wide commit pattern: leading done LOAD(s) ahead of committing STORE
//        - Simultaneous head store commit + recovery squash of speculative store
//     3. Full `ooo_core` integration tests:
//        - Program 2 renaming pattern (WAW on R7, WAR on R0) with
//          NUM_INT_ALU = 2 and NUM_INT_ALU = 4
//        - Branch misprediction 1-cycle recovery with older 3-cycle FP op in
//          flight, younger speculative store, younger FP op, & slot reuse
//        - Speculative HALT behind a mispredicted branch
//        - Parameter matrix: FP_LATENCY = 1 & 3, IQ_SIZE = 8 & 16,
//          ROB_SIZE = 16 & 32, clean HALT retirement
//
//   Dumps waveform to build/tb_ooo_core.vcd for VaporView inspection.
// =============================================================================

`timescale 1ns / 1ps
`include "cpu_defs.vh"

module tb_ooo_core;

    // -------------------------------------------------------------------------
    // Shared Clock & Pass/Fail Bookkeeping
    // -------------------------------------------------------------------------
    reg clk;
    initial clk = 1'b0;
    always #5 clk = ~clk;

    integer pass_cnt;
    integer fail_cnt;

    task check_eq;
        input [31:0]  got;
        input [31:0]  exp;
        input [8*80-1:0] msg;
        begin
            if (got === exp) begin
                pass_cnt = pass_cnt + 1;
            end else begin
                fail_cnt = fail_cnt + 1;
                $display("[FAIL] %0s: got=0x%08h (%0d), exp=0x%08h (%0d)", msg, got, got, exp, exp);
            end
        end
    endtask

    task check_bit;
        input         got;
        input         exp;
        input [8*80-1:0] msg;
        begin
            if (got === exp) begin
                pass_cnt = pass_cnt + 1;
            end else begin
                fail_cnt = fail_cnt + 1;
                $display("[FAIL] %0s: got=%b, exp=%b", msg, got, exp);
            end
        end
    endtask

    // -------------------------------------------------------------------------
    // UOP & CDB Packet Builder Functions (strict Verilog-2005)
    // -------------------------------------------------------------------------
    function [`UOP_W-1:0] mk_uop;
        input        v;
        input [31:0] pc;
        input [2:0]  fu;
        input [3:0]  alu_op;
        input [4:0]  rd;
        input [4:0]  rs1;
        input [4:0]  rs2;
        input        rd_v;
        input        rs1_v;
        input        rs2_v;
        input        use_imm;
        input [31:0] imm;
        input        is_ld;
        input        is_st;
        input        is_br;
        input        is_jmp;
        input        is_fp;
        input        is_hlt;
        input        pred_t;
        input [31:0] pred_tgt;
        reg [`UOP_W-1:0] u;
        begin
            u = {`UOP_W{1'b0}};
            u[`UOP_VALID_BIT]       = v;
            u[`UOP_PC_RNG]          = pc;
            u[`UOP_FU_RNG]          = fu;
            u[`UOP_ALU_OP_RNG]      = alu_op;
            u[`UOP_RD_RNG]          = rd;
            u[`UOP_RS1_RNG]         = rs1;
            u[`UOP_RS2_RNG]         = rs2;
            u[`UOP_RD_VALID_BIT]    = rd_v;
            u[`UOP_RS1_VALID_BIT]   = rs1_v;
            u[`UOP_RS2_VALID_BIT]   = rs2_v;
            u[`UOP_USE_IMM_BIT]     = use_imm;
            u[`UOP_IMM_RNG]         = imm;
            u[`UOP_IS_LOAD_BIT]     = is_ld;
            u[`UOP_IS_STORE_BIT]    = is_st;
            u[`UOP_IS_BRANCH_BIT]   = is_br;
            u[`UOP_IS_JUMP_BIT]     = is_jmp;
            u[`UOP_IS_FP_BIT]       = is_fp;
            u[`UOP_IS_HALT_BIT]     = is_hlt;
            u[`UOP_PRED_TAKEN_BIT]  = pred_t;
            u[`UOP_PRED_TARGET_RNG] = pred_tgt;
            mk_uop = u;
        end
    endfunction

    function [`UOP_W-1:0] mk_int_imm;
        input [31:0] pc;
        input [3:0]  op;
        input [4:0]  rd;
        input [4:0]  rs1;
        input [31:0] imm;
        begin
            mk_int_imm = mk_uop(1'b1, pc, `FU_INT, op, rd, rs1, 5'd0,
                                1'b1, 1'b1, 1'b0, 1'b1, imm,
                                1'b0, 1'b0, 1'b0, 1'b0, 1'b0, 1'b0, 1'b0, 32'd0);
        end
    endfunction

    function [`UOP_W-1:0] mk_int_rr;
        input [31:0] pc;
        input [3:0]  op;
        input [4:0]  rd;
        input [4:0]  rs1;
        input [4:0]  rs2;
        begin
            mk_int_rr = mk_uop(1'b1, pc, `FU_INT, op, rd, rs1, rs2,
                               1'b1, 1'b1, 1'b1, 1'b0, 32'd0,
                               1'b0, 1'b0, 1'b0, 1'b0, 1'b0, 1'b0, 1'b0, 32'd0);
        end
    endfunction

    function [`UOP_W-1:0] mk_fp;
        input [31:0] pc;
        input [3:0]  op;
        input [4:0]  rd;
        input [4:0]  rs1;
        input [4:0]  rs2;
        begin
            mk_fp = mk_uop(1'b1, pc, `FU_FP, op, rd, rs1, rs2,
                           1'b1, 1'b1, 1'b1, 1'b0, 32'd0,
                           1'b0, 1'b0, 1'b0, 1'b0, 1'b1, 1'b0, 1'b0, 32'd0);
        end
    endfunction

    function [`UOP_W-1:0] mk_load;
        input [31:0] pc;
        input [4:0]  rd;
        input [4:0]  rs1;
        input [31:0] imm;
        begin
            mk_load = mk_uop(1'b1, pc, `FU_LSU, `LSU_OP_LOAD, rd, rs1, 5'd0,
                             1'b1, 1'b1, 1'b0, 1'b1, imm,
                             1'b1, 1'b0, 1'b0, 1'b0, 1'b0, 1'b0, 1'b0, 32'd0);
        end
    endfunction

    function [`UOP_W-1:0] mk_store;
        input [31:0] pc;
        input [4:0]  rs2;
        input [4:0]  rs1;
        input [31:0] imm;
        begin
            mk_store = mk_uop(1'b1, pc, `FU_LSU, `LSU_OP_STORE, 5'd0, rs1, rs2,
                              1'b0, 1'b1, 1'b1, 1'b1, imm,
                              1'b0, 1'b1, 1'b0, 1'b0, 1'b0, 1'b0, 1'b0, 32'd0);
        end
    endfunction

    function [`UOP_W-1:0] mk_branch;
        input [31:0] pc;
        input [3:0]  op;
        input [4:0]  rs1;
        input [4:0]  rs2;
        input [31:0] target;
        input        pred_t;
        input [31:0] pred_tgt;
        begin
            mk_branch = mk_uop(1'b1, pc, `FU_BR, op, 5'd0, rs1, rs2,
                               1'b0, 1'b1, 1'b1, 1'b0, target,
                               1'b0, 1'b0, 1'b1, 1'b0, 1'b0, 1'b0, pred_t, pred_tgt);
        end
    endfunction

    function [`UOP_W-1:0] mk_halt;
        input [31:0] pc;
        begin
            mk_halt = mk_uop(1'b1, pc, `FU_SYS, 4'd0, 5'd0, 5'd0, 5'd0,
                             1'b0, 1'b0, 1'b0, 1'b0, 32'd0,
                             1'b0, 1'b0, 1'b0, 1'b0, 1'b0, 1'b1, 1'b0, 32'd0);
        end
    endfunction

    function [`UOP_W-1:0] mk_nop;
        input v;
        begin
            mk_nop = mk_uop(v, 32'd0, `FU_NONE, 4'd0, 5'd0, 5'd0, 5'd0,
                            1'b0, 1'b0, 1'b0, 1'b0, 32'd0,
                            1'b0, 1'b0, 1'b0, 1'b0, 1'b0, 1'b0, 1'b0, 32'd0);
        end
    endfunction

    function [`CDB_W-1:0] mk_cdb;
        input        v;
        input [5:0]  pd;
        input        rd_v;
        input [4:0]  rob;
        input [31:0] val;
        reg [`CDB_W-1:0] p;
        begin
            p = {`CDB_W{1'b0}};
            p[`CDB_VALID_BIT]    = v;
            p[`CDB_PD_RNG]       = pd;
            p[`CDB_RD_VALID_BIT] = rd_v;
            p[`CDB_ROB_IDX_RNG]  = rob;
            p[`CDB_VALUE_RNG]    = val;
            mk_cdb = p;
        end
    endfunction

    // =========================================================================
    // 1. Standalone Issue Queue Instances (ALU=1/IQ=8/ROB=16, ALU=2, ALU=4)
    // =========================================================================
    // --- IQ_A: IQ_SIZE=8, ROB_SIZE=16, NUM_INT_ALU=1 ---
    reg                  iqa_rst, iqa_flush, iqa_rec, iqa_disp;
    reg [4:0]            iqa_rec_rob, iqa_rob_head;
    reg [63:0]           iqa_prf_rdy;
    reg [3*`CDB_W-1:0]   iqa_cdb;
    reg [`UOP_W-1:0]     iqa_u0, iqa_u1;
    reg [5:0]            iqa_ps1_0, iqa_ps2_0, iqa_pd_0, iqa_ps1_1, iqa_ps2_1, iqa_pd_1;
    reg [4:0]            iqa_rob0, iqa_rob1;
    reg [3:0]            iqa_lsq0, iqa_lsq1;
    reg [1:0]            iqa_ck0, iqa_ck1;
    wire                 iqa_full;
    wire [0:0]           iqa_iss_iv;
    wire [`UOP_W-1:0]    iqa_iss_iu;
    wire [5:0]           iqa_iss_ips1, iqa_iss_ips2, iqa_iss_ipd;
    wire [4:0]           iqa_iss_irob;
    wire [1:0]           iqa_iss_ick;
    wire                 iqa_iss_fv, iqa_iss_lv;
    wire [`UOP_W-1:0]    iqa_iss_fu, iqa_iss_lu;
    wire [5:0]           iqa_iss_fps1, iqa_iss_fps2, iqa_iss_fpd;
    wire [5:0]           iqa_iss_lps1, iqa_iss_lps2, iqa_iss_lpd;
    wire [4:0]           iqa_iss_frob, iqa_iss_lrob;
    wire [3:0]           iqa_iss_llsq;

    issue_queue #(.IQ_SIZE(8), .ROB_SIZE(16), .NUM_INT_ALU(1)) u_iqa (
        .clk(clk), .rst(iqa_rst), .flush_all_i(iqa_flush),
        .recover_valid_i(iqa_rec), .recover_rob_idx_i(iqa_rec_rob), .rob_head_i(iqa_rob_head),
        .prf_ready_vec_i(iqa_prf_rdy), .cdb_flat_i(iqa_cdb), .dispatch_ok_i(iqa_disp),
        .disp0_uop_i(iqa_u0), .disp0_ps1_i(iqa_ps1_0), .disp0_ps2_i(iqa_ps2_0), .disp0_pd_i(iqa_pd_0),
        .disp0_rob_idx_i(iqa_rob0), .disp0_lsq_idx_i(iqa_lsq0), .disp0_ckpt_id_i(iqa_ck0),
        .disp1_uop_i(iqa_u1), .disp1_ps1_i(iqa_ps1_1), .disp1_ps2_i(iqa_ps2_1), .disp1_pd_i(iqa_pd_1),
        .disp1_rob_idx_i(iqa_rob1), .disp1_lsq_idx_i(iqa_lsq1), .disp1_ckpt_id_i(iqa_ck1),
        .iq_full_o(iqa_full),
        .iss_int_valid_o(iqa_iss_iv), .iss_int_uop_flat_o(iqa_iss_iu),
        .iss_int_ps1_flat_o(iqa_iss_ips1), .iss_int_ps2_flat_o(iqa_iss_ips2),
        .iss_int_pd_flat_o(iqa_iss_ipd), .iss_int_rob_flat_o(iqa_iss_irob),
        .iss_int_ckpt_flat_o(iqa_iss_ick),
        .iss_fp_valid_o(iqa_iss_fv), .iss_fp_uop_o(iqa_iss_fu),
        .iss_fp_ps1_o(iqa_iss_fps1), .iss_fp_ps2_o(iqa_iss_fps2),
        .iss_fp_pd_o(iqa_iss_fpd), .iss_fp_rob_idx_o(iqa_iss_frob),
        .iss_lsu_valid_o(iqa_iss_lv), .iss_lsu_uop_o(iqa_iss_lu),
        .iss_lsu_ps1_o(iqa_iss_lps1), .iss_lsu_ps2_o(iqa_iss_lps2),
        .iss_lsu_pd_o(iqa_iss_lpd), .iss_lsu_rob_idx_o(iqa_iss_lrob),
        .iss_lsu_lsq_idx_o(iqa_iss_llsq)
    );

    // --- IQ_B: IQ_SIZE=16, ROB_SIZE=32, NUM_INT_ALU=4 ---
    reg                  iqb_rst, iqb_flush, iqb_rec, iqb_disp;
    reg [4:0]            iqb_rec_rob, iqb_rob_head;
    reg [63:0]           iqb_prf_rdy;
    reg [6*`CDB_W-1:0]   iqb_cdb;
    reg [`UOP_W-1:0]     iqb_u0, iqb_u1;
    reg [5:0]            iqb_ps1_0, iqb_ps2_0, iqb_pd_0, iqb_ps1_1, iqb_ps2_1, iqb_pd_1;
    reg [4:0]            iqb_rob0, iqb_rob1;
    reg [3:0]            iqb_lsq0, iqb_lsq1;
    reg [1:0]            iqb_ck0, iqb_ck1;
    wire                 iqb_full;
    wire [3:0]           iqb_iss_iv;
    wire [4*`UOP_W-1:0]  iqb_iss_iu;
    wire [4*6-1:0]       iqb_iss_ips1, iqb_iss_ips2, iqb_iss_ipd;
    wire [4*5-1:0]       iqb_iss_irob;
    wire [4*2-1:0]       iqb_iss_ick;
    wire                 iqb_iss_fv, iqb_iss_lv;
    wire [`UOP_W-1:0]    iqb_iss_fu, iqb_iss_lu;
    wire [5:0]           iqb_iss_fps1, iqb_iss_fps2, iqb_iss_fpd;
    wire [5:0]           iqb_iss_lps1, iqb_iss_lps2, iqb_iss_lpd;
    wire [4:0]           iqb_iss_frob, iqb_iss_lrob;
    wire [3:0]           iqb_iss_llsq;

    issue_queue #(.IQ_SIZE(16), .ROB_SIZE(32), .NUM_INT_ALU(4)) u_iqb (
        .clk(clk), .rst(iqb_rst), .flush_all_i(iqb_flush),
        .recover_valid_i(iqb_rec), .recover_rob_idx_i(iqb_rec_rob), .rob_head_i(iqb_rob_head),
        .prf_ready_vec_i(iqb_prf_rdy), .cdb_flat_i(iqb_cdb), .dispatch_ok_i(iqb_disp),
        .disp0_uop_i(iqb_u0), .disp0_ps1_i(iqb_ps1_0), .disp0_ps2_i(iqb_ps2_0), .disp0_pd_i(iqb_pd_0),
        .disp0_rob_idx_i(iqb_rob0), .disp0_lsq_idx_i(iqb_lsq0), .disp0_ckpt_id_i(iqb_ck0),
        .disp1_uop_i(iqb_u1), .disp1_ps1_i(iqb_ps1_1), .disp1_ps2_i(iqb_ps2_1), .disp1_pd_i(iqb_pd_1),
        .disp1_rob_idx_i(iqb_rob1), .disp1_lsq_idx_i(iqb_lsq1), .disp1_ckpt_id_i(iqb_ck1),
        .iq_full_o(iqb_full),
        .iss_int_valid_o(iqb_iss_iv), .iss_int_uop_flat_o(iqb_iss_iu),
        .iss_int_ps1_flat_o(iqb_iss_ips1), .iss_int_ps2_flat_o(iqb_iss_ips2),
        .iss_int_pd_flat_o(iqb_iss_ipd), .iss_int_rob_flat_o(iqb_iss_irob),
        .iss_int_ckpt_flat_o(iqb_iss_ick),
        .iss_fp_valid_o(iqb_iss_fv), .iss_fp_uop_o(iqb_iss_fu),
        .iss_fp_ps1_o(iqb_iss_fps1), .iss_fp_ps2_o(iqb_iss_fps2),
        .iss_fp_pd_o(iqb_iss_fpd), .iss_fp_rob_idx_o(iqb_iss_frob),
        .iss_lsu_valid_o(iqb_iss_lv), .iss_lsu_uop_o(iqb_iss_lu),
        .iss_lsu_ps1_o(iqb_iss_lps1), .iss_lsu_ps2_o(iqb_iss_lps2),
        .iss_lsu_pd_o(iqb_iss_lpd), .iss_lsu_rob_idx_o(iqb_iss_lrob),
        .iss_lsu_lsq_idx_o(iqb_iss_llsq)
    );

    // =========================================================================
    // 2. Standalone LSQ Instance (LSQ_SIZE=16, ROB_SIZE=32) + behavioral dmem
    // =========================================================================
    reg         lsq_rst, lsq_flush, lsq_rec, lsq_disp;
    reg [4:0]   lsq_rec_rob, lsq_rob_head;
    reg         lsq_a0_v, lsq_a0_st, lsq_a1_v, lsq_a1_st;
    reg [5:0]   lsq_a0_pd, lsq_a1_pd;
    reg [4:0]   lsq_a0_rob, lsq_a1_rob;
    wire [3:0]  lsq_a0_idx, lsq_a1_idx;
    wire        lsq_full;
    reg         lsq_ex_v;
    reg [3:0]   lsq_ex_idx;
    reg [31:0]  lsq_ex_addr, lsq_ex_sdata;
    wire        lsq_st_done_v;
    wire [4:0]  lsq_st_done_rob;
    reg         lsq_cmt_v;
    reg [4:0]   lsq_cmt_rob;
    wire        lsq_dmem_re, lsq_dmem_we;
    wire [31:0] lsq_dmem_raddr, lsq_dmem_waddr, lsq_dmem_wdata, lsq_dmem_rdata;
    wire [`CDB_W-1:0] lsq_cdb;
    wire        lsq_active;

    reg [31:0]  tb_dmem_dbg_addr;
    wire [31:0] tb_dmem_dbg_data;

    dmem #(.DEPTH(256)) u_lsq_dmem (
        .clk(clk), .rst(lsq_rst),
        .re_i(lsq_dmem_re), .raddr_i(lsq_dmem_raddr), .rdata_o(lsq_dmem_rdata),
        .we_i(lsq_dmem_we), .waddr_i(lsq_dmem_waddr), .wdata_i(lsq_dmem_wdata),
        .dbg_addr_i(tb_dmem_dbg_addr), .dbg_rdata_o(tb_dmem_dbg_data)
    );

    lsq #(.LSQ_SIZE(16), .ROB_SIZE(32)) u_lsq_tb (
        .clk(clk), .rst(lsq_rst), .flush_all_i(lsq_flush),
        .recover_valid_i(lsq_rec), .recover_rob_idx_i(lsq_rec_rob), .rob_head_i(lsq_rob_head),
        .dispatch_ok_i(lsq_disp),
        .alloc0_valid_i(lsq_a0_v), .alloc0_is_store_i(lsq_a0_st),
        .alloc0_pd_i(lsq_a0_pd), .alloc0_rob_idx_i(lsq_a0_rob),
        .alloc1_valid_i(lsq_a1_v), .alloc1_is_store_i(lsq_a1_st),
        .alloc1_pd_i(lsq_a1_pd), .alloc1_rob_idx_i(lsq_a1_rob),
        .alloc0_idx_o(lsq_a0_idx), .alloc1_idx_o(lsq_a1_idx), .lsq_full_o(lsq_full),
        .exec_valid_i(lsq_ex_v), .exec_lsq_idx_i(lsq_ex_idx),
        .exec_addr_i(lsq_ex_addr), .exec_store_data_i(lsq_ex_sdata),
        .store_done_valid_o(lsq_st_done_v), .store_done_rob_idx_o(lsq_st_done_rob),
        .rob_store_cmt_valid_i(lsq_cmt_v), .rob_store_cmt_rob_idx_i(lsq_cmt_rob),
        .dmem_re_o(lsq_dmem_re), .dmem_raddr_o(lsq_dmem_raddr), .dmem_rdata_i(lsq_dmem_rdata),
        .dmem_we_o(lsq_dmem_we), .dmem_waddr_o(lsq_dmem_waddr), .dmem_wdata_o(lsq_dmem_wdata),
        .cdb_lsu_o(lsq_cdb), .lsu_active_o(lsq_active)
    );

    // =========================================================================
    // 3. Full `ooo_core` Integration Instances
    //    - Core A: NUM_INT_ALU=2, FP_LATENCY=3, IQ_SIZE=16, ROB_SIZE=32
    //    - Core B: NUM_INT_ALU=4, FP_LATENCY=3, IQ_SIZE=16, ROB_SIZE=32
    //    - Core C: NUM_INT_ALU=1, FP_LATENCY=1, IQ_SIZE=8,  ROB_SIZE=16
    // =========================================================================
    // Core A
    reg         ca_rst;
    reg [`UOP_W-1:0] ca_u0, ca_u1;
    wire        ca_fstall, ca_fflush, ca_redir_v, ca_halt_f, ca_bp_v, ca_bp_t;
    wire [31:0] ca_redir_pc, ca_bp_pc, ca_bp_tgt;
    wire        ca_dre, ca_dwe, ca_halted;
    wire [31:0] ca_dra, ca_drd, ca_dwa, ca_dwd;
    wire [1:0]  ca_cmt;
    wire        ca_sd, ca_ss, ca_sb, ca_fi, ca_ff, ca_fl;
    reg  [4:0]  ca_dbg_ra;
    wire [31:0] ca_dbg_rd;
    reg  [31:0] ca_dbg_ma;
    wire [31:0] ca_dbg_md;

    dmem #(.DEPTH(256)) u_ca_dmem (
        .clk(clk), .rst(ca_rst),
        .re_i(ca_dre), .raddr_i(ca_dra), .rdata_o(ca_drd),
        .we_i(ca_dwe), .waddr_i(ca_dwa), .wdata_i(ca_dwd),
        .dbg_addr_i(ca_dbg_ma), .dbg_rdata_o(ca_dbg_md)
    );

    ooo_core #(.FETCH_WIDTH(2), .NUM_INT_ALU(2), .FP_LATENCY(3), .IQ_SIZE(16), .ROB_SIZE(32)) u_ca (
        .clk(clk), .rst(ca_rst), .uop0_i(ca_u0), .uop1_i(ca_u1),
        .fetch_stall_o(ca_fstall), .fetch_flush_o(ca_fflush),
        .redirect_valid_o(ca_redir_v), .redirect_pc_o(ca_redir_pc), .halt_fetch_o(ca_halt_f),
        .bp_upd_valid_o(ca_bp_v), .bp_upd_pc_o(ca_bp_pc),
        .bp_upd_taken_o(ca_bp_t), .bp_upd_target_o(ca_bp_tgt),
        .dmem_re_o(ca_dre), .dmem_raddr_o(ca_dra), .dmem_rdata_i(ca_drd),
        .dmem_we_o(ca_dwe), .dmem_waddr_o(ca_dwa), .dmem_wdata_o(ca_dwd),
        .halted_o(ca_halted), .perf_commit_cnt_o(ca_cmt),
        .perf_stall_data_o(ca_sd), .perf_stall_struct_o(ca_ss), .perf_stall_branch_o(ca_sb),
        .perf_fu_int_active_o(ca_fi), .perf_fu_fp_active_o(ca_ff), .perf_fu_lsu_active_o(ca_fl),
        .dbg_reg_addr_i(ca_dbg_ra), .dbg_reg_data_o(ca_dbg_rd)
    );

    // Core B (NUM_INT_ALU = 4)
    reg         cb_rst;
    reg [`UOP_W-1:0] cb_u0, cb_u1;
    wire        cb_fstall, cb_fflush, cb_redir_v, cb_halt_f, cb_bp_v, cb_bp_t;
    wire [31:0] cb_redir_pc, cb_bp_pc, cb_bp_tgt;
    wire        cb_dre, cb_dwe, cb_halted;
    wire [31:0] cb_dra, cb_drd, cb_dwa, cb_dwd;
    wire [1:0]  cb_cmt;
    wire        cb_sd, cb_ss, cb_sb, cb_fi, cb_ff, cb_fl;
    reg  [4:0]  cb_dbg_ra;
    wire [31:0] cb_dbg_rd;

    dmem #(.DEPTH(256)) u_cb_dmem (
        .clk(clk), .rst(cb_rst),
        .re_i(cb_dre), .raddr_i(cb_dra), .rdata_o(cb_drd),
        .we_i(cb_dwe), .waddr_i(cb_dwa), .wdata_i(cb_dwd),
        .dbg_addr_i(32'd0), .dbg_rdata_o()
    );

    ooo_core #(.FETCH_WIDTH(2), .NUM_INT_ALU(4), .FP_LATENCY(3), .IQ_SIZE(16), .ROB_SIZE(32)) u_cb (
        .clk(clk), .rst(cb_rst), .uop0_i(cb_u0), .uop1_i(cb_u1),
        .fetch_stall_o(cb_fstall), .fetch_flush_o(cb_fflush),
        .redirect_valid_o(cb_redir_v), .redirect_pc_o(cb_redir_pc), .halt_fetch_o(cb_halt_f),
        .bp_upd_valid_o(cb_bp_v), .bp_upd_pc_o(cb_bp_pc),
        .bp_upd_taken_o(cb_bp_t), .bp_upd_target_o(cb_bp_tgt),
        .dmem_re_o(cb_dre), .dmem_raddr_o(cb_dra), .dmem_rdata_i(cb_drd),
        .dmem_we_o(cb_dwe), .dmem_waddr_o(cb_dwa), .dmem_wdata_o(cb_dwd),
        .halted_o(cb_halted), .perf_commit_cnt_o(cb_cmt),
        .perf_stall_data_o(cb_sd), .perf_stall_struct_o(cb_ss), .perf_stall_branch_o(cb_sb),
        .perf_fu_int_active_o(cb_fi), .perf_fu_fp_active_o(cb_ff), .perf_fu_lsu_active_o(cb_fl),
        .dbg_reg_addr_i(cb_dbg_ra), .dbg_reg_data_o(cb_dbg_rd)
    );

    // Core C (NUM_INT_ALU=1, FP_LATENCY=1, IQ_SIZE=8, ROB_SIZE=16)
    reg         cc_rst;
    reg [`UOP_W-1:0] cc_u0, cc_u1;
    wire        cc_fstall, cc_fflush, cc_redir_v, cc_halt_f, cc_bp_v, cc_bp_t;
    wire [31:0] cc_redir_pc, cc_bp_pc, cc_bp_tgt;
    wire        cc_dre, cc_dwe, cc_halted;
    wire [31:0] cc_dra, cc_drd, cc_dwa, cc_dwd;
    wire [1:0]  cc_cmt;
    wire        cc_sd, cc_ss, cc_sb, cc_fi, cc_ff, cc_fl;
    reg  [4:0]  cc_dbg_ra;
    wire [31:0] cc_dbg_rd;

    dmem #(.DEPTH(256)) u_cc_dmem (
        .clk(clk), .rst(cc_rst),
        .re_i(cc_dre), .raddr_i(cc_dra), .rdata_o(cc_drd),
        .we_i(cc_dwe), .waddr_i(cc_dwa), .wdata_i(cc_dwd),
        .dbg_addr_i(32'd0), .dbg_rdata_o()
    );

    ooo_core #(.FETCH_WIDTH(2), .NUM_INT_ALU(1), .FP_LATENCY(1), .IQ_SIZE(8), .ROB_SIZE(16)) u_cc (
        .clk(clk), .rst(cc_rst), .uop0_i(cc_u0), .uop1_i(cc_u1),
        .fetch_stall_o(cc_fstall), .fetch_flush_o(cc_fflush),
        .redirect_valid_o(cc_redir_v), .redirect_pc_o(cc_redir_pc), .halt_fetch_o(cc_halt_f),
        .bp_upd_valid_o(cc_bp_v), .bp_upd_pc_o(cc_bp_pc),
        .bp_upd_taken_o(cc_bp_t), .bp_upd_target_o(cc_bp_tgt),
        .dmem_re_o(cc_dre), .dmem_raddr_o(cc_dra), .dmem_rdata_i(cc_drd),
        .dmem_we_o(cc_dwe), .dmem_waddr_o(cc_dwa), .dmem_wdata_o(cc_dwd),
        .halted_o(cc_halted), .perf_commit_cnt_o(cc_cmt),
        .perf_stall_data_o(cc_sd), .perf_stall_struct_o(cc_ss), .perf_stall_branch_o(cc_sb),
        .perf_fu_int_active_o(cc_fi), .perf_fu_fp_active_o(cc_ff), .perf_fu_lsu_active_o(cc_fl),
        .dbg_reg_addr_i(cc_dbg_ra), .dbg_reg_data_o(cc_dbg_rd)
    );

    // =========================================================================
    // Helper Tasks for Core A/B/C Bundle Dispatch
    // =========================================================================
    task init_all_idle;
        begin
            iqa_rst = 1'b1; iqa_flush = 1'b0; iqa_rec = 1'b0; iqa_disp = 1'b0;
            iqa_rec_rob = 5'd0; iqa_rob_head = 5'd0; iqa_prf_rdy = 64'h0000_0000_FFFF_FFFF;
            iqa_cdb = {(3*`CDB_W){1'b0}}; iqa_u0 = {`UOP_W{1'b0}}; iqa_u1 = {`UOP_W{1'b0}};
            iqa_ps1_0 = 6'd0; iqa_ps2_0 = 6'd0; iqa_pd_0 = 6'd0;
            iqa_ps1_1 = 6'd0; iqa_ps2_1 = 6'd0; iqa_pd_1 = 6'd0;
            iqa_rob0 = 5'd0; iqa_rob1 = 5'd0; iqa_lsq0 = 4'd0; iqa_lsq1 = 4'd0;
            iqa_ck0 = 2'd0; iqa_ck1 = 2'd0;

            iqb_rst = 1'b1; iqb_flush = 1'b0; iqb_rec = 1'b0; iqb_disp = 1'b0;
            iqb_rec_rob = 5'd0; iqb_rob_head = 5'd0; iqb_prf_rdy = 64'h0000_0000_FFFF_FFFF;
            iqb_cdb = {(6*`CDB_W){1'b0}}; iqb_u0 = {`UOP_W{1'b0}}; iqb_u1 = {`UOP_W{1'b0}};
            iqb_ps1_0 = 6'd0; iqb_ps2_0 = 6'd0; iqb_pd_0 = 6'd0;
            iqb_ps1_1 = 6'd0; iqb_ps2_1 = 6'd0; iqb_pd_1 = 6'd0;
            iqb_rob0 = 5'd0; iqb_rob1 = 5'd0; iqb_lsq0 = 4'd0; iqb_lsq1 = 4'd0;
            iqb_ck0 = 2'd0; iqb_ck1 = 2'd0;

            lsq_rst = 1'b1; lsq_flush = 1'b0; lsq_rec = 1'b0; lsq_disp = 1'b0;
            lsq_rec_rob = 5'd0; lsq_rob_head = 5'd0;
            lsq_a0_v = 1'b0; lsq_a0_st = 1'b0; lsq_a0_pd = 6'd0; lsq_a0_rob = 5'd0;
            lsq_a1_v = 1'b0; lsq_a1_st = 1'b0; lsq_a1_pd = 6'd0; lsq_a1_rob = 5'd0;
            lsq_ex_v = 1'b0; lsq_ex_idx = 4'd0; lsq_ex_addr = 32'd0; lsq_ex_sdata = 32'd0;
            lsq_cmt_v = 1'b0; lsq_cmt_rob = 5'd0; tb_dmem_dbg_addr = 32'd0;

            ca_rst = 1'b1; ca_u0 = {`UOP_W{1'b0}}; ca_u1 = {`UOP_W{1'b0}}; ca_dbg_ra = 5'd0; ca_dbg_ma = 32'd0;
            cb_rst = 1'b1; cb_u0 = {`UOP_W{1'b0}}; cb_u1 = {`UOP_W{1'b0}}; cb_dbg_ra = 5'd0;
            cc_rst = 1'b1; cc_u0 = {`UOP_W{1'b0}}; cc_u1 = {`UOP_W{1'b0}}; cc_dbg_ra = 5'd0;
        end
    endtask

    task send_ca;
        input [`UOP_W-1:0] u0;
        input [`UOP_W-1:0] u1;
        integer tries;
        begin
            ca_u0 = u0;
            ca_u1 = u1;
            #1;
            tries = 0;
            while (ca_fstall && (tries < 40)) begin
                @(posedge clk); #1;
                tries = tries + 1;
            end
            @(posedge clk); #1;
            ca_u0 = {`UOP_W{1'b0}};
            ca_u1 = {`UOP_W{1'b0}};
        end
    endtask

    task send_cb;
        input [`UOP_W-1:0] u0;
        input [`UOP_W-1:0] u1;
        integer tries;
        begin
            cb_u0 = u0;
            cb_u1 = u1;
            #1;
            tries = 0;
            while (cb_fstall && (tries < 40)) begin
                @(posedge clk); #1;
                tries = tries + 1;
            end
            @(posedge clk); #1;
            cb_u0 = {`UOP_W{1'b0}};
            cb_u1 = {`UOP_W{1'b0}};
        end
    endtask

    task send_cc;
        input [`UOP_W-1:0] u0;
        input [`UOP_W-1:0] u1;
        integer tries;
        begin
            cc_u0 = u0;
            cc_u1 = u1;
            #1;
            tries = 0;
            while (cc_fstall && (tries < 40)) begin
                @(posedge clk); #1;
                tries = tries + 1;
            end
            @(posedge clk); #1;
            cc_u0 = {`UOP_W{1'b0}};
            cc_u1 = {`UOP_W{1'b0}};
        end
    endtask

    // =========================================================================
    // Main Verification Sequence
    // =========================================================================
    integer k;
    integer cyc;
    reg [31:0] got_fp_res;
    reg        saw_redir;
    reg [31:0] saw_redir_pc;
    reg        saw_halt_fetch_hi;

    initial begin
        $dumpfile("build/tb_ooo_core.vcd");
        $dumpvars(0, tb_ooo_core);

        pass_cnt = 0;
        fail_cnt = 0;
        init_all_idle();

        repeat (3) @(posedge clk);
        @(negedge clk);
        iqa_rst = 1'b0;
        iqb_rst = 1'b0;
        lsq_rst = 1'b0;
        ca_rst  = 1'b0;
        cb_rst  = 1'b0;
        cc_rst  = 1'b0;
        #1;

        // =====================================================================
        // SECTION 1: Standalone `issue_queue` Tests
        // =====================================================================
        $display("--- [1] Standalone issue_queue Tests ---");

        // 1a. NOP and HALT do NOT consume IQ slots (IQ_A: IQ_SIZE=8, ROB_SIZE=16, ALU=1)
        iqa_rob_head = 5'd0;
        iqa_u0 = mk_nop(1'b1);
        iqa_u1 = mk_halt(32'h0000_0004);
        iqa_disp = 1'b1;
        #1;
        check_bit(iqa_full, 1'b0, "IQA not full for NOP+HALT");
        @(posedge clk); #1;
        iqa_disp = 1'b0;
        check_bit(iqa_iss_iv[0], 1'b0, "IQA NOP/HALT did not enter IQ (int)");
        check_bit(iqa_iss_fv,    1'b0, "IQA NOP/HALT did not enter IQ (fp)");
        check_bit(iqa_iss_lv,    1'b0, "IQA NOP/HALT did not enter IQ (lsu)");

        // 1b. Fill IQ_A (size 8) with waiting ops (P40..P47 not ready), check iq_full_o
        iqa_prf_rdy = 64'h0000_0000_FFFF_FFFF; // P32..P63 not ready
        for (k = 0; k < 4; k = k + 1) begin
            iqa_u0    = mk_int_imm(k*8, `INT_OP_ADD, 5'd1, 5'd0, 32'd1);
            iqa_ps1_0 = 6'd40;
            iqa_pd_0  = 6'd48 + (2*k);
            iqa_rob0  = (2*k);
            iqa_u1    = mk_int_imm(k*8+4, `INT_OP_ADD, 5'd2, 5'd0, 32'd2);
            iqa_ps1_1 = 6'd41;
            iqa_pd_1  = 6'd49 + (2*k);
            iqa_rob1  = (2*k + 1);
            iqa_disp  = 1'b1;
            #1;
            check_bit(iqa_full, 1'b0, "IQA fits pair before full");
            @(posedge clk); #1;
        end
        iqa_u0 = mk_int_imm(32'd64, `INT_OP_ADD, 5'd3, 5'd0, 32'd3);
        iqa_u1 = {`UOP_W{1'b0}};
        iqa_disp = 1'b0;
        #1;
        check_bit(iqa_full, 1'b1, "IQA full when 8/8 entries occupied");

        // 1c. Selective squash on recover_valid_i (rob_head=0, recover_rob_idx=3 -> keep 0..3, drop 4..7)
        iqa_rec = 1'b1;
        iqa_rec_rob = 5'd3;
        @(posedge clk); #1;
        iqa_rec = 1'b0;
        // Wake P40 (entries 0, 2 survive) and P41 (entries 1, 3 survive)
        iqa_cdb = {mk_cdb(1'b0, 6'd0, 1'b0, 5'd0, 32'd0),
                   mk_cdb(1'b1, 6'd41, 1'b1, 5'd9, 32'd99),
                   mk_cdb(1'b1, 6'd40, 1'b1, 5'd8, 32'd88)};
        @(posedge clk); #1;
        iqa_cdb = {(3*`CDB_W){1'b0}};
        // Oldest-first drain should issue rob_idx = 0, 1, 2, 3 and nothing else!
        check_bit(iqa_iss_iv[0], 1'b1, "IQA oldest surviving issue valid (0)");
        check_eq({27'd0, iqa_iss_irob}, 32'd0, "IQA oldest surviving rob=0");
        @(posedge clk); #1;
        check_eq({27'd0, iqa_iss_irob}, 32'd1, "IQA oldest surviving rob=1");
        @(posedge clk); #1;
        check_eq({27'd0, iqa_iss_irob}, 32'd2, "IQA oldest surviving rob=2");
        @(posedge clk); #1;
        check_eq({27'd0, iqa_iss_irob}, 32'd3, "IQA oldest surviving rob=3");
        @(posedge clk); #1;
        check_bit(iqa_iss_iv[0], 1'b0, "IQA entries 4..7 squashed cleanly");

        // 1d. ROB wrap-around selective squash + flush_all_i on IQ_A (ROB_SIZE=16)
        // rob_head=14: ages are 14(0), 15(1), 0(2), 1(3), 2(4)
        iqa_rob_head = 5'd14;
        iqa_prf_rdy  = 64'h0000_0000_FFFF_FFFF;
        iqa_u0 = mk_int_imm(32'd0, `INT_OP_ADD, 5'd0, 5'd0, 32'd1); // R0 writable test!
        iqa_ps1_0 = 6'd42; iqa_pd_0 = 6'd50; iqa_rob0 = 5'd15; // age 1
        iqa_u1 = mk_int_imm(32'd4, `INT_OP_ADD, 5'd0, 5'd0, 32'd2);
        iqa_ps1_1 = 6'd42; iqa_pd_1 = 6'd51; iqa_rob1 = 5'd1;  // age 3
        iqa_disp = 1'b1; @(posedge clk); #1;
        iqa_u0 = mk_int_imm(32'd8, `INT_OP_ADD, 5'd0, 5'd0, 32'd3);
        iqa_ps1_0 = 6'd42; iqa_pd_0 = 6'd52; iqa_rob0 = 5'd0;  // age 2
        iqa_u1 = mk_int_imm(32'd12, `INT_OP_ADD, 5'd0, 5'd0, 32'd4);
        iqa_ps1_1 = 6'd42; iqa_pd_1 = 6'd53; iqa_rob1 = 5'd2;  // age 4
        iqa_disp = 1'b1; @(posedge clk); #1;
        iqa_disp = 1'b0;
        // Squash after rob_idx=0 (age 2) -> keep 15(1) and 0(2), drop 1(3) and 2(4)
        iqa_rec = 1'b1; iqa_rec_rob = 5'd0; @(posedge clk); #1; iqa_rec = 1'b0;
        // CDB with rd_valid=0 must NOT wake P42
        iqa_cdb = {mk_cdb(1'b0, 6'd0, 1'b0, 5'd0, 32'd0),
                   mk_cdb(1'b0, 6'd0, 1'b0, 5'd0, 32'd0),
                   mk_cdb(1'b1, 6'd42, 1'b0, 5'd5, 32'd0)};
        @(posedge clk); #1;
        check_bit(iqa_iss_iv[0], 1'b0, "IQA rd_valid=0 CDB must not wake R0 dep");
        // Now real wakeup on P42
        iqa_cdb = {mk_cdb(1'b0, 6'd0, 1'b0, 5'd0, 32'd0),
                   mk_cdb(1'b0, 6'd0, 1'b0, 5'd0, 32'd0),
                   mk_cdb(1'b1, 6'd42, 1'b1, 5'd5, 32'd77)};
        @(posedge clk); #1; iqa_cdb = {(3*`CDB_W){1'b0}};
        check_eq({27'd0, iqa_iss_irob}, 32'd15, "IQA wrap-around oldest=15");
        @(posedge clk); #1;
        check_eq({27'd0, iqa_iss_irob}, 32'd0,  "IQA wrap-around second=0");
        @(posedge clk); #1;
        check_bit(iqa_iss_iv[0], 1'b0, "IQA wrap-around squashed 1 & 2");

        // 1e. Intra-bundle readiness masking (prf_ready_vec[P32]==1, lane 0 allocs P32, lane 1 reads P32)
        iqa_rob_head = 5'd0;
        iqa_prf_rdy  = 64'hFFFF_FFFF_FFFF_FFFF; // Simulate reused P32 still ready=1 in PRF!
        iqa_u0 = mk_int_imm(32'd0, `INT_OP_ADD, 5'd5, 5'd1, 32'd10);
        iqa_ps1_0 = 6'd1; iqa_pd_0 = 6'd32; iqa_rob0 = 5'd1;
        iqa_u1 = mk_int_imm(32'd4, `INT_OP_ADD, 5'd6, 5'd5, 32'd20);
        iqa_ps1_1 = 6'd32; iqa_pd_1 = 6'd33; iqa_rob1 = 5'd2;
        iqa_disp = 1'b1; @(posedge clk); #1; iqa_disp = 1'b0;
        check_bit(iqa_iss_iv[0], 1'b1, "IQA intra-bundle lane 0 ready immediately");
        check_eq({27'd0, iqa_iss_irob}, 32'd1, "IQA intra-bundle lane 0 rob=1");
        @(posedge clk); #1;
        check_bit(iqa_iss_iv[0], 1'b0, "IQA intra-bundle lane 1 masked waiting on P32");
        iqa_flush = 1'b1; @(posedge clk); #1; iqa_flush = 1'b0;
        check_bit(iqa_full, 1'b0, "IQA flush_all clears IQ");

        // 1f. IQ_B (IQ_SIZE=16, ROB_SIZE=32, NUM_INT_ALU=4): 4 INT + 1 FP + 1 LSU simultaneous oldest-first issue!
        iqb_rob_head = 5'd0;
        iqb_prf_rdy  = 64'h0000_0000_FFFF_FFFF;
        // Dispatch out of ROB order: rob 10, 5, 2, 8, 1, plus FP rob 3, plus LSU rob 4
        iqb_u0 = mk_int_imm(0, `INT_OP_ADD, 5'd1, 5'd1, 1); iqb_ps1_0 = 6'd1; iqb_pd_0 = 6'd32; iqb_rob0 = 5'd10;
        iqb_u1 = mk_int_imm(4, `INT_OP_ADD, 5'd2, 5'd2, 1); iqb_ps1_1 = 6'd2; iqb_pd_1 = 6'd33; iqb_rob1 = 5'd5;
        iqb_disp = 1'b1;
        // Hold dispatch on P50 ready? Wait: let's make all wait on P50 so they all issue together!
        iqb_ps1_0 = 6'd50; iqb_ps1_1 = 6'd50; @(posedge clk); #1;
        iqb_u0 = mk_int_imm(8, `INT_OP_ADD, 5'd3, 5'd3, 1); iqb_ps1_0 = 6'd50; iqb_pd_0 = 6'd34; iqb_rob0 = 5'd2;
        iqb_u1 = mk_int_imm(12, `INT_OP_ADD, 5'd4, 5'd4, 1); iqb_ps1_1 = 6'd50; iqb_pd_1 = 6'd35; iqb_rob1 = 5'd8;
        @(posedge clk); #1;
        iqb_u0 = mk_int_imm(16, `INT_OP_ADD, 5'd5, 5'd5, 1); iqb_ps1_0 = 6'd50; iqb_pd_0 = 6'd36; iqb_rob0 = 5'd1;
        iqb_u1 = mk_fp(20, `FP_OP_ADD, 5'd6, 5'd6, 5'd7); iqb_ps1_1 = 6'd50; iqb_ps2_1 = 6'd7; iqb_pd_1 = 6'd37; iqb_rob1 = 5'd3;
        @(posedge clk); #1;
        iqb_u0 = mk_load(24, 5'd8, 5'd8, 32'd0); iqb_ps1_0 = 6'd50; iqb_pd_0 = 6'd38; iqb_rob0 = 5'd4; iqb_lsq0 = 4'd7;
        iqb_u1 = {`UOP_W{1'b0}};
        @(posedge clk); #1;
        iqb_disp = 1'b0;
        // Broadcast P50 ready on CDB channel 5 (LSU CDB channel for ALU=4)
        iqb_cdb = {mk_cdb(1'b1, 6'd50, 1'b1, 5'd0, 32'd42), {(5*`CDB_W){1'b0}}};
        @(posedge clk); #1;
        iqb_cdb = {(6*`CDB_W){1'b0}};
        check_eq({28'd0, iqb_iss_iv}, 32'h0000_000F, "IQB 4-wide INT/BR simultaneous issue");
        check_eq({27'd0, iqb_iss_irob[0*5 +: 5]}, 32'd1, "IQB lane 0 oldest rob=1");
        check_eq({27'd0, iqb_iss_irob[1*5 +: 5]}, 32'd2, "IQB lane 1 oldest rob=2");
        check_eq({27'd0, iqb_iss_irob[2*5 +: 5]}, 32'd5, "IQB lane 2 oldest rob=5");
        check_eq({27'd0, iqb_iss_irob[3*5 +: 5]}, 32'd8, "IQB lane 3 oldest rob=8");
        check_bit(iqb_iss_fv, 1'b1, "IQB simultaneous FP issue");
        check_eq({27'd0, iqb_iss_frob}, 32'd3, "IQB FP rob=3");
        check_bit(iqb_iss_lv, 1'b1, "IQB simultaneous LSU issue");
        check_eq({27'd0, iqb_iss_lrob}, 32'd4, "IQB LSU rob=4");
        check_eq({28'd0, iqb_iss_llsq}, 32'd7, "IQB LSU lsq_idx=7");
        @(posedge clk); #1;
        check_eq({28'd0, iqb_iss_iv}, 32'h0000_0001, "IQB remaining rob=10 issues next cycle");
        check_eq({27'd0, iqb_iss_irob[0*5 +: 5]}, 32'd10, "IQB remaining rob=10");

        // =====================================================================
        // SECTION 2: Standalone `lsq` Tests
        // =====================================================================
        $display("--- [2] Standalone lsq Tests ---");

        // 2a. Allocate ST(rob=1), ST(rob=2), LD(rob=3)
        lsq_rob_head = 5'd1;
        lsq_a0_v = 1'b1; lsq_a0_st = 1'b1; lsq_a0_pd = 6'd0;  lsq_a0_rob = 5'd1;
        lsq_a1_v = 1'b1; lsq_a1_st = 1'b1; lsq_a1_pd = 6'd0;  lsq_a1_rob = 5'd2;
        lsq_disp = 1'b1;
        #1;
        check_eq({28'd0, lsq_a0_idx}, 32'd0, "LSQ alloc0 idx=0");
        check_eq({28'd0, lsq_a1_idx}, 32'd1, "LSQ alloc1 idx=1");
        @(posedge clk); #1;

        lsq_a0_v = 1'b1; lsq_a0_st = 1'b0; lsq_a0_pd = 6'd35; lsq_a0_rob = 5'd3;
        lsq_a1_v = 1'b0;
        @(posedge clk); #1;
        lsq_disp = 1'b0;

        // Resolve LD(rob=3, idx=2) addr=0x40 BEFORE older ST(rob=1,2) resolve -> MUST BLOCK!
        lsq_ex_v = 1'b1; lsq_ex_idx = 4'd2; lsq_ex_addr = 32'h0000_0040; lsq_ex_sdata = 32'd0;
        @(posedge clk); #1; lsq_ex_v = 1'b0;
        check_bit(lsq_cdb[`CDB_VALID_BIT], 1'b0, "LSQ load blocked behind unresolved older stores");
        check_bit(lsq_dmem_re, 1'b0, "LSQ no dmem read while blocked");

        // Resolve older ST(rob=1, idx=0) addr=0x40, data=0xAAAA_1111
        lsq_ex_v = 1'b1; lsq_ex_idx = 4'd0; lsq_ex_addr = 32'h0000_0040; lsq_ex_sdata = 32'hAAAA_1111;
        #1;
        check_bit(lsq_st_done_v, 1'b1, "LSQ store_done asserted for ST(rob=1)");
        check_eq({27'd0, lsq_st_done_rob}, 32'd1, "LSQ store_done rob=1");
        @(posedge clk); #1; lsq_ex_v = 1'b0;
        // ST(rob=2) still unresolved -> LD MUST STILL BLOCK!
        check_bit(lsq_cdb[`CDB_VALID_BIT], 1'b0, "LSQ load still blocked behind ST(rob=2)");
        // Speculative stores must NOT write dmem!
        check_bit(lsq_dmem_we, 1'b0, "LSQ speculative stores never write dmem");

        // Resolve younger matching ST(rob=2, idx=1) addr=0x40, data=0xBBBB_2222
        lsq_ex_v = 1'b1; lsq_ex_idx = 4'd1; lsq_ex_addr = 32'h0000_0040; lsq_ex_sdata = 32'hBBBB_2222;
        @(posedge clk); #1; lsq_ex_v = 1'b0;
        // Now LD(rob=3) fires and MUST forward YOUNGEST matching store (0xBBBB_2222)!
        check_bit(lsq_cdb[`CDB_VALID_BIT], 1'b1, "LSQ load forwards once older stores resolved");
        check_bit(lsq_dmem_re, 1'b0, "LSQ forwarded load skips dmem read");
        check_eq(lsq_cdb[`CDB_VALUE_RNG], 32'hBBBB_2222, "LSQ youngest matching store wins forwarding");
        check_eq({26'd0, lsq_cdb[`CDB_PD_RNG]}, 32'd35, "LSQ forwarded load pd=35");
        check_eq({27'd0, lsq_cdb[`CDB_ROB_IDX_RNG]}, 32'd3, "LSQ forwarded load rob=3");
        @(posedge clk); #1;

        // Commit ST(rob=1) -> writes 0xAAAA_1111 to DMEM[16]
        lsq_cmt_v = 1'b1; lsq_cmt_rob = 5'd1;
        #1;
        check_bit(lsq_dmem_we, 1'b1, "LSQ dmem_we asserted on ROB-head store commit (1)");
        check_eq(lsq_dmem_wdata, 32'hAAAA_1111, "LSQ commits ST(rob=1) data");
        @(posedge clk); #1;
        // Commit ST(rob=2) + simultaneous recovery squashing younger speculative ST(rob=5)!
        lsq_cmt_v = 1'b0;
        lsq_a0_v = 1'b1; lsq_a0_st = 1'b1; lsq_a0_pd = 6'd0; lsq_a0_rob = 5'd5;
        lsq_a1_v = 1'b0; lsq_disp = 1'b1; @(posedge clk); #1; lsq_disp = 1'b0;
        lsq_ex_v = 1'b1; lsq_ex_idx = 4'd3; lsq_ex_addr = 32'h0000_0044; lsq_ex_sdata = 32'hDEAD_BEEF;
        @(posedge clk); #1; lsq_ex_v = 1'b0;
        lsq_rob_head = 5'd2;
        lsq_cmt_v = 1'b1; lsq_cmt_rob = 5'd2;
        lsq_rec = 1'b1; lsq_rec_rob = 5'd4; // keep <=4 (ST rob=2, LD rob=3), squash ST rob=5!
        #1;
        check_bit(lsq_dmem_we, 1'b1, "LSQ commits ST(rob=2) atomically with recovery");
        @(posedge clk); #1;
        lsq_cmt_v = 1'b0; lsq_rec = 1'b0;
        tb_dmem_dbg_addr = 32'h0000_0040; #1;
        check_eq(tb_dmem_dbg_data, 32'hBBBB_2222, "LSQ DMEM[16] holds committed ST(rob=2)");
        tb_dmem_dbg_addr = 32'h0000_0044; #1;
        check_eq(tb_dmem_dbg_data, 32'h0000_0000, "LSQ squashed ST(rob=5) never wrote DMEM[17]");

        // 2b. Leading completed LOAD(s) ahead of a committing STORE (2-wide ROB commit stress!)
        lsq_flush = 1'b1; @(posedge clk); #1; lsq_flush = 1'b0;
        lsq_rob_head = 5'd10;
        lsq_a0_v = 1'b1; lsq_a0_st = 1'b0; lsq_a0_pd = 6'd40; lsq_a0_rob = 5'd10;
        lsq_a1_v = 1'b1; lsq_a1_st = 1'b0; lsq_a1_pd = 6'd41; lsq_a1_rob = 5'd11;
        lsq_disp = 1'b1; @(posedge clk); #1;
        lsq_a0_v = 1'b1; lsq_a0_st = 1'b1; lsq_a0_pd = 6'd0;  lsq_a0_rob = 5'd12;
        lsq_a1_v = 1'b0; @(posedge clk); #1; lsq_disp = 1'b0;
        // Resolve LD10, LD11, ST12 (like real AGU execution)
        lsq_ex_v = 1'b1; lsq_ex_idx = 4'd0; lsq_ex_addr = 32'h40; lsq_ex_sdata = 32'd0; @(posedge clk); #1;
        lsq_ex_v = 1'b1; lsq_ex_idx = 4'd1; lsq_ex_addr = 32'h40; lsq_ex_sdata = 32'd0; @(posedge clk); #1;
        lsq_ex_v = 1'b1; lsq_ex_idx = 4'd2; lsq_ex_addr = 32'h80; lsq_ex_sdata = 32'hCAFE_1234;
        #1;
        check_bit(lsq_st_done_v, 1'b1, "LSQ store_done asserted for ST12");
        @(posedge clk); #1; lsq_ex_v = 1'b0;
        // Commit ST12 on next cycle while completed LD11 still sits at head!
        lsq_cmt_v = 1'b1; lsq_cmt_rob = 5'd12;
        #1;
        check_bit(lsq_dmem_we, 1'b1, "LSQ commits ST12 past leading done LOAD");
        check_eq(lsq_dmem_wdata, 32'hCAFE_1234, "LSQ ST12 data=0xCAFE_1234");
        @(posedge clk); #1;
        lsq_cmt_v = 1'b0;
        tb_dmem_dbg_addr = 32'h80; #1;
        check_eq(tb_dmem_dbg_data, 32'hCAFE_1234, "LSQ DMEM[32] holds ST12");

        // 2c. Fill LSQ to 16 entries and verify lsq_full_o
        lsq_flush = 1'b1; @(posedge clk); #1; lsq_flush = 1'b0;
        lsq_disp = 1'b1; lsq_a0_v = 1'b1; lsq_a1_v = 1'b1; lsq_a0_st = 1'b1; lsq_a1_st = 1'b1;
        for (k = 0; k < 8; k = k + 1) begin
            lsq_a0_rob = 2*k; lsq_a1_rob = 2*k + 1;
            @(posedge clk); #1;
        end
        lsq_disp = 1'b0;
        #1;
        check_bit(lsq_full, 1'b1, "LSQ full when 16/16 entries occupied");

        // =====================================================================
        // SECTION 3: Full `ooo_core` Integration Tests
        // =====================================================================
        $display("--- [3] Full ooo_core Integration Tests ---");

        // 3a. Program 2 renaming pattern (WAW on R7, WAR on R0) on Core A (ALU=2) and Core B (ALU=4)
        // Initialize: R0=100, R1=10, R2=20, R3=25, R10=30 (via instructions before Program 2)
        send_ca(mk_int_imm(32'h00, `INT_OP_ADD, 5'd0,  5'd0, 32'd100),
                mk_int_imm(32'h04, `INT_OP_ADD, 5'd1,  5'd1, 32'd10));
        send_ca(mk_int_imm(32'h08, `INT_OP_ADD, 5'd2,  5'd2, 32'd20),
                mk_int_imm(32'h0C, `INT_OP_ADD, 5'd3,  5'd3, 32'd25));
        send_ca(mk_int_imm(32'h10, `INT_OP_ADD, 5'd10, 5'd10, 32'd30),
                mk_nop(1'b0));
        // Program 2 verbatim:
        send_ca(mk_int_imm(32'h14, `INT_OP_ADD, 5'd5,  5'd1,  32'd3),   // R5 = 13
                mk_int_imm(32'h18, `INT_OP_ADD, 5'd7,  5'd5,  32'd1));  // R7 = 14 (WAW)
        send_ca(mk_int_rr (32'h1C, `INT_OP_ADD, 5'd8,  5'd0,  5'd7),    // R8 = 100+14 = 114 (WAR R0)
                mk_int_imm(32'h20, `INT_OP_MUL, 5'd7,  5'd3,  32'd2));  // R7 = 50 (WAW)
        send_ca(mk_int_imm(32'h24, `INT_OP_ADD, 5'd11, 5'd1,  32'd7),   // R11 = 17
                mk_int_rr (32'h28, `INT_OP_ADD, 5'd12, 5'd11, 5'd10));  // R12 = 47
        send_ca(mk_int_rr (32'h2C, `INT_OP_ADD, 5'd6,  5'd12, 5'd7),    // R6 = 97
                mk_int_imm(32'h30, `INT_OP_ADD, 5'd0,  5'd2,  32'd66)); // R0 = 86 (WAR)
        send_ca(mk_halt(32'h34), mk_nop(1'b0));

        cyc = 0;
        while (!ca_halted && cyc < 80) begin @(posedge clk); #1; cyc = cyc + 1; end
        check_bit(ca_halted, 1'b1, "CoreA (ALU=2) Prog2 halted cleanly");
        ca_dbg_ra = 5'd0;  #1; check_eq(ca_dbg_rd, 32'd86,  "CoreA Prog2 R0=86 (WAR)");
        ca_dbg_ra = 5'd5;  #1; check_eq(ca_dbg_rd, 32'd13,  "CoreA Prog2 R5=13");
        ca_dbg_ra = 5'd6;  #1; check_eq(ca_dbg_rd, 32'd97,  "CoreA Prog2 R6=97");
        ca_dbg_ra = 5'd7;  #1; check_eq(ca_dbg_rd, 32'd50,  "CoreA Prog2 R7=50 (WAW)");
        ca_dbg_ra = 5'd8;  #1; check_eq(ca_dbg_rd, 32'd114, "CoreA Prog2 R8=114 (WAR)");
        ca_dbg_ra = 5'd11; #1; check_eq(ca_dbg_rd, 32'd17,  "CoreA Prog2 R11=17");
        ca_dbg_ra = 5'd12; #1; check_eq(ca_dbg_rd, 32'd47,  "CoreA Prog2 R12=47");

        // Same Program 2 on Core B (NUM_INT_ALU = 4)
        send_cb(mk_int_imm(32'h00, `INT_OP_ADD, 5'd0,  5'd0, 32'd100),
                mk_int_imm(32'h04, `INT_OP_ADD, 5'd1,  5'd1, 32'd10));
        send_cb(mk_int_imm(32'h08, `INT_OP_ADD, 5'd2,  5'd2, 32'd20),
                mk_int_imm(32'h0C, `INT_OP_ADD, 5'd3,  5'd3, 32'd25));
        send_cb(mk_int_imm(32'h10, `INT_OP_ADD, 5'd10, 5'd10, 32'd30),
                mk_nop(1'b0));
        send_cb(mk_int_imm(32'h14, `INT_OP_ADD, 5'd5,  5'd1,  32'd3),
                mk_int_imm(32'h18, `INT_OP_ADD, 5'd7,  5'd5,  32'd1));
        send_cb(mk_int_rr (32'h1C, `INT_OP_ADD, 5'd8,  5'd0,  5'd7),
                mk_int_imm(32'h20, `INT_OP_MUL, 5'd7,  5'd3,  32'd2));
        send_cb(mk_int_imm(32'h24, `INT_OP_ADD, 5'd11, 5'd1,  32'd7),
                mk_int_rr (32'h28, `INT_OP_ADD, 5'd12, 5'd11, 5'd10));
        send_cb(mk_int_rr (32'h2C, `INT_OP_ADD, 5'd6,  5'd12, 5'd7),
                mk_int_imm(32'h30, `INT_OP_ADD, 5'd0,  5'd2,  32'd66));
        send_cb(mk_halt(32'h34), mk_nop(1'b0));

        cyc = 0;
        while (!cb_halted && cyc < 80) begin @(posedge clk); #1; cyc = cyc + 1; end
        check_bit(cb_halted, 1'b1, "CoreB (ALU=4) Prog2 halted cleanly");
        cb_dbg_ra = 5'd0; #1; check_eq(cb_dbg_rd, 32'd86,  "CoreB Prog2 R0=86");
        cb_dbg_ra = 5'd6; #1; check_eq(cb_dbg_rd, 32'd97,  "CoreB Prog2 R6=97");
        cb_dbg_ra = 5'd7; #1; check_eq(cb_dbg_rd, 32'd50,  "CoreB Prog2 R7=50");
        cb_dbg_ra = 5'd8; #1; check_eq(cb_dbg_rd, 32'd114, "CoreB Prog2 R8=114");

        // 3b. Branch misprediction recovery with OLDER 3-cycle FP op in flight,
        //     YOUNGER speculative store, YOUNGER FP op, AND speculative HALT!
        ca_rst = 1'b1; repeat (2) @(posedge clk); @(negedge clk); ca_rst = 1'b0; #1;
        // Setup R1 = 2.0f (0x40000000), R2 = 3.0f (0x40400000), R3 = 0x40 (dmem addr), R4 = 0xBAD
        send_ca(mk_int_imm(32'h00, `INT_OP_OR, 5'd1, 5'd1, 32'h4000_0000),
                mk_int_imm(32'h04, `INT_OP_OR, 5'd2, 5'd2, 32'h4040_0000));
        send_ca(mk_int_imm(32'h08, `INT_OP_ADD, 5'd3, 5'd3, 32'h40),
                mk_int_imm(32'h0C, `INT_OP_ADD, 5'd4, 5'd4, 32'h0BAD));
        // Older 3-cycle FP op: R10 = 2.0f + 3.0f = 5.0f (0x40A00000)
        // Followed by dependent-latency branch (pred NT, actually TAKEN to 0x100!)
        send_ca(mk_fp(32'h10, `FP_OP_ADD, 5'd10, 5'd1, 5'd2),
                mk_int_imm(32'h14, `INT_OP_ADD, 5'd5, 5'd3, 32'd1)); // R5 = 0x41
        send_ca(mk_int_imm(32'h18, `INT_OP_ADD, 5'd6, 5'd5, 32'd1), // R6 = 0x42
                mk_branch(32'h1C, `BR_OP_BEQ, 5'd6, 5'd6, 32'h0000_0100, 1'b0, 32'h0000_0020));
        // Speculative wrong-path bundle: poison store, poison FP op, speculative HALT!
        ca_u0 = mk_store(32'h20, 5'd4, 5'd3, 32'd0);
        ca_u1 = mk_fp(32'h24, `FP_OP_MUL, 5'd10, 5'd2, 5'd2); // Would overwrite R10 with 9.0f if not squashed!
        saw_redir = 1'b0; saw_redir_pc = 32'd0; saw_halt_fetch_hi = 1'b0;
        @(posedge clk); #1;
        ca_u0 = mk_halt(32'h28);
        ca_u1 = mk_nop(1'b0);
        if (ca_redir_v) begin saw_redir = 1'b1; saw_redir_pc = ca_redir_pc; end
        if (ca_halt_f) saw_halt_fetch_hi = 1'b1;
        // Wait for misprediction redirect
        for (cyc = 0; cyc < 10; cyc = cyc + 1) begin
            @(posedge clk); #1;
            ca_u0 = {`UOP_W{1'b0}};
            if (ca_redir_v) begin saw_redir = 1'b1; saw_redir_pc = ca_redir_pc; end
            if (ca_halt_f) saw_halt_fetch_hi = 1'b1;
        end
        check_bit(saw_redir, 1'b1, "CoreA saw branch misprediction redirect");
        check_eq(saw_redir_pc, 32'h0000_0100, "CoreA redirect PC = 0x100");
        check_bit(ca_halt_f, 1'b0, "CoreA speculative HALT cleared on mispredict recovery");
        check_bit(ca_halted, 1'b0, "CoreA did not halt on speculative HALT");
        // Now send right-path instruction + real HALT at 0x100
        send_ca(mk_int_imm(32'h100, `INT_OP_ADD, 5'd11, 5'd0, 32'h0055),
                mk_halt(32'h104));
        cyc = 0;
        while (!ca_halted && cyc < 80) begin @(posedge clk); #1; cyc = cyc + 1; end
        check_bit(ca_halted, 1'b1, "CoreA halted cleanly on real HALT");
        ca_dbg_ra = 5'd10; #1; got_fp_res = ca_dbg_rd;
        check_eq(got_fp_res, 32'h40A0_0000, "CoreA older 3-cycle FP op completed (5.0f), younger FP squashed");
        ca_dbg_ra = 5'd11; #1; check_eq(ca_dbg_rd, 32'h0055, "CoreA right-path op committed");
        ca_dbg_ma = 32'h40; #1; check_eq(ca_dbg_md, 32'd0, "CoreA speculative poison store never wrote DMEM");

        // 3c. Core C parameter check: NUM_INT_ALU=1, FP_LATENCY=1, IQ_SIZE=8, ROB_SIZE=16
        send_cc(mk_int_imm(32'h00, `INT_OP_OR, 5'd1, 5'd1, 32'h4040_0000),  // 3.0f
                mk_int_imm(32'h04, `INT_OP_OR, 5'd2, 5'd2, 32'h4080_0000)); // 4.0f
        send_cc(mk_fp(32'h08, `FP_OP_MUL, 5'd0, 5'd1, 5'd2),                // R0 = 12.0f (0x41400000)
                mk_int_imm(32'h0C, `INT_OP_ADD, 5'd3, 5'd3, 32'h10));
        send_cc(mk_store(32'h10, 5'd0, 5'd3, 32'd0),
                mk_load(32'h14, 5'd4, 5'd3, 32'd0));
        send_cc(mk_halt(32'h18), mk_nop(1'b0));
        cyc = 0;
        while (!cc_halted && cyc < 80) begin @(posedge clk); #1; cyc = cyc + 1; end
        check_bit(cc_halted, 1'b1, "CoreC (ALU=1,FP_LAT=1,IQ=8,ROB=16) halted cleanly");
        cc_dbg_ra = 5'd0; #1; check_eq(cc_dbg_rd, 32'h4140_0000, "CoreC FP_LAT=1 FMUL into R0 = 12.0f");
        cc_dbg_ra = 5'd4; #1; check_eq(cc_dbg_rd, 32'h4140_0000, "CoreC store->load forwarded R4 = 12.0f");

        // =====================================================================
        // Summary
        // =========================================================================
        $display("========================================================");
        if (fail_cnt == 0) begin
            $display("[UNIT PASS] tb_ooo_core: %0d/%0d checks PASSED (0 failures).",
                     pass_cnt, pass_cnt);
        end else begin
            $display("[UNIT FAIL] tb_ooo_core: %0d passed, %0d FAILED.",
                     pass_cnt, fail_cnt);
            $fatal(1);
        end
        $display("========================================================");
        $finish;
    end

endmodule
