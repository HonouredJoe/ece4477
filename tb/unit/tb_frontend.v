// =============================================================================
// File: tb/unit/tb_frontend.v
// Owner: Member 1 (Branch: feat/m1-frontend)
// Description:
//   Comprehensive self-checking unit testbench for all Member 1 frontend and
//   performance counter modules:
//     1. decoder.v       - Exhaustive ISA decode, R0 writability, SEXT vs ZEXT,
//                          rs2=[25:21] for STORE/branches, targets, illegal ops
//     2. branch_pred.v   - BP_MODE=0 (Always NT) and BP_MODE=1 (Static BTFN),
//                          both slots, JMP always taken, valid=0 gating
//     3. fetch_unit.v    - FETCH_WIDTH=1 (+4) and FETCH_WIDTH=2 (+8), stall,
//                          flush, slot-0 taken/HALT squash, slot-1 taken,
//                          redirect overriding stall & halt_fetch, halt_fetch
//     4. perf_counters.v - Sync reset, +0/+1/+2 commit, all 3 stall counters,
//                          all 3 FU active counters, permanent freeze on halt
//
// Run with: make test_frontend
// Dumps:    build/tb_frontend.vcd
// =============================================================================

`include "cpu_defs.vh"

module tb_frontend;

    // -------------------------------------------------------------------------
    // Global Clock & Error Tracking
    // -------------------------------------------------------------------------
    reg clk;
    initial clk = 1'b0;
    always #5 clk = ~clk;

    integer err_cnt;
    integer chk_cnt;

    task check_eq;
        input [31:0] got;
        input [31:0] exp;
        input [8*64-1:0] label;
        begin
            chk_cnt = chk_cnt + 1;
            if (got !== exp) begin
                $display("[FAIL] %0s: got=0x%08h exp=0x%08h (t=%0t)",
                         label, got, exp, $time);
                err_cnt = err_cnt + 1;
            end
        end
    endtask

    task check_bit;
        input got;
        input exp;
        input [8*64-1:0] label;
        begin
            chk_cnt = chk_cnt + 1;
            if (got !== exp) begin
                $display("[FAIL] %0s: got=%b exp=%b (t=%0t)",
                         label, got, exp, $time);
                err_cnt = err_cnt + 1;
            end
        end
    endtask

    // Instruction encoding helpers (Verilog-2005 functions)
    function [31:0] enc_r;
        input [5:0] op;
        input [4:0] rd;
        input [4:0] rs1;
        input [4:0] rs2;
        input [4:0] shamt;
        input [5:0] funct;
        begin
            enc_r = {op, rd, rs1, rs2, shamt, funct};
        end
    endfunction

    function [31:0] enc_i;
        input [5:0]  op;
        input [4:0]  rd_or_rs2;
        input [4:0]  rs1;
        input [15:0] imm16;
        begin
            enc_i = {op, rd_or_rs2, rs1, imm16};
        end
    endfunction

    function [31:0] enc_j;
        input [5:0]  op;
        input [25:0] target26;
        begin
            enc_j = {op, target26};
        end
    endfunction

    // =========================================================================
    // 1. DECODER INSTANCE & SIGNALS
    // =========================================================================
    reg                dec_valid;
    reg  [31:0]        dec_pc;
    reg  [31:0]        dec_inst;
    reg                dec_pred_taken;
    reg  [31:0]        dec_pred_target;
    wire [`UOP_W-1:0]  dec_uop;
    wire               dec_illegal;

    decoder u_dec (
        .valid_i        (dec_valid),
        .pc_i           (dec_pc),
        .inst_i         (dec_inst),
        .pred_taken_i   (dec_pred_taken),
        .pred_target_i  (dec_pred_target),
        .uop_o          (dec_uop),
        .illegal_inst_o (dec_illegal)
    );

    task verify_dec_full;
        input [8*48-1:0] tag;
        input            v_in;
        input [31:0]     pc_in;
        input [31:0]     inst_in;
        input            pt_in;
        input [31:0]     ptgt_in;
        input [`FU_W-1:0]     exp_fu;
        input [`ALU_OP_W-1:0] exp_alu_op;
        input [4:0]      exp_rd;
        input [4:0]      exp_rs1;
        input [4:0]      exp_rs2;
        input            exp_rd_v;
        input            exp_rs1_v;
        input            exp_rs2_v;
        input            exp_use_imm;
        input [31:0]     exp_imm;
        input            exp_load;
        input            exp_store;
        input            exp_br;
        input            exp_jmp;
        input            exp_fp;
        input            exp_halt;
        input            exp_illegal;
        begin
            dec_valid       = v_in;
            dec_pc          = pc_in;
            dec_inst        = inst_in;
            dec_pred_taken  = pt_in;
            dec_pred_target = ptgt_in;
            #1;
            check_bit(dec_uop[`UOP_VALID_BIT], v_in,        {tag, " valid"});
            check_bit(dec_illegal,             exp_illegal, {tag, " illegal"});
            if (v_in) begin
                check_eq(dec_uop[`UOP_PC_RNG],              pc_in,               {tag, " pc"});
                check_eq({29'd0, dec_uop[`UOP_FU_RNG]},     {29'd0, exp_fu},     {tag, " fu"});
                check_eq({28'd0, dec_uop[`UOP_ALU_OP_RNG]}, {28'd0, exp_alu_op}, {tag, " alu_op"});
                check_eq({27'd0, dec_uop[`UOP_RD_RNG]},     {27'd0, exp_rd},     {tag, " rd"});
                check_eq({27'd0, dec_uop[`UOP_RS1_RNG]},    {27'd0, exp_rs1},    {tag, " rs1"});
                check_eq({27'd0, dec_uop[`UOP_RS2_RNG]},    {27'd0, exp_rs2},    {tag, " rs2"});
                check_bit(dec_uop[`UOP_RD_VALID_BIT],       exp_rd_v,            {tag, " rd_v"});
                check_bit(dec_uop[`UOP_RS1_VALID_BIT],      exp_rs1_v,           {tag, " rs1_v"});
                check_bit(dec_uop[`UOP_RS2_VALID_BIT],      exp_rs2_v,           {tag, " rs2_v"});
                check_bit(dec_uop[`UOP_USE_IMM_BIT],        exp_use_imm,         {tag, " use_imm"});
                check_eq(dec_uop[`UOP_IMM_RNG],             exp_imm,             {tag, " imm"});
                check_bit(dec_uop[`UOP_IS_LOAD_BIT],        exp_load,            {tag, " is_load"});
                check_bit(dec_uop[`UOP_IS_STORE_BIT],       exp_store,           {tag, " is_store"});
                check_bit(dec_uop[`UOP_IS_BRANCH_BIT],      exp_br,              {tag, " is_br"});
                check_bit(dec_uop[`UOP_IS_JUMP_BIT],        exp_jmp,             {tag, " is_jmp"});
                check_bit(dec_uop[`UOP_IS_FP_BIT],          exp_fp,              {tag, " is_fp"});
                check_bit(dec_uop[`UOP_IS_HALT_BIT],        exp_halt,            {tag, " is_halt"});
                check_bit(dec_uop[`UOP_PRED_TAKEN_BIT],     pt_in,               {tag, " pred_t"});
                check_eq(dec_uop[`UOP_PRED_TARGET_RNG],     ptgt_in,             {tag, " pred_tgt"});
            end else begin
                check_eq(dec_uop[31:0],   32'd0, {tag, " zero[31:0]"});
                check_eq(dec_uop[63:32],  32'd0, {tag, " zero[63:32]"});
                check_eq(dec_uop[95:64],  32'd0, {tag, " zero[95:64]"});
                check_eq(dec_uop[127:96], 32'd0, {tag, " zero[127:96]"});
                check_eq({30'd0, dec_uop[129:128]}, 32'd0, {tag, " zero[129:128]"});
            end
        end
    endtask

    // =========================================================================
    // 2. BRANCH PREDICTOR INSTANCES (BP_MODE=0 AND BP_MODE=1)
    // =========================================================================
    reg         bp_rst;
    reg         bp_v0, bp_v1;
    reg  [31:0] bp_pc0, bp_pc1;
    reg  [31:0] bp_inst0, bp_inst1;

    wire        bp0_pt0, bp0_pt1, bp0_ctrl0, bp0_ctrl1;
    wire [31:0] bp0_tgt0, bp0_tgt1;

    wire        bp1_pt0, bp1_pt1, bp1_ctrl0, bp1_ctrl1;
    wire [31:0] bp1_tgt0, bp1_tgt1;

    branch_pred #(.BP_MODE(`BP_ALWAYS_NT)) u_bp_nt (
        .clk            (clk),
        .rst            (bp_rst),
        .valid0_i       (bp_v0),
        .pc0_i          (bp_pc0),
        .inst0_i        (bp_inst0),
        .pred_taken0_o  (bp0_pt0),
        .pred_target0_o (bp0_tgt0),
        .is_ctrl0_o     (bp0_ctrl0),
        .valid1_i       (bp_v1),
        .pc1_i          (bp_pc1),
        .inst1_i        (bp_inst1),
        .pred_taken1_o  (bp0_pt1),
        .pred_target1_o (bp0_tgt1),
        .is_ctrl1_o     (bp0_ctrl1),
        .upd_valid_i    (1'b0),
        .upd_pc_i       (32'd0),
        .upd_taken_i    (1'b0),
        .upd_target_i   (32'd0)
    );

    branch_pred #(.BP_MODE(`BP_STATIC_BTFN)) u_bp_btfn (
        .clk            (clk),
        .rst            (bp_rst),
        .valid0_i       (bp_v0),
        .pc0_i          (bp_pc0),
        .inst0_i        (bp_inst0),
        .pred_taken0_o  (bp1_pt0),
        .pred_target0_o (bp1_tgt0),
        .is_ctrl0_o     (bp1_ctrl0),
        .valid1_i       (bp_v1),
        .pc1_i          (bp_pc1),
        .inst1_i        (bp_inst1),
        .pred_taken1_o  (bp1_pt1),
        .pred_target1_o (bp1_tgt1),
        .is_ctrl1_o     (bp1_ctrl1),
        .upd_valid_i    (1'b0),
        .upd_pc_i       (32'd0),
        .upd_taken_i    (1'b0),
        .upd_target_i   (32'd0)
    );

    // =========================================================================
    // 3. FETCH UNIT INSTANCES (FETCH_WIDTH=1 AND FETCH_WIDTH=2 + LIVE BP)
    // =========================================================================
    // Simple testbench instruction ROM (64 words = 256 bytes)
    reg [31:0] test_imem [0:63];

    // --- FETCH_WIDTH = 1 ---
    reg         fu1_rst, fu1_stall, fu1_flush, fu1_redir_v, fu1_halt;
    reg  [31:0] fu1_redir_pc;
    wire [31:0] fu1_imem_a0, fu1_imem_a1;
    wire [31:0] fu1_imem_d0 = (fu1_imem_a0[31:2] < 64) ? test_imem[fu1_imem_a0[7:2]] : `NOP_INST;
    wire [31:0] fu1_imem_d1 = (fu1_imem_a1[31:2] < 64) ? test_imem[fu1_imem_a1[7:2]] : `NOP_INST;

    wire        fu1_bp_v0, fu1_bp_v1;
    wire [31:0] fu1_bp_pc0, fu1_bp_pc1, fu1_bp_i0, fu1_bp_i1;
    wire        fu1_bp_pt0, fu1_bp_pt1, fu1_bp_c0, fu1_bp_c1;
    wire [31:0] fu1_bp_tgt0, fu1_bp_tgt1;

    wire        fu1_f0_v, fu1_f1_v, fu1_f0_pt, fu1_f1_pt;
    wire [31:0] fu1_f0_pc, fu1_f1_pc, fu1_f0_inst, fu1_f1_inst, fu1_f0_tgt, fu1_f1_tgt;

    branch_pred #(.BP_MODE(`BP_STATIC_BTFN)) u_fu1_bp (
        .clk            (clk),
        .rst            (fu1_rst),
        .valid0_i       (fu1_bp_v0),
        .pc0_i          (fu1_bp_pc0),
        .inst0_i        (fu1_bp_i0),
        .pred_taken0_o  (fu1_bp_pt0),
        .pred_target0_o (fu1_bp_tgt0),
        .is_ctrl0_o     (fu1_bp_c0),
        .valid1_i       (fu1_bp_v1),
        .pc1_i          (fu1_bp_pc1),
        .inst1_i        (fu1_bp_i1),
        .pred_taken1_o  (fu1_bp_pt1),
        .pred_target1_o (fu1_bp_tgt1),
        .is_ctrl1_o     (fu1_bp_c1),
        .upd_valid_i    (1'b0),
        .upd_pc_i       (32'd0),
        .upd_taken_i    (1'b0),
        .upd_target_i   (32'd0)
    );

    fetch_unit #(.FETCH_WIDTH(1)) u_fu1 (
        .clk               (clk),
        .rst               (fu1_rst),
        .stall_i           (fu1_stall),
        .flush_i           (fu1_flush),
        .redirect_valid_i  (fu1_redir_v),
        .redirect_pc_i     (fu1_redir_pc),
        .halt_fetch_i      (fu1_halt),
        .imem_addr0_o      (fu1_imem_a0),
        .imem_addr1_o      (fu1_imem_a1),
        .imem_rdata0_i     (fu1_imem_d0),
        .imem_rdata1_i     (fu1_imem_d1),
        .bp_valid0_o       (fu1_bp_v0),
        .bp_pc0_o          (fu1_bp_pc0),
        .bp_inst0_o        (fu1_bp_i0),
        .bp_pred_taken0_i  (fu1_bp_pt0),
        .bp_pred_target0_i (fu1_bp_tgt0),
        .bp_valid1_o       (fu1_bp_v1),
        .bp_pc1_o          (fu1_bp_pc1),
        .bp_inst1_o        (fu1_bp_i1),
        .bp_pred_taken1_i  (fu1_bp_pt1),
        .bp_pred_target1_i (fu1_bp_tgt1),
        .f0_valid_o        (fu1_f0_v),
        .f0_pc_o           (fu1_f0_pc),
        .f0_inst_o         (fu1_f0_inst),
        .f0_pred_taken_o   (fu1_f0_pt),
        .f0_pred_target_o  (fu1_f0_tgt),
        .f1_valid_o        (fu1_f1_v),
        .f1_pc_o           (fu1_f1_pc),
        .f1_inst_o         (fu1_f1_inst),
        .f1_pred_taken_o   (fu1_f1_pt),
        .f1_pred_target_o  (fu1_f1_tgt)
    );

    // --- FETCH_WIDTH = 2 ---
    reg         fu2_rst, fu2_stall, fu2_flush, fu2_redir_v, fu2_halt;
    reg  [31:0] fu2_redir_pc;
    wire [31:0] fu2_imem_a0, fu2_imem_a1;
    wire [31:0] fu2_imem_d0 = (fu2_imem_a0[31:2] < 64) ? test_imem[fu2_imem_a0[7:2]] : `NOP_INST;
    wire [31:0] fu2_imem_d1 = (fu2_imem_a1[31:2] < 64) ? test_imem[fu2_imem_a1[7:2]] : `NOP_INST;

    wire        fu2_bp_v0, fu2_bp_v1;
    wire [31:0] fu2_bp_pc0, fu2_bp_pc1, fu2_bp_i0, fu2_bp_i1;
    wire        fu2_bp_pt0, fu2_bp_pt1, fu2_bp_c0, fu2_bp_c1;
    wire [31:0] fu2_bp_tgt0, fu2_bp_tgt1;

    wire        fu2_f0_v, fu2_f1_v, fu2_f0_pt, fu2_f1_pt;
    wire [31:0] fu2_f0_pc, fu2_f1_pc, fu2_f0_inst, fu2_f1_inst, fu2_f0_tgt, fu2_f1_tgt;

    branch_pred #(.BP_MODE(`BP_STATIC_BTFN)) u_fu2_bp (
        .clk            (clk),
        .rst            (fu2_rst),
        .valid0_i       (fu2_bp_v0),
        .pc0_i          (fu2_bp_pc0),
        .inst0_i        (fu2_bp_i0),
        .pred_taken0_o  (fu2_bp_pt0),
        .pred_target0_o (fu2_bp_tgt0),
        .is_ctrl0_o     (fu2_bp_c0),
        .valid1_i       (fu2_bp_v1),
        .pc1_i          (fu2_bp_pc1),
        .inst1_i        (fu2_bp_i1),
        .pred_taken1_o  (fu2_bp_pt1),
        .pred_target1_o (fu2_bp_tgt1),
        .is_ctrl1_o     (fu2_bp_c1),
        .upd_valid_i    (1'b0),
        .upd_pc_i       (32'd0),
        .upd_taken_i    (1'b0),
        .upd_target_i   (32'd0)
    );

    fetch_unit #(.FETCH_WIDTH(2)) u_fu2 (
        .clk               (clk),
        .rst               (fu2_rst),
        .stall_i           (fu2_stall),
        .flush_i           (fu2_flush),
        .redirect_valid_i  (fu2_redir_v),
        .redirect_pc_i     (fu2_redir_pc),
        .halt_fetch_i      (fu2_halt),
        .imem_addr0_o      (fu2_imem_a0),
        .imem_addr1_o      (fu2_imem_a1),
        .imem_rdata0_i     (fu2_imem_d0),
        .imem_rdata1_i     (fu2_imem_d1),
        .bp_valid0_o       (fu2_bp_v0),
        .bp_pc0_o          (fu2_bp_pc0),
        .bp_inst0_o        (fu2_bp_i0),
        .bp_pred_taken0_i  (fu2_bp_pt0),
        .bp_pred_target0_i (fu2_bp_tgt0),
        .bp_valid1_o       (fu2_bp_v1),
        .bp_pc1_o          (fu2_bp_pc1),
        .bp_inst1_o        (fu2_bp_i1),
        .bp_pred_taken1_i  (fu2_bp_pt1),
        .bp_pred_target1_i (fu2_bp_tgt1),
        .f0_valid_o        (fu2_f0_v),
        .f0_pc_o           (fu2_f0_pc),
        .f0_inst_o         (fu2_f0_inst),
        .f0_pred_taken_o   (fu2_f0_pt),
        .f0_pred_target_o  (fu2_f0_tgt),
        .f1_valid_o        (fu2_f1_v),
        .f1_pc_o           (fu2_f1_pc),
        .f1_inst_o         (fu2_f1_inst),
        .f1_pred_taken_o   (fu2_f1_pt),
        .f1_pred_target_o  (fu2_f1_tgt)
    );

    // =========================================================================
    // 4. PERFORMANCE COUNTERS INSTANCE
    // =========================================================================
    reg         pc_rst, pc_halted;
    reg  [1:0]  pc_cmt;
    reg         pc_sd, pc_ss, pc_sb, pc_fint, pc_ffp, pc_flsu;
    wire [31:0] pc_tot, pc_icnt, pc_sdc, pc_ssc, pc_sbc, pc_fic, pc_ffc, pc_flc;

    perf_counters u_perf (
        .clk                    (clk),
        .rst                    (pc_rst),
        .halted_i               (pc_halted),
        .commit_cnt_i           (pc_cmt),
        .stall_data_i           (pc_sd),
        .stall_struct_i         (pc_ss),
        .stall_branch_i         (pc_sb),
        .fu_int_active_i        (pc_fint),
        .fu_fp_active_i         (pc_ffp),
        .fu_lsu_active_i        (pc_flsu),
        .total_cycles_o         (pc_tot),
        .committed_insts_o      (pc_icnt),
        .stall_data_cycles_o    (pc_sdc),
        .stall_struct_cycles_o  (pc_ssc),
        .stall_branch_cycles_o  (pc_sbc),
        .fu_int_active_cycles_o (pc_fic),
        .fu_fp_active_cycles_o  (pc_ffc),
        .fu_lsu_active_cycles_o (pc_flc)
    );

    // =========================================================================
    // MAIN TEST SEQUENCE
    // =========================================================================
    integer i;
    initial begin
        $dumpfile("build/tb_frontend.vcd");
        $dumpvars(0, tb_frontend);

        err_cnt = 0;
        chk_cnt = 0;

        // Default signal init
        dec_valid = 1'b0; dec_pc = 32'd0; dec_inst = `NOP_INST;
        dec_pred_taken = 1'b0; dec_pred_target = 32'd0;

        bp_rst = 1'b1; bp_v0 = 1'b0; bp_v1 = 1'b0;
        bp_pc0 = 32'd0; bp_pc1 = 32'd4; bp_inst0 = `NOP_INST; bp_inst1 = `NOP_INST;

        fu1_rst = 1'b1; fu1_stall = 1'b0; fu1_flush = 1'b0;
        fu1_redir_v = 1'b0; fu1_redir_pc = 32'd0; fu1_halt = 1'b0;

        fu2_rst = 1'b1; fu2_stall = 1'b0; fu2_flush = 1'b0;
        fu2_redir_v = 1'b0; fu2_redir_pc = 32'd0; fu2_halt = 1'b0;

        pc_rst = 1'b1; pc_halted = 1'b0; pc_cmt = 2'd0;
        pc_sd = 1'b0; pc_ss = 1'b0; pc_sb = 1'b0;
        pc_fint = 1'b0; pc_ffp = 1'b0; pc_flsu = 1'b0;

        for (i = 0; i < 64; i = i + 1) begin
            test_imem[i] = `NOP_INST;
        end

        // =====================================================================
        // SECTION 1: EXHAUSTIVE DECODER TESTS
        // =====================================================================
        $display("=== [1/4] Testing decoder.v ===");

        // Invalid bubble (even with illegal opcode -> must output 0 & illegal=0)
        verify_dec_full("DEC_INVALID", 1'b0, 32'h0000_0040, enc_i(6'h2A, 5'd1, 5'd2, 16'h1234),
                        1'b1, 32'h0000_0080,
                        `FU_NONE, 4'd0, 5'd0, 5'd0, 5'd0, 1'b0, 1'b0, 1'b0, 1'b0, 32'd0,
                        1'b0, 1'b0, 1'b0, 1'b0, 1'b0, 1'b0, 1'b0);

        // NOP
        verify_dec_full("DEC_NOP", 1'b1, 32'h0000_0000, `NOP_INST, 1'b0, 32'h0000_0004,
                        `FU_NONE, 4'd0, 5'd0, 5'd0, 5'd0, 1'b0, 1'b0, 1'b0, 1'b0, 32'd0,
                        1'b0, 1'b0, 1'b0, 1'b0, 1'b0, 1'b0, 1'b0);

        // All 11 OP_ALU_R instructions (including R0 writable check on ADD and SLL!)
        verify_dec_full("DEC_ADD_R0", 1'b1, 32'h10, enc_r(`OP_ALU_R, 5'd0, 5'd4, 5'd7, 5'd0, `FUNCT_ADD),
                        1'b0, 32'h14,
                        `FU_INT, `INT_OP_ADD, 5'd0, 5'd4, 5'd7, 1'b1, 1'b1, 1'b1, 1'b0, 32'd0,
                        1'b0, 1'b0, 1'b0, 1'b0, 1'b0, 1'b0, 1'b0);

        verify_dec_full("DEC_SUB", 1'b1, 32'h14, enc_r(`OP_ALU_R, 5'd3, 5'd5, 5'd6, 5'd0, `FUNCT_SUB),
                        1'b0, 32'h18,
                        `FU_INT, `INT_OP_SUB, 5'd3, 5'd5, 5'd6, 1'b1, 1'b1, 1'b1, 1'b0, 32'd0,
                        1'b0, 1'b0, 1'b0, 1'b0, 1'b0, 1'b0, 1'b0);

        verify_dec_full("DEC_AND", 1'b1, 32'h18, enc_r(`OP_ALU_R, 5'd8, 5'd9, 5'd10, 5'd0, `FUNCT_AND),
                        1'b0, 32'h1C,
                        `FU_INT, `INT_OP_AND, 5'd8, 5'd9, 5'd10, 1'b1, 1'b1, 1'b1, 1'b0, 32'd0,
                        1'b0, 1'b0, 1'b0, 1'b0, 1'b0, 1'b0, 1'b0);

        verify_dec_full("DEC_OR", 1'b1, 32'h1C, enc_r(`OP_ALU_R, 5'd11, 5'd12, 5'd13, 5'd0, `FUNCT_OR),
                        1'b0, 32'h20,
                        `FU_INT, `INT_OP_OR, 5'd11, 5'd12, 5'd13, 1'b1, 1'b1, 1'b1, 1'b0, 32'd0,
                        1'b0, 1'b0, 1'b0, 1'b0, 1'b0, 1'b0, 1'b0);

        verify_dec_full("DEC_XOR", 1'b1, 32'h20, enc_r(`OP_ALU_R, 5'd14, 5'd15, 5'd16, 5'd0, `FUNCT_XOR),
                        1'b0, 32'h24,
                        `FU_INT, `INT_OP_XOR, 5'd14, 5'd15, 5'd16, 1'b1, 1'b1, 1'b1, 1'b0, 32'd0,
                        1'b0, 1'b0, 1'b0, 1'b0, 1'b0, 1'b0, 1'b0);

        verify_dec_full("DEC_SLL_R0", 1'b1, 32'h24, enc_r(`OP_ALU_R, 5'd0, 5'd2, 5'd19, 5'd17, `FUNCT_SLL),
                        1'b0, 32'h28,
                        `FU_INT, `INT_OP_SLL, 5'd0, 5'd2, 5'd19, 1'b1, 1'b1, 1'b0, 1'b1, 32'd17,
                        1'b0, 1'b0, 1'b0, 1'b0, 1'b0, 1'b0, 1'b0);

        verify_dec_full("DEC_SRL", 1'b1, 32'h28, enc_r(`OP_ALU_R, 5'd17, 5'd18, 5'd0, 5'd5, `FUNCT_SRL),
                        1'b0, 32'h2C,
                        `FU_INT, `INT_OP_SRL, 5'd17, 5'd18, 5'd0, 1'b1, 1'b1, 1'b0, 1'b1, 32'd5,
                        1'b0, 1'b0, 1'b0, 1'b0, 1'b0, 1'b0, 1'b0);

        verify_dec_full("DEC_SRA", 1'b1, 32'h2C, enc_r(`OP_ALU_R, 5'd20, 5'd21, 5'd0, 5'd31, `FUNCT_SRA),
                        1'b0, 32'h30,
                        `FU_INT, `INT_OP_SRA, 5'd20, 5'd21, 5'd0, 1'b1, 1'b1, 1'b0, 1'b1, 32'd31,
                        1'b0, 1'b0, 1'b0, 1'b0, 1'b0, 1'b0, 1'b0);

        verify_dec_full("DEC_SLLV", 1'b1, 32'h30, enc_r(`OP_ALU_R, 5'd22, 5'd23, 5'd24, 5'd0, `FUNCT_SLLV),
                        1'b0, 32'h34,
                        `FU_INT, `INT_OP_SLLV, 5'd22, 5'd23, 5'd24, 1'b1, 1'b1, 1'b1, 1'b0, 32'd0,
                        1'b0, 1'b0, 1'b0, 1'b0, 1'b0, 1'b0, 1'b0);

        verify_dec_full("DEC_SRLV", 1'b1, 32'h34, enc_r(`OP_ALU_R, 5'd25, 5'd26, 5'd27, 5'd0, `FUNCT_SRLV),
                        1'b0, 32'h38,
                        `FU_INT, `INT_OP_SRLV, 5'd25, 5'd26, 5'd27, 1'b1, 1'b1, 1'b1, 1'b0, 32'd0,
                        1'b0, 1'b0, 1'b0, 1'b0, 1'b0, 1'b0, 1'b0);

        verify_dec_full("DEC_MUL", 1'b1, 32'h38, enc_r(`OP_ALU_R, 5'd28, 5'd29, 5'd30, 5'd0, `FUNCT_MUL),
                        1'b0, 32'h3C,
                        `FU_INT, `INT_OP_MUL, 5'd28, 5'd29, 5'd30, 1'b1, 1'b1, 1'b1, 1'b0, 32'd0,
                        1'b0, 1'b0, 1'b0, 1'b0, 1'b0, 1'b0, 1'b0);

        // Illegal ALU_R funct
        verify_dec_full("DEC_ALU_BAD_F", 1'b1, 32'h3C, enc_r(`OP_ALU_R, 5'd1, 5'd2, 5'd3, 5'd0, 6'h3B),
                        1'b0, 32'h40,
                        `FU_NONE, 4'd0, 5'd1, 5'd2, 5'd3, 1'b0, 1'b0, 1'b0, 1'b0, 32'd0,
                        1'b0, 1'b0, 1'b0, 1'b0, 1'b0, 1'b0, 1'b1);

        // All 3 OP_FP_R instructions (including R0 destination check on FADD)
        verify_dec_full("DEC_FADD_R0", 1'b1, 32'h40, enc_r(`OP_FP_R, 5'd0, 5'd14, 5'd11, 5'd0, `FUNCT_FADD),
                        1'b0, 32'h44,
                        `FU_FP, `FP_OP_ADD, 5'd0, 5'd14, 5'd11, 1'b1, 1'b1, 1'b1, 1'b0, 32'd0,
                        1'b0, 1'b0, 1'b0, 1'b0, 1'b1, 1'b0, 1'b0);

        verify_dec_full("DEC_FSUB", 1'b1, 32'h44, enc_r(`OP_FP_R, 5'd5, 5'd6, 5'd7, 5'd0, `FUNCT_FSUB),
                        1'b0, 32'h48,
                        `FU_FP, `FP_OP_SUB, 5'd5, 5'd6, 5'd7, 1'b1, 1'b1, 1'b1, 1'b0, 32'd0,
                        1'b0, 1'b0, 1'b0, 1'b0, 1'b1, 1'b0, 1'b0);

        verify_dec_full("DEC_FMUL", 1'b1, 32'h48, enc_r(`OP_FP_R, 5'd12, 5'd10, 5'd5, 5'd0, `FUNCT_FMUL),
                        1'b0, 32'h4C,
                        `FU_FP, `FP_OP_MUL, 5'd12, 5'd10, 5'd5, 1'b1, 1'b1, 1'b1, 1'b0, 32'd0,
                        1'b0, 1'b0, 1'b0, 1'b0, 1'b1, 1'b0, 1'b0);

        // Illegal FP_R funct
        verify_dec_full("DEC_FP_BAD_F", 1'b1, 32'h4C, enc_r(`OP_FP_R, 5'd1, 5'd2, 5'd3, 5'd0, 6'h1F),
                        1'b0, 32'h50,
                        `FU_NONE, 4'd0, 5'd1, 5'd2, 5'd3, 1'b0, 1'b0, 1'b0, 1'b0, 32'd0,
                        1'b0, 1'b0, 1'b0, 1'b0, 1'b0, 1'b0, 1'b1);

        // I-Type ALU: ADDI (-3 -> SEXT, writing R0!), MULI (-4 -> SEXT), ANDI/ORI (0x800F -> ZEXT)
        verify_dec_full("DEC_ADDI_R0_NEG", 1'b1, 32'h50, enc_i(`OP_ADDI, 5'd0, 5'd2, 16'hFFFD),
                        1'b0, 32'h54,
                        `FU_INT, `INT_OP_ADD, 5'd0, 5'd2, 5'd0, 1'b1, 1'b1, 1'b0, 1'b1, 32'hFFFF_FFFD,
                        1'b0, 1'b0, 1'b0, 1'b0, 1'b0, 1'b0, 1'b0);

        verify_dec_full("DEC_MULI_NEG", 1'b1, 32'h54, enc_i(`OP_MULI, 5'd7, 5'd3, 16'hFFFC),
                        1'b0, 32'h58,
                        `FU_INT, `INT_OP_MUL, 5'd7, 5'd3, 5'd0, 1'b1, 1'b1, 1'b0, 1'b1, 32'hFFFF_FFFC,
                        1'b0, 1'b0, 1'b0, 1'b0, 1'b0, 1'b0, 1'b0);

        verify_dec_full("DEC_ANDI_ZEXT", 1'b1, 32'h58, enc_i(`OP_ANDI, 5'd4, 5'd5, 16'h80FF),
                        1'b0, 32'h5C,
                        `FU_INT, `INT_OP_AND, 5'd4, 5'd5, 5'd0, 1'b1, 1'b1, 1'b0, 1'b1, 32'h0000_80FF,
                        1'b0, 1'b0, 1'b0, 1'b0, 1'b0, 1'b0, 1'b0);

        verify_dec_full("DEC_ORI_ZEXT", 1'b1, 32'h5C, enc_i(`OP_ORI, 5'd6, 5'd7, 16'hABCD),
                        1'b0, 32'h60,
                        `FU_INT, `INT_OP_OR, 5'd6, 5'd7, 5'd0, 1'b1, 1'b1, 1'b0, 1'b1, 32'h0000_ABCD,
                        1'b0, 1'b0, 1'b0, 1'b0, 1'b0, 1'b0, 1'b0);

        // LOAD (R0 writable, negative offset) & STORE (rs2=[25:21], rd_valid=0)
        verify_dec_full("DEC_LOAD_R0", 1'b1, 32'h60, enc_i(`OP_LOAD, 5'd0, 5'd3, 16'hFFF8),
                        1'b0, 32'h64,
                        `FU_LSU, `LSU_OP_LOAD, 5'd0, 5'd3, 5'd0, 1'b1, 1'b1, 1'b0, 1'b1, 32'hFFFF_FFF8,
                        1'b1, 1'b0, 1'b0, 1'b0, 1'b0, 1'b0, 1'b0);

        verify_dec_full("DEC_STORE", 1'b1, 32'h64, enc_i(`OP_STORE, 5'd9, 5'd3, 16'h000C),
                        1'b0, 32'h68,
                        `FU_LSU, `LSU_OP_STORE, 5'd0, 5'd3, 5'd9, 1'b0, 1'b1, 1'b1, 1'b1, 32'h0000_000C,
                        1'b0, 1'b1, 1'b0, 1'b0, 1'b0, 1'b0, 1'b0);

        // Branches: BEQ (fwd), BNE (bwd), BLT (bwd), BLE (fwd), BGEZ (bwd, rs2_valid=0)
        // PC=0x100, imm16=+4 -> target = 0x100 + 4 + 16 = 0x114
        verify_dec_full("DEC_BEQ_FWD", 1'b1, 32'h100, enc_i(`OP_BEQ, 5'd12, 5'd11, 16'h0004),
                        1'b0, 32'h104,
                        `FU_BR, `BR_OP_BEQ, 5'd0, 5'd11, 5'd12, 1'b0, 1'b1, 1'b1, 1'b0, 32'h0000_0114,
                        1'b0, 1'b0, 1'b1, 1'b0, 1'b0, 1'b0, 1'b0);

        // PC=0x100, imm16=-4 (0xFFFC) -> target = 0x100 + 4 - 16 = 0xF4
        verify_dec_full("DEC_BNE_BWD", 1'b1, 32'h100, enc_i(`OP_BNE, 5'd15, 5'd14, 16'hFFFC),
                        1'b1, 32'h0F4,
                        `FU_BR, `BR_OP_BNE, 5'd0, 5'd14, 5'd15, 1'b0, 1'b1, 1'b1, 1'b0, 32'h0000_00F4,
                        1'b0, 1'b0, 1'b1, 1'b0, 1'b0, 1'b0, 1'b0);

        // PC=0x030, imm16=-13 (0xFFF3) -> target = 0x30 + 4 - 52 = 0x000
        verify_dec_full("DEC_BLT_BWD", 1'b1, 32'h030, enc_i(`OP_BLT, 5'd4, 5'd6, 16'hFFF3),
                        1'b1, 32'h000,
                        `FU_BR, `BR_OP_BLT, 5'd0, 5'd6, 5'd4, 1'b0, 1'b1, 1'b1, 1'b0, 32'h0000_0000,
                        1'b0, 1'b0, 1'b1, 1'b0, 1'b0, 1'b0, 1'b0);

        verify_dec_full("DEC_BLE_FWD", 1'b1, 32'h010, enc_i(`OP_BLE, 5'd9, 5'd8, 16'h0005),
                        1'b0, 32'h014,
                        `FU_BR, `BR_OP_BLE, 5'd0, 5'd8, 5'd9, 1'b0, 1'b1, 1'b1, 1'b0, 32'h0000_0028,
                        1'b0, 1'b0, 1'b1, 1'b0, 1'b0, 1'b0, 1'b0);

        verify_dec_full("DEC_BGEZ_BWD", 1'b1, 32'h080, enc_i(`OP_BGEZ, 5'd31, 5'd10, 16'hFFFE),
                        1'b1, 32'h07C,
                        `FU_BR, `BR_OP_BGEZ, 5'd0, 5'd10, 5'd0, 1'b0, 1'b1, 1'b0, 1'b0, 32'h0000_007C,
                        1'b0, 1'b0, 1'b1, 1'b0, 1'b0, 1'b0, 1'b0);

        // JMP: target26 = 26'h000_0040 -> target = 0x0000_0100
        verify_dec_full("DEC_JMP", 1'b1, 32'h020, enc_j(`OP_JMP, 26'h000_0040),
                        1'b1, 32'h100,
                        `FU_BR, `BR_OP_JMP, 5'd0, 5'd0, 5'd0, 1'b0, 1'b0, 1'b0, 1'b0, 32'h0000_0100,
                        1'b0, 1'b0, 1'b0, 1'b1, 1'b0, 1'b0, 1'b0);

        // HALT
        verify_dec_full("DEC_HALT", 1'b1, 32'h0FC, {`OP_HALT, 26'd0},
                        1'b0, 32'h100,
                        `FU_SYS, 4'd0, 5'd0, 5'd0, 5'd0, 1'b0, 1'b0, 1'b0, 1'b0, 32'd0,
                        1'b0, 1'b0, 1'b0, 1'b0, 1'b0, 1'b1, 1'b0);

        // Unrecognized opcode -> illegal=1, FU_NONE
        verify_dec_full("DEC_ILLEGAL_OP", 1'b1, 32'h120, enc_i(6'h2A, 5'd1, 5'd2, 16'h0001),
                        1'b0, 32'h124,
                        `FU_NONE, 4'd0, 5'd0, 5'd0, 5'd0, 1'b0, 1'b0, 1'b0, 1'b0, 32'd0,
                        1'b0, 1'b0, 1'b0, 1'b0, 1'b0, 1'b0, 1'b1);

        // =====================================================================
        // SECTION 2: BRANCH PREDICTOR TESTS (BP_MODE=0 AND BP_MODE=1)
        // =====================================================================
        $display("=== [2/4] Testing branch_pred.v (BP_MODE=0 and BP_MODE=1) ===");
        @(negedge clk); bp_rst = 1'b0;

        // Non-control in slot 0, JMP in slot 1
        bp_v0 = 1'b1; bp_pc0 = 32'h040; bp_inst0 = enc_i(`OP_ADDI, 5'd1, 5'd2, 16'd5);
        bp_v1 = 1'b1; bp_pc1 = 32'h044; bp_inst1 = enc_j(`OP_JMP, 26'h000_0050); // target 0x140
        #1;
        // Slot 0: non-ctrl
        check_bit(bp0_ctrl0, 1'b0, "BP0_ALU_s0_ctrl");
        check_bit(bp0_pt0,   1'b0, "BP0_ALU_s0_pt");
        check_eq (bp0_tgt0,  32'h044, "BP0_ALU_s0_tgt");
        check_bit(bp1_ctrl0, 1'b0, "BP1_ALU_s0_ctrl");
        check_bit(bp1_pt0,   1'b0, "BP1_ALU_s0_pt");
        check_eq (bp1_tgt0,  32'h044, "BP1_ALU_s0_tgt");
        // Slot 1: JMP taken in BOTH BP_MODE=0 and BP_MODE=1
        check_bit(bp0_ctrl1, 1'b1, "BP0_JMP_s1_ctrl");
        check_bit(bp0_pt1,   1'b1, "BP0_JMP_s1_pt");
        check_eq (bp0_tgt1,  32'h140, "BP0_JMP_s1_tgt");
        check_bit(bp1_ctrl1, 1'b1, "BP1_JMP_s1_ctrl");
        check_bit(bp1_pt1,   1'b1, "BP1_JMP_s1_pt");
        check_eq (bp1_tgt1,  32'h140, "BP1_JMP_s1_tgt");

        // Slot 0: Forward BLT (+4), Slot 1: Backward BLE (-5 -> 0x44+4-20 = 0x34)
        bp_v0 = 1'b1; bp_pc0 = 32'h040; bp_inst0 = enc_i(`OP_BLT, 5'd1, 5'd2, 16'h0004);
        bp_v1 = 1'b1; bp_pc1 = 32'h044; bp_inst1 = enc_i(`OP_BLE, 5'd3, 5'd4, 16'hFFFB);
        #1;
        // Forward branch: NT in both modes
        check_bit(bp0_ctrl0, 1'b1, "BP0_FWD_s0_ctrl");
        check_bit(bp0_pt0,   1'b0, "BP0_FWD_s0_pt");
        check_eq (bp0_tgt0,  32'h044, "BP0_FWD_s0_tgt");
        check_bit(bp1_ctrl0, 1'b1, "BP1_FWD_s0_ctrl");
        check_bit(bp1_pt0,   1'b0, "BP1_FWD_s0_pt");
        check_eq (bp1_tgt0,  32'h044, "BP1_FWD_s0_tgt");
        // Backward branch: NT in BP_MODE=0, TAKEN in BP_MODE=1
        check_bit(bp0_ctrl1, 1'b1, "BP0_BWD_s1_ctrl");
        check_bit(bp0_pt1,   1'b0, "BP0_BWD_s1_pt");
        check_eq (bp0_tgt1,  32'h048, "BP0_BWD_s1_tgt");
        check_bit(bp1_ctrl1, 1'b1, "BP1_BWD_s1_ctrl");
        check_bit(bp1_pt1,   1'b1, "BP1_BWD_s1_pt");
        check_eq (bp1_tgt1,  32'h034, "BP1_BWD_s1_tgt");

        // Backward BGEZ in slot 0 (-1 -> target = pc+4-4 = pc = 0x080), BEQ backward in slot 1
        bp_v0 = 1'b1; bp_pc0 = 32'h080; bp_inst0 = enc_i(`OP_BGEZ, 5'd0, 5'd5, 16'hFFFF);
        bp_v1 = 1'b1; bp_pc1 = 32'h084; bp_inst1 = enc_i(`OP_BNE,  5'd6, 5'd7, 16'hFFFE); // 0x84+4-8=0x80
        #1;
        check_bit(bp0_pt0,  1'b0, "BP0_BGEZ_bwd_pt");
        check_bit(bp1_pt0,  1'b1, "BP1_BGEZ_bwd_pt");
        check_eq (bp1_tgt0, 32'h080, "BP1_BGEZ_bwd_tgt");
        check_bit(bp0_pt1,  1'b0, "BP0_BNE_bwd_pt");
        check_bit(bp1_pt1,  1'b1, "BP1_BNE_bwd_pt");
        check_eq (bp1_tgt1, 32'h080, "BP1_BNE_bwd_tgt");

        // valid=0 must suppress is_ctrl and pred_taken even on JMP / backward branch
        bp_v0 = 1'b0; bp_inst0 = enc_j(`OP_JMP, 26'h000_0020);
        bp_v1 = 1'b0; bp_inst1 = enc_i(`OP_BEQ, 5'd1, 5'd2, 16'hFFFC);
        #1;
        check_bit(bp0_ctrl0, 1'b0, "BP0_INV_s0_ctrl");
        check_bit(bp0_pt0,   1'b0, "BP0_INV_s0_pt");
        check_bit(bp1_ctrl0, 1'b0, "BP1_INV_s0_ctrl");
        check_bit(bp1_pt0,   1'b0, "BP1_INV_s0_pt");
        check_bit(bp1_ctrl1, 1'b0, "BP1_INV_s1_ctrl");
        check_bit(bp1_pt1,   1'b0, "BP1_INV_s1_pt");

        // =====================================================================
        // SECTION 3: FETCH UNIT TESTS (FETCH_WIDTH=1 AND FETCH_WIDTH=2)
        // =====================================================================
        $display("=== [3/4] Testing fetch_unit.v (FETCH_WIDTH=1 and FETCH_WIDTH=2) ===");

        // Populate test IMEM:
        // Word 0 (0x00): ADDI R1, R0, 1
        // Word 1 (0x04): ADDI R2, R0, 2
        // Word 2 (0x08): ADDI R3, R0, 3
        // Word 3 (0x0C): BLT  R1, R2, -4  (bwd branch -> 0x0C+4-16 = 0x00)
        // Word 4 (0x10): JMP  0x20        (target26 = 8 -> 0x20)
        // Word 5 (0x14): ADDI R5, R0, 5   (must be squashed when slot 0 is JMP at 0x10)
        // Word 6 (0x18): HALT             (must squash slot 1 at 0x1C)
        // Word 7 (0x1C): ADDI R7, R0, 7
        // Word 8 (0x20): ADDI R8, R0, 8
        // Word 9 (0x24): ADDI R9, R0, 9
        test_imem[0] = enc_i(`OP_ADDI, 5'd1, 5'd0, 16'd1);
        test_imem[1] = enc_i(`OP_ADDI, 5'd2, 5'd0, 16'd2);
        test_imem[2] = enc_i(`OP_ADDI, 5'd3, 5'd0, 16'd3);
        test_imem[3] = enc_i(`OP_BLT,  5'd2, 5'd1, 16'hFFFC);
        test_imem[4] = enc_j(`OP_JMP,  26'd8);
        test_imem[5] = enc_i(`OP_ADDI, 5'd5, 5'd0, 16'd5);
        test_imem[6] = {`OP_HALT, 26'd0};
        test_imem[7] = enc_i(`OP_ADDI, 5'd7, 5'd0, 16'd7);
        test_imem[8] = enc_i(`OP_ADDI, 5'd8, 5'd0, 16'd8);
        test_imem[9] = enc_i(`OP_ADDI, 5'd9, 5'd0, 16'd9);

        // --- 3A: Test FETCH_WIDTH = 1 ---
        @(negedge clk);
        fu1_rst = 1'b1; fu1_stall = 1'b0; fu1_flush = 1'b0;
        fu1_redir_v = 1'b0; fu1_halt = 1'b0;
        @(posedge clk); #1;
        check_eq (fu1_imem_a0, 32'h00, "FU1_RST_pc");
        check_bit(fu1_f0_v,    1'b0,   "FU1_RST_f0_v");
        check_bit(fu1_f1_v,    1'b0,   "FU1_RST_f1_v");
        check_bit(fu1_bp_v1,   1'b0,   "FU1_bp_v1_always_0");

        // Cycle 1: fetch 0x00 -> PC becomes 0x04
        @(negedge clk); fu1_rst = 1'b0;
        @(posedge clk); #1;
        check_bit(fu1_f0_v,    1'b1,         "FU1_C1_f0_v");
        check_eq (fu1_f0_pc,   32'h00,       "FU1_C1_f0_pc");
        check_eq (fu1_f0_inst, test_imem[0], "FU1_C1_f0_inst");
        check_bit(fu1_f1_v,    1'b0,         "FU1_C1_f1_v");
        check_eq (fu1_imem_a0, 32'h04,       "FU1_C1_next_pc");

        // Cycle 2: stall -> hold PC=0x04 and f0=0x00
        @(negedge clk); fu1_stall = 1'b1;
        @(posedge clk); #1;
        check_bit(fu1_f0_v,    1'b1,         "FU1_STALL_f0_v");
        check_eq (fu1_f0_pc,   32'h00,       "FU1_STALL_f0_pc");
        check_eq (fu1_imem_a0, 32'h04,       "FU1_STALL_pc_held");

        // Cycle 3: redirect overrides stall -> PC=0x0C, outputs invalidated
        @(negedge clk); fu1_redir_v = 1'b1; fu1_redir_pc = 32'h0C;
        @(posedge clk); #1;
        check_bit(fu1_f0_v,    1'b0,   "FU1_REDIR_f0_v");
        check_eq (fu1_imem_a0, 32'h0C, "FU1_REDIR_pc");

        // Cycle 4: fetch backward BLT at 0x0C -> predicted taken to 0x00!
        @(negedge clk); fu1_redir_v = 1'b0; fu1_stall = 1'b0;
        @(posedge clk); #1;
        check_bit(fu1_f0_v,    1'b1,         "FU1_BR_f0_v");
        check_eq (fu1_f0_pc,   32'h0C,       "FU1_BR_f0_pc");
        check_bit(fu1_f0_pt,   1'b1,         "FU1_BR_f0_pt");
        check_eq (fu1_f0_tgt,  32'h00,       "FU1_BR_f0_tgt");
        check_eq (fu1_imem_a0, 32'h00,       "FU1_BR_next_pc");

        // --- 3B: Test FETCH_WIDTH = 2 ---
        @(negedge clk);
        fu2_rst = 1'b1; fu2_stall = 1'b0; fu2_flush = 1'b0;
        fu2_redir_v = 1'b0; fu2_halt = 1'b0;
        @(posedge clk); #1;
        check_eq (fu2_imem_a0, 32'h00, "FU2_RST_pc");
        check_bit(fu2_f0_v,    1'b0,   "FU2_RST_f0_v");
        check_bit(fu2_f1_v,    1'b0,   "FU2_RST_f1_v");

        // Cycle 1: Normal 2-way fetch at 0x00 & 0x04 -> next PC = 0x08
        @(negedge clk); fu2_rst = 1'b0;
        @(posedge clk); #1;
        check_bit(fu2_f0_v,    1'b1,         "FU2_C1_f0_v");
        check_eq (fu2_f0_pc,   32'h00,       "FU2_C1_f0_pc");
        check_eq (fu2_f0_inst, test_imem[0], "FU2_C1_f0_inst");
        check_bit(fu2_f1_v,    1'b1,         "FU2_C1_f1_v");
        check_eq (fu2_f1_pc,   32'h04,       "FU2_C1_f1_pc");
        check_eq (fu2_f1_inst, test_imem[1], "FU2_C1_f1_inst");
        check_eq (fu2_imem_a0, 32'h08,       "FU2_C1_next_pc");

        // Cycle 2: Fetch 0x08 (ADDI) and 0x0C (backward BLT -> taken to 0x00)
        // Slot 1 taken: BOTH slots valid, next PC = 0x00!
        @(posedge clk); #1;
        check_bit(fu2_f0_v,    1'b1,         "FU2_S1BR_f0_v");
        check_eq (fu2_f0_pc,   32'h08,       "FU2_S1BR_f0_pc");
        check_bit(fu2_f0_pt,   1'b0,         "FU2_S1BR_f0_pt");
        check_bit(fu2_f1_v,    1'b1,         "FU2_S1BR_f1_v");
        check_eq (fu2_f1_pc,   32'h0C,       "FU2_S1BR_f1_pc");
        check_bit(fu2_f1_pt,   1'b1,         "FU2_S1BR_f1_pt");
        check_eq (fu2_f1_tgt,  32'h00,       "FU2_S1BR_f1_tgt");
        check_eq (fu2_imem_a0, 32'h00,       "FU2_S1BR_next_pc");

        // Cycle 3: Stall holds PC=0x00 and keeps 0x08/0x0C outputs unchanged
        @(negedge clk); fu2_stall = 1'b1;
        @(posedge clk); #1;
        check_bit(fu2_f0_v,    1'b1,   "FU2_STALL_f0_v");
        check_eq (fu2_f0_pc,   32'h08, "FU2_STALL_f0_pc");
        check_bit(fu2_f1_v,    1'b1,   "FU2_STALL_f1_v");
        check_eq (fu2_f1_pc,   32'h0C, "FU2_STALL_f1_pc");
        check_eq (fu2_imem_a0, 32'h00, "FU2_STALL_pc_held");

        // Cycle 4: Flush invalidates outputs while holding PC=0x00 (overrides stall)
        @(negedge clk); fu2_flush = 1'b1;
        @(posedge clk); #1;
        check_bit(fu2_f0_v,    1'b0,   "FU2_FLUSH_f0_v");
        check_bit(fu2_f1_v,    1'b0,   "FU2_FLUSH_f1_v");
        check_eq (fu2_imem_a0, 32'h00, "FU2_FLUSH_pc_held");

        // Cycle 5: Redirect to 0x10 (slot 0 = JMP 0x20) while stall=1 & halt=1 -> must override!
        @(negedge clk);
        fu2_flush = 1'b0; fu2_stall = 1'b1; fu2_halt = 1'b1;
        fu2_redir_v = 1'b1; fu2_redir_pc = 32'h10;
        @(posedge clk); #1;
        check_bit(fu2_f0_v,    1'b0,   "FU2_REDIR_OVR_f0_v");
        check_bit(fu2_f1_v,    1'b0,   "FU2_REDIR_OVR_f1_v");
        check_eq (fu2_imem_a0, 32'h10, "FU2_REDIR_OVR_pc");

        // Cycle 6: Fetch at 0x10 (slot 0 = JMP 0x20, slot 1 = ADDI) -> slot 1 SQUASHED, PC = 0x20!
        @(negedge clk);
        fu2_redir_v = 1'b0; fu2_stall = 1'b0; fu2_halt = 1'b0;
        @(posedge clk); #1;
        check_bit(fu2_f0_v,    1'b1,         "FU2_S0JMP_f0_v");
        check_eq (fu2_f0_pc,   32'h10,       "FU2_S0JMP_f0_pc");
        check_bit(fu2_f0_pt,   1'b1,         "FU2_S0JMP_f0_pt");
        check_eq (fu2_f0_tgt,  32'h20,       "FU2_S0JMP_f0_tgt");
        check_bit(fu2_f1_v,    1'b0,         "FU2_S0JMP_f1_squashed");
        check_eq (fu2_imem_a0, 32'h20,       "FU2_S0JMP_next_pc");

        // Cycle 7: Redirect to 0x18 (slot 0 = OP_HALT)
        @(negedge clk); fu2_redir_v = 1'b1; fu2_redir_pc = 32'h18;
        @(posedge clk); #1;
        check_eq (fu2_imem_a0, 32'h18, "FU2_HALT_SETUP_pc");

        // Cycle 8: Fetch OP_HALT in slot 0 -> slot 1 MUST be squashed, PC = 0x1C
        @(negedge clk); fu2_redir_v = 1'b0;
        @(posedge clk); #1;
        check_bit(fu2_f0_v,    1'b1,         "FU2_S0HALT_f0_v");
        check_eq (fu2_f0_pc,   32'h18,       "FU2_S0HALT_f0_pc");
        check_eq (fu2_f0_inst, test_imem[6], "FU2_S0HALT_f0_inst");
        check_bit(fu2_f1_v,    1'b0,         "FU2_S0HALT_f1_squashed");
        check_eq (fu2_imem_a0, 32'h1C,       "FU2_S0HALT_next_pc");

        // Cycle 9: halt_fetch_i asserted -> outputs bubbles, bp_valid=0, PC held at 0x1C
        @(negedge clk); fu2_halt = 1'b1;
        #1;
        check_bit(fu2_bp_v0,   1'b0, "FU2_HALTF_bp_v0");
        check_bit(fu2_bp_v1,   1'b0, "FU2_HALTF_bp_v1");
        @(posedge clk); #1;
        check_bit(fu2_f0_v,    1'b0,   "FU2_HALTF_f0_v");
        check_bit(fu2_f1_v,    1'b0,   "FU2_HALTF_f1_v");
        check_eq (fu2_imem_a0, 32'h1C, "FU2_HALTF_pc_held");

        // =====================================================================
        // SECTION 4: PERFORMANCE COUNTERS TESTS
        // =====================================================================
        $display("=== [4/4] Testing perf_counters.v ===");

        // Synchronous reset
        @(negedge clk);
        pc_rst = 1'b1; pc_halted = 1'b0; pc_cmt = 2'd2;
        pc_sd = 1'b1; pc_ss = 1'b1; pc_sb = 1'b1;
        pc_fint = 1'b1; pc_ffp = 1'b1; pc_flsu = 1'b1;
        @(posedge clk); #1;
        check_eq(pc_tot,  32'd0, "PERF_RST_tot");
        check_eq(pc_icnt, 32'd0, "PERF_RST_icnt");
        check_eq(pc_sdc,  32'd0, "PERF_RST_sd");
        check_eq(pc_ssc,  32'd0, "PERF_RST_ss");
        check_eq(pc_sbc,  32'd0, "PERF_RST_sb");
        check_eq(pc_fic,  32'd0, "PERF_RST_fint");
        check_eq(pc_ffc,  32'd0, "PERF_RST_ffp");
        check_eq(pc_flc,  32'd0, "PERF_RST_flsu");

        // Cycle 1: commit +0, stall_data=1, fu_int=1
        @(negedge clk);
        pc_rst = 1'b0; pc_cmt = 2'd0;
        pc_sd = 1'b1; pc_ss = 1'b0; pc_sb = 1'b0;
        pc_fint = 1'b1; pc_ffp = 1'b0; pc_flsu = 1'b0;
        @(posedge clk); #1;
        check_eq(pc_tot,  32'd1, "PERF_C1_tot");
        check_eq(pc_icnt, 32'd0, "PERF_C1_icnt");
        check_eq(pc_sdc,  32'd1, "PERF_C1_sd");
        check_eq(pc_fic,  32'd1, "PERF_C1_fint");

        // Cycle 2: commit +1, stall_struct=1, fu_fp=1
        @(negedge clk);
        pc_cmt = 2'd1;
        pc_sd = 1'b0; pc_ss = 1'b1; pc_sb = 1'b0;
        pc_fint = 1'b0; pc_ffp = 1'b1; pc_flsu = 1'b0;
        @(posedge clk); #1;
        check_eq(pc_tot,  32'd2, "PERF_C2_tot");
        check_eq(pc_icnt, 32'd1, "PERF_C2_icnt");
        check_eq(pc_ssc,  32'd1, "PERF_C2_ss");
        check_eq(pc_ffc,  32'd1, "PERF_C2_ffp");

        // Cycle 3: commit +2, stall_branch=1, all 3 FUs active
        @(negedge clk);
        pc_cmt = 2'd2;
        pc_sd = 1'b0; pc_ss = 1'b0; pc_sb = 1'b1;
        pc_fint = 1'b1; pc_ffp = 1'b1; pc_flsu = 1'b1;
        @(posedge clk); #1;
        check_eq(pc_tot,  32'd3, "PERF_C3_tot");
        check_eq(pc_icnt, 32'd3, "PERF_C3_icnt");
        check_eq(pc_sdc,  32'd1, "PERF_C3_sd");
        check_eq(pc_ssc,  32'd1, "PERF_C3_ss");
        check_eq(pc_sbc,  32'd1, "PERF_C3_sb");
        check_eq(pc_fic,  32'd2, "PERF_C3_fint");
        check_eq(pc_ffc,  32'd2, "PERF_C3_ffp");
        check_eq(pc_flc,  32'd1, "PERF_C3_flsu");

        // Cycle 4: halted_i = 1 with all inputs high -> MUST FREEZE immediately!
        @(negedge clk);
        pc_halted = 1'b1; pc_cmt = 2'd2;
        pc_sd = 1'b1; pc_ss = 1'b1; pc_sb = 1'b1;
        pc_fint = 1'b1; pc_ffp = 1'b1; pc_flsu = 1'b1;
        @(posedge clk); #1;
        check_eq(pc_tot,  32'd3, "PERF_HALT1_tot");
        check_eq(pc_icnt, 32'd3, "PERF_HALT1_icnt");
        check_eq(pc_sdc,  32'd1, "PERF_HALT1_sd");
        check_eq(pc_ssc,  32'd1, "PERF_HALT1_ss");
        check_eq(pc_sbc,  32'd1, "PERF_HALT1_sb");
        check_eq(pc_fic,  32'd2, "PERF_HALT1_fint");
        check_eq(pc_ffc,  32'd2, "PERF_HALT1_ffp");
        check_eq(pc_flc,  32'd1, "PERF_HALT1_flsu");

        // Cycle 5: even if halted_i drops, counters stay permanently frozen until rst
        @(negedge clk); pc_halted = 1'b0;
        @(posedge clk); #1;
        check_eq(pc_tot,  32'd3, "PERF_HALT2_tot");
        check_eq(pc_icnt, 32'd3, "PERF_HALT2_icnt");

        // Cycle 6: new synchronous rst clears all 8 counters and unfreezes
        @(negedge clk); pc_rst = 1'b1;
        @(posedge clk); #1;
        check_eq(pc_tot,  32'd0, "PERF_RERST_tot");
        check_eq(pc_icnt, 32'd0, "PERF_RERST_icnt");

        @(negedge clk); pc_rst = 1'b0; pc_cmt = 2'd2;
        @(posedge clk); #1;
        check_eq(pc_tot,  32'd1, "PERF_POSTRST_tot");
        check_eq(pc_icnt, 32'd2, "PERF_POSTRST_icnt");

        // =====================================================================
        // FINAL SUMMARY
        // =====================================================================
        if (err_cnt == 0) begin
            $display("========================================================");
            $display("[PASS] tb_frontend: ALL %0d checks passed (0 errors)!", chk_cnt);
            $display("========================================================");
            $finish;
        end else begin
            $display("========================================================");
            $display("[FAIL] tb_frontend: %0d errors out of %0d checks!", err_cnt, chk_cnt);
            $display("========================================================");
            $fatal(1);
        end
    end

endmodule
