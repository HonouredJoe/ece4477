// =============================================================================
// File: tb/unit/tb_rename_rob.v
// Owner: Member 5 (Branch: feat/m5-ooo-rename-rob)
// Description:
//   Self-checking unit & integration testbench for Policy C backend modules:
//     1. rename_unit.v (RAT, RRAT, Free List, 4-entry Checkpoints, R0 write,
//        intra-bundle RAW/WAW bypass, checkpoint reuse, commit+recovery, flush)
//     2. prf.v (REG_INIT_HEX, ready bits, alloc clear, CDB write-through bypass,
//        NUM_INT_ALU = 2 and NUM_INT_ALU = 4)
//     3. rob.v (ROB_SIZE = 16 and 32, OoO completion -> in-order 2-wide commit,
//        store commit exclusivity, HALT isolation, rollback + commit+recovery)
//     4. Integrated Rename + PRF + ROB mini-loop running prog2_rename_8inst
//        (WAW on R7, WAR on R0, verified via RRAT -> PRF debug read)
//
//   Dumps waveform to build/tb_rename_rob.vcd.
//   Runs via: make test_rename_rob
// =============================================================================

`include "cpu_defs.vh"

module tb_rename_rob;

    // -------------------------------------------------------------------------
    // Global Clock, Counters & Helper Function
    // -------------------------------------------------------------------------
    reg clk;
    integer pass_cnt;
    integer fail_cnt;

    initial clk = 1'b0;
    always #5 clk = ~clk;

    function [`CDB_W-1:0] make_cdb;
        input                  valid;
        input [`PREG_W-1:0]    pd;
        input                  rd_valid;
        input [`ROB_IDX_W-1:0] rob_idx;
        input [31:0]           value;
        input                  mispred;
        input [31:0]           redirect_pc;
        input [`CKPT_IDX_W-1:0] ckpt_id;
        begin
            make_cdb = {`CDB_W{1'b0}};
            make_cdb[`CDB_VALID_BIT]      = valid;
            make_cdb[`CDB_PD_RNG]         = pd;
            make_cdb[`CDB_RD_VALID_BIT]   = rd_valid;
            make_cdb[`CDB_ROB_IDX_RNG]    = rob_idx;
            make_cdb[`CDB_VALUE_RNG]      = value;
            make_cdb[`CDB_MISPRED_BIT]    = mispred;
            make_cdb[`CDB_REDIRECT_PC_RNG]= redirect_pc;
            make_cdb[`CDB_CKPT_ID_RNG]    = ckpt_id;
        end
    endfunction

    task check_eq32;
        input [31:0] actual;
        input [31:0] expected;
        input [255:0] label;
        begin
            if (actual === expected) begin
                pass_cnt = pass_cnt + 1;
            end else begin
                fail_cnt = fail_cnt + 1;
                $display("[FAIL] %0s: got 0x%08x (%0d), expected 0x%08x (%0d)",
                         label, actual, actual, expected, expected);
            end
        end
    endtask

    task check_eq6;
        input [`PREG_W-1:0] actual;
        input [`PREG_W-1:0] expected;
        input [255:0] label;
        begin
            if (actual === expected) begin
                pass_cnt = pass_cnt + 1;
            end else begin
                fail_cnt = fail_cnt + 1;
                $display("[FAIL] %0s: got P%0d, expected P%0d", label, actual, expected);
            end
        end
    endtask

    task check_eq5;
        input [4:0] actual;
        input [4:0] expected;
        input [255:0] label;
        begin
            if (actual === expected) begin
                pass_cnt = pass_cnt + 1;
            end else begin
                fail_cnt = fail_cnt + 1;
                $display("[FAIL] %0s: got %0d, expected %0d", label, actual, expected);
            end
        end
    endtask

    task check_eq2;
        input [1:0] actual;
        input [1:0] expected;
        input [255:0] label;
        begin
            if (actual === expected) begin
                pass_cnt = pass_cnt + 1;
            end else begin
                fail_cnt = fail_cnt + 1;
                $display("[FAIL] %0s: got %0d, expected %0d", label, actual, expected);
            end
        end
    endtask

    task check_bit;
        input actual;
        input expected;
        input [255:0] label;
        begin
            if (actual === expected) begin
                pass_cnt = pass_cnt + 1;
            end else begin
                fail_cnt = fail_cnt + 1;
                $display("[FAIL] %0s: got %b, expected %b", label, actual, expected);
            end
        end
    endtask

    task tick;
        begin
            @(posedge clk);
            #1;
        end
    endtask

    // =========================================================================
    // DUT 1: Standalone rename_unit
    // =========================================================================
    reg                   ru_rst;
    reg                   ru_dispatch_ok;
    reg                   ru_v0, ru_rdv0, ru_br0;
    reg [4:0]             ru_rs1_0, ru_rs2_0, ru_rd0;
    reg                   ru_v1, ru_rdv1, ru_br1;
    reg [4:0]             ru_rs1_1, ru_rs2_1, ru_rd1;
    wire [`PREG_W-1:0]    ru_ps1_0, ru_ps2_0, ru_pd0, ru_old_pd0;
    wire [`CKPT_IDX_W-1:0] ru_ckpt0;
    wire [`PREG_W-1:0]    ru_ps1_1, ru_ps2_1, ru_pd1, ru_old_pd1;
    wire [`CKPT_IDX_W-1:0] ru_ckpt1;
    wire                  ru_stall_fl, ru_stall_ckpt;
    reg                   ru_cmt0_v, ru_cmt0_rdv, ru_cmt0_br;
    reg [4:0]             ru_cmt0_ard;
    reg [`PREG_W-1:0]     ru_cmt0_pd, ru_cmt0_old_pd;
    reg [`CKPT_IDX_W-1:0] ru_cmt0_ckpt;
    reg                   ru_cmt1_v, ru_cmt1_rdv, ru_cmt1_br;
    reg [4:0]             ru_cmt1_ard;
    reg [`PREG_W-1:0]     ru_cmt1_pd, ru_cmt1_old_pd;
    reg [`CKPT_IDX_W-1:0] ru_cmt1_ckpt;
    reg                   ru_rec_v, ru_flush_all;
    reg [`CKPT_IDX_W-1:0] ru_rec_ckpt;
    reg [4:0]             ru_dbg_areg;
    wire [`PREG_W-1:0]    ru_dbg_preg;

    rename_unit #(.NUM_PREGS(64)) u_ru (
        .clk              (clk),
        .rst              (ru_rst),
        .dispatch_ok_i    (ru_dispatch_ok),
        .v0_i             (ru_v0),
        .rs1_0_i          (ru_rs1_0),
        .rs2_0_i          (ru_rs2_0),
        .rd_0_i           (ru_rd0),
        .rd_valid_0_i     (ru_rdv0),
        .is_branch_0_i    (ru_br0),
        .v1_i             (ru_v1),
        .rs1_1_i          (ru_rs1_1),
        .rs2_1_i          (ru_rs2_1),
        .rd_1_i           (ru_rd1),
        .rd_valid_1_i     (ru_rdv1),
        .is_branch_1_i    (ru_br1),
        .ps1_0_o          (ru_ps1_0),
        .ps2_0_o          (ru_ps2_0),
        .pd_0_o           (ru_pd0),
        .old_pd_0_o       (ru_old_pd0),
        .ckpt_id_0_o      (ru_ckpt0),
        .ps1_1_o          (ru_ps1_1),
        .ps2_1_o          (ru_ps2_1),
        .pd_1_o           (ru_pd1),
        .old_pd_1_o       (ru_old_pd1),
        .ckpt_id_1_o      (ru_ckpt1),
        .stall_freelist_o (ru_stall_fl),
        .stall_ckpt_o     (ru_stall_ckpt),
        .cmt0_valid_i     (ru_cmt0_v),
        .cmt0_rd_valid_i  (ru_cmt0_rdv),
        .cmt0_ard_i       (ru_cmt0_ard),
        .cmt0_pd_i        (ru_cmt0_pd),
        .cmt0_old_pd_i    (ru_cmt0_old_pd),
        .cmt0_is_branch_i (ru_cmt0_br),
        .cmt0_ckpt_id_i   (ru_cmt0_ckpt),
        .cmt1_valid_i     (ru_cmt1_v),
        .cmt1_rd_valid_i  (ru_cmt1_rdv),
        .cmt1_ard_i       (ru_cmt1_ard),
        .cmt1_pd_i        (ru_cmt1_pd),
        .cmt1_old_pd_i    (ru_cmt1_old_pd),
        .cmt1_is_branch_i (ru_cmt1_br),
        .cmt1_ckpt_id_i   (ru_cmt1_ckpt),
        .recover_valid_i  (ru_rec_v),
        .recover_ckpt_id_i(ru_rec_ckpt),
        .flush_all_i      (ru_flush_all),
        .dbg_areg_i       (ru_dbg_areg),
        .dbg_preg_o       (ru_dbg_preg)
    );

    task ru_clear_inputs;
        begin
            ru_dispatch_ok = 1'b0;
            ru_v0 = 1'b0; ru_rs1_0 = 5'd0; ru_rs2_0 = 5'd0; ru_rd0 = 5'd0; ru_rdv0 = 1'b0; ru_br0 = 1'b0;
            ru_v1 = 1'b0; ru_rs1_1 = 5'd0; ru_rs2_1 = 5'd0; ru_rd1 = 5'd0; ru_rdv1 = 1'b0; ru_br1 = 1'b0;
            ru_cmt0_v = 1'b0; ru_cmt0_rdv = 1'b0; ru_cmt0_ard = 5'd0; ru_cmt0_pd = 6'd0; ru_cmt0_old_pd = 6'd0; ru_cmt0_br = 1'b0; ru_cmt0_ckpt = 2'd0;
            ru_cmt1_v = 1'b0; ru_cmt1_rdv = 1'b0; ru_cmt1_ard = 5'd0; ru_cmt1_pd = 6'd0; ru_cmt1_old_pd = 6'd0; ru_cmt1_br = 1'b0; ru_cmt1_ckpt = 2'd0;
            ru_rec_v = 1'b0; ru_rec_ckpt = 2'd0; ru_flush_all = 1'b0;
        end
    endtask

    // =========================================================================
    // DUT 2A: prf (NUM_INT_ALU = 2, REG_INIT_HEX = "build/tb_prf_init.hex")
    // =========================================================================
    localparam PRF2_PORTS = 2 * (2 + 2); // 8
    localparam PRF2_CDB   = 2 + 2;       // 4
    reg                        prf2_rst;
    reg                        prf2_a0_v, prf2_a1_v;
    reg [`PREG_W-1:0]          prf2_a0_pd, prf2_a1_pd;
    reg [PRF2_CDB*`CDB_W-1:0]  prf2_cdb;
    reg [PRF2_PORTS*`PREG_W-1:0] prf2_raddr;
    wire [PRF2_PORTS*32-1:0]   prf2_rdata;
    wire [63:0]                prf2_ready;
    reg [`PREG_W-1:0]          prf2_dbg_paddr;
    wire [31:0]                prf2_dbg_pdata;

    prf #(
        .NUM_PREGS   (64),
        .NUM_INT_ALU (2),
        .REG_INIT_HEX("build/tb_prf_init.hex")
    ) u_prf2 (
        .clk           (clk),
        .rst           (prf2_rst),
        .alloc0_valid_i(prf2_a0_v),
        .alloc0_pd_i   (prf2_a0_pd),
        .alloc1_valid_i(prf2_a1_v),
        .alloc1_pd_i   (prf2_a1_pd),
        .cdb_flat_i    (prf2_cdb),
        .raddr_flat_i  (prf2_raddr),
        .rdata_flat_o  (prf2_rdata),
        .ready_vec_o   (prf2_ready),
        .dbg_paddr_i   (prf2_dbg_paddr),
        .dbg_pdata_o   (prf2_dbg_pdata)
    );

    // =========================================================================
    // DUT 2B: prf (NUM_INT_ALU = 4)
    // =========================================================================
    localparam PRF4_PORTS = 2 * (4 + 2); // 12
    localparam PRF4_CDB   = 4 + 2;       // 6
    reg                        prf4_rst;
    reg                        prf4_a0_v, prf4_a1_v;
    reg [`PREG_W-1:0]          prf4_a0_pd, prf4_a1_pd;
    reg [PRF4_CDB*`CDB_W-1:0]  prf4_cdb;
    reg [PRF4_PORTS*`PREG_W-1:0] prf4_raddr;
    wire [PRF4_PORTS*32-1:0]   prf4_rdata;
    wire [63:0]                prf4_ready;
    reg [`PREG_W-1:0]          prf4_dbg_paddr;
    wire [31:0]                prf4_dbg_pdata;

    prf #(
        .NUM_PREGS  (64),
        .NUM_INT_ALU(4)
    ) u_prf4 (
        .clk           (clk),
        .rst           (prf4_rst),
        .alloc0_valid_i(prf4_a0_v),
        .alloc0_pd_i   (prf4_a0_pd),
        .alloc1_valid_i(prf4_a1_v),
        .alloc1_pd_i   (prf4_a1_pd),
        .cdb_flat_i    (prf4_cdb),
        .raddr_flat_i  (prf4_raddr),
        .rdata_flat_o  (prf4_rdata),
        .ready_vec_o   (prf4_ready),
        .dbg_paddr_i   (prf4_dbg_paddr),
        .dbg_pdata_o   (prf4_dbg_pdata)
    );

    // =========================================================================
    // DUT 3A: rob (ROB_SIZE = 16, NUM_INT_ALU = 2)
    // =========================================================================
    localparam ROB_CDB = 2 + 2; // 4
    reg                      r16_rst, r16_flush, r16_rec_v;
    reg [`ROB_IDX_W-1:0]     r16_rec_idx;
    reg                      r16_disp;
    reg                      r16_a0_v, r16_a0_rdv, r16_a0_st, r16_a0_br, r16_a0_halt, r16_a0_rdy;
    reg [31:0]               r16_a0_pc;
    reg [4:0]                r16_a0_ard;
    reg [`PREG_W-1:0]        r16_a0_pd, r16_a0_old_pd;
    reg [`CKPT_IDX_W-1:0]    r16_a0_ckpt;
    reg                      r16_a1_v, r16_a1_rdv, r16_a1_st, r16_a1_br, r16_a1_halt, r16_a1_rdy;
    reg [31:0]               r16_a1_pc;
    reg [4:0]                r16_a1_ard;
    reg [`PREG_W-1:0]        r16_a1_pd, r16_a1_old_pd;
    reg [`CKPT_IDX_W-1:0]    r16_a1_ckpt;
    wire [`ROB_IDX_W-1:0]    r16_a0_idx, r16_a1_idx, r16_head;
    wire                     r16_full;
    reg [ROB_CDB*`CDB_W-1:0] r16_cdb;
    reg                      r16_st_done_v;
    reg [`ROB_IDX_W-1:0]     r16_st_done_idx;
    wire                     r16_c0_v, r16_c0_rdv, r16_c0_st, r16_c0_br;
    wire [4:0]               r16_c0_ard;
    wire [`PREG_W-1:0]       r16_c0_pd, r16_c0_old_pd;
    wire [`CKPT_IDX_W-1:0]   r16_c0_ckpt;
    wire [`ROB_IDX_W-1:0]    r16_c0_idx;
    wire                     r16_c1_v, r16_c1_rdv, r16_c1_st, r16_c1_br;
    wire [4:0]               r16_c1_ard;
    wire [`PREG_W-1:0]       r16_c1_pd, r16_c1_old_pd;
    wire [`CKPT_IDX_W-1:0]   r16_c1_ckpt;
    wire [`ROB_IDX_W-1:0]    r16_c1_idx;
    wire                     r16_halted;

    rob #(.ROB_SIZE(16), .NUM_INT_ALU(2)) u_rob16 (
        .clk                 (clk),
        .rst                 (r16_rst),
        .flush_all_i         (r16_flush),
        .recover_valid_i     (r16_rec_v),
        .recover_rob_idx_i   (r16_rec_idx),
        .dispatch_ok_i       (r16_disp),
        .alloc0_valid_i      (r16_a0_v),
        .alloc0_pc_i         (r16_a0_pc),
        .alloc0_rd_valid_i   (r16_a0_rdv),
        .alloc0_ard_i        (r16_a0_ard),
        .alloc0_pd_i         (r16_a0_pd),
        .alloc0_old_pd_i     (r16_a0_old_pd),
        .alloc0_is_store_i   (r16_a0_st),
        .alloc0_is_branch_i  (r16_a0_br),
        .alloc0_ckpt_id_i    (r16_a0_ckpt),
        .alloc0_is_halt_i    (r16_a0_halt),
        .alloc0_ready_init_i (r16_a0_rdy),
        .alloc1_valid_i      (r16_a1_v),
        .alloc1_pc_i         (r16_a1_pc),
        .alloc1_rd_valid_i   (r16_a1_rdv),
        .alloc1_ard_i        (r16_a1_ard),
        .alloc1_pd_i         (r16_a1_pd),
        .alloc1_old_pd_i     (r16_a1_old_pd),
        .alloc1_is_store_i   (r16_a1_st),
        .alloc1_is_branch_i  (r16_a1_br),
        .alloc1_ckpt_id_i    (r16_a1_ckpt),
        .alloc1_is_halt_i    (r16_a1_halt),
        .alloc1_ready_init_i (r16_a1_rdy),
        .alloc0_idx_o        (r16_a0_idx),
        .alloc1_idx_o        (r16_a1_idx),
        .rob_head_o          (r16_head),
        .rob_full_o          (r16_full),
        .cdb_flat_i          (r16_cdb),
        .store_done_valid_i  (r16_st_done_v),
        .store_done_rob_idx_i(r16_st_done_idx),
        .cmt0_valid_o        (r16_c0_v),
        .cmt0_rd_valid_o     (r16_c0_rdv),
        .cmt0_ard_o          (r16_c0_ard),
        .cmt0_pd_o           (r16_c0_pd),
        .cmt0_old_pd_o       (r16_c0_old_pd),
        .cmt0_is_store_o     (r16_c0_st),
        .cmt0_is_branch_o    (r16_c0_br),
        .cmt0_ckpt_id_o      (r16_c0_ckpt),
        .cmt0_rob_idx_o      (r16_c0_idx),
        .cmt1_valid_o        (r16_c1_v),
        .cmt1_rd_valid_o     (r16_c1_rdv),
        .cmt1_ard_o          (r16_c1_ard),
        .cmt1_pd_o           (r16_c1_pd),
        .cmt1_old_pd_o       (r16_c1_old_pd),
        .cmt1_is_store_o     (r16_c1_st),
        .cmt1_is_branch_o    (r16_c1_br),
        .cmt1_ckpt_id_o      (r16_c1_ckpt),
        .cmt1_rob_idx_o      (r16_c1_idx),
        .halted_o            (r16_halted)
    );

    // Continuous invariant check: NEVER both stores committing simultaneously
    always @(posedge clk) begin
        if (!r16_rst && r16_c0_st && r16_c1_st) begin
            fail_cnt = fail_cnt + 1;
            $display("[FAIL] ROB16 violated store commit exclusivity!");
        end
    end

    task r16_clear_inputs;
        begin
            r16_flush = 1'b0; r16_rec_v = 1'b0; r16_rec_idx = 5'd0; r16_disp = 1'b0;
            r16_a0_v = 1'b0; r16_a0_pc = 32'd0; r16_a0_rdv = 1'b0; r16_a0_ard = 5'd0; r16_a0_pd = 6'd0; r16_a0_old_pd = 6'd0; r16_a0_st = 1'b0; r16_a0_br = 1'b0; r16_a0_ckpt = 2'd0; r16_a0_halt = 1'b0; r16_a0_rdy = 1'b0;
            r16_a1_v = 1'b0; r16_a1_pc = 32'd0; r16_a1_rdv = 1'b0; r16_a1_ard = 5'd0; r16_a1_pd = 6'd0; r16_a1_old_pd = 6'd0; r16_a1_st = 1'b0; r16_a1_br = 1'b0; r16_a1_ckpt = 2'd0; r16_a1_halt = 1'b0; r16_a1_rdy = 1'b0;
            r16_cdb = {(ROB_CDB*`CDB_W){1'b0}};
            r16_st_done_v = 1'b0; r16_st_done_idx = 5'd0;
        end
    endtask

    // =========================================================================
    // DUT 3B: rob (ROB_SIZE = 32, NUM_INT_ALU = 2)
    // =========================================================================
    reg                      r32_rst, r32_flush, r32_rec_v;
    reg [`ROB_IDX_W-1:0]     r32_rec_idx;
    reg                      r32_disp;
    reg                      r32_a0_v, r32_a0_rdv, r32_a0_st, r32_a0_br, r32_a0_halt, r32_a0_rdy;
    reg [31:0]               r32_a0_pc;
    reg [4:0]                r32_a0_ard;
    reg [`PREG_W-1:0]        r32_a0_pd, r32_a0_old_pd;
    reg [`CKPT_IDX_W-1:0]    r32_a0_ckpt;
    reg                      r32_a1_v, r32_a1_rdv, r32_a1_st, r32_a1_br, r32_a1_halt, r32_a1_rdy;
    reg [31:0]               r32_a1_pc;
    reg [4:0]                r32_a1_ard;
    reg [`PREG_W-1:0]        r32_a1_pd, r32_a1_old_pd;
    reg [`CKPT_IDX_W-1:0]    r32_a1_ckpt;
    wire [`ROB_IDX_W-1:0]    r32_a0_idx, r32_a1_idx, r32_head;
    wire                     r32_full;
    reg [ROB_CDB*`CDB_W-1:0] r32_cdb;
    reg                      r32_st_done_v;
    reg [`ROB_IDX_W-1:0]     r32_st_done_idx;
    wire                     r32_c0_v, r32_c0_rdv, r32_c0_st, r32_c0_br;
    wire [4:0]               r32_c0_ard;
    wire [`PREG_W-1:0]       r32_c0_pd, r32_c0_old_pd;
    wire [`CKPT_IDX_W-1:0]   r32_c0_ckpt;
    wire [`ROB_IDX_W-1:0]    r32_c0_idx;
    wire                     r32_c1_v, r32_c1_rdv, r32_c1_st, r32_c1_br;
    wire [4:0]               r32_c1_ard;
    wire [`PREG_W-1:0]       r32_c1_pd, r32_c1_old_pd;
    wire [`CKPT_IDX_W-1:0]   r32_c1_ckpt;
    wire [`ROB_IDX_W-1:0]    r32_c1_idx;
    wire                     r32_halted;

    rob #(.ROB_SIZE(32), .NUM_INT_ALU(2)) u_rob32 (
        .clk                 (clk),
        .rst                 (r32_rst),
        .flush_all_i         (r32_flush),
        .recover_valid_i     (r32_rec_v),
        .recover_rob_idx_i   (r32_rec_idx),
        .dispatch_ok_i       (r32_disp),
        .alloc0_valid_i      (r32_a0_v),
        .alloc0_pc_i         (r32_a0_pc),
        .alloc0_rd_valid_i   (r32_a0_rdv),
        .alloc0_ard_i        (r32_a0_ard),
        .alloc0_pd_i         (r32_a0_pd),
        .alloc0_old_pd_i     (r32_a0_old_pd),
        .alloc0_is_store_i   (r32_a0_st),
        .alloc0_is_branch_i  (r32_a0_br),
        .alloc0_ckpt_id_i    (r32_a0_ckpt),
        .alloc0_is_halt_i    (r32_a0_halt),
        .alloc0_ready_init_i (r32_a0_rdy),
        .alloc1_valid_i      (r32_a1_v),
        .alloc1_pc_i         (r32_a1_pc),
        .alloc1_rd_valid_i   (r32_a1_rdv),
        .alloc1_ard_i        (r32_a1_ard),
        .alloc1_pd_i         (r32_a1_pd),
        .alloc1_old_pd_i     (r32_a1_old_pd),
        .alloc1_is_store_i   (r32_a1_st),
        .alloc1_is_branch_i  (r32_a1_br),
        .alloc1_ckpt_id_i    (r32_a1_ckpt),
        .alloc1_is_halt_i    (r32_a1_halt),
        .alloc1_ready_init_i (r32_a1_rdy),
        .alloc0_idx_o        (r32_a0_idx),
        .alloc1_idx_o        (r32_a1_idx),
        .rob_head_o          (r32_head),
        .rob_full_o          (r32_full),
        .cdb_flat_i          (r32_cdb),
        .store_done_valid_i  (r32_st_done_v),
        .store_done_rob_idx_i(r32_st_done_idx),
        .cmt0_valid_o        (r32_c0_v),
        .cmt0_rd_valid_o     (r32_c0_rdv),
        .cmt0_ard_o          (r32_c0_ard),
        .cmt0_pd_o           (r32_c0_pd),
        .cmt0_old_pd_o       (r32_c0_old_pd),
        .cmt0_is_store_o     (r32_c0_st),
        .cmt0_is_branch_o    (r32_c0_br),
        .cmt0_ckpt_id_o      (r32_c0_ckpt),
        .cmt0_rob_idx_o      (r32_c0_idx),
        .cmt1_valid_o        (r32_c1_v),
        .cmt1_rd_valid_o     (r32_c1_rdv),
        .cmt1_ard_o          (r32_c1_ard),
        .cmt1_pd_o           (r32_c1_pd),
        .cmt1_old_pd_o       (r32_c1_old_pd),
        .cmt1_is_store_o     (r32_c1_st),
        .cmt1_is_branch_o    (r32_c1_br),
        .cmt1_ckpt_id_o      (r32_c1_ckpt),
        .cmt1_rob_idx_o      (r32_c1_idx),
        .halted_o            (r32_halted)
    );

    always @(posedge clk) begin
        if (!r32_rst && r32_c0_st && r32_c1_st) begin
            fail_cnt = fail_cnt + 1;
            $display("[FAIL] ROB32 violated store commit exclusivity!");
        end
    end

    task r32_clear_inputs;
        begin
            r32_flush = 1'b0; r32_rec_v = 1'b0; r32_rec_idx = 5'd0; r32_disp = 1'b0;
            r32_a0_v = 1'b0; r32_a0_pc = 32'd0; r32_a0_rdv = 1'b0; r32_a0_ard = 5'd0; r32_a0_pd = 6'd0; r32_a0_old_pd = 6'd0; r32_a0_st = 1'b0; r32_a0_br = 1'b0; r32_a0_ckpt = 2'd0; r32_a0_halt = 1'b0; r32_a0_rdy = 1'b0;
            r32_a1_v = 1'b0; r32_a1_pc = 32'd0; r32_a1_rdv = 1'b0; r32_a1_ard = 5'd0; r32_a1_pd = 6'd0; r32_a1_old_pd = 6'd0; r32_a1_st = 1'b0; r32_a1_br = 1'b0; r32_a1_ckpt = 2'd0; r32_a1_halt = 1'b0; r32_a1_rdy = 1'b0;
            r32_cdb = {(ROB_CDB*`CDB_W){1'b0}};
            r32_st_done_v = 1'b0; r32_st_done_idx = 5'd0;
        end
    endtask

    // =========================================================================
    // DUT 4: Integrated rename_unit + prf + rob Mini-Loop (prog2_rename_8inst)
    // =========================================================================
    reg                       int_rst;
    reg                       int_disp;
    reg                       int_v0, int_rdv0, int_br0, int_st0, int_halt0, int_rdy0;
    reg [4:0]                 int_rs1_0, int_rs2_0, int_rd0;
    reg [31:0]                int_pc0;
    reg                       int_v1, int_rdv1, int_br1, int_st1, int_halt1, int_rdy1;
    reg [4:0]                 int_rs1_1, int_rs2_1, int_rd1;
    reg [31:0]                int_pc1;
    reg [ROB_CDB*`CDB_W-1:0]  int_cdb;
    reg [4:0]                 int_dbg_areg;

    wire [`PREG_W-1:0]        int_ps1_0, int_ps2_0, int_pd0, int_old_pd0;
    wire [`CKPT_IDX_W-1:0]    int_ckpt0;
    wire [`PREG_W-1:0]        int_ps1_1, int_ps2_1, int_pd1, int_old_pd1;
    wire [`CKPT_IDX_W-1:0]    int_ckpt1;
    wire                      int_stall_fl, int_stall_ckpt;
    wire [`ROB_IDX_W-1:0]     int_rob_a0_idx, int_rob_a1_idx, int_rob_head;
    wire                      int_rob_full;
    wire                      int_c0_v, int_c0_rdv, int_c0_st, int_c0_br;
    wire [4:0]                int_c0_ard;
    wire [`PREG_W-1:0]        int_c0_pd, int_c0_old_pd;
    wire [`CKPT_IDX_W-1:0]    int_c0_ckpt;
    wire [`ROB_IDX_W-1:0]     int_c0_rob_idx;
    wire                      int_c1_v, int_c1_rdv, int_c1_st, int_c1_br;
    wire [4:0]                int_c1_ard;
    wire [`PREG_W-1:0]        int_c1_pd, int_c1_old_pd;
    wire [`CKPT_IDX_W-1:0]    int_c1_ckpt;
    wire [`ROB_IDX_W-1:0]     int_c1_rob_idx;
    wire                      int_halted;
    wire [`PREG_W-1:0]        int_dbg_preg;
    wire [31:0]               int_dbg_pdata;
    wire [63:0]               int_prf_ready;
    wire [PRF2_PORTS*32-1:0]  int_prf_rdata;
    wire [PRF2_PORTS*`PREG_W-1:0] int_prf_raddr = {
        {`PREG_W{1'b0}}, {`PREG_W{1'b0}},
        {`PREG_W{1'b0}}, {`PREG_W{1'b0}},
        int_ps2_1, int_ps1_1, int_ps2_0, int_ps1_0
    };

    rename_unit #(.NUM_PREGS(64)) u_int_ru (
        .clk              (clk),
        .rst              (int_rst),
        .dispatch_ok_i    (int_disp),
        .v0_i             (int_v0),
        .rs1_0_i          (int_rs1_0),
        .rs2_0_i          (int_rs2_0),
        .rd_0_i           (int_rd0),
        .rd_valid_0_i     (int_rdv0),
        .is_branch_0_i    (int_br0),
        .v1_i             (int_v1),
        .rs1_1_i          (int_rs1_1),
        .rs2_1_i          (int_rs2_1),
        .rd_1_i           (int_rd1),
        .rd_valid_1_i     (int_rdv1),
        .is_branch_1_i    (int_br1),
        .ps1_0_o          (int_ps1_0),
        .ps2_0_o          (int_ps2_0),
        .pd_0_o           (int_pd0),
        .old_pd_0_o       (int_old_pd0),
        .ckpt_id_0_o      (int_ckpt0),
        .ps1_1_o          (int_ps1_1),
        .ps2_1_o          (int_ps2_1),
        .pd_1_o           (int_pd1),
        .old_pd_1_o       (int_old_pd1),
        .ckpt_id_1_o      (int_ckpt1),
        .stall_freelist_o (int_stall_fl),
        .stall_ckpt_o     (int_stall_ckpt),
        .cmt0_valid_i     (int_c0_v),
        .cmt0_rd_valid_i  (int_c0_rdv),
        .cmt0_ard_i       (int_c0_ard),
        .cmt0_pd_i        (int_c0_pd),
        .cmt0_old_pd_i    (int_c0_old_pd),
        .cmt0_is_branch_i (int_c0_br),
        .cmt0_ckpt_id_i   (int_c0_ckpt),
        .cmt1_valid_i     (int_c1_v),
        .cmt1_rd_valid_i  (int_c1_rdv),
        .cmt1_ard_i       (int_c1_ard),
        .cmt1_pd_i        (int_c1_pd),
        .cmt1_old_pd_i    (int_c1_old_pd),
        .cmt1_is_branch_i (int_c1_br),
        .cmt1_ckpt_id_i   (int_c1_ckpt),
        .recover_valid_i  (1'b0),
        .recover_ckpt_id_i(2'd0),
        .flush_all_i      (1'b0),
        .dbg_areg_i       (int_dbg_areg),
        .dbg_preg_o       (int_dbg_preg)
    );

    prf #(.NUM_PREGS(64), .NUM_INT_ALU(2)) u_int_prf (
        .clk           (clk),
        .rst           (int_rst),
        .alloc0_valid_i(int_disp && int_v0 && int_rdv0),
        .alloc0_pd_i   (int_pd0),
        .alloc1_valid_i(int_disp && int_v1 && int_rdv1),
        .alloc1_pd_i   (int_pd1),
        .cdb_flat_i    (int_cdb),
        .raddr_flat_i  (int_prf_raddr),
        .rdata_flat_o  (int_prf_rdata),
        .ready_vec_o   (int_prf_ready),
        .dbg_paddr_i   (int_dbg_preg),
        .dbg_pdata_o   (int_dbg_pdata)
    );

    rob #(.ROB_SIZE(32), .NUM_INT_ALU(2)) u_int_rob (
        .clk                 (clk),
        .rst                 (int_rst),
        .flush_all_i         (1'b0),
        .recover_valid_i     (1'b0),
        .recover_rob_idx_i   (5'd0),
        .dispatch_ok_i       (int_disp),
        .alloc0_valid_i      (int_v0),
        .alloc0_pc_i         (int_pc0),
        .alloc0_rd_valid_i   (int_rdv0),
        .alloc0_ard_i        (int_rd0),
        .alloc0_pd_i         (int_pd0),
        .alloc0_old_pd_i     (int_old_pd0),
        .alloc0_is_store_i   (int_st0),
        .alloc0_is_branch_i  (int_br0),
        .alloc0_ckpt_id_i    (int_ckpt0),
        .alloc0_is_halt_i    (int_halt0),
        .alloc0_ready_init_i (int_rdy0),
        .alloc1_valid_i      (int_v1),
        .alloc1_pc_i         (int_pc1),
        .alloc1_rd_valid_i   (int_rdv1),
        .alloc1_ard_i        (int_rd1),
        .alloc1_pd_i         (int_pd1),
        .alloc1_old_pd_i     (int_old_pd1),
        .alloc1_is_store_i   (int_st1),
        .alloc1_is_branch_i  (int_br1),
        .alloc1_ckpt_id_i    (int_ckpt1),
        .alloc1_is_halt_i    (int_halt1),
        .alloc1_ready_init_i (int_rdy1),
        .alloc0_idx_o        (int_rob_a0_idx),
        .alloc1_idx_o        (int_rob_a1_idx),
        .rob_head_o          (int_rob_head),
        .rob_full_o          (int_rob_full),
        .cdb_flat_i          (int_cdb),
        .store_done_valid_i  (1'b0),
        .store_done_rob_idx_i(5'd0),
        .cmt0_valid_o        (int_c0_v),
        .cmt0_rd_valid_o     (int_c0_rdv),
        .cmt0_ard_o          (int_c0_ard),
        .cmt0_pd_o           (int_c0_pd),
        .cmt0_old_pd_o       (int_c0_old_pd),
        .cmt0_is_store_o     (int_c0_st),
        .cmt0_is_branch_o    (int_c0_br),
        .cmt0_ckpt_id_o      (int_c0_ckpt),
        .cmt0_rob_idx_o      (int_c0_rob_idx),
        .cmt1_valid_o        (int_c1_v),
        .cmt1_rd_valid_o     (int_c1_rdv),
        .cmt1_ard_o          (int_c1_ard),
        .cmt1_pd_o           (int_c1_pd),
        .cmt1_old_pd_o       (int_c1_old_pd),
        .cmt1_is_store_o     (int_c1_st),
        .cmt1_is_branch_o    (int_c1_br),
        .cmt1_ckpt_id_o      (int_c1_ckpt),
        .cmt1_rob_idx_o      (int_c1_rob_idx),
        .halted_o            (int_halted)
    );

    task int_clear_inputs;
        begin
            int_disp = 1'b0;
            int_v0 = 1'b0; int_rs1_0 = 5'd0; int_rs2_0 = 5'd0; int_rd0 = 5'd0; int_rdv0 = 1'b0; int_br0 = 1'b0; int_st0 = 1'b0; int_halt0 = 1'b0; int_rdy0 = 1'b0; int_pc0 = 32'd0;
            int_v1 = 1'b0; int_rs1_1 = 5'd0; int_rs2_1 = 5'd0; int_rd1 = 5'd0; int_rdv1 = 1'b0; int_br1 = 1'b0; int_st1 = 1'b0; int_halt1 = 1'b0; int_rdy1 = 1'b0; int_pc1 = 32'd0;
            int_cdb = {(ROB_CDB*`CDB_W){1'b0}};
        end
    endtask

    // =========================================================================
    // Test Sequence Variables
    // =========================================================================
    integer fd;
    integer idx;
    integer round;
    reg [63:0] seen_mask;
    reg [`PREG_W-1:0] alloc_pd_log [0:31];
    reg [`PREG_W-1:0] alloc_old_log [0:31];
    reg [`PREG_W-1:0] saved_r0_pd0, saved_r0_pd1;
    reg [`PREG_W-1:0] saved_r5_pd0, saved_r5_pd1;
    reg [`PREG_W-1:0] saved_r4_pd, saved_r10_pd, saved_r11_pd;
    reg [`PREG_W-1:0] p_tmp0, p_tmp1;
    reg [`CKPT_IDX_W-1:0] ck_a, ck_b, ck_c, ck_d;

    // prog2 tracking
    reg [`PREG_W-1:0]    i_pd [1:8];
    reg [`ROB_IDX_W-1:0] i_rob [1:8];
    reg [`PREG_W-1:0]    i_ps1 [1:8];
    reg [`PREG_W-1:0]    i_ps2 [1:8];

    initial begin
        $dumpfile("build/tb_rename_rob.vcd");
        $dumpvars(0, tb_rename_rob);

        pass_cnt = 0;
        fail_cnt = 0;

        // Write PRF REG_INIT_HEX fixture before pulsing reset
        fd = $fopen("build/tb_prf_init.hex", "w");
        if (fd == 0) begin
            $display("[FAIL] Could not open build/tb_prf_init.hex for writing");
            fail_cnt = fail_cnt + 1;
        end else begin
            for (idx = 0; idx < 32; idx = idx + 1) begin
                $fwrite(fd, "%08x\n", 32'hA500_0000 + idx);
            end
            $fclose(fd);
        end

        // Initial resets
        ru_rst = 1'b1; ru_clear_inputs; ru_dbg_areg = 5'd0;
        prf2_rst = 1'b1; prf2_a0_v = 1'b0; prf2_a1_v = 1'b0; prf2_a0_pd = 6'd0; prf2_a1_pd = 6'd0; prf2_cdb = 0; prf2_raddr = 0; prf2_dbg_paddr = 6'd0;
        prf4_rst = 1'b1; prf4_a0_v = 1'b0; prf4_a1_v = 1'b0; prf4_a0_pd = 6'd0; prf4_a1_pd = 6'd0; prf4_cdb = 0; prf4_raddr = 0; prf4_dbg_paddr = 6'd0;
        r16_rst = 1'b1; r16_clear_inputs;
        r32_rst = 1'b1; r32_clear_inputs;
        int_rst = 1'b1; int_clear_inputs; int_dbg_areg = 5'd0;

        tick;
        tick;

        ru_rst   = 1'b0;
        prf2_rst = 1'b0;
        prf4_rst = 1'b0;
        r16_rst  = 1'b0;
        r32_rst  = 1'b0;
        int_rst  = 1'b0;
        #1;

        // =====================================================================
        // TEST 1: rename_unit Standalone
        // =====================================================================
        $display("--- [TEST 1] rename_unit Standalone ---");

        // 1a. Reset identity mapping R0..R31 -> P0..P31
        for (idx = 0; idx < 32; idx = idx + 1) begin
            ru_dbg_areg = idx[4:0];
            #1;
            check_eq6(ru_dbg_preg, idx[`PREG_W-1:0], "RU reset RRAT identity");
        end
        check_bit(ru_stall_fl, 1'b0, "RU reset stall_freelist=0");
        check_bit(ru_stall_ckpt, 1'b0, "RU reset stall_ckpt=0");

        // 1b. Intra-bundle RAW & WAW on R5 (Lane 0 -> Lane 1)
        ru_clear_inputs;
        ru_v0 = 1'b1; ru_rs1_0 = 5'd1; ru_rs2_0 = 5'd2; ru_rd0 = 5'd5; ru_rdv0 = 1'b1;
        ru_v1 = 1'b1; ru_rs1_1 = 5'd5; ru_rs2_1 = 5'd5; ru_rd1 = 5'd5; ru_rdv1 = 1'b1;
        ru_dispatch_ok = 1'b1;
        #1;
        saved_r5_pd0 = ru_pd0;
        saved_r5_pd1 = ru_pd1;
        check_eq6(ru_ps1_0, 6'd1, "RU R5 L0 ps1");
        check_eq6(ru_ps2_0, 6'd2, "RU R5 L0 ps2");
        check_eq6(ru_old_pd0, 6'd5, "RU R5 L0 old_pd");
        check_eq6(ru_pd0, 6'd32, "RU R5 L0 pd");
        check_eq6(ru_pd1, 6'd33, "RU R5 L1 pd");
        check_eq6(ru_ps1_1, saved_r5_pd0, "RU R5 L1 RAW ps1 bypass");
        check_eq6(ru_ps2_1, saved_r5_pd0, "RU R5 L1 RAW ps2 bypass");
        check_eq6(ru_old_pd1, saved_r5_pd0, "RU R5 L1 WAW old_pd bypass");
        tick;

        // 1c. Writable R0 intra-bundle RAW & WAW! (CRITICAL)
        ru_clear_inputs;
        ru_v0 = 1'b1; ru_rs1_0 = 5'd0; ru_rs2_0 = 5'd3; ru_rd0 = 5'd0; ru_rdv0 = 1'b1;
        ru_v1 = 1'b1; ru_rs1_1 = 5'd0; ru_rs2_1 = 5'd0; ru_rd1 = 5'd0; ru_rdv1 = 1'b1;
        ru_dispatch_ok = 1'b1;
        #1;
        saved_r0_pd0 = ru_pd0;
        saved_r0_pd1 = ru_pd1;
        check_eq6(ru_ps1_0, 6'd0, "RU R0 L0 initial ps1");
        check_eq6(ru_old_pd0, 6'd0, "RU R0 L0 old_pd=P0");
        check_eq6(ru_pd0, 6'd34, "RU R0 L0 renamed pd=P34");
        check_eq6(ru_pd1, 6'd35, "RU R0 L1 renamed pd=P35");
        check_eq6(ru_ps1_1, saved_r0_pd0, "RU R0 L1 RAW ps1 bypass");
        check_eq6(ru_ps2_1, saved_r0_pd0, "RU R0 L1 RAW ps2 bypass");
        check_eq6(ru_old_pd1, saved_r0_pd0, "RU R0 L1 WAW old_pd bypass");
        tick;

        // Dual commit of same architectural reg (R5 then R0)
        ru_clear_inputs;
        ru_cmt0_v = 1'b1; ru_cmt0_rdv = 1'b1; ru_cmt0_ard = 5'd5; ru_cmt0_pd = saved_r5_pd0; ru_cmt0_old_pd = 6'd5;
        ru_cmt1_v = 1'b1; ru_cmt1_rdv = 1'b1; ru_cmt1_ard = 5'd5; ru_cmt1_pd = saved_r5_pd1; ru_cmt1_old_pd = saved_r5_pd0;
        tick;
        ru_clear_inputs;
        ru_dbg_areg = 5'd5; #1;
        check_eq6(ru_dbg_preg, saved_r5_pd1, "RU dual-commit same ard R5");

        ru_cmt0_v = 1'b1; ru_cmt0_rdv = 1'b1; ru_cmt0_ard = 5'd0; ru_cmt0_pd = saved_r0_pd0; ru_cmt0_old_pd = 6'd0;
        ru_cmt1_v = 1'b1; ru_cmt1_rdv = 1'b1; ru_cmt1_ard = 5'd0; ru_cmt1_pd = saved_r0_pd1; ru_cmt1_old_pd = saved_r0_pd0;
        tick;
        ru_clear_inputs;
        ru_dbg_areg = 5'd0; #1;
        check_eq6(ru_dbg_preg, saved_r0_pd1, "RU dual-commit writable R0");

        // 1d. Lane 0 non-dest + Lane 1 dest uses head[0] without wasting a slot
        ru_clear_inputs;
        ru_v0 = 1'b1; ru_rdv0 = 1'b0;
        ru_v1 = 1'b1; ru_rd1 = 5'd9; ru_rdv1 = 1'b1;
        ru_dispatch_ok = 1'b1;
        #1;
        p_tmp0 = ru_pd1;
        check_eq6(ru_pd0, 6'd0, "RU L0 non-dest pd=0");
        check_eq6(ru_pd1, 6'd36, "RU L1 gets fl_head when L0 non-dest");
        tick;
        ru_clear_inputs;
        ru_cmt0_v = 1'b1; ru_cmt0_rdv = 1'b1; ru_cmt0_ard = 5'd9; ru_cmt0_pd = p_tmp0; ru_cmt0_old_pd = 6'd9;
        tick;

        // 1e. Free List exhaustion & 2 full wrap-around rounds (zero leak!)
        ru_rst = 1'b1; ru_clear_inputs; tick; ru_rst = 1'b0; #1;
        for (round = 0; round < 2; round = round + 1) begin
            seen_mask = 64'd0;
            for (idx = 0; idx < 16; idx = idx + 1) begin
                ru_clear_inputs;
                ru_v0 = 1'b1; ru_rd0 = (idx*2) & 31;     ru_rdv0 = 1'b1;
                ru_v1 = 1'b1; ru_rd1 = (idx*2 + 1) & 31; ru_rdv1 = 1'b1;
                ru_dispatch_ok = 1'b1;
                #1;
                check_bit(ru_stall_fl, 1'b0, "RU FL alloc no stall");
                if (seen_mask[ru_pd0] || seen_mask[ru_pd1] || (ru_pd0 == ru_pd1)) begin
                    fail_cnt = fail_cnt + 1;
                    $display("[FAIL] RU FL duplicate alloc round=%0d idx=%0d pd0=%0d pd1=%0d",
                             round, idx, ru_pd0, ru_pd1);
                end
                seen_mask[ru_pd0] = 1'b1;
                seen_mask[ru_pd1] = 1'b1;
                alloc_pd_log[idx*2]      = ru_pd0;
                alloc_old_log[idx*2]     = ru_old_pd0;
                alloc_pd_log[idx*2 + 1]  = ru_pd1;
                alloc_old_log[idx*2 + 1] = ru_old_pd1;
                tick;
            end

            // Exhausted: must stall on 1-need and 2-need
            ru_clear_inputs;
            ru_v0 = 1'b1; ru_rd0 = 5'd1; ru_rdv0 = 1'b1;
            #1;
            check_bit(ru_stall_fl, 1'b1, "RU FL empty stall 1-need");
            ru_v1 = 1'b1; ru_rd1 = 5'd2; ru_rdv1 = 1'b1;
            #1;
            check_bit(ru_stall_fl, 1'b1, "RU FL empty stall 2-need");

            // Reclaim 1 reg: 1-need ok, 2-need still stalls
            ru_clear_inputs;
            ru_cmt0_v = 1'b1; ru_cmt0_rdv = 1'b1; ru_cmt0_ard = 5'd0;
            ru_cmt0_pd = alloc_pd_log[0]; ru_cmt0_old_pd = alloc_old_log[0];
            tick;
            ru_clear_inputs;
            ru_v0 = 1'b1; ru_rd0 = 5'd0; ru_rdv0 = 1'b1;
            #1;
            check_bit(ru_stall_fl, 1'b0, "RU FL 1-free ok for 1-need");
            ru_v1 = 1'b1; ru_rd1 = 5'd1; ru_rdv1 = 1'b1;
            #1;
            check_bit(ru_stall_fl, 1'b1, "RU FL 1-free stall for 2-need");

            // Reclaim remaining 31 regs
            for (idx = 1; idx < 32; idx = idx + 1) begin
                ru_clear_inputs;
                ru_cmt0_v = 1'b1; ru_cmt0_rdv = 1'b1; ru_cmt0_ard = idx[4:0];
                ru_cmt0_pd = alloc_pd_log[idx]; ru_cmt0_old_pd = alloc_old_log[idx];
                tick;
            end
            ru_clear_inputs;
            // Verify RRAT has all 32 new regs
            for (idx = 0; idx < 32; idx = idx + 1) begin
                ru_dbg_areg = idx[4:0]; #1;
                check_eq6(ru_dbg_preg, alloc_pd_log[idx], "RU FL wrap RRAT check");
            end
        end

        // 1f. 4-Entry Branch Checkpoints + Intra-Bundle Snapshot Timing
        ru_rst = 1'b1; ru_clear_inputs; tick; ru_rst = 1'b0; #1;
        // Bundle 1: Lane 0 writes R11 + is branch (ck_a snapshots AFTER R11, BEFORE R10!)
        //           Lane 1 writes R10 + is branch (ck_b snapshots AFTER R10!)
        ru_clear_inputs;
        ru_v0 = 1'b1; ru_rd0 = 5'd11; ru_rdv0 = 1'b1; ru_br0 = 1'b1;
        ru_v1 = 1'b1; ru_rd1 = 5'd10; ru_rdv1 = 1'b1; ru_br1 = 1'b1;
        ru_dispatch_ok = 1'b1;
        #1;
        saved_r11_pd = ru_pd0;
        saved_r10_pd = ru_pd1;
        ck_a = ru_ckpt0;
        ck_b = ru_ckpt1;
        check_bit(ru_stall_ckpt, 1'b0, "RU ckpt 0/1 alloc ok");
        check_bit(ck_a != ck_b, 1'b1, "RU ckpt 0 != ckpt 1");
        tick;

        // Bundle 2: 2 more branches -> all 4 checkpoints occupied
        ru_clear_inputs;
        ru_v0 = 1'b1; ru_br0 = 1'b1;
        ru_v1 = 1'b1; ru_br1 = 1'b1;
        ru_dispatch_ok = 1'b1;
        #1;
        ck_c = ru_ckpt0;
        ck_d = ru_ckpt1;
        check_bit(ru_stall_ckpt, 1'b0, "RU ckpt 2/3 alloc ok");
        tick;

        // Must stall with 4 active checkpoints
        ru_clear_inputs;
        ru_v0 = 1'b1; ru_br0 = 1'b1;
        #1;
        check_bit(ru_stall_ckpt, 1'b1, "RU stall_ckpt when 4 active");

        // Recover ck_b first: R10 and R11 must BOTH still be renamed, ck_c/ck_d freed
        ru_clear_inputs;
        ru_rec_v = 1'b1; ru_rec_ckpt = ck_b;
        tick;
        ru_clear_inputs;
        ru_v0 = 1'b1; ru_rs1_0 = 5'd11; ru_rs2_0 = 5'd10;
        #1;
        check_eq6(ru_ps1_0, saved_r11_pd, "RU rec ck_b keeps R11");
        check_eq6(ru_ps2_0, saved_r10_pd, "RU rec ck_b keeps R10");
        // Now 2 checkpoints free (ck_c, ck_d) -> 2 branches fit
        ru_br0 = 1'b1; ru_v1 = 1'b1; ru_br1 = 1'b1;
        #1;
        check_bit(ru_stall_ckpt, 1'b0, "RU rec ck_b freed 2 younger ckpts");

        // Now recover ck_a: R11 kept (post-L0), R10 rolled back to P10 (pre-L1!), ck_b freed
        ru_clear_inputs;
        ru_rec_v = 1'b1; ru_rec_ckpt = ck_a;
        tick;
        ru_clear_inputs;
        ru_v0 = 1'b1; ru_rs1_0 = 5'd11; ru_rs2_0 = 5'd10;
        #1;
        check_eq6(ru_ps1_0, saved_r11_pd, "RU rec ck_a keeps L0 R11");
        check_eq6(ru_ps2_0, 6'd10,        "RU rec ck_a restores pre-L1 R10=P10");
        // Commit ck_a so all 4 checkpoints are free again
        ru_clear_inputs;
        ru_cmt0_v = 1'b1; ru_cmt0_br = 1'b1; ru_cmt0_ckpt = ck_a;
        tick;

        // 1g. Checkpoint reuse bug regression test (A alloc -> B alloc -> A commit -> D reuse A -> B recover!)
        ru_rst = 1'b1; ru_clear_inputs; tick; ru_rst = 1'b0; #1;
        ru_clear_inputs; ru_v0 = 1'b1; ru_br0 = 1'b1; ru_dispatch_ok = 1'b1; #1; ck_a = ru_ckpt0; tick;
        ru_clear_inputs; ru_v0 = 1'b1; ru_br0 = 1'b1; ru_dispatch_ok = 1'b1; #1; ck_b = ru_ckpt0; tick;
        ru_clear_inputs; ru_cmt0_v = 1'b1; ru_cmt0_br = 1'b1; ru_cmt0_ckpt = ck_a; tick;
        ru_clear_inputs; ru_v0 = 1'b1; ru_br0 = 1'b1; ru_dispatch_ok = 1'b1; #1; ck_d = ru_ckpt0; tick;
        check_eq2(ck_d, ck_a, "RU ckpt ID reused cleanly");
        // Recover B: D (which reused A's slot!) MUST be freed; only B stays active -> 3 free!
        ru_clear_inputs; ru_rec_v = 1'b1; ru_rec_ckpt = ck_b; tick;
        ru_clear_inputs; ru_v0 = 1'b1; ru_br0 = 1'b1; ru_v1 = 1'b1; ru_br1 = 1'b1; ru_dispatch_ok = 1'b1; #1;
        check_bit(ru_stall_ckpt, 1'b0, "RU reuse rec B free 2 of 3"); tick;
        ru_clear_inputs; ru_v0 = 1'b1; ru_br0 = 1'b1; #1;
        check_bit(ru_stall_ckpt, 1'b0, "RU reuse rec B freed D (3rd free)");
        ru_v1 = 1'b1; ru_br1 = 1'b1; #1;
        check_bit(ru_stall_ckpt, 1'b1, "RU reuse rec B kept B (not 4 free)");

        // 1h. Simultaneous commit + recovery with zero leaked physical registers
        ru_rst = 1'b1; ru_clear_inputs; tick; ru_rst = 1'b0; #1;
        // I0: writes R4 (allocates P32, old P4)
        ru_clear_inputs; ru_v0 = 1'b1; ru_rd0 = 5'd4; ru_rdv0 = 1'b1; ru_dispatch_ok = 1'b1; #1;
        saved_r4_pd = ru_pd0; tick;
        // B1: branch (snapshots R4=P32, fl_head=1)
        ru_clear_inputs; ru_v0 = 1'b1; ru_br0 = 1'b1; ru_dispatch_ok = 1'b1; #1;
        ck_a = ru_ckpt0; tick;
        // I2, I3: speculative writes to R5 and R6 (allocates P33, P34) + B2
        ru_clear_inputs;
        ru_v0 = 1'b1; ru_rd0 = 5'd5; ru_rdv0 = 1'b1;
        ru_v1 = 1'b1; ru_rd1 = 5'd6; ru_rdv1 = 1'b1; ru_br1 = 1'b1;
        ru_dispatch_ok = 1'b1; tick;
        // Simultaneous commit I0 + recover B1!
        ru_clear_inputs;
        ru_cmt0_v = 1'b1; ru_cmt0_rdv = 1'b1; ru_cmt0_ard = 5'd4;
        ru_cmt0_pd = saved_r4_pd; ru_cmt0_old_pd = 6'd4;
        ru_rec_v = 1'b1; ru_rec_ckpt = ck_a;
        tick;
        // Check RRAT[4]==P32, RAT[4]==P32, RAT[5]==P5, RAT[6]==P6
        ru_clear_inputs;
        ru_dbg_areg = 5'd4;
        ru_v0 = 1'b1; ru_rs1_0 = 5'd4; ru_rs2_0 = 5'd5;
        ru_v1 = 1'b1; ru_rs1_1 = 5'd6;
        #1;
        check_eq6(ru_dbg_preg, saved_r4_pd, "RU sim cmt+rec RRAT[4]");
        check_eq6(ru_ps1_0, saved_r4_pd, "RU sim cmt+rec RAT[4]");
        check_eq6(ru_ps2_0, 6'd5, "RU sim cmt+rec RAT[5] restored");
        check_eq6(ru_ps1_1, 6'd6, "RU sim cmt+rec RAT[6] restored");
        // Verify ALL 32 non-RAT physical regs can still be allocated (ZERO leak!)
        seen_mask = 64'd0;
        seen_mask[saved_r4_pd] = 1'b1;
        for (idx = 0; idx < 32; idx = idx + 1) begin
            if (idx != 4) seen_mask[idx] = 1'b1;
        end
        for (idx = 0; idx < 16; idx = idx + 1) begin
            ru_clear_inputs;
            ru_v0 = 1'b1; ru_rd0 = (idx*2) & 31;     ru_rdv0 = 1'b1;
            ru_v1 = 1'b1; ru_rd1 = (idx*2 + 1) & 31; ru_rdv1 = 1'b1;
            ru_dispatch_ok = 1'b1;
            #1;
            check_bit(ru_stall_fl, 1'b0, "RU sim cmt+rec FL zero-leak alloc");
            if (seen_mask[ru_pd0] || seen_mask[ru_pd1] || (ru_pd0 == ru_pd1)) begin
                fail_cnt = fail_cnt + 1;
                $display("[FAIL] RU sim cmt+rec leaked/aliased preg pd0=%0d pd1=%0d", ru_pd0, ru_pd1);
            end
            seen_mask[ru_pd0] = 1'b1;
            seen_mask[ru_pd1] = 1'b1;
            tick;
        end
        check_bit(&seen_mask, 1'b1, "RU sim cmt+rec all 64 pregs accounted");

        // 1i. Fallback flush_all_i with same-cycle commit
        ru_rst = 1'b1; ru_clear_inputs; tick; ru_rst = 1'b0; #1;
        ru_clear_inputs;
        ru_v0 = 1'b1; ru_rd0 = 5'd7; ru_rdv0 = 1'b1; ru_br0 = 1'b1;
        ru_v1 = 1'b1; ru_rd1 = 5'd8; ru_rdv1 = 1'b1; ru_br1 = 1'b1;
        ru_dispatch_ok = 1'b1;
        #1; p_tmp0 = ru_pd0; tick;
        ru_clear_inputs;
        ru_cmt0_v = 1'b1; ru_cmt0_rdv = 1'b1; ru_cmt0_ard = 5'd7; ru_cmt0_pd = p_tmp0; ru_cmt0_old_pd = 6'd7;
        ru_flush_all = 1'b1;
        tick;
        ru_clear_inputs;
        ru_dbg_areg = 5'd7;
        ru_v0 = 1'b1; ru_rs1_0 = 5'd7; ru_rs2_0 = 5'd8; ru_br0 = 1'b1;
        #1;
        check_eq6(ru_dbg_preg, p_tmp0, "RU flush_all keeps cmt0 RRAT[7]");
        check_eq6(ru_ps1_0, p_tmp0, "RU flush_all RAT[7]=RRAT[7]");
        check_eq6(ru_ps2_0, 6'd8, "RU flush_all rolls back R8");
        check_bit(ru_stall_ckpt, 1'b0, "RU flush_all clears ckpts");
        seen_mask = 64'd0;
        for (idx = 0; idx < 32; idx = idx + 1) begin
            ru_dbg_areg = idx[4:0]; #1;
            seen_mask[ru_dbg_preg] = 1'b1;
        end
        for (idx = 0; idx < 16; idx = idx + 1) begin
            ru_clear_inputs;
            ru_v0 = 1'b1; ru_rd0 = (idx*2) & 31;     ru_rdv0 = 1'b1;
            ru_v1 = 1'b1; ru_rd1 = (idx*2 + 1) & 31; ru_rdv1 = 1'b1;
            ru_dispatch_ok = 1'b1; #1;
            check_bit(ru_stall_fl, 1'b0, "RU flush_all FL 32 regs available");
            seen_mask[ru_pd0] = 1'b1;
            seen_mask[ru_pd1] = 1'b1;
            tick;
        end
        check_bit(&seen_mask, 1'b1, "RU flush_all all 64 pregs accounted");

        // =====================================================================
        // TEST 2: prf Standalone (NUM_INT_ALU = 2 w/ REG_INIT_HEX & NUM_INT_ALU = 4)
        // =====================================================================
        $display("--- [TEST 2] prf Standalone (ALU=2 & ALU=4) ---");

        // 2a. Reset REG_INIT_HEX and ready bits
        check_eq32(prf2_ready[31:0],  32'hFFFF_FFFF, "PRF2 reset ready[31:0]");
        check_eq32(prf2_ready[63:32], 32'h0000_0000, "PRF2 reset ready[63:32]");
        for (idx = 0; idx < 32; idx = idx + 1) begin
            prf2_dbg_paddr = idx[`PREG_W-1:0]; #1;
            check_eq32(prf2_dbg_pdata, 32'hA500_0000 + idx, "PRF2 REG_INIT_HEX load");
        end
        prf2_dbg_paddr = 6'd32; #1;
        check_eq32(prf2_dbg_pdata, 32'h0000_0000, "PRF2 P32 zeroed on reset");

        // 2b. alloc clear ready bits (including P0!)
        prf2_a0_v = 1'b1; prf2_a0_pd = 6'd0;
        prf2_a1_v = 1'b1; prf2_a1_pd = 6'd7;
        tick;
        prf2_a0_v = 1'b0; prf2_a1_v = 1'b0; #1;
        check_bit(prf2_ready[0], 1'b0, "PRF2 alloc clears ready[0]");
        check_bit(prf2_ready[7], 1'b0, "PRF2 alloc clears ready[7]");

        // 2c. 4-CDB simultaneous write + same-cycle bypass on all 8 read ports
        // Also verify rd_valid=0 CDB does NOT write or set ready!
        prf2_cdb = {
            make_cdb(1'b1, 6'd35, 1'b1, 5'd3, 32'hDEAD_0003, 1'b0, 32'd0, 2'd0),
            make_cdb(1'b1, 6'd34, 1'b1, 5'd2, 32'hDEAD_0002, 1'b0, 32'd0, 2'd0),
            make_cdb(1'b1, 6'd33, 1'b1, 5'd1, 32'hDEAD_0001, 1'b0, 32'd0, 2'd0),
            make_cdb(1'b1, 6'd32, 1'b1, 5'd0, 32'hDEAD_0000, 1'b0, 32'd0, 2'd0)
        };
        prf2_raddr = {6'd35, 6'd34, 6'd33, 6'd32, 6'd35, 6'd34, 6'd33, 6'd32};
        #1;
        check_bit(prf2_ready[32] & prf2_ready[33] & prf2_ready[34] & prf2_ready[35], 1'b1, "PRF2 same-cycle ready bypass");
        check_eq32(prf2_rdata[0*32 +: 32], 32'hDEAD_0000, "PRF2 bypass port 0");
        check_eq32(prf2_rdata[1*32 +: 32], 32'hDEAD_0001, "PRF2 bypass port 1");
        check_eq32(prf2_rdata[2*32 +: 32], 32'hDEAD_0002, "PRF2 bypass port 2");
        check_eq32(prf2_rdata[3*32 +: 32], 32'hDEAD_0003, "PRF2 bypass port 3");
        check_eq32(prf2_rdata[4*32 +: 32], 32'hDEAD_0000, "PRF2 bypass port 4");
        check_eq32(prf2_rdata[5*32 +: 32], 32'hDEAD_0001, "PRF2 bypass port 5");
        check_eq32(prf2_rdata[6*32 +: 32], 32'hDEAD_0002, "PRF2 bypass port 6");
        check_eq32(prf2_rdata[7*32 +: 32], 32'hDEAD_0003, "PRF2 bypass port 7");
        tick;
        // Drop CDB; verify registered persistence + rd_valid=0 guard
        prf2_cdb = {
            make_cdb(1'b1, 6'd36, 1'b0, 5'd4, 32'hBAD0_BAD0, 1'b0, 32'd0, 2'd0),
            make_cdb(1'b1, 6'd0,  1'b1, 5'd5, 32'h0000_BEEF, 1'b0, 32'd0, 2'd0),
            make_cdb(1'b0, 6'd32, 1'b1, 5'd6, 32'hBAD1_BAD1, 1'b0, 32'd0, 2'd0),
            make_cdb(1'b0, 6'd33, 1'b1, 5'd7, 32'hBAD2_BAD2, 1'b0, 32'd0, 2'd0)
        };
        #1;
        check_bit(prf2_ready[36], 1'b0, "PRF2 rd_valid=0 no wakeup");
        check_bit(prf2_ready[0],  1'b1, "PRF2 P0 CDB wakeup");
        check_eq32(prf2_rdata[0*32 +: 32], 32'hDEAD_0000, "PRF2 persisted P32");
        check_eq32(prf2_rdata[1*32 +: 32], 32'hDEAD_0001, "PRF2 persisted P33");
        tick;
        prf2_cdb = 0;
        prf2_dbg_paddr = 6'd0; #1;
        check_eq32(prf2_dbg_pdata, 32'h0000_BEEF, "PRF2 writable P0 persisted");
        prf2_dbg_paddr = 6'd36; #1;
        check_eq32(prf2_dbg_pdata, 32'h0000_0000, "PRF2 rd_valid=0 no write");
        check_bit(prf2_ready[36], 1'b0, "PRF2 rd_valid=0 ready stays 0");

        // 2d. NUM_INT_ALU = 4 (6 CDB channels, 12 read ports)
        check_eq32(prf4_ready[31:0],  32'hFFFF_FFFF, "PRF4 reset ready[31:0]");
        check_eq32(prf4_ready[63:32], 32'h0000_0000, "PRF4 reset ready[63:32]");
        prf4_cdb = {
            make_cdb(1'b1, 6'd63, 1'b1, 5'd5, 32'hCAFE_0005, 1'b0, 32'd0, 2'd0),
            make_cdb(1'b1, 6'd54, 1'b1, 5'd4, 32'hCAFE_0004, 1'b0, 32'd0, 2'd0),
            make_cdb(1'b1, 6'd53, 1'b1, 5'd3, 32'hCAFE_0003, 1'b0, 32'd0, 2'd0),
            make_cdb(1'b1, 6'd52, 1'b1, 5'd2, 32'hCAFE_0002, 1'b0, 32'd0, 2'd0),
            make_cdb(1'b1, 6'd51, 1'b1, 5'd1, 32'hCAFE_0001, 1'b0, 32'd0, 2'd0),
            make_cdb(1'b1, 6'd50, 1'b1, 5'd0, 32'hCAFE_0000, 1'b0, 32'd0, 2'd0)
        };
        prf4_raddr = {6'd63, 6'd54, 6'd53, 6'd52, 6'd51, 6'd50,
                      6'd63, 6'd54, 6'd53, 6'd52, 6'd51, 6'd50};
        #1;
        for (idx = 0; idx < 6; idx = idx + 1) begin
            check_eq32(prf4_rdata[idx*32 +: 32],     32'hCAFE_0000 + idx, "PRF4 bypass low ports");
            check_eq32(prf4_rdata[(idx+6)*32 +: 32], 32'hCAFE_0000 + idx, "PRF4 bypass high ports");
        end
        check_bit(prf4_ready[63], 1'b1, "PRF4 P63 ready bypass");
        tick;
        prf4_cdb = 0;
        prf4_dbg_paddr = 6'd63; #1;
        check_eq32(prf4_dbg_pdata, 32'hCAFE_0005, "PRF4 P63 persisted");

        // =====================================================================
        // TEST 3A: rob Standalone (ROB_SIZE = 16)
        // =====================================================================
        $display("--- [TEST 3A] rob Standalone (ROB_SIZE=16) ---");

        // Fill all 16 entries (8 x 2-wide)
        for (idx = 0; idx < 8; idx = idx + 1) begin
            r16_clear_inputs;
            r16_disp = 1'b1;
            r16_a0_v = 1'b1; r16_a0_rdv = 1'b1; r16_a0_ard = (idx*2) & 31;     r16_a0_pd = 6'd32 + idx*2;     r16_a0_old_pd = idx*2;
            r16_a1_v = 1'b1; r16_a1_rdv = 1'b1; r16_a1_ard = (idx*2 + 1) & 31; r16_a1_pd = 6'd33 + idx*2; r16_a1_old_pd = idx*2 + 1;
            #1;
            check_bit(r16_full, 1'b0, "ROB16 fill not full");
            check_eq5(r16_a0_idx, idx*2, "ROB16 alloc0_idx");
            check_eq5(r16_a1_idx, idx*2 + 1, "ROB16 alloc1_idx");
            tick;
        end
        // Full checks
        r16_clear_inputs; r16_a0_v = 1'b1; #1;
        check_bit(r16_full, 1'b1, "ROB16 full 1-wide");
        r16_a1_v = 1'b1; #1;
        check_bit(r16_full, 1'b1, "ROB16 full 2-wide");

        // Complete entries 1..15 out-of-order first; head 0 NOT done -> no commit!
        for (idx = 1; idx < 16; idx = idx + 4) begin
            r16_clear_inputs;
            r16_cdb = {
                make_cdb((idx+3 < 16), 6'd0, 1'b1, idx+3, 32'd0, 1'b0, 32'd0, 2'd0),
                make_cdb((idx+2 < 16), 6'd0, 1'b1, idx+2, 32'd0, 1'b0, 32'd0, 2'd0),
                make_cdb((idx+1 < 16), 6'd0, 1'b1, idx+1, 32'd0, 1'b0, 32'd0, 2'd0),
                make_cdb(1'b1,         6'd0, 1'b1, idx,   32'd0, 1'b0, 32'd0, 2'd0)
            };
            tick;
            r16_clear_inputs; #1;
            check_bit(r16_c0_v, 1'b0, "ROB16 OoO done does not commit early");
        end

        // Complete head 0 -> strictly in-order 2-wide drain!
        r16_clear_inputs;
        r16_cdb = {240'd0, make_cdb(1'b1, 6'd0, 1'b1, 5'd0, 32'd0, 1'b0, 32'd0, 2'd0)};
        tick;
        for (idx = 0; idx < 8; idx = idx + 1) begin
            r16_clear_inputs; #1;
            check_bit(r16_c0_v, 1'b1, "ROB16 drain cmt0 valid");
            check_bit(r16_c1_v, 1'b1, "ROB16 drain cmt1 valid");
            check_eq5(r16_c0_idx, idx*2,     "ROB16 drain cmt0 idx");
            check_eq5(r16_c1_idx, idx*2 + 1, "ROB16 drain cmt1 idx");
            tick;
        end
        r16_clear_inputs; #1;
        check_bit(r16_c0_v, 1'b0, "ROB16 empty after drain");

        // Store commit exclusivity (back-to-back stores, store+ALU, ALU+store)
        // Mark slot 1 done FIRST so both stores are ready together when slot 0 completes.
        r16_clear_inputs; r16_disp = 1'b1;
        r16_a0_v = 1'b1; r16_a0_st = 1'b1; r16_a0_rdy = 1'b0;
        r16_a1_v = 1'b1; r16_a1_st = 1'b1; r16_a1_rdy = 1'b0;
        tick;
        r16_clear_inputs; r16_st_done_v = 1'b1; r16_st_done_idx = 5'd1; tick;
        r16_clear_inputs; #1;
        check_bit(r16_c0_v,  1'b0, "ROB16 b2b store waits for slot 0");
        r16_clear_inputs; r16_st_done_v = 1'b1; r16_st_done_idx = 5'd0; tick;
        r16_clear_inputs; #1;
        check_bit(r16_c0_v,  1'b1, "ROB16 b2b store cycle1 cmt0");
        check_bit(r16_c0_st, 1'b1, "ROB16 b2b store cycle1 cmt0_st");
        check_eq5(r16_c0_idx, 5'd0, "ROB16 b2b store cycle1 idx 0");
        check_bit(r16_c1_v,  1'b0, "ROB16 b2b store cycle1 cmt1 suppressed");
        check_bit(r16_c1_st, 1'b0, "ROB16 b2b store cycle1 cmt1_st=0");
        tick;
        r16_clear_inputs; #1;
        check_bit(r16_c0_v,  1'b1, "ROB16 b2b store cycle2 cmt0");
        check_bit(r16_c0_st, 1'b1, "ROB16 b2b store cycle2 cmt0_st");
        check_eq5(r16_c0_idx, 5'd1, "ROB16 b2b store cycle2 idx 1");
        check_bit(r16_c1_v,  1'b0, "ROB16 b2b store cycle2 empty lane1");
        tick;

        // Store + ALU and ALU + Store both commit 2-wide
        r16_clear_inputs; r16_disp = 1'b1;
        r16_a0_v = 1'b1; r16_a0_st = 1'b1; r16_a0_rdy = 1'b1;
        r16_a1_v = 1'b1; r16_a1_rdv = 1'b1; r16_a1_rdy = 1'b1;
        tick;
        r16_clear_inputs; #1;
        check_bit(r16_c0_v && r16_c0_st && r16_c1_v && !r16_c1_st, 1'b1, "ROB16 store+ALU dual commit");
        tick;

        r16_clear_inputs; r16_disp = 1'b1;
        r16_a0_v = 1'b1; r16_a0_rdv = 1'b1; r16_a0_rdy = 1'b1;
        r16_a1_v = 1'b1; r16_a1_st = 1'b1; r16_a1_rdy = 1'b1;
        tick;
        r16_clear_inputs; #1;
        check_bit(r16_c0_v && !r16_c0_st && r16_c1_v && r16_c1_st, 1'b1, "ROB16 ALU+store dual commit");
        tick;

        // Wrap-around rollback + simultaneous commit (ROB_SIZE = 16)
        r16_flush = 1'b1; r16_clear_inputs; r16_flush = 1'b1; tick; r16_flush = 1'b0; #1;
        // Advance head/tail to index 14
        for (idx = 0; idx < 7; idx = idx + 1) begin
            r16_clear_inputs; r16_disp = 1'b1;
            r16_a0_v = 1'b1; r16_a0_rdy = 1'b1;
            r16_a1_v = 1'b1; r16_a1_rdy = 1'b1;
            tick;
            r16_clear_inputs; tick;
        end
        check_eq5(r16_head, 5'd14, "ROB16 head positioned at 14");
        // Dispatch 6 ops across wrap (all undone initially): 14, 15 (br), 0, 1, 2, 3
        r16_clear_inputs; r16_disp = 1'b1;
        r16_a0_v = 1'b1; r16_a0_rdy = 1'b0;
        r16_a1_v = 1'b1; r16_a1_br = 1'b1; r16_a1_rdy = 1'b0;
        tick;
        r16_clear_inputs; r16_disp = 1'b1;
        r16_a0_v = 1'b1; r16_a0_rdy = 1'b0;
        r16_a1_v = 1'b1; r16_a1_rdy = 1'b0;
        tick;
        r16_clear_inputs; r16_disp = 1'b1;
        r16_a0_v = 1'b1; r16_a0_rdy = 1'b0;
        r16_a1_v = 1'b1; r16_a1_rdy = 1'b0;
        tick;
        // Now complete slot 14 so cmt0 commits slot 14 in the exact same cycle as recovery!
        r16_clear_inputs;
        r16_cdb = {240'd0, make_cdb(1'b1, 6'd0, 1'b0, 5'd14, 32'd0, 1'b0, 32'd0, 2'd0)};
        tick;
        // Simultaneous: cmt0 commits slot 14 + recover slot 15 (also assert disp=1 to verify it is ignored!)
        r16_clear_inputs;
        r16_rec_v = 1'b1; r16_rec_idx = 5'd15;
        r16_disp = 1'b1; r16_a0_v = 1'b1; r16_a0_rdy = 1'b1;
        #1;
        check_bit(r16_c0_v, 1'b1, "ROB16 sim cmt0 valid on wrap");
        check_eq5(r16_c0_idx, 5'd14, "ROB16 sim cmt0 idx 14");
        tick;
        r16_clear_inputs; #1;
        check_eq5(r16_head, 5'd15, "ROB16 post-rec head=15");
        check_eq5(r16_a0_idx, 5'd0, "ROB16 post-rec tail wrapped to 0");
        // Verify count==1 by completing slot 15, seeing 1 commit and empty afterward
        r16_cdb = {240'd0, make_cdb(1'b1, 6'd0, 1'b0, 5'd15, 32'd0, 1'b0, 32'd0, 2'd0)};
        tick;
        r16_clear_inputs; #1;
        check_bit(r16_c0_v && !r16_c1_v, 1'b1, "ROB16 post-rec count was exactly 1");
        check_eq5(r16_c0_idx, 5'd15, "ROB16 post-rec branch commits");
        tick;
        r16_clear_inputs; #1;
        check_bit(r16_c0_v, 1'b0, "ROB16 empty after branch commits");

        // Test recover_rob_idx == head with simultaneous cmt0 -> count == 0
        r16_clear_inputs; r16_disp = 1'b1;
        r16_a0_v = 1'b1; r16_a0_rdy = 1'b1;
        r16_a1_v = 1'b1; r16_a1_rdy = 1'b0;
        tick;
        r16_clear_inputs; r16_rec_v = 1'b1; r16_rec_idx = 5'd0;
        #1; check_eq5(r16_c0_idx, 5'd0, "ROB16 same-slot rec cmt0=0");
        tick;
        r16_clear_inputs; #1;
        check_bit(r16_c0_v, 1'b0, "ROB16 same-slot rec count=0");
        check_eq5(r16_head, 5'd1, "ROB16 same-slot rec head=1");
        check_eq5(r16_a0_idx, 5'd1, "ROB16 same-slot rec tail=1");

        // Test full-ROB rollback (branch at youngest slot -> count == ROB_SIZE, NOT 0!)
        r16_flush = 1'b1; tick; r16_flush = 1'b0; #1;
        for (idx = 0; idx < 8; idx = idx + 1) begin
            r16_clear_inputs; r16_disp = 1'b1;
            r16_a0_v = 1'b1; r16_a0_rdy = 1'b0;
            r16_a1_v = 1'b1; r16_a1_rdy = 1'b0;
            tick;
        end
        r16_clear_inputs; r16_rec_v = 1'b1; r16_rec_idx = 5'd15; tick;
        r16_clear_inputs; r16_a0_v = 1'b1; #1;
        check_bit(r16_full, 1'b1, "ROB16 full-ROB rollback keeps count=16");

        // Test HALT commits alone and latches halted_o
        r16_flush = 1'b1; tick; r16_flush = 1'b0; #1;
        r16_clear_inputs; r16_disp = 1'b1;
        r16_a0_v = 1'b1; r16_a0_rdv = 1'b1; r16_a0_rdy = 1'b1;
        r16_a1_v = 1'b1; r16_a1_halt = 1'b1; r16_a1_rdy = 1'b1;
        tick;
        r16_clear_inputs; #1;
        check_bit(r16_c0_v && !r16_c1_v, 1'b1, "ROB16 HALT at slot 1 blocks dual commit");
        check_bit(r16_halted, 1'b0, "ROB16 not halted before HALT commits");
        tick;
        r16_clear_inputs; #1;
        check_bit(r16_c0_v && !r16_c1_v, 1'b1, "ROB16 HALT commits alone");
        check_eq5(r16_c0_idx, 5'd1, "ROB16 HALT idx=1");
        tick;
        r16_clear_inputs; #1;
        check_bit(r16_halted, 1'b1, "ROB16 halted latched=1");
        check_bit(r16_c0_v, 1'b0, "ROB16 no commits after halt");

        // =====================================================================
        // TEST 3B: rob Standalone (ROB_SIZE = 32)
        // =====================================================================
        $display("--- [TEST 3B] rob Standalone (ROB_SIZE=32) ---");

        // Fill all 32 entries
        for (idx = 0; idx < 16; idx = idx + 1) begin
            r32_clear_inputs; r32_disp = 1'b1;
            r32_a0_v = 1'b1; r32_a0_rdv = 1'b1; r32_a0_rdy = 1'b0;
            r32_a1_v = 1'b1; r32_a1_rdv = 1'b1; r32_a1_rdy = 1'b0;
            #1;
            check_bit(r32_full, 1'b0, "ROB32 fill not full");
            tick;
        end
        r32_clear_inputs; r32_a0_v = 1'b1; #1;
        check_bit(r32_full, 1'b1, "ROB32 full at 32");

        // Full-ROB rollback on ROB32 (branch at slot 31 -> count stays 32!)
        r32_clear_inputs; r32_rec_v = 1'b1; r32_rec_idx = 5'd31; tick;
        r32_clear_inputs; r32_a0_v = 1'b1; #1;
        check_bit(r32_full, 1'b1, "ROB32 full-ROB rollback keeps count=32");

        // Complete 2-wide commit + simultaneous recover at slot 2!
        r32_clear_inputs;
        r32_cdb = {
            240'd0,
            make_cdb(1'b1, 6'd0, 1'b1, 5'd1, 32'd0, 1'b0, 32'd0, 2'd0)
        };
        tick;
        r32_clear_inputs;
        r32_cdb = {
            240'd0,
            make_cdb(1'b1, 6'd0, 1'b1, 5'd0, 32'd0, 1'b0, 32'd0, 2'd0)
        };
        tick;
        r32_clear_inputs;
        r32_rec_v = 1'b1; r32_rec_idx = 5'd2;
        #1;
        check_bit(r32_c0_v && r32_c1_v, 1'b1, "ROB32 dual commit during rec");
        check_eq5(r32_c0_idx, 5'd0, "ROB32 dual commit idx 0");
        check_eq5(r32_c1_idx, 5'd1, "ROB32 dual commit idx 1");
        tick;
        r32_clear_inputs; #1;
        check_eq5(r32_head, 5'd2, "ROB32 post-rec head=2");
        check_eq5(r32_a0_idx, 5'd3, "ROB32 post-rec tail=3");
        r32_cdb = {240'd0, make_cdb(1'b1, 6'd0, 1'b1, 5'd2, 32'd0, 1'b0, 32'd0, 2'd0)};
        tick;
        r32_clear_inputs; #1;
        check_bit(r32_c0_v && !r32_c1_v, 1'b1, "ROB32 post-rec count=1");
        tick;
        r32_clear_inputs; #1;
        check_bit(r32_c0_v, 1'b0, "ROB32 empty after final commit");

        // =====================================================================
        // TEST 4: Integrated rename_unit + prf + rob Mini-Loop (prog2_rename_8inst)
        //   Initial state: R0=10, R1=5, R2=20, R3=7, R10=100
        //   1: R5  = R1  + 3   (= 8)
        //   2: R7  = R5  + 1   (= 9)    RAW on R5
        //   3: R8  = R0  + R7  (= 19)   WAR on R0 w/ inst 8
        //   4: R7  = R3  * 2   (= 14)   WAW on R7 w/ inst 2
        //   5: R11 = R1  + 7   (= 12)
        //   6: R12 = R11 + R10 (= 112)  RAW on R11
        //   7: R6  = R12 + R7  (= 126)  reads inst 4's R7
        //   8: R0  = R2  + 66  (= 86)   writes R0 (WAR w/ inst 3!)
        //   9: HALT
        // =====================================================================
        $display("--- [TEST 4] Integrated Rename+PRF+ROB (prog2_rename_8inst) ---");

        // Preload architectural base regs into P0..P31 via CDB (no rd_valid allocation)
        int_clear_inputs;
        int_cdb = {
            make_cdb(1'b1, 6'd3,  1'b1, 5'd0, 32'd7,   1'b0, 32'd0, 2'd0),
            make_cdb(1'b1, 6'd2,  1'b1, 5'd0, 32'd20,  1'b0, 32'd0, 2'd0),
            make_cdb(1'b1, 6'd1,  1'b1, 5'd0, 32'd5,   1'b0, 32'd0, 2'd0),
            make_cdb(1'b1, 6'd0,  1'b1, 5'd0, 32'd10,  1'b0, 32'd0, 2'd0)
        };
        tick;
        int_clear_inputs;
        int_cdb = {240'd0, make_cdb(1'b1, 6'd10, 1'b1, 5'd0, 32'd100, 1'b0, 32'd0, 2'd0)};
        tick;

        // Dispatch Bundle 1: inst 1 (R5=R1+3), inst 2 (R7=R5+1)
        int_clear_inputs; int_disp = 1'b1;
        int_v0 = 1'b1; int_pc0 = 32'h00; int_rs1_0 = 5'd1; int_rd0 = 5'd5; int_rdv0 = 1'b1;
        int_v1 = 1'b1; int_pc1 = 32'h04; int_rs1_1 = 5'd5; int_rd1 = 5'd7; int_rdv1 = 1'b1;
        #1;
        i_ps1[1] = int_ps1_0; i_pd[1] = int_pd0; i_rob[1] = int_rob_a0_idx;
        i_ps1[2] = int_ps1_1; i_pd[2] = int_pd1; i_rob[2] = int_rob_a1_idx;
        check_eq6(i_ps1[2], i_pd[1], "INT prog2 RAW R5 rename");
        tick;

        // Dispatch Bundle 2: inst 3 (R8=R0+R7), inst 4 (R7=R3*2)
        int_clear_inputs; int_disp = 1'b1;
        int_v0 = 1'b1; int_pc0 = 32'h08; int_rs1_0 = 5'd0; int_rs2_0 = 5'd7; int_rd0 = 5'd8; int_rdv0 = 1'b1;
        int_v1 = 1'b1; int_pc1 = 32'h0C; int_rs1_1 = 5'd3; int_rd1 = 5'd7; int_rdv1 = 1'b1;
        #1;
        i_ps1[3] = int_ps1_0; i_ps2[3] = int_ps2_0; i_pd[3] = int_pd0; i_rob[3] = int_rob_a0_idx;
        i_ps1[4] = int_ps1_1; i_pd[4] = int_pd1; i_rob[4] = int_rob_a1_idx;
        check_eq6(i_ps1[3], 6'd0,    "INT prog2 inst3 reads old P0");
        check_eq6(i_ps2[3], i_pd[2], "INT prog2 inst3 reads inst2 R7");
        check_bit(i_pd[4] != i_pd[2], 1'b1, "INT prog2 WAW R7 gets distinct preg");
        tick;

        // Dispatch Bundle 3: inst 5 (R11=R1+7), inst 6 (R12=R11+R10)
        int_clear_inputs; int_disp = 1'b1;
        int_v0 = 1'b1; int_pc0 = 32'h10; int_rs1_0 = 5'd1; int_rd0 = 5'd11; int_rdv0 = 1'b1;
        int_v1 = 1'b1; int_pc1 = 32'h14; int_rs1_1 = 5'd11; int_rs2_1 = 5'd10; int_rd1 = 5'd12; int_rdv1 = 1'b1;
        #1;
        i_ps1[5] = int_ps1_0; i_pd[5] = int_pd0; i_rob[5] = int_rob_a0_idx;
        i_ps1[6] = int_ps1_1; i_ps2[6] = int_ps2_1; i_pd[6] = int_pd1; i_rob[6] = int_rob_a1_idx;
        check_eq6(i_ps1[6], i_pd[5], "INT prog2 RAW R11 rename");
        tick;

        // Dispatch Bundle 4: inst 7 (R6=R12+R7), inst 8 (R0=R2+66)
        int_clear_inputs; int_disp = 1'b1;
        int_v0 = 1'b1; int_pc0 = 32'h18; int_rs1_0 = 5'd12; int_rs2_0 = 5'd7; int_rd0 = 5'd6; int_rdv0 = 1'b1;
        int_v1 = 1'b1; int_pc1 = 32'h1C; int_rs1_1 = 5'd2; int_rd1 = 5'd0; int_rdv1 = 1'b1;
        #1;
        i_ps1[7] = int_ps1_0; i_ps2[7] = int_ps2_0; i_pd[7] = int_pd0; i_rob[7] = int_rob_a0_idx;
        i_ps1[8] = int_ps1_1; i_pd[8] = int_pd1; i_rob[8] = int_rob_a1_idx;
        check_eq6(i_ps2[7], i_pd[4], "INT prog2 inst7 reads inst4 R7");
        check_bit(i_pd[8] != 6'd0, 1'b1, "INT prog2 WAR R0 renamed off P0");
        tick;

        // Dispatch HALT
        int_clear_inputs; int_disp = 1'b1;
        int_v0 = 1'b1; int_pc0 = 32'h20; int_halt0 = 1'b1; int_rdy0 = 1'b1;
        tick;

        // Complete deliberately OUT OF ORDER (inst 8 & 4 & 5 & 1 first, then 6, 7, 2, 3!)
        int_clear_inputs;
        int_cdb = {
            make_cdb(1'b1, i_pd[1], 1'b1, i_rob[1], 32'd8,  1'b0, 32'd0, 2'd0),
            make_cdb(1'b1, i_pd[5], 1'b1, i_rob[5], 32'd12, 1'b0, 32'd0, 2'd0),
            make_cdb(1'b1, i_pd[4], 1'b1, i_rob[4], 32'd14, 1'b0, 32'd0, 2'd0),
            make_cdb(1'b1, i_pd[8], 1'b1, i_rob[8], 32'd86, 1'b0, 32'd0, 2'd0)
        };
        tick;

        // inst 8 (R0=86) and inst 4 (R7=14) already wrote PRF, yet R0 and R7 RRAT must STILL point to P0/P7!
        int_clear_inputs;
        int_dbg_areg = 5'd0; #1; check_eq32(int_dbg_pdata, 32'd10, "INT prog2 uncommitted R0 stays 10");
        int_dbg_areg = 5'd7; #1; check_eq32(int_dbg_pdata, 32'd0,  "INT prog2 uncommitted R7 stays 0");

        // Now complete inst 6, 7, 2, 3
        int_clear_inputs;
        int_cdb = {
            make_cdb(1'b1, i_pd[3], 1'b1, i_rob[3], 32'd19,  1'b0, 32'd0, 2'd0),
            make_cdb(1'b1, i_pd[2], 1'b1, i_rob[2], 32'd9,   1'b0, 32'd0, 2'd0),
            make_cdb(1'b1, i_pd[7], 1'b1, i_rob[7], 32'd126, 1'b0, 32'd0, 2'd0),
            make_cdb(1'b1, i_pd[6], 1'b1, i_rob[6], 32'd112, 1'b0, 32'd0, 2'd0)
        };
        tick;

        // Drain ROB in order until halted_o == 1
        int_clear_inputs;
        for (idx = 0; idx < 12; idx = idx + 1) begin
            if (!int_halted) tick;
        end
        check_bit(int_halted, 1'b1, "INT prog2 halted=1 after drain");

        // Verify committed architectural register values via RRAT -> PRF debug path!
        int_dbg_areg = 5'd0;  #1; check_eq32(int_dbg_pdata, 32'd86,  "INT prog2 final R0");
        int_dbg_areg = 5'd1;  #1; check_eq32(int_dbg_pdata, 32'd5,   "INT prog2 final R1");
        int_dbg_areg = 5'd2;  #1; check_eq32(int_dbg_pdata, 32'd20,  "INT prog2 final R2");
        int_dbg_areg = 5'd3;  #1; check_eq32(int_dbg_pdata, 32'd7,   "INT prog2 final R3");
        int_dbg_areg = 5'd5;  #1; check_eq32(int_dbg_pdata, 32'd8,   "INT prog2 final R5");
        int_dbg_areg = 5'd6;  #1; check_eq32(int_dbg_pdata, 32'd126, "INT prog2 final R6");
        int_dbg_areg = 5'd7;  #1; check_eq32(int_dbg_pdata, 32'd14,  "INT prog2 final R7");
        int_dbg_areg = 5'd8;  #1; check_eq32(int_dbg_pdata, 32'd19,  "INT prog2 final R8");
        int_dbg_areg = 5'd10; #1; check_eq32(int_dbg_pdata, 32'd100, "INT prog2 final R10");
        int_dbg_areg = 5'd11; #1; check_eq32(int_dbg_pdata, 32'd12,  "INT prog2 final R11");
        int_dbg_areg = 5'd12; #1; check_eq32(int_dbg_pdata, 32'd112, "INT prog2 final R12");

        $display("=============================================================");
        if (fail_cnt == 0) begin
            $display("tb_rename_rob RESULT: PASS (%0d checks passed, 0 failed)", pass_cnt);
        end else begin
            $display("tb_rename_rob RESULT: FAIL (%0d checks passed, %0d failed)", pass_cnt, fail_cnt);
        end
        $display("=============================================================");
        $finish;
    end

endmodule
