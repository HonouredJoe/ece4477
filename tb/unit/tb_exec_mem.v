// =============================================================================
// File: tb/unit/tb_exec_mem.v
// Owner: Member 2 (Branch: feat/m2-exec-mem)
// Description:
//   Comprehensive self-checking unit testbench for all Member 2 execution
//   units and behavioral memories:
//     1. int_alu.v - All 11 ALU ops (incl. negative SRA, MUL low-32, 5-bit
//                    shift mask) and all 6 branch ops (incl. signed BLT/BLE,
//                    BGEZ boundary values, JMP).
//     2. fp_alu.v  - Both FP_LATENCY=1 and FP_LATENCY=3 against 48 bit-exact
//                    vectors matching simplified IEEE-754 Binary32 RTZ model,
//                    back-to-back throughput, stall_i, flush_i, rst, tag_i.
//     3. imem.v    - Default NOP init, dual combinational reads, word-aligned
//                    indexing, out-of-bounds returns NOP_INST.
//     4. dmem.v    - Synchronous write, combinational read, re_i gating,
//                    debug read port, OOB safety, synchronous rst reload/zero.
//     5. lsu.v     - Effective address calculation (incl. negative offset),
//                    valid_i gating, store/load round-trip with dmem, tags.
//
// Run with: make test_exec_mem
// Dumps:    build/tb_exec_mem.vcd
// =============================================================================

