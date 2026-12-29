// =============================================================================
// File: tb/unit/tb_inorder_core.v
// Owner: Member 4 (Branch: feat/m4-inorder-core)
// Description:
//   Self-checking unit testbench for Member 4's Policy A & B core:
//     1. regfile_arch: writable R0, dual-write collision (port 1 wins),
//        same-cycle WB-to-ID bypass, REG_INIT_HEX reset loading.
//     2. inorder_hazard_unit: R0 RAW/WAW hazard detection, load-use stall,
//        NUM_INT_ALU=1 vs 2 vs 4 structural checks, forwarding priority
//        (EX1 > EX0 > MEM > WB1 > WB0 > RF), Policy A vs B FP scoreboard.
//     3. inorder_core M1 (FETCH_WIDTH=1, POLICY=0) & M2 (FETCH_WIDTH=2, POLICY=0):
//        ALU forwarding, load-use stall, store+load round-trip, branch
//        mispredict flush, writable R0, dual-issue IPC > 1, skid buffer
//        zero-drop on intra-bundle RAW, HALT draining.
//     4. inorder_core Policy B (FETCH_WIDTH=2, POLICY=1, FP_LATENCY=3):
//        verifies younger independent ADD writes regfile_arch OUT-OF-ORDER
//        ahead of an older 3-cycle FMUL, while WAW/RAW ops stall safely.
// =============================================================================

`timescale 1ns / 1ps
`include "cpu_defs.vh"