`include "cpu_defs.vh"

module tb_exec_mem;

    // -------------------------------------------------------------------------
    // Clock & Test Tracking
    // -------------------------------------------------------------------------
    reg clk;
    initial clk = 1'b0;
    always #5 clk = ~clk;

    integer err_cnt;
    integer chk_cnt;

    task check_eq32;
        input [31:0]     got;
        input [31:0]     exp;
        input [8*64-1:0] label;
        begin
            chk_cnt = chk_cnt + 1;
            if (got !== exp) begin
                $display("[FAIL] %0s: got=32'h%08h exp=32'h%08h", label, got, exp);
                err_cnt = err_cnt + 1;
            end
        end
    endtask

    task check_eq16;
        input [`TAG_W-1:0] got;
        input [`TAG_W-1:0] exp;
        input [8*64-1:0]   label;
        begin
            chk_cnt = chk_cnt + 1;
            if (got !== exp) begin
                $display("[FAIL] %0s: got=16'h%04h exp=16'h%04h", label, got, exp);
                err_cnt = err_cnt + 1;
            end
        end
    endtask

    task check_eq1;
        input            got;
        input            exp;
        input [8*64-1:0] label;
        begin
            chk_cnt = chk_cnt + 1;
            if (got !== exp) begin
                $display("[FAIL] %0s: got=%b exp=%b", label, got, exp);
                err_cnt = err_cnt + 1;
            end
        end
    endtask

    // -------------------------------------------------------------------------
    // DUT 1: int_alu
    // -------------------------------------------------------------------------
    reg                 alu_is_br;
    reg [`ALU_OP_W-1:0] alu_op;
    reg [31:0]          alu_a;
    reg [31:0]          alu_b;
    wire [31:0]         alu_res;
    wire                alu_br_taken;

    int_alu u_int_alu (
        .is_branch_i    (alu_is_br),
        .alu_op_i       (alu_op),
        .op_a_i         (alu_a),
        .op_b_i         (alu_b),
        .result_o       (alu_res),
        .branch_taken_o (alu_br_taken)
    );

    task test_alu_op;
        input [`ALU_OP_W-1:0] op;
        input [31:0]          a;
        input [31:0]          b;
        input [31:0]          exp;
        input [8*64-1:0]      label;
        begin
            alu_is_br = 1'b0;
            alu_op    = op;
            alu_a     = a;
            alu_b     = b;
            #1;
            check_eq32(alu_res, exp, label);
            check_eq1(alu_br_taken, 1'b0, "ALU_br_taken_0");
        end
    endtask

    task test_br_op;
        input [`ALU_OP_W-1:0] op;
        input [31:0]          a;
        input [31:0]          b;
        input                 exp;
        input [8*64-1:0]      label;
        begin
            alu_is_br = 1'b1;
            alu_op    = op;
            alu_a     = a;
            alu_b     = b;
            #1;
            check_eq32(alu_res, 32'h0000_0000, "BR_res_0");
            check_eq1(alu_br_taken, exp, label);
        end
    endtask

    // -------------------------------------------------------------------------
    // DUT 2 & 3: fp_alu (FP_LATENCY = 1 and FP_LATENCY = 3)
    // -------------------------------------------------------------------------
    reg                 fp_rst;
    reg                 fp_flush;
    reg                 fp_stall;
    reg                 fp_valid_i;
    reg [`ALU_OP_W-1:0] fp_op;
    reg [31:0]          fp_a;
    reg [31:0]          fp_b;
    reg [`TAG_W-1:0]    fp_tag_i;

    wire                fp1_valid_o;
    wire [31:0]         fp1_res_o;
    wire [`TAG_W-1:0]   fp1_tag_o;

    wire                fp3_valid_o;
    wire [31:0]         fp3_res_o;
    wire [`TAG_W-1:0]   fp3_tag_o;

    fp_alu #(
        .FP_LATENCY (1)
    ) u_fp_lat1 (
        .clk      (clk),
        .rst      (fp_rst),
        .flush_i  (fp_flush),
        .stall_i  (fp_stall),
        .valid_i  (fp_valid_i),
        .fp_op_i  (fp_op),
        .op_a_i   (fp_a),
        .op_b_i   (fp_b),
        .tag_i    (fp_tag_i),
        .valid_o  (fp1_valid_o),
        .result_o (fp1_res_o),
        .tag_o    (fp1_tag_o)
    );

    fp_alu #(
        .FP_LATENCY (3)
    ) u_fp_lat3 (
        .clk      (clk),
        .rst      (fp_rst),
        .flush_i  (fp_flush),
        .stall_i  (fp_stall),
        .valid_i  (fp_valid_i),
        .fp_op_i  (fp_op),
        .op_a_i   (fp_a),
        .op_b_i   (fp_b),
        .tag_i    (fp_tag_i),
        .valid_o  (fp3_valid_o),
        .result_o (fp3_res_o),
        .tag_o    (fp3_tag_o)
    );

    // Checks one FP vector on both FP_LATENCY=1 (combinational) and
    // FP_LATENCY=3 (2 posedge clocks later, matching 3-cycle EX timing).
    task test_fp_vec;
        input [`ALU_OP_W-1:0] op;
        input [31:0]          a;
        input [31:0]          b;
        input [31:0]          exp;
        input [`TAG_W-1:0]    tag;
        input [8*64-1:0]      label;
        begin
            // Combinational check on FP_LATENCY = 1
            @(negedge clk);
            fp_rst     = 1'b0;
            fp_flush   = 1'b0;
            fp_stall   = 1'b0;
            fp_valid_i = 1'b1;
            fp_op      = op;
            fp_a       = a;
            fp_b       = b;
            fp_tag_i   = tag;
            #1;
            check_eq1(fp1_valid_o, 1'b1, label);
            check_eq32(fp1_res_o, exp, label);
            check_eq16(fp1_tag_o, tag, label);

            // Cycle 1 edge captures into stage 0 of FP_LATENCY = 3
            @(posedge clk); #1;
            check_eq1(fp3_valid_o, 1'b0, "FP3_vec_wait");

            // Deassert valid_i for next cycle
            @(negedge clk);
            fp_valid_i = 1'b0;
            fp_tag_i   = 16'h0000;

            // Cycle 2 edge shifts into stage 1 (output of FP_LATENCY = 3)
            @(posedge clk); #1;
            check_eq1(fp3_valid_o, 1'b1, label);
            check_eq32(fp3_res_o, exp, label);
            check_eq16(fp3_tag_o, tag, label);

            // Cycle 3 edge drains stage 1
            @(posedge clk); #1;
            check_eq1(fp3_valid_o, 1'b0, "FP3_vec_drain");
        end
    endtask

    // -------------------------------------------------------------------------
    // DUT 4: imem
    // -------------------------------------------------------------------------
    reg  [31:0] imem_addr0;
    reg  [31:0] imem_addr1;
    wire [31:0] imem_rdata0;
    wire [31:0] imem_rdata1;

    imem #(
        .DEPTH    (16),
        .INIT_HEX ("")
    ) u_imem (
        .addr0_i  (imem_addr0),
        .addr1_i  (imem_addr1),
        .rdata0_o (imem_rdata0),
        .rdata1_o (imem_rdata1)
    );

    // -------------------------------------------------------------------------
    // DUT 5: dmem (direct unit tests)
    // -------------------------------------------------------------------------
    reg         dmem_rst;
    reg         dmem_re;
    reg  [31:0] dmem_raddr;
    wire [31:0] dmem_rdata;
    reg         dmem_we;
    reg  [31:0] dmem_waddr;
    reg  [31:0] dmem_wdata;
    reg  [31:0] dmem_dbg_addr;
    wire [31:0] dmem_dbg_rdata;

    dmem #(
        .DEPTH    (16),
        .INIT_HEX ("")
    ) u_dmem (
        .clk         (clk),
        .rst         (dmem_rst),
        .re_i        (dmem_re),
        .raddr_i     (dmem_raddr),
        .rdata_o     (dmem_rdata),
        .we_i        (dmem_we),
        .waddr_i     (dmem_waddr),
        .wdata_i     (dmem_wdata),
        .dbg_addr_i  (dmem_dbg_addr),
        .dbg_rdata_o (dmem_dbg_rdata)
    );

    // -------------------------------------------------------------------------
    // DUT 6: lsu wired to dedicated dmem
    // -------------------------------------------------------------------------
    reg               lsu_rst;
    reg               lsu_valid;
    reg               lsu_is_store;
    reg  [31:0]       lsu_base;
    reg  [31:0]       lsu_offset;
    reg  [31:0]       lsu_store_data;
    reg  [`TAG_W-1:0] lsu_tag_i;
    wire [31:0]       lsu_eff_addr;
    wire              lsu_dmem_re;
    wire [31:0]       lsu_dmem_raddr;
    wire [31:0]       lsu_dmem_rdata;
    wire              lsu_dmem_we;
    wire [31:0]       lsu_dmem_waddr;
    wire [31:0]       lsu_dmem_wdata;
    wire              lsu_resp_valid;
    wire [31:0]       lsu_load_data;
    wire [`TAG_W-1:0] lsu_tag_o;
    reg  [31:0]       lsu_dbg_addr;
    wire [31:0]       lsu_dbg_rdata;

    lsu u_lsu (
        .clk          (clk),
        .rst          (lsu_rst),
        .valid_i      (lsu_valid),
        .is_store_i   (lsu_is_store),
        .base_val_i   (lsu_base),
        .offset_i     (lsu_offset),
        .store_data_i (lsu_store_data),
        .tag_i        (lsu_tag_i),
        .eff_addr_o   (lsu_eff_addr),
        .dmem_re_o    (lsu_dmem_re),
        .dmem_raddr_o (lsu_dmem_raddr),
        .dmem_rdata_i (lsu_dmem_rdata),
        .dmem_we_o    (lsu_dmem_we),
        .dmem_waddr_o (lsu_dmem_waddr),
        .dmem_wdata_o (lsu_dmem_wdata),
        .resp_valid_o (lsu_resp_valid),
        .load_data_o  (lsu_load_data),
        .tag_o        (lsu_tag_o)
    );

    dmem #(
        .DEPTH    (16),
        .INIT_HEX ("")
    ) u_lsu_dmem (
        .clk         (clk),
        .rst         (lsu_rst),
        .re_i        (lsu_dmem_re),
        .raddr_i     (lsu_dmem_raddr),
        .rdata_o     (lsu_dmem_rdata),
        .we_i        (lsu_dmem_we),
        .waddr_i     (lsu_dmem_waddr),
        .wdata_i     (lsu_dmem_wdata),
        .dbg_addr_i  (lsu_dbg_addr),
        .dbg_rdata_o (lsu_dbg_rdata)
    );

    // -------------------------------------------------------------------------
    // Main Test Sequence
    // -------------------------------------------------------------------------
    integer idx;

    initial begin
        $dumpfile("build/tb_exec_mem.vcd");
        $dumpvars(0, tb_exec_mem);

        err_cnt = 0;
        chk_cnt = 0;

        // Default stimulus initialization
        alu_is_br      = 1'b0;
        alu_op         = 4'd0;
        alu_a          = 32'd0;
        alu_b          = 32'd0;

        fp_rst         = 1'b1;
        fp_flush       = 1'b0;
        fp_stall       = 1'b0;
        fp_valid_i     = 1'b0;
        fp_op          = `FP_OP_ADD;
        fp_a           = 32'd0;
        fp_b           = 32'd0;
        fp_tag_i       = 16'd0;

        imem_addr0     = 32'd0;
        imem_addr1     = 32'd4;

        dmem_rst       = 1'b1;
        dmem_re        = 1'b0;
        dmem_raddr     = 32'd0;
        dmem_we        = 1'b0;
        dmem_waddr     = 32'd0;
        dmem_wdata     = 32'd0;
        dmem_dbg_addr  = 32'd0;

        lsu_rst        = 1'b1;
        lsu_valid      = 1'b0;
        lsu_is_store   = 1'b0;
        lsu_base       = 32'd0;
        lsu_offset     = 32'd0;
        lsu_store_data = 32'd0;
        lsu_tag_i      = 16'd0;
        lsu_dbg_addr   = 32'd0;

        // Hold reset for 2 cycles
        repeat (2) @(posedge clk);
        #1;
        fp_rst   = 1'b0;
        dmem_rst = 1'b0;
        lsu_rst  = 1'b0;

        // =====================================================================
        // SECTION 1: int_alu (all 11 ALU ops + all 6 branch ops)
        // =====================================================================
        test_alu_op(`INT_OP_ADD,  32'h0000_000A, 32'h0000_0014, 32'h0000_001E, "ALU_ADD_pos");
        test_alu_op(`INT_OP_ADD,  32'hFFFF_FFFF, 32'h0000_0002, 32'h0000_0001, "ALU_ADD_wrap");
        test_alu_op(`INT_OP_SUB,  32'h0000_0005, 32'h0000_000C, 32'hFFFF_FFF9, "ALU_SUB_neg");
        test_alu_op(`INT_OP_SUB,  32'h8000_0000, 32'h0000_0001, 32'h7FFF_FFFF, "ALU_SUB_wrap");
        test_alu_op(`INT_OP_AND,  32'hF0F0_AA55, 32'h0FF0_5A5A, 32'h00F0_0A50, "ALU_AND");
        test_alu_op(`INT_OP_OR,   32'hF0F0_AA55, 32'h0FF0_5A5A, 32'hFFF0_FA5F, "ALU_OR");
        test_alu_op(`INT_OP_XOR,  32'hF0F0_AA55, 32'h0FF0_5A5A, 32'hFF00_F00F, "ALU_XOR");
        test_alu_op(`INT_OP_SLL,  32'h0000_0001, 32'h0000_0024, 32'h0000_0010, "ALU_SLL_mask");
        test_alu_op(`INT_OP_SLL,  32'h1234_5678, 32'h0000_001F, 32'h0000_0000, "ALU_SLL_31");
        test_alu_op(`INT_OP_SRL,  32'hF000_000F, 32'h0000_0004, 32'h0F00_0000, "ALU_SRL_4");
        test_alu_op(`INT_OP_SRL,  32'h8000_0001, 32'h0000_0021, 32'h4000_0000, "ALU_SRL_mask");
        test_alu_op(`INT_OP_SRA,  32'h8000_0010, 32'h0000_0004, 32'hF800_0001, "ALU_SRA_neg4");
        test_alu_op(`INT_OP_SRA,  32'h8000_0000, 32'h0000_001F, 32'hFFFF_FFFF, "ALU_SRA_neg31");
        test_alu_op(`INT_OP_SRA,  32'h8000_0010, 32'h0000_0024, 32'hF800_0001, "ALU_SRA_mask");
        test_alu_op(`INT_OP_SRA,  32'h4000_0000, 32'h0000_0004, 32'h0400_0000, "ALU_SRA_pos");
        test_alu_op(`INT_OP_SLLV, 32'h0000_00A5, 32'h0000_0028, 32'h0000_A500, "ALU_SLLV_mask");
        test_alu_op(`INT_OP_SRLV, 32'hA500_0000, 32'h0000_0028, 32'h00A5_0000, "ALU_SRLV_mask");
        test_alu_op(`INT_OP_MUL,  32'h0000_0007, 32'h0000_0006, 32'h0000_002A, "ALU_MUL_small");
        test_alu_op(`INT_OP_MUL,  32'h1234_5678, 32'h9ABC_DEF0, 32'h242D_2080, "ALU_MUL_low32");
        test_alu_op(`INT_OP_MUL,  32'hFFFF_FFFF, 32'h0000_0005, 32'hFFFF_FFFB, "ALU_MUL_neg");
        test_alu_op(4'd15,        32'h1234_5678, 32'h8765_4321, 32'h0000_0000, "ALU_default");

        // All 6 branch ops
        test_br_op(`BR_OP_BEQ,  32'hDEAD_BEEF, 32'hDEAD_BEEF, 1'b1, "BR_BEQ_eq");
        test_br_op(`BR_OP_BEQ,  32'hDEAD_BEEF, 32'hDEAD_BEEE, 1'b0, "BR_BEQ_ne");
        test_br_op(`BR_OP_BNE,  32'h0000_0001, 32'h0000_0002, 1'b1, "BR_BNE_ne");
        test_br_op(`BR_OP_BNE,  32'h0000_0005, 32'h0000_0005, 1'b0, "BR_BNE_eq");
        test_br_op(`BR_OP_BLT,  32'hFFFF_FFFF, 32'h0000_0001, 1'b1, "BR_BLT_neg_pos");
        test_br_op(`BR_OP_BLT,  32'h8000_0000, 32'h7FFF_FFFF, 1'b1, "BR_BLT_min_max");
        test_br_op(`BR_OP_BLT,  32'h0000_0005, 32'h0000_0005, 1'b0, "BR_BLT_eq");
        test_br_op(`BR_OP_BLT,  32'h0000_0001, 32'hFFFF_FFFF, 1'b0, "BR_BLT_pos_neg");
        test_br_op(`BR_OP_BLE,  32'hFFFF_FFFF, 32'h0000_0000, 1'b1, "BR_BLE_neg_zero");
        test_br_op(`BR_OP_BLE,  32'hFFFF_FFFE, 32'hFFFF_FFFE, 1'b1, "BR_BLE_neg_eq");
        test_br_op(`BR_OP_BLE,  32'h0000_0001, 32'hFFFF_FFFF, 1'b0, "BR_BLE_pos_neg");
        test_br_op(`BR_OP_BLE,  32'h7FFF_FFFF, 32'h8000_0000, 1'b0, "BR_BLE_max_min");
        test_br_op(`BR_OP_BGEZ, 32'hFFFF_FFFF, 32'h0000_0000, 1'b0, "BR_BGEZ_m1");
        test_br_op(`BR_OP_BGEZ, 32'h8000_0000, 32'h0000_0000, 1'b0, "BR_BGEZ_min");
        test_br_op(`BR_OP_BGEZ, 32'h0000_0000, 32'h0000_0000, 1'b1, "BR_BGEZ_0");
        test_br_op(`BR_OP_BGEZ, 32'h0000_0001, 32'h0000_0000, 1'b1, "BR_BGEZ_p1");
        test_br_op(`BR_OP_BGEZ, 32'h7FFF_FFFF, 32'h0000_0000, 1'b1, "BR_BGEZ_max");
        test_br_op(`BR_OP_JMP,  32'h0000_0000, 32'h0000_0000, 1'b1, "BR_JMP_0");
        test_br_op(`BR_OP_JMP,  32'h1234_5678, 32'h9ABC_DEF0, 1'b1, "BR_JMP_any");
        test_br_op(4'd15,       32'h0000_0000, 32'h0000_0000, 1'b0, "BR_default");

        // =====================================================================
        // SECTION 2: fp_alu (48 Python-verified bit-exact vectors)
        // =====================================================================
        // Normal FADD, FSUB, FMUL
        test_fp_vec(`FP_OP_ADD, 32'h3FC0_0000, 32'h4020_0000, 32'h4080_0000, 16'h0100, "FP_00_add_pos");
        test_fp_vec(`FP_OP_ADD, 32'h4060_0000, 32'hC000_0000, 32'h3FC0_0000, 16'h0101, "FP_01_add_pn");
        test_fp_vec(`FP_OP_ADD, 32'hC040_0000, 32'h40A0_0000, 32'h4000_0000, 16'h0102, "FP_02_add_np");
        test_fp_vec(`FP_OP_ADD, 32'hC020_0000, 32'hBFC0_0000, 32'hC080_0000, 16'h0103, "FP_03_add_nn");
        test_fp_vec(`FP_OP_SUB, 32'h40A0_0000, 32'h4000_0000, 32'h4040_0000, 16'h0104, "FP_04_sub_pp");
        test_fp_vec(`FP_OP_SUB, 32'h4000_0000, 32'h40A0_0000, 32'hC040_0000, 16'h0105, "FP_05_sub_neg");
        test_fp_vec(`FP_OP_SUB, 32'hC000_0000, 32'h4040_0000, 32'hC0A0_0000, 16'h0106, "FP_06_sub_np");
        test_fp_vec(`FP_OP_MUL, 32'h4040_0000, 32'h4080_0000, 32'h4140_0000, 16'h0107, "FP_07_mul_pp");
        test_fp_vec(`FP_OP_MUL, 32'hC060_0000, 32'h4000_0000, 32'hC0E0_0000, 16'h0108, "FP_08_mul_np");
        test_fp_vec(`FP_OP_MUL, 32'hBFC0_0000, 32'hC040_0000, 32'h4090_0000, 16'h0109, "FP_09_mul_nn");
        test_fp_vec(`FP_OP_MUL, 32'h3FC0_0000, 32'h3FC0_0000, 32'h4010_0000, 16'h010A, "FP_10_mul_p47");

        // Exact cancellation -> +0
        test_fp_vec(`FP_OP_SUB, 32'h4049_0FDB, 32'h4049_0FDB, 32'h0000_0000, 16'h010B, "FP_11_cancel_pp");
        test_fp_vec(`FP_OP_SUB, 32'hC049_0FDB, 32'hC049_0FDB, 32'h0000_0000, 16'h010C, "FP_12_cancel_nn");
        test_fp_vec(`FP_OP_ADD, 32'hC049_0FDB, 32'h4049_0FDB, 32'h0000_0000, 16'h010D, "FP_13_cancel_add");

        // Signed zeros
        test_fp_vec(`FP_OP_ADD, 32'h0000_0000, 32'h0000_0000, 32'h0000_0000, 16'h010E, "FP_14_p0_add_p0");
        test_fp_vec(`FP_OP_ADD, 32'h8000_0000, 32'h8000_0000, 32'h8000_0000, 16'h010F, "FP_15_n0_add_n0");
        test_fp_vec(`FP_OP_ADD, 32'h0000_0000, 32'h8000_0000, 32'h0000_0000, 16'h0110, "FP_16_p0_add_n0");
        test_fp_vec(`FP_OP_SUB, 32'h8000_0000, 32'h8000_0000, 32'h0000_0000, 16'h0111, "FP_17_n0_sub_n0");
        test_fp_vec(`FP_OP_SUB, 32'h8000_0000, 32'h0000_0000, 32'h8000_0000, 16'h0112, "FP_18_n0_sub_p0");
        test_fp_vec(`FP_OP_ADD, 32'h0000_0000, 32'hC060_0000, 32'hC060_0000, 16'h0113, "FP_19_p0_add_neg");
        test_fp_vec(`FP_OP_SUB, 32'h4060_0000, 32'h8000_0000, 32'h4060_0000, 16'h0114, "FP_20_pos_sub_n0");
        test_fp_vec(`FP_OP_SUB, 32'h0000_0000, 32'h4060_0000, 32'hC060_0000, 16'h0115, "FP_21_p0_sub_pos");
        test_fp_vec(`FP_OP_MUL, 32'h8000_0000, 32'h40A0_0000, 32'h8000_0000, 16'h0116, "FP_22_n0_mul_pos");
        test_fp_vec(`FP_OP_MUL, 32'h8000_0000, 32'hC0A0_0000, 32'h0000_0000, 16'h0117, "FP_23_n0_mul_neg");

        // Subnormal flush-to-zero
        test_fp_vec(`FP_OP_ADD, 32'h007F_FFFF, 32'h3F80_0000, 32'h3F80_0000, 16'h0118, "FP_24_ftz_add_p");
        test_fp_vec(`FP_OP_ADD, 32'h8000_0001, 32'h8000_0000, 32'h8000_0000, 16'h0119, "FP_25_ftz_add_n");
        test_fp_vec(`FP_OP_MUL, 32'h0000_0001, 32'h7F7F_FFFF, 32'h0000_0000, 16'h011A, "FP_26_ftz_mul");

        // Large exponent difference & alignment
        test_fp_vec(`FP_OP_ADD, 32'h4C00_0000, 32'h3F80_0000, 32'h4C00_0000, 16'h011B, "FP_27_expd25_add");
        test_fp_vec(`FP_OP_SUB, 32'h4C00_0000, 32'h3F80_0000, 32'h4C00_0000, 16'h011C, "FP_28_expd25_sub");
        test_fp_vec(`FP_OP_ADD, 32'h4B80_0000, 32'h3F80_0000, 32'h4B80_0000, 16'h011D, "FP_29_expd24_add");

        // Heavy LZC normalization on FSUB
        test_fp_vec(`FP_OP_SUB, 32'h3F80_0000, 32'h3F7F_FFFF, 32'h3400_0000, 16'h011E, "FP_30_lzc_23");
        test_fp_vec(`FP_OP_SUB, 32'h3F80_0001, 32'h3F80_0000, 32'h3400_0000, 16'h011F, "FP_31_lzc_1ulp");

        // RTZ truncation
        test_fp_vec(`FP_OP_ADD, 32'h3FFF_FFFF, 32'h3FFF_FFFF, 32'h407F_FFFF, 16'h0120, "FP_32_rtz_add1");
        test_fp_vec(`FP_OP_ADD, 32'h3F80_0001, 32'h3F80_0000, 32'h4000_0000, 16'h0121, "FP_33_rtz_add2");
        test_fp_vec(`FP_OP_MUL, 32'h3FFF_FFFF, 32'h3FFF_FFFF, 32'h407F_FFFE, 16'h0122, "FP_34_rtz_m47_1");
        test_fp_vec(`FP_OP_MUL, 32'h3F99_9999, 32'h3F8C_CCCC, 32'h3FA8_F5C0, 16'h0123, "FP_35_rtz_m47_0");

        // Underflow & boundary exp_sum == 0
        test_fp_vec(`FP_OP_MUL, 32'h0080_0000, 32'h3F00_0000, 32'h0000_0000, 16'h0124, "FP_36_udf_mul_p");
        test_fp_vec(`FP_OP_MUL, 32'h80C0_0000, 32'h3F40_0000, 32'h8090_0000, 16'h0125, "FP_37_udf_rescue");
        test_fp_vec(`FP_OP_MUL, 32'h8080_0000, 32'h0080_0000, 32'h8000_0000, 16'h0126, "FP_38_udf_mul_n");
        test_fp_vec(`FP_OP_SUB, 32'h0080_0001, 32'h0080_0000, 32'h0000_0000, 16'h0127, "FP_39_udf_lzc_p");
        test_fp_vec(`FP_OP_SUB, 32'h8080_0001, 32'h8080_0000, 32'h8000_0000, 16'h0128, "FP_40_udf_lzc_n");

        // Overflow & exp==8'hFF clamping
        test_fp_vec(`FP_OP_ADD, 32'h7F7F_FFFF, 32'h7F7F_FFFF, 32'h7F7F_FFFF, 16'h0129, "FP_41_ovf_add_p");
        test_fp_vec(`FP_OP_ADD, 32'hFF7F_FFFF, 32'hFF7F_FFFF, 32'hFF7F_FFFF, 16'h012A, "FP_42_ovf_add_n");
        test_fp_vec(`FP_OP_MUL, 32'h7F7F_FFFF, 32'h4000_0000, 32'h7F7F_FFFF, 16'h012B, "FP_43_ovf_mul_p");
        test_fp_vec(`FP_OP_MUL, 32'hFF7F_FFFF, 32'h4000_0000, 32'hFF7F_FFFF, 16'h012C, "FP_44_ovf_mul_n");
        test_fp_vec(`FP_OP_ADD, 32'h0000_0000, 32'h7F80_0000, 32'h7F7F_FFFF, 16'h012D, "FP_45_clamp_pff");
        test_fp_vec(`FP_OP_ADD, 32'hFF80_0000, 32'h8000_0000, 32'hFF7F_FFFF, 16'h012E, "FP_46_clamp_nff");
        test_fp_vec(`FP_OP_MUL, 32'h7F00_0000, 32'h4040_0000, 32'h7F7F_FFFF, 16'hFFFF, "FP_47_ovf_m47_1");

        // Back-to-back pipelined throughput on FP_LATENCY = 3 (4 ops on cycles 0..3)
        // Op0: 1.5 + 2.5 = 4.0 (tag A55A)
        @(negedge clk);
        fp_valid_i = 1'b1; fp_op = `FP_OP_ADD; fp_a = 32'h3FC0_0000; fp_b = 32'h4020_0000; fp_tag_i = 16'hA55A;
        @(posedge clk); #1; // End of cycle 0: op0 in stage 0
        check_eq1(fp3_valid_o, 1'b0, "FP3_pipe_c0_v");

        // Op1: 5.0 - 2.0 = 3.0 (tag 0001)
        @(negedge clk);
        fp_valid_i = 1'b1; fp_op = `FP_OP_SUB; fp_a = 32'h40A0_0000; fp_b = 32'h4000_0000; fp_tag_i = 16'h0001;
        @(posedge clk); #1; // End of cycle 1: op0 in stage 1 (out), op1 in stage 0
        check_eq1(fp3_valid_o, 1'b1, "FP3_pipe_c1_op0_v");
        check_eq32(fp3_res_o, 32'h4080_0000, "FP3_pipe_c1_op0_r");
        check_eq16(fp3_tag_o, 16'hA55A, "FP3_pipe_c1_op0_t");

        // Op2: 3.0 * 4.0 = 12.0 (tag 8000)
        @(negedge clk);
        fp_valid_i = 1'b1; fp_op = `FP_OP_MUL; fp_a = 32'h4040_0000; fp_b = 32'h4080_0000; fp_tag_i = 16'h8000;
        @(posedge clk); #1; // End of cycle 2: op1 out, op2 in stage 0
        check_eq1(fp3_valid_o, 1'b1, "FP3_pipe_c2_op1_v");
        check_eq32(fp3_res_o, 32'h4040_0000, "FP3_pipe_c2_op1_r");
        check_eq16(fp3_tag_o, 16'h0001, "FP3_pipe_c2_op1_t");

        // Op3: (-1.5) * (-3.0) = 4.5 (tag FFFE)
        @(negedge clk);
        fp_valid_i = 1'b1; fp_op = `FP_OP_MUL; fp_a = 32'hBFC0_0000; fp_b = 32'hC040_0000; fp_tag_i = 16'hFFFE;
        @(posedge clk); #1; // End of cycle 3: op2 out, op3 in stage 0
        check_eq1(fp3_valid_o, 1'b1, "FP3_pipe_c3_op2_v");
        check_eq32(fp3_res_o, 32'h4140_0000, "FP3_pipe_c3_op2_r");
        check_eq16(fp3_tag_o, 16'h8000, "FP3_pipe_c3_op2_t");

        // Stall for 2 cycles while op2 is at output and op3 is in stage 0
        @(negedge clk);
        fp_valid_i = 1'b0; fp_stall = 1'b1; fp_tag_i = 16'hDEAD;
        @(posedge clk); #1;
        check_eq1(fp3_valid_o, 1'b1, "FP3_stall1_v");
        check_eq32(fp3_res_o, 32'h4140_0000, "FP3_stall1_r");
        check_eq16(fp3_tag_o, 16'h8000, "FP3_stall1_t");
        @(posedge clk); #1;
        check_eq1(fp3_valid_o, 1'b1, "FP3_stall2_v");
        check_eq32(fp3_res_o, 32'h4140_0000, "FP3_stall2_r");
        check_eq16(fp3_tag_o, 16'h8000, "FP3_stall2_t");

        // Release stall: op3 must appear cleanly with no drop or duplicate
        @(negedge clk);
        fp_stall = 1'b0;
        @(posedge clk); #1;
        check_eq1(fp3_valid_o, 1'b1, "FP3_resume_op3_v");
        check_eq32(fp3_res_o, 32'h4090_0000, "FP3_resume_op3_r");
        check_eq16(fp3_tag_o, 16'hFFFE, "FP3_resume_op3_t");

        // Next cycle drains to invalid
        @(posedge clk); #1;
        check_eq1(fp3_valid_o, 1'b0, "FP3_pipe_drain_v");

        // Flush test: load 2 in-flight ops, then assert flush_i together with stall_i
        @(negedge clk);
        fp_valid_i = 1'b1; fp_op = `FP_OP_ADD; fp_a = 32'h3F80_0000; fp_b = 32'h3F80_0000; fp_tag_i = 16'h1111;
        @(posedge clk); #1;
        @(negedge clk);
        fp_valid_i = 1'b1; fp_op = `FP_OP_ADD; fp_a = 32'h4000_0000; fp_b = 32'h4000_0000; fp_tag_i = 16'h2222;
        @(posedge clk); #1;
        check_eq1(fp3_valid_o, 1'b1, "FP3_preflush_v");
        @(negedge clk);
        fp_valid_i = 1'b0; fp_flush = 1'b1; fp_stall = 1'b1;
        @(posedge clk); #1;
        check_eq1(fp3_valid_o, 1'b0, "FP3_flush_ovr_stall_v");
        check_eq32(fp3_res_o, 32'h0000_0000, "FP3_flush_r");
        check_eq16(fp3_tag_o, 16'h0000, "FP3_flush_t");
        @(negedge clk);
        fp_flush = 1'b0; fp_stall = 1'b0;
        @(posedge clk); #1;
        check_eq1(fp3_valid_o, 1'b0, "FP3_postflush_v");

        // Synchronous reset clears in-flight op
        @(negedge clk);
        fp_valid_i = 1'b1; fp_op = `FP_OP_ADD; fp_a = 32'h3F80_0000; fp_b = 32'h4000_0000; fp_tag_i = 16'h3333;
        @(posedge clk); #1;
        @(posedge clk); #1;
        check_eq1(fp3_valid_o, 1'b1, "FP3_prerst_v");
        @(negedge clk);
        fp_valid_i = 1'b0; fp_rst = 1'b1;
        @(posedge clk); #1;
        check_eq1(fp3_valid_o, 1'b0, "FP3_rst_v");
        fp_rst = 1'b0;

        // =====================================================================
        // SECTION 3: imem
        // =====================================================================
        for (idx = 0; idx < 16; idx = idx + 1) begin
            imem_addr0 = idx * 4;
            imem_addr1 = (15 - idx) * 4;
            #1;
            check_eq32(imem_rdata0, `NOP_INST, "IMEM_init_nop0");
            check_eq32(imem_rdata1, `NOP_INST, "IMEM_init_nop1");
        end

        // Populate known words directly in TB to verify dual read & word alignment
        u_imem.mem[0]  = 32'h2001_0005;
        u_imem.mem[1]  = 32'h0421_0800;
        u_imem.mem[15] = 32'hFC00_0000;

        imem_addr0 = 32'd0;
        imem_addr1 = 32'd4;
        #1;
        check_eq32(imem_rdata0, 32'h2001_0005, "IMEM_dual_0");
        check_eq32(imem_rdata1, 32'h0421_0800, "IMEM_dual_1");

        // Word-alignment ignores low 2 address bits
        imem_addr0 = 32'd3;
        imem_addr1 = 32'd62; // 15*4 + 2
        #1;
        check_eq32(imem_rdata0, 32'h2001_0005, "IMEM_align_0");
        check_eq32(imem_rdata1, 32'hFC00_0000, "IMEM_align_15");

        // Out-of-bounds reads return NOP_INST
        imem_addr0 = 32'd64; // DEPTH * 4
        imem_addr1 = 32'hFFFF_FFFC;
        #1;
        check_eq32(imem_rdata0, `NOP_INST, "IMEM_oob_depth");
        check_eq32(imem_rdata1, `NOP_INST, "IMEM_oob_max");

        // =====================================================================
        // SECTION 4: dmem
        // =====================================================================
        // Write 32'hCAFE_BABE at byte address 8 (word index 2)
        @(negedge clk);
        dmem_we       = 1'b1;
        dmem_waddr    = 32'd8;
        dmem_wdata    = 32'hCAFE_BABE;
        dmem_re       = 1'b1;
        dmem_raddr    = 32'd8;
        dmem_dbg_addr = 32'd8;
        #1;
        // Must NOT be visible before posedge clk (synchronous write)
        check_eq32(dmem_rdata, 32'h0000_0000, "DMEM_preedge_r");
        check_eq32(dmem_dbg_rdata, 32'h0000_0000, "DMEM_preedge_dbg");

        @(posedge clk); #1;
        check_eq32(dmem_rdata, 32'hCAFE_BABE, "DMEM_postedge_r");
        check_eq32(dmem_dbg_rdata, 32'hCAFE_BABE, "DMEM_postedge_dbg");

        // re_i == 0 forces rdata_o to 0 while dbg_rdata_o still sees stored word
        dmem_we = 1'b0;
        dmem_re = 1'b0;
        #1;
        check_eq32(dmem_rdata, 32'h0000_0000, "DMEM_re0_gate");
        check_eq32(dmem_dbg_rdata, 32'hCAFE_BABE, "DMEM_dbg_no_re");

        // Out-of-bounds read/write safety
        @(negedge clk);
        dmem_we       = 1'b1;
        dmem_waddr    = 32'd64; // OOB
        dmem_wdata    = 32'hBAD0_BAD0;
        dmem_re       = 1'b1;
        dmem_raddr    = 32'd64;
        dmem_dbg_addr = 32'd64;
        @(posedge clk); #1;
        check_eq32(dmem_rdata, 32'h0000_0000, "DMEM_oob_r");
        check_eq32(dmem_dbg_rdata, 32'h0000_0000, "DMEM_oob_dbg");

        // Write suppressed during synchronous rst, and rst zeroes memory
        @(negedge clk);
        dmem_rst      = 1'b1;
        dmem_we       = 1'b1;
        dmem_waddr    = 32'd12;
        dmem_wdata    = 32'h1234_5678;
        dmem_dbg_addr = 32'd8;
        @(posedge clk); #1;
        check_eq32(dmem_dbg_rdata, 32'h0000_0000, "DMEM_rst_zero_8");
        dmem_dbg_addr = 32'd12;
        #1;
        check_eq32(dmem_dbg_rdata, 32'h0000_0000, "DMEM_rst_block_we");
        dmem_rst = 1'b0;
        dmem_we  = 1'b0;

        // =====================================================================
        // SECTION 5: lsu + dmem round-trip
        // =====================================================================
        // Idle (valid_i == 0): no read/write strobes, eff_addr still computed
        @(negedge clk);
        lsu_valid      = 1'b0;
        lsu_is_store   = 1'b1;
        lsu_base       = 32'd20;
        lsu_offset     = 32'hFFFF_FFFC; // -4 -> effective address 16
        lsu_store_data = 32'h55AA_33CC;
        lsu_tag_i      = 16'hBEEF;
        #1;
        check_eq32(lsu_eff_addr, 32'd16, "LSU_eff_addr_neg");
        check_eq1(lsu_dmem_re, 1'b0, "LSU_idle_re0");
        check_eq1(lsu_dmem_we, 1'b0, "LSU_idle_we0");
        check_eq1(lsu_resp_valid, 1'b0, "LSU_idle_rv0");
        check_eq16(lsu_tag_o, 16'hBEEF, "LSU_idle_tag");

        // Store 32'h55AA_33CC to byte address 16 (base=20, offset=-4)
        lsu_valid    = 1'b1;
        lsu_is_store = 1'b1;
        lsu_dbg_addr = 32'd16;
        #1;
        check_eq1(lsu_dmem_we, 1'b1, "LSU_st_we1");
        check_eq1(lsu_dmem_re, 1'b0, "LSU_st_re0");
        check_eq32(lsu_dmem_waddr, 32'd16, "LSU_st_waddr");
        check_eq32(lsu_dmem_wdata, 32'h55AA_33CC, "LSU_st_wdata");
        check_eq1(lsu_resp_valid, 1'b1, "LSU_st_rv1");
        @(posedge clk); #1;
        check_eq32(lsu_dbg_rdata, 32'h55AA_33CC, "LSU_st_commit");

        // Load back from byte address 16 (base=8, offset=+8)
        @(negedge clk);
        lsu_valid    = 1'b1;
        lsu_is_store = 1'b0;
        lsu_base     = 32'd8;
        lsu_offset   = 32'd8;
        lsu_tag_i    = 16'h4321;
        #1;
        check_eq32(lsu_eff_addr, 32'd16, "LSU_ld_addr");
        check_eq1(lsu_dmem_re, 1'b1, "LSU_ld_re1");
        check_eq1(lsu_dmem_we, 1'b0, "LSU_ld_we0");
        check_eq1(lsu_resp_valid, 1'b1, "LSU_ld_rv1");
        check_eq32(lsu_load_data, 32'h55AA_33CC, "LSU_ld_data");
        check_eq16(lsu_tag_o, 16'h4321, "LSU_ld_tag");

        // =====================================================================
        // FINAL SUMMARY
        // =====================================================================
        if (err_cnt == 0) begin
            $display("========================================================");
            $display("[PASS] tb_exec_mem: ALL %0d checks passed (0 errors)!", chk_cnt);
            $display("========================================================");
            $finish;
        end else begin
            $display("========================================================");
            $display("[FAIL] tb_exec_mem: %0d errors out of %0d checks!", err_cnt, chk_cnt);
            $display("========================================================");
            $fatal(1);
        end
    end

endmodule