module tb_inorder_core;

    reg clk;
    initial clk = 1'b0;
    always #5 clk = ~clk;

    integer pass_cnt;
    integer fail_cnt;

    task check_eq32;
        input [31:0] got;
        input [31:0] exp;
        input [8*64-1:0] label;
        begin
            if (got === exp) begin
                pass_cnt = pass_cnt + 1;
            end else begin
                $display("[FAIL] %0s: got=0x%08X exp=0x%08X", label, got, exp);
                fail_cnt = fail_cnt + 1;
            end
        end
    endtask

    task check_eq1;
        input got;
        input exp;
        input [8*64-1:0] label;
        begin
            if (got === exp) begin
                pass_cnt = pass_cnt + 1;
            end else begin
                $display("[FAIL] %0s: got=%0b exp=%0b", label, got, exp);
                fail_cnt = fail_cnt + 1;
            end
        end
    endtask

    task check_eq3;
        input [2:0] got;
        input [2:0] exp;
        input [8*64-1:0] label;
        begin
            if (got === exp) begin
                pass_cnt = pass_cnt + 1;
            end else begin
                $display("[FAIL] %0s: got=%0d exp=%0d", label, got, exp);
                fail_cnt = fail_cnt + 1;
            end
        end
    endtask

    // Helper: pack a decoded UOP matching cpu_defs.vh layout
    function [`UOP_W-1:0] make_uop;
        input                  valid;
        input [31:0]           pc;
        input [`FU_W-1:0]      fu;
        input [`ALU_OP_W-1:0]  op;
        input [4:0]            rd;
        input [4:0]            rs1;
        input [4:0]            rs2;
        input                  rd_v;
        input                  rs1_v;
        input                  rs2_v;
        input                  use_imm;
        input [31:0]           imm;
        input                  is_ld;
        input                  is_st;
        input                  is_br;
        input                  is_jmp;
        input                  is_fp;
        input                  is_hlt;
        input                  pred_t;
        input [31:0]           pred_tgt;
        reg [`UOP_W-1:0] u;
        begin
            u = {`UOP_W{1'b0}};
            u[`UOP_VALID_BIT]       = valid;
            u[`UOP_PC_RNG]          = pc;
            u[`UOP_FU_RNG]          = fu;
            u[`UOP_ALU_OP_RNG]      = op;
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
            make_uop = u;
        end
    endfunction

    // =========================================================================
    // TEST 1: regfile_arch (writable R0, collision, bypass, REG_INIT_HEX)
    // =========================================================================
    reg         rf_rst;
    reg  [4:0]  rf_ra0, rf_ra1, rf_ra2, rf_ra3, rf_dbg_a;
    wire [31:0] rf_rd0, rf_rd1, rf_rd2, rf_rd3, rf_dbg_d;
    reg         rf_we0, rf_we1;
    reg  [4:0]  rf_wa0, rf_wa1;
    reg  [31:0] rf_wd0, rf_wd1;

    regfile_arch #(
        .REG_INIT_HEX ("programs/prog2_rename_8inst.reg.hex")
    ) u_rf_test (
        .clk         (clk),
        .rst         (rf_rst),
        .raddr0_i    (rf_ra0), .rdata0_o (rf_rd0),
        .raddr1_i    (rf_ra1), .rdata1_o (rf_rd1),
        .raddr2_i    (rf_ra2), .rdata2_o (rf_rd2),
        .raddr3_i    (rf_ra3), .rdata3_o (rf_rd3),
        .we0_i       (rf_we0), .waddr0_i (rf_wa0), .wdata0_i (rf_wd0),
        .we1_i       (rf_we1), .waddr1_i (rf_wa1), .wdata1_i (rf_wd1),
        .dbg_raddr_i (rf_dbg_a), .dbg_rdata_o (rf_dbg_d)
    );

    // =========================================================================
    // TEST 2: inorder_hazard_unit (Policy A, Policy B, ALU=1/2/4, R0, fwd)
    // =========================================================================
    reg                hu_rst, hu_flush;
    reg  [`UOP_W-1:0]  hu_u0, hu_u1;
    reg                hu_ex0_v, hu_ex0_rdv, hu_ex0_ld;
    reg  [4:0]         hu_ex0_rd;
    reg                hu_ex1_v, hu_ex1_rdv, hu_ex1_ld;
    reg  [4:0]         hu_ex1_rd;
    reg                hu_mem_v, hu_mem_rdv;
    reg  [4:0]         hu_mem_rd;
    reg                hu_wb0_v, hu_wb1_v, hu_fp_wb_v;
    reg  [4:0]         hu_wb0_rd, hu_wb1_rd, hu_fp_wb_rd;

    wire       huA_iss0, huA_iss1, huA_stall, huA_sd, huA_ss;
    wire [2:0] huA_f01, huA_f02, huA_f11, huA_f12;
    inorder_hazard_unit #(.FETCH_WIDTH(2), .POLICY(`POLICY_A), .NUM_INT_ALU(2), .FP_LATENCY(3)) u_hu_polA (
        .clk(clk), .rst(hu_rst), .flush_i(hu_flush),
        .id_uop0_i(hu_u0), .id_uop1_i(hu_u1),
        .ex0_valid_i(hu_ex0_v), .ex0_rd_valid_i(hu_ex0_rdv), .ex0_rd_i(hu_ex0_rd), .ex0_is_load_i(hu_ex0_ld),
        .ex1_valid_i(hu_ex1_v), .ex1_rd_valid_i(hu_ex1_rdv), .ex1_rd_i(hu_ex1_rd), .ex1_is_load_i(hu_ex1_ld),
        .mem_valid_i(hu_mem_v), .mem_rd_valid_i(hu_mem_rdv), .mem_rd_i(hu_mem_rd),
        .wb0_valid_i(hu_wb0_v), .wb0_rd_i(hu_wb0_rd),
        .wb1_valid_i(hu_wb1_v), .wb1_rd_i(hu_wb1_rd),
        .fp_wb_valid_i(hu_fp_wb_v), .fp_wb_rd_i(hu_fp_wb_rd),
        .issue0_ok_o(huA_iss0), .issue1_ok_o(huA_iss1),
        .stall_fetch_o(huA_stall), .stall_data_o(huA_sd), .stall_struct_o(huA_ss),
        .fwd_l0_rs1_o(huA_f01), .fwd_l0_rs2_o(huA_f02),
        .fwd_l1_rs1_o(huA_f11), .fwd_l1_rs2_o(huA_f12)
    );

    wire       huB_iss0, huB_iss1, huB_stall, huB_sd, huB_ss;
    wire [2:0] huB_f01, huB_f02, huB_f11, huB_f12;
    inorder_hazard_unit #(.FETCH_WIDTH(2), .POLICY(`POLICY_B), .NUM_INT_ALU(2), .FP_LATENCY(3)) u_hu_polB (
        .clk(clk), .rst(hu_rst), .flush_i(hu_flush),
        .id_uop0_i(hu_u0), .id_uop1_i(hu_u1),
        .ex0_valid_i(hu_ex0_v), .ex0_rd_valid_i(hu_ex0_rdv), .ex0_rd_i(hu_ex0_rd), .ex0_is_load_i(hu_ex0_ld),
        .ex1_valid_i(hu_ex1_v), .ex1_rd_valid_i(hu_ex1_rdv), .ex1_rd_i(hu_ex1_rd), .ex1_is_load_i(hu_ex1_ld),
        .mem_valid_i(hu_mem_v), .mem_rd_valid_i(hu_mem_rdv), .mem_rd_i(hu_mem_rd),
        .wb0_valid_i(hu_wb0_v), .wb0_rd_i(hu_wb0_rd),
        .wb1_valid_i(hu_wb1_v), .wb1_rd_i(hu_wb1_rd),
        .fp_wb_valid_i(hu_fp_wb_v), .fp_wb_rd_i(hu_fp_wb_rd),
        .issue0_ok_o(huB_iss0), .issue1_ok_o(huB_iss1),
        .stall_fetch_o(huB_stall), .stall_data_o(huB_sd), .stall_struct_o(huB_ss),
        .fwd_l0_rs1_o(huB_f01), .fwd_l0_rs2_o(huB_f02),
        .fwd_l1_rs1_o(huB_f11), .fwd_l1_rs2_o(huB_f12)
    );

    wire hu1_iss0, hu1_iss1, hu1_stall, hu1_sd, hu1_ss;
    inorder_hazard_unit #(.FETCH_WIDTH(2), .POLICY(`POLICY_A), .NUM_INT_ALU(1), .FP_LATENCY(1)) u_hu_alu1 (
        .clk(clk), .rst(hu_rst), .flush_i(hu_flush),
        .id_uop0_i(hu_u0), .id_uop1_i(hu_u1),
        .ex0_valid_i(1'b0), .ex0_rd_valid_i(1'b0), .ex0_rd_i(5'd0), .ex0_is_load_i(1'b0),
        .ex1_valid_i(1'b0), .ex1_rd_valid_i(1'b0), .ex1_rd_i(5'd0), .ex1_is_load_i(1'b0),
        .mem_valid_i(1'b0), .mem_rd_valid_i(1'b0), .mem_rd_i(5'd0),
        .wb0_valid_i(1'b0), .wb0_rd_i(5'd0), .wb1_valid_i(1'b0), .wb1_rd_i(5'd0),
        .fp_wb_valid_i(1'b0), .fp_wb_rd_i(5'd0),
        .issue0_ok_o(hu1_iss0), .issue1_ok_o(hu1_iss1),
        .stall_fetch_o(hu1_stall), .stall_data_o(hu1_sd), .stall_struct_o(hu1_ss),
        .fwd_l0_rs1_o(), .fwd_l0_rs2_o(), .fwd_l1_rs1_o(), .fwd_l1_rs2_o()
    );

    wire hu4_iss0, hu4_iss1, hu4_stall, hu4_sd, hu4_ss;
    inorder_hazard_unit #(.FETCH_WIDTH(2), .POLICY(`POLICY_B), .NUM_INT_ALU(4), .FP_LATENCY(3)) u_hu_alu4 (
        .clk(clk), .rst(hu_rst), .flush_i(hu_flush),
        .id_uop0_i(hu_u0), .id_uop1_i(hu_u1),
        .ex0_valid_i(1'b0), .ex0_rd_valid_i(1'b0), .ex0_rd_i(5'd0), .ex0_is_load_i(1'b0),
        .ex1_valid_i(1'b0), .ex1_rd_valid_i(1'b0), .ex1_rd_i(5'd0), .ex1_is_load_i(1'b0),
        .mem_valid_i(1'b0), .mem_rd_valid_i(1'b0), .mem_rd_i(5'd0),
        .wb0_valid_i(1'b0), .wb0_rd_i(5'd0), .wb1_valid_i(1'b0), .wb1_rd_i(5'd0),
        .fp_wb_valid_i(1'b0), .fp_wb_rd_i(5'd0),
        .issue0_ok_o(hu4_iss0), .issue1_ok_o(hu4_iss1),
        .stall_fetch_o(hu4_stall), .stall_data_o(hu4_sd), .stall_struct_o(hu4_ss),
        .fwd_l0_rs1_o(), .fwd_l0_rs2_o(), .fwd_l1_rs1_o(), .fwd_l1_rs2_o()
    );

    // =========================================================================
    // TEST 3 & 4: Full cpu_top instances (M1 Scalar, M2 Pol A, M3 Pol B)
    // =========================================================================
    reg         c_rst;
    reg  [4:0]  c_dbg_reg;
    reg  [31:0] c_dbg_dmem;

    // M1 Scalar Policy A (FW=1, POLICY=0)
    wire        m1_halted;
    wire [31:0] m1_cyc, m1_cmt, m1_sd, m1_ss, m1_sb, m1_reg_d, m1_dmem_d;
    cpu_top #(
        .FETCH_WIDTH(1), .POLICY(`POLICY_A), .NUM_INT_ALU(1), .FP_LATENCY(3), .BP_MODE(`BP_STATIC_BTFN)
    ) u_cpu_m1 (
        .clk(clk), .rst(c_rst), .halted_o(m1_halted),
        .total_cycles_o(m1_cyc), .committed_insts_o(m1_cmt),
        .stall_data_cycles_o(m1_sd), .stall_struct_cycles_o(m1_ss), .stall_branch_cycles_o(m1_sb),
        .fu_int_active_cycles_o(), .fu_fp_active_cycles_o(), .fu_lsu_active_cycles_o(),
        .dbg_reg_addr_i(c_dbg_reg), .dbg_reg_data_o(m1_reg_d),
        .dbg_dmem_addr_i(c_dbg_dmem), .dbg_dmem_data_o(m1_dmem_d)
    );

    // M2 2-Way Policy A (FW=2, POLICY=0)
    wire        m2_halted;
    wire [31:0] m2_cyc, m2_cmt, m2_sd, m2_ss, m2_sb, m2_reg_d, m2_dmem_d;
    cpu_top #(
        .FETCH_WIDTH(2), .POLICY(`POLICY_A), .NUM_INT_ALU(2), .FP_LATENCY(3), .BP_MODE(`BP_STATIC_BTFN)
    ) u_cpu_m2 (
        .clk(clk), .rst(c_rst), .halted_o(m2_halted),
        .total_cycles_o(m2_cyc), .committed_insts_o(m2_cmt),
        .stall_data_cycles_o(m2_sd), .stall_struct_cycles_o(m2_ss), .stall_branch_cycles_o(m2_sb),
        .fu_int_active_cycles_o(), .fu_fp_active_cycles_o(), .fu_lsu_active_cycles_o(),
        .dbg_reg_addr_i(c_dbg_reg), .dbg_reg_data_o(m2_reg_d),
        .dbg_dmem_addr_i(c_dbg_dmem), .dbg_dmem_data_o(m2_dmem_d)
    );

    // M3 2-Way Policy B (FW=2, POLICY=1, FP_LATENCY=3)
    wire        m3_halted;
    wire [31:0] m3_cyc, m3_cmt, m3_sd, m3_ss, m3_sb, m3_reg_d, m3_dmem_d;
    cpu_top #(
        .FETCH_WIDTH(2), .POLICY(`POLICY_B), .NUM_INT_ALU(2), .FP_LATENCY(3), .BP_MODE(`BP_STATIC_BTFN)
    ) u_cpu_m3 (
        .clk(clk), .rst(c_rst), .halted_o(m3_halted),
        .total_cycles_o(m3_cyc), .committed_insts_o(m3_cmt),
        .stall_data_cycles_o(m3_sd), .stall_struct_cycles_o(m3_ss), .stall_branch_cycles_o(m3_sb),
        .fu_int_active_cycles_o(), .fu_fp_active_cycles_o(), .fu_lsu_active_cycles_o(),
        .dbg_reg_addr_i(c_dbg_reg), .dbg_reg_data_o(m3_reg_d),
        .dbg_dmem_addr_i(c_dbg_dmem), .dbg_dmem_data_o(m3_dmem_d)
    );

    // Direct Policy B inorder_core test to observe exact OoO writeback timing
    reg                pb_rst;
    reg  [`UOP_W-1:0]  pb_u0, pb_u1;
    wire               pb_halted;
    reg  [4:0]         pb_dbg_a;
    wire [31:0]        pb_dbg_d;
    inorder_core #(
        .FETCH_WIDTH(2), .POLICY(`POLICY_B), .NUM_INT_ALU(2), .FP_LATENCY(3),
        .REG_INIT_HEX("programs/directed/test04_waw_war_scoreboard.reg.hex")
    ) u_pb_ooo_obs (
        .clk(clk), .rst(pb_rst),
        .uop0_i(pb_u0), .uop1_i(pb_u1),
        .fetch_stall_o(), .fetch_flush_o(), .redirect_valid_o(), .redirect_pc_o(), .halt_fetch_o(),
        .bp_upd_valid_o(), .bp_upd_pc_o(), .bp_upd_taken_o(), .bp_upd_target_o(),
        .dmem_re_o(), .dmem_raddr_o(), .dmem_rdata_i(32'd0),
        .dmem_we_o(), .dmem_waddr_o(), .dmem_wdata_o(),
        .halted_o(pb_halted), .perf_commit_cnt_o(),
        .perf_stall_data_o(), .perf_stall_struct_o(), .perf_stall_branch_o(),
        .perf_fu_int_active_o(), .perf_fu_fp_active_o(), .perf_fu_lsu_active_o(),
        .dbg_reg_addr_i(pb_dbg_a), .dbg_reg_data_o(pb_dbg_d)
    );

    // Instruction encoding helpers
    function [31:0] enc_r;
        input [5:0] op, funct;
        input [4:0] rd, rs1, rs2, shamt;
        enc_r = {op, rd, rs1, rs2, shamt, funct};
    endfunction

    function [31:0] enc_i;
        input [5:0]  op;
        input [4:0]  r25_21, rs1;
        input [15:0] imm16;
        enc_i = {op, r25_21, rs1, imm16};
    endfunction

    integer k, cyc, saw_ooo_r6_before_r5;

    task load_imem_all;
        input integer idx;
        input [31:0] word;
        begin
            u_cpu_m1.u_imem.mem[idx] = word;
            u_cpu_m2.u_imem.mem[idx] = word;
            u_cpu_m3.u_imem.mem[idx] = word;
        end
    endtask

    initial begin
        $dumpfile("build/tb_inorder_core.vcd");
        $dumpvars(0, tb_inorder_core);

        pass_cnt = 0;
        fail_cnt = 0;

        // ---------------------------------------------------------------------
        // Initialize all test inputs
        // ---------------------------------------------------------------------
        rf_rst = 1'b1; rf_ra0 = 0; rf_ra1 = 0; rf_ra2 = 0; rf_ra3 = 0; rf_dbg_a = 0;
        rf_we0 = 0; rf_we1 = 0; rf_wa0 = 0; rf_wa1 = 0; rf_wd0 = 0; rf_wd1 = 0;

        hu_rst = 1'b1; hu_flush = 0; hu_u0 = 0; hu_u1 = 0;
        hu_ex0_v = 0; hu_ex0_rdv = 0; hu_ex0_rd = 0; hu_ex0_ld = 0;
        hu_ex1_v = 0; hu_ex1_rdv = 0; hu_ex1_rd = 0; hu_ex1_ld = 0;
        hu_mem_v = 0; hu_mem_rdv = 0; hu_mem_rd = 0;
        hu_wb0_v = 0; hu_wb0_rd = 0; hu_wb1_v = 0; hu_wb1_rd = 0;
        hu_fp_wb_v = 0; hu_fp_wb_rd = 0;

        c_rst = 1'b1; c_dbg_reg = 0; c_dbg_dmem = 0;
        pb_rst = 1'b1; pb_u0 = 0; pb_u1 = 0; pb_dbg_a = 0;

        for (k = 0; k < 1024; k = k + 1)
            load_imem_all(k, `NOP_INST);

        // =====================================================================
        // SECTION 1: regfile_arch tests
        // =====================================================================
        $display("=== [1/4] Testing regfile_arch.v ===");
        repeat (2) @(posedge clk);
        @(negedge clk);
        rf_rst = 1'b0;
        #1;
        // Verify REG_INIT_HEX loaded prog2_rename_8inst.reg.hex (R0=100, R1=10, R2=20, R3=25, R10=30)
        rf_ra0 = 5'd0; rf_ra1 = 5'd1; rf_ra2 = 5'd3; rf_ra3 = 5'd10; rf_dbg_a = 5'd0;
        #1;
        check_eq32(rf_rd0, 32'd100, "rf REG_INIT_HEX R0=100");
        check_eq32(rf_rd1, 32'd10,  "rf REG_INIT_HEX R1=10");
        check_eq32(rf_rd2, 32'd25,  "rf REG_INIT_HEX R3=25");
        check_eq32(rf_rd3, 32'd30,  "rf REG_INIT_HEX R10=30");
        check_eq32(rf_dbg_d, 32'd100, "rf dbg port R0=100");

        // Write non-zero value to R0 + check same-cycle WB-to-ID bypass
        rf_we0 = 1'b1; rf_wa0 = 5'd0; rf_wd0 = 32'hDEAD_BEEF;
        rf_we1 = 1'b0;
        rf_ra0 = 5'd0;
        #1;
        check_eq32(rf_rd0, 32'hDEAD_BEEF, "rf bypass R0 port0");
        @(posedge clk); @(negedge clk);
        rf_we0 = 1'b0; #1;
        check_eq32(rf_rd0, 32'hDEAD_BEEF, "rf stored R0 non-zero");

        // Dual-write collision on R0: port 1 (younger) MUST win
        rf_we0 = 1'b1; rf_wa0 = 5'd0; rf_wd0 = 32'h1111_2222;
        rf_we1 = 1'b1; rf_wa1 = 5'd0; rf_wd1 = 32'h3333_4444;
        rf_ra0 = 5'd0; #1;
        check_eq32(rf_rd0, 32'h3333_4444, "rf bypass collision port1 wins on R0");
        @(posedge clk); @(negedge clk);
        rf_we0 = 1'b0; rf_we1 = 1'b0; #1;
        check_eq32(rf_rd0, 32'h3333_4444, "rf stored collision port1 wins on R0");

        // Synchronous reset restores REG_INIT_HEX
        rf_rst = 1'b1;
        @(posedge clk); @(negedge clk);
        rf_rst = 1'b0; #1;
        check_eq32(rf_rd0, 32'd100, "rf reset reloads REG_INIT_HEX R0");

        // =====================================================================
        // SECTION 2: inorder_hazard_unit tests
        // =====================================================================
        $display("=== [2/4] Testing inorder_hazard_unit.v ===");
        @(posedge clk); @(negedge clk);
        hu_rst = 1'b0;

        // 2A. Intra-bundle RAW on R0 must serialize Lane 1
        hu_u0 = make_uop(1, 0, `FU_INT, `INT_OP_ADD, 5'd0, 5'd1, 5'd2, 1,1,1,0,0, 0,0,0,0,0,0,0,0);
        hu_u1 = make_uop(1, 4, `FU_INT, `INT_OP_ADD, 5'd3, 5'd0, 5'd4, 1,1,1,0,0, 0,0,0,0,0,0,0,0);
        #1;
        check_eq1(huA_iss0, 1'b1, "hu intra-RAW R0 iss0");
        check_eq1(huA_iss1, 1'b0, "hu intra-RAW R0 blocks iss1");
        check_eq1(huA_sd,   1'b1, "hu intra-RAW R0 stall_data");

        // 2B. Intra-bundle WAW on R0 must serialize Lane 1
        hu_u1 = make_uop(1, 4, `FU_INT, `INT_OP_ADD, 5'd0, 5'd5, 5'd6, 1,1,1,0,0, 0,0,0,0,0,0,0,0);
        #1;
        check_eq1(huA_iss1, 1'b0, "hu intra-WAW R0 blocks iss1");
        check_eq1(huA_sd,   1'b1, "hu intra-WAW R0 stall_data");

        // 2C. Independent INT+INT: NUM_INT_ALU=1 blocks iss1 (struct), =2 and =4 allow iss1!
        hu_u1 = make_uop(1, 4, `FU_INT, `INT_OP_ADD, 5'd3, 5'd5, 5'd6, 1,1,1,0,0, 0,0,0,0,0,0,0,0);
        #1;
        check_eq1(hu1_iss1, 1'b0, "hu ALU=1 blocks 2nd INT");
        check_eq1(hu1_ss,   1'b1, "hu ALU=1 stall_struct");
        check_eq1(huA_iss1, 1'b1, "hu ALU=2 dual-issues 2 INTs");
        check_eq1(hu4_iss1, 1'b1, "hu ALU=4 dual-issues 2 INTs (no 2-bit wrap!)");

        // 2D. Forwarding priority: EX1(2) > EX0(1) > MEM(3) > WB1(5) > WB0(4) > RF(0) on R0
        hu_ex1_v = 1; hu_ex1_rdv = 1; hu_ex1_ld = 0; hu_ex1_rd = 5'd0;
        hu_ex0_v = 1; hu_ex0_rdv = 1; hu_ex0_ld = 0; hu_ex0_rd = 5'd0;
        hu_mem_v = 1; hu_mem_rdv = 1; hu_mem_rd = 5'd0;
        hu_wb1_v = 1; hu_wb1_rd = 5'd0;
        hu_wb0_v = 1; hu_wb0_rd = 5'd0;
        hu_u0 = make_uop(1, 0, `FU_INT, `INT_OP_ADD, 5'd7, 5'd0, 5'd1, 1,1,1,0,0, 0,0,0,0,0,0,0,0);
        hu_u1 = {`UOP_W{1'b0}};
        #1; check_eq3(huA_f01, 3'd2, "fwd prio EX1 on R0");
        hu_ex1_v = 0; #1; check_eq3(huA_f01, 3'd1, "fwd prio EX0 on R0");
        hu_ex0_v = 0; #1; check_eq3(huA_f01, 3'd3, "fwd prio MEM on R0");
        hu_mem_v = 0; #1; check_eq3(huA_f01, 3'd5, "fwd prio WB1 on R0");
        hu_wb1_v = 0; #1; check_eq3(huA_f01, 3'd4, "fwd prio WB0 on R0");
        hu_wb0_v = 0; #1; check_eq3(huA_f01, 3'd0, "fwd prio RF on R0");

        // 2E. Load-use stall on R0
        hu_ex0_v = 1; hu_ex0_rdv = 1; hu_ex0_ld = 1; hu_ex0_rd = 5'd0;
        #1;
        check_eq1(huA_iss0, 1'b0, "hu load-use R0 blocks iss0");
        check_eq1(huA_sd,   1'b1, "hu load-use R0 stall_data");
        hu_ex0_v = 0; hu_ex0_ld = 0;

        // 2F. Policy A vs Policy B multi-cycle FP scoreboard
        hu_u0 = make_uop(1, 0, `FU_FP, `FP_OP_MUL, 5'd5, 5'd1, 5'd2, 1,1,1,0,0, 0,0,0,0,1,0,0,0);
        hu_u1 = {`UOP_W{1'b0}};
        @(posedge clk); @(negedge clk); // Issue FMUL R5 into both Policy A & B scoreboards

        // Next cycle: independent ADD R6, R1, R2
        hu_u0 = make_uop(1, 4, `FU_INT, `INT_OP_ADD, 5'd6, 5'd1, 5'd2, 1,1,1,0,0, 0,0,0,0,0,0,0,0);
        #1;
        check_eq1(huA_iss0, 1'b0, "hu PolA holds indep ADD behind FP");
        check_eq1(huA_ss,   1'b1, "hu PolA stall_struct during FP");
        check_eq1(huB_iss0, 1'b1, "hu PolB issues indep ADD during FP");

        // Next cycle: WAW on R5 must stall in Policy B too
        hu_u0 = make_uop(1, 8, `FU_INT, `INT_OP_ADD, 5'd5, 5'd1, 5'd2, 1,1,1,0,0, 0,0,0,0,0,0,0,0);
        #1;
        check_eq1(huB_iss0, 1'b0, "hu PolB stalls WAW on R5");
        check_eq1(huB_sd,   1'b1, "hu PolB WAW stall_data");

        // Clear FP scoreboard on R5 -> both PolA and PolB unblock!
        hu_fp_wb_v = 1'b1; hu_fp_wb_rd = 5'd5;
        @(posedge clk); @(negedge clk);
        hu_fp_wb_v = 1'b0;
        #1;
        check_eq1(huA_iss0, 1'b1, "hu PolA unblocks after FP wb");
        check_eq1(huB_iss0, 1'b1, "hu PolB unblocks after FP wb");

        // =====================================================================
        // SECTION 3: Full cpu_top — M1 Scalar vs M2 Policy A vs M3 Policy B
        //   Program tests: writable R0, ALU forwarding, dual-issue indep ops,
        //   skid buffer (intra-bundle RAW), store+load round-trip, branch
        //   mispredict squashing speculative store, HALT drain.
        // =====================================================================
        $display("=== [3/4] Testing cpu_top M1 (FW=1), M2 (PolA FW=2), M3 (PolB FW=2) ===");
        load_imem_all(0,  enc_i(`OP_ADDI, 5'd1, 5'd0, 16'd10));              // R1 = 10
        load_imem_all(1,  enc_i(`OP_ADDI, 5'd2, 5'd0, 16'd20));              // R2 = 20
        load_imem_all(2,  enc_i(`OP_ADDI, 5'd3, 5'd0, 16'd30));              // R3 = 30
        load_imem_all(3,  enc_i(`OP_ADDI, 5'd4, 5'd0, 16'd40));              // R4 = 40
        load_imem_all(4,  enc_r(`OP_ALU_R, `FUNCT_ADD, 5'd0, 5'd1, 5'd2, 0));// R0 = 30 (writable R0!)
        load_imem_all(5,  enc_r(`OP_ALU_R, `FUNCT_ADD, 5'd5, 5'd0, 5'd3, 0));// R5 = 60 (intra-bundle RAW on R0!)
        load_imem_all(6,  enc_i(`OP_STORE, 5'd5, 5'd1, 16'd6));              // DMEM[16/4=4] = 60
        load_imem_all(7,  enc_i(`OP_LOAD,  5'd6, 5'd1, 16'd6));              // R6 = 60
        load_imem_all(8,  enc_i(`OP_ADDI,  5'd7, 5'd6, 16'd5));              // R7 = 65 (load-use!)
        load_imem_all(9,  enc_i(`OP_BEQ,   5'd5, 5'd6, 16'd2));              // forward taken -> PC=12*4 (skips poison!)
        load_imem_all(10, enc_i(`OP_STORE, 5'd7, 5'd1, 16'd6));              // POISON store (must be squashed!)
        load_imem_all(11, enc_i(`OP_ADDI,  5'd0, 5'd0, 16'd999));            // POISON R0 write (must be squashed!)
        load_imem_all(12, enc_i(`OP_LOAD,  5'd8, 5'd1, 16'd6));              // R8 = 60
        load_imem_all(13, enc_i(`OP_HALT,  5'd0, 5'd0, 16'd0));              // HALT (13 dynamic insts)

        repeat (3) @(posedge clk);
        @(negedge clk);
        c_rst = 1'b0;

        for (cyc = 0; cyc < 200; cyc = cyc + 1) begin
            @(posedge clk);
            if (m1_halted && m2_halted && m3_halted)
                cyc = 200;
        end
        #1;
        check_eq1(m1_halted, 1'b1, "M1 halted");
        check_eq1(m2_halted, 1'b1, "M2 halted");
        check_eq1(m3_halted, 1'b1, "M3 halted");

        // Verify architectural registers & DMEM across all 3 cores
        c_dbg_reg = 5'd0;  c_dbg_dmem = 32'd16; #1;
        check_eq32(m1_reg_d, 32'd30, "M1 R0=30");
        check_eq32(m2_reg_d, 32'd30, "M2 R0=30");
        check_eq32(m3_reg_d, 32'd30, "M3 R0=30");
        check_eq32(m1_dmem_d, 32'd60, "M1 DMEM[4]=60 (poison squashed)");
        check_eq32(m2_dmem_d, 32'd60, "M2 DMEM[4]=60 (poison squashed)");
        check_eq32(m3_dmem_d, 32'd60, "M3 DMEM[4]=60 (poison squashed)");

        c_dbg_reg = 5'd5; #1;
        check_eq32(m1_reg_d, 32'd60, "M1 R5=60 (skid/fwd)");
        check_eq32(m2_reg_d, 32'd60, "M2 R5=60 (skid/fwd)");
        check_eq32(m3_reg_d, 32'd60, "M3 R5=60 (skid/fwd)");

        c_dbg_reg = 5'd7; #1;
        check_eq32(m1_reg_d, 32'd65, "M1 R7=65 (load-use)");
        check_eq32(m2_reg_d, 32'd65, "M2 R7=65 (load-use)");
        check_eq32(m3_reg_d, 32'd65, "M3 R7=65 (load-use)");

        c_dbg_reg = 5'd8; #1;
        check_eq32(m1_reg_d, 32'd60, "M1 R8=60");
        check_eq32(m2_reg_d, 32'd60, "M2 R8=60");
        check_eq32(m3_reg_d, 32'd60, "M3 R8=60");

        // Verify exact dynamic committed instruction count (11 non-squashed insts before HALT)
        check_eq32(m1_cmt, 32'd11, "M1 committed_insts=11");
        check_eq32(m2_cmt, 32'd11, "M2 committed_insts=11");
        check_eq32(m3_cmt, 32'd11, "M3 committed_insts=11");

        // Verify 2-way M2 finishes strictly faster than scalar M1!
        if (m2_cyc < m1_cyc) begin
            pass_cnt = pass_cnt + 1;
        end else begin
            $display("[FAIL] M2 dual-issue (%0d cyc) should be faster than M1 scalar (%0d cyc)", m2_cyc, m1_cyc);
            fail_cnt = fail_cnt + 1;
        end
        $display("  Perf: M1=%0d cyc, M2(PolA)=%0d cyc, M3(PolB)=%0d cyc (cmt=%0d)", m1_cyc, m2_cyc, m3_cyc, m2_cmt);

        // =====================================================================
        // SECTION 4: Policy B Out-of-Order Completion Observation
        //   Issue older 3-cycle FMUL R5, R1, R2 + younger indep ADDI R6, R4, 1
        //   Confirm R6 writes regfile_arch BEFORE R5 finishes, then WAW R5=105!
        // =====================================================================
        $display("=== [4/4] Testing Policy B OoO Completion ahead of 3-cycle FMUL ===");
        saw_ooo_r6_before_r5 = 0;
        repeat (3) @(posedge clk);
        @(negedge clk);
        pb_rst = 1'b0;

        // Cycle 0: FMUL R5, R1, R2 (2.0f*3.0f=6.0f) + ADDI R6, R4, 1 (11)
        pb_u0 = make_uop(1, 0, `FU_FP,  `FP_OP_MUL, 5'd5, 5'd1, 5'd2, 1,1,1,0,0,     0,0,0,0,1,0,0,0);
        pb_u1 = make_uop(1, 4, `FU_INT, `INT_OP_ADD, 5'd6, 5'd4, 5'd0, 1,1,0,1,32'd1, 0,0,0,0,0,0,0,0);
        @(posedge clk); @(negedge clk);

        // Cycle 1: ADDI R5, R10, 5 (WAW on R5 -> stalls!) + HALT
        pb_u0 = make_uop(1, 8,  `FU_INT, `INT_OP_ADD, 5'd5, 5'd10, 5'd0, 1,1,0,1,32'd5, 0,0,0,0,0,0,0,0);
        pb_u1 = make_uop(1, 12, `FU_SYS, 4'd0,        5'd0, 5'd0,  5'd0, 0,0,0,0,32'd0, 0,0,0,0,0,1,0,0);

        for (cyc = 0; cyc < 20 && !pb_halted; cyc = cyc + 1) begin
            @(posedge clk); #1;
            // Check committed regfile_arch values directly via debug port
            pb_dbg_a = 5'd6; #1;
            if (pb_dbg_d == 32'd11) begin
                pb_dbg_a = 5'd5; #1;
                if (pb_dbg_d == 32'd0)
                    saw_ooo_r6_before_r5 = 1;
            end
            // Once stall drops on cycle 4+, switch to HALT
            if (cyc == 5) begin
                @(negedge clk);
                pb_u0 = make_uop(1, 12, `FU_SYS, 4'd0, 5'd0, 5'd0, 5'd0, 0,0,0,0,32'd0, 0,0,0,0,0,1,0,0);
                pb_u1 = {`UOP_W{1'b0}};
            end
        end

        check_eq1(saw_ooo_r6_before_r5[0], 1'b1, "PolB R6 wrote RF BEFORE older FMUL R5");
        check_eq1(pb_halted, 1'b1, "PolB halted cleanly");
        pb_dbg_a = 5'd6; #1; check_eq32(pb_dbg_d, 32'd11,  "PolB final R6=11");
        pb_dbg_a = 5'd5; #1; check_eq32(pb_dbg_d, 32'd105, "PolB final R5=105 (WAW preserved!)");

        if (fail_cnt == 0) begin
            $display("========================================================");
            $display("[PASS] tb_inorder_core: ALL %0d checks passed (0 errors)!", pass_cnt);
            $display("========================================================");
            $finish;
        end else begin
            $display("========================================================");
            $display("[FAIL] tb_inorder_core: %0d passed, %0d FAILED!", pass_cnt, fail_cnt);
            $display("========================================================");
            $fatal(1);
        end
    end

endmodule
