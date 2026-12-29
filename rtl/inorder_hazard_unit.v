// =============================================================================
// File: rtl/inorder_hazard_unit.v
// Owner: Member 4 (Branch: feat/m4-inorder-core)
// Description:
//   Hazard Detection, Forwarding Control, and Scoreboard for Policies A & B.
//   - POLICY == `POLICY_A (0): In-order issue / in-order commit.
//       * Checks RAW hazards (including load-use and multi-cycle FP RAW),
//         structural hazards (ALU/FP/LSU port contention), and intra-bundle
//         lane-0 -> lane-1 RAW/WAW/control dependencies.
//       * Enforces strict in-order writeback/commit when FP_LATENCY > 1.
//   - POLICY == `POLICY_B (1): In-order issue / out-of-order completion.
//       * Maintains a 32-register pending-write scoreboard (for RAW & WAW)
//         so faster younger ops may complete out of order while stalling on
//         true RAW or WAW hazards (and in-order issue prevents WAR clobbers).
//   - CRITICAL: R0 is writable! Always gate register comparisons with
//     *_valid signals, NEVER with (reg != 5'd0).
//
// STATUS: IMPLEMENTED — LOCKED PORT LIST PRESERVED.
// =============================================================================

`include "cpu_defs.vh"

module inorder_hazard_unit #(
    parameter FETCH_WIDTH = 2,
    parameter POLICY      = `POLICY_A,
    parameter NUM_INT_ALU = 2,
    parameter FP_LATENCY  = 3
) (
    input  wire                clk,
    input  wire                rst,
    input  wire                flush_i,

    // Decoded candidate micro-ops at ID/Issue stage
    input  wire [`UOP_W-1:0]   id_uop0_i,
    input  wire [`UOP_W-1:0]   id_uop1_i,

    // In-flight EX/MEM/WB register write info (for forwarding & hazard checks)
    input  wire                ex0_valid_i,
    input  wire                ex0_rd_valid_i,
    input  wire [4:0]          ex0_rd_i,
    input  wire                ex0_is_load_i,

    input  wire                ex1_valid_i,
    input  wire                ex1_rd_valid_i,
    input  wire [4:0]          ex1_rd_i,
    input  wire                ex1_is_load_i,

    input  wire                mem_valid_i,
    input  wire                mem_rd_valid_i,
    input  wire [4:0]          mem_rd_i,

    // Scoreboard clear signals when OoO / FP / WB writes complete
    input  wire                wb0_valid_i,
    input  wire [4:0]          wb0_rd_i,
    input  wire                wb1_valid_i,
    input  wire [4:0]          wb1_rd_i,
    input  wire                fp_wb_valid_i,
    input  wire [4:0]          fp_wb_rd_i,

    // Issue grant & stall outputs
    output wire                issue0_ok_o,       // Lane 0 can issue this cycle
    output wire                issue1_ok_o,       // Lane 1 can issue this cycle (requires issue0_ok_o)
    output wire                stall_fetch_o,     // Stall IF/ID (cannot accept new bundle)
    output wire                stall_data_o,      // Perf counter: stalled on data hazard
    output wire                stall_struct_o,    // Perf counter: stalled on structural hazard

    // Forwarding mux selects (3-bit per source: 0=RF, 1=EX0, 2=EX1, 3=MEM, 4=WB0, 5=WB1)
    output wire [2:0]          fwd_l0_rs1_o,
    output wire [2:0]          fwd_l0_rs2_o,
    output wire [2:0]          fwd_l1_rs1_o,
    output wire [2:0]          fwd_l1_rs2_o
);

    // -------------------------------------------------------------------------
    // Unpack Candidate Micro-Ops (strictly via cpu_defs.vh macros)
    // -------------------------------------------------------------------------
    wire             u0_valid  = id_uop0_i[`UOP_VALID_BIT];
    wire [`FU_W-1:0] u0_fu     = id_uop0_i[`UOP_FU_RNG];
    wire [4:0]       u0_rd     = id_uop0_i[`UOP_RD_RNG];
    wire [4:0]       u0_rs1    = id_uop0_i[`UOP_RS1_RNG];
    wire [4:0]       u0_rs2    = id_uop0_i[`UOP_RS2_RNG];
    wire             u0_rd_v   = id_uop0_i[`UOP_RD_VALID_BIT];
    wire             u0_rs1_v  = id_uop0_i[`UOP_RS1_VALID_BIT];
    wire             u0_rs2_v  = id_uop0_i[`UOP_RS2_VALID_BIT];
    wire             u0_is_ld  = id_uop0_i[`UOP_IS_LOAD_BIT];
    wire             u0_is_st  = id_uop0_i[`UOP_IS_STORE_BIT];
    wire             u0_is_br  = id_uop0_i[`UOP_IS_BRANCH_BIT];
    wire             u0_is_jmp = id_uop0_i[`UOP_IS_JUMP_BIT];
    wire             u0_is_fp  = id_uop0_i[`UOP_IS_FP_BIT];
    wire             u0_is_hlt = id_uop0_i[`UOP_IS_HALT_BIT];
    wire             u0_is_lsu = u0_is_ld || u0_is_st;
    wire             u0_is_int = (u0_fu == `FU_INT) || (u0_fu == `FU_BR);

    wire             u1_valid  = id_uop1_i[`UOP_VALID_BIT];
    wire [`FU_W-1:0] u1_fu     = id_uop1_i[`UOP_FU_RNG];
    wire [4:0]       u1_rd     = id_uop1_i[`UOP_RD_RNG];
    wire [4:0]       u1_rs1    = id_uop1_i[`UOP_RS1_RNG];
    wire [4:0]       u1_rs2    = id_uop1_i[`UOP_RS2_RNG];
    wire             u1_rd_v   = id_uop1_i[`UOP_RD_VALID_BIT];
    wire             u1_rs1_v  = id_uop1_i[`UOP_RS1_VALID_BIT];
    wire             u1_rs2_v  = id_uop1_i[`UOP_RS2_VALID_BIT];
    wire             u1_is_ld  = id_uop1_i[`UOP_IS_LOAD_BIT];
    wire             u1_is_st  = id_uop1_i[`UOP_IS_STORE_BIT];
    wire             u1_is_fp  = id_uop1_i[`UOP_IS_FP_BIT];
    wire             u1_is_hlt = id_uop1_i[`UOP_IS_HALT_BIT];
    wire             u1_is_lsu = u1_is_ld || u1_is_st;
    wire             u1_is_int = (u1_fu == `FU_INT) || (u1_fu == `FU_BR);

    // -------------------------------------------------------------------------
    // Multi-Cycle FP Scoreboard (active when FP_LATENCY > 1)
    //   Tracks pending FP destination registers (R0..R31) and in-flight count.
    //   NOT cleared by flush_i because any FP op already issued into fp_alu
    //   is strictly older than a mispredicting branch resolving in EX.
    // -------------------------------------------------------------------------
    reg [31:0] sb_fp_pending_q;
    reg [3:0]  fp_inflight_cnt_q;

    wire fp_multicycle = (FP_LATENCY > 1);

    // -------------------------------------------------------------------------
    // Lane 0 Hazard Checks (R0 is writable: never test reg != 0)
    // -------------------------------------------------------------------------
    wire ex0_ld_valid = ex0_valid_i && ex0_is_load_i && ex0_rd_valid_i;
    wire ex1_ld_valid = ex1_valid_i && ex1_is_load_i && ex1_rd_valid_i;

    wire l0_load_use_raw =
        (u0_rs1_v && ((ex0_ld_valid && (ex0_rd_i == u0_rs1)) ||
                      (ex1_ld_valid && (ex1_rd_i == u0_rs1)))) ||
        (u0_rs2_v && ((ex0_ld_valid && (ex0_rd_i == u0_rs2)) ||
                      (ex1_ld_valid && (ex1_rd_i == u0_rs2))));

    wire l0_fp_raw = fp_multicycle &&
        ((u0_rs1_v && sb_fp_pending_q[u0_rs1]) ||
         (u0_rs2_v && sb_fp_pending_q[u0_rs2]));

    wire l0_fp_waw = fp_multicycle && (u0_rd_v && sb_fp_pending_q[u0_rd]);

    wire l0_data_haz = u0_valid && (l0_load_use_raw || l0_fp_raw || l0_fp_waw);

    // Policy A strict in-order commit: hold younger instructions while any
    // multi-cycle FP op is still executing so nothing overtakes it at WB.
    wire l0_struct_haz = u0_valid && (POLICY == `POLICY_A) &&
                         fp_multicycle && (fp_inflight_cnt_q != 4'd0);

    assign issue0_ok_o = !flush_i && u0_valid && !l0_data_haz && !l0_struct_haz;

    // -------------------------------------------------------------------------
    // Lane 1 Dual-Issue Hazard Checks (only when FETCH_WIDTH == 2)
    // -------------------------------------------------------------------------
    wire l1_ctrl_block = u0_is_br || u0_is_jmp || u0_is_hlt || u1_is_hlt;

    wire l1_intra_raw = u0_rd_v &&
        ((u1_rs1_v && (u1_rs1 == u0_rd)) ||
         (u1_rs2_v && (u1_rs2 == u0_rd)));

    wire l1_intra_waw = u0_rd_v && u1_rd_v && (u1_rd == u0_rd);

    wire l1_load_use_raw =
        (u1_rs1_v && ((ex0_ld_valid && (ex0_rd_i == u1_rs1)) ||
                      (ex1_ld_valid && (ex1_rd_i == u1_rs1)))) ||
        (u1_rs2_v && ((ex0_ld_valid && (ex0_rd_i == u1_rs2)) ||
                      (ex1_ld_valid && (ex1_rd_i == u1_rs2))));

    wire l1_fp_raw = fp_multicycle &&
        ((u1_rs1_v && sb_fp_pending_q[u1_rs1]) ||
         (u1_rs2_v && sb_fp_pending_q[u1_rs2]));

    wire l1_fp_waw = fp_multicycle && (u1_rd_v && sb_fp_pending_q[u1_rd]);

    wire [1:0] int_alu_need = {1'b0, u0_is_int} + {1'b0, u1_is_int};
    localparam integer MAX_INT_ALUS = NUM_INT_ALU;
    wire l1_int_struct = ({30'd0, int_alu_need} > MAX_INT_ALUS);
    wire l1_fp_struct  = u0_is_fp  && u1_is_fp;
    wire l1_lsu_struct = u0_is_lsu && u1_is_lsu;

    wire l1_data_haz   = u1_valid && (l1_intra_raw || l1_intra_waw ||
                                      l1_load_use_raw || l1_fp_raw || l1_fp_waw);
    wire l1_struct_haz = u1_valid && (l1_ctrl_block || l1_int_struct ||
                                      l1_fp_struct || l1_lsu_struct);

    assign issue1_ok_o = (FETCH_WIDTH == 2) && issue0_ok_o && u1_valid &&
                         !l1_data_haz && !l1_struct_haz;

    // -------------------------------------------------------------------------
    // Stall Outputs (mutually exclusive stall_data_o / stall_struct_o)
    // -------------------------------------------------------------------------
    wire l0_blocked = u0_valid && !issue0_ok_o;
    wire l1_blocked = (FETCH_WIDTH == 2) && issue0_ok_o && u1_valid && !issue1_ok_o;

    assign stall_fetch_o  = !flush_i && (l0_blocked || l1_blocked);

    assign stall_data_o   = !flush_i && (
                                (u0_valid && l0_data_haz) ||
                                (l1_blocked && l1_data_haz && !l1_struct_haz)
                            );

    assign stall_struct_o = !flush_i && (
                                (u0_valid && !l0_data_haz && l0_struct_haz) ||
                                (l1_blocked && l1_struct_haz)
                            );

    // -------------------------------------------------------------------------
    // Sequential FP Scoreboard Update (clear-before-set on same cycle)
    // -------------------------------------------------------------------------
    wire iss0_fp = issue0_ok_o && u0_is_fp;
    wire iss1_fp = issue1_ok_o && u1_is_fp;
    wire iss_fp  = fp_multicycle && (iss0_fp || iss1_fp);
    wire       iss_fp_rd_v = iss0_fp ? u0_rd_v : u1_rd_v;
    wire [4:0] iss_fp_rd   = iss0_fp ? u0_rd   : u1_rd;

    always @(posedge clk) begin
        if (rst) begin
            sb_fp_pending_q   <= 32'h0000_0000;
            fp_inflight_cnt_q <= 4'd0;
        end else if (fp_multicycle) begin
            if (fp_wb_valid_i)
                sb_fp_pending_q[fp_wb_rd_i] <= 1'b0;
            if (iss_fp && iss_fp_rd_v)
                sb_fp_pending_q[iss_fp_rd]  <= 1'b1;

            case ({iss_fp, fp_wb_valid_i})
                2'b10:   fp_inflight_cnt_q <= fp_inflight_cnt_q + 4'd1;
                2'b01:   fp_inflight_cnt_q <= (fp_inflight_cnt_q != 4'd0)
                                              ? (fp_inflight_cnt_q - 4'd1) : 4'd0;
                default: fp_inflight_cnt_q <= fp_inflight_cnt_q;
            endcase
        end
    end

    // -------------------------------------------------------------------------
    // Forwarding Mux Selects (3-bit: 0=RF, 1=EX0, 2=EX1, 3=MEM, 4=WB0, 5=WB1)
    //   Priority newest -> oldest, NEVER gated by reg != 0.
    // -------------------------------------------------------------------------
    function [2:0] pick_fwd;
        input       rs_v;
        input [4:0] rs;
        input       e0_v, e0_rd_v, e0_is_ld;
        input [4:0] e0_rd;
        input       e1_v, e1_rd_v, e1_is_ld;
        input [4:0] e1_rd;
        input       m_v, m_rd_v;
        input [4:0] m_rd;
        input       w0_v;
        input [4:0] w0_rd;
        input       w1_v;
        input [4:0] w1_rd;
        begin
            if (!rs_v)
                pick_fwd = 3'd0;
            else if (e1_v && e1_rd_v && !e1_is_ld && (e1_rd == rs))
                pick_fwd = 3'd2;
            else if (e0_v && e0_rd_v && !e0_is_ld && (e0_rd == rs))
                pick_fwd = 3'd1;
            else if (m_v && m_rd_v && (m_rd == rs))
                pick_fwd = 3'd3;
            else if (w1_v && (w1_rd == rs))
                pick_fwd = 3'd5;
            else if (w0_v && (w0_rd == rs))
                pick_fwd = 3'd4;
            else
                pick_fwd = 3'd0;
        end
    endfunction

    assign fwd_l0_rs1_o = pick_fwd(
        u0_rs1_v, u0_rs1,
        ex0_valid_i, ex0_rd_valid_i, ex0_is_load_i, ex0_rd_i,
        ex1_valid_i, ex1_rd_valid_i, ex1_is_load_i, ex1_rd_i,
        mem_valid_i, mem_rd_valid_i, mem_rd_i,
        wb0_valid_i, wb0_rd_i, wb1_valid_i, wb1_rd_i
    );

    assign fwd_l0_rs2_o = pick_fwd(
        u0_rs2_v, u0_rs2,
        ex0_valid_i, ex0_rd_valid_i, ex0_is_load_i, ex0_rd_i,
        ex1_valid_i, ex1_rd_valid_i, ex1_is_load_i, ex1_rd_i,
        mem_valid_i, mem_rd_valid_i, mem_rd_i,
        wb0_valid_i, wb0_rd_i, wb1_valid_i, wb1_rd_i
    );

    assign fwd_l1_rs1_o = pick_fwd(
        u1_rs1_v, u1_rs1,
        ex0_valid_i, ex0_rd_valid_i, ex0_is_load_i, ex0_rd_i,
        ex1_valid_i, ex1_rd_valid_i, ex1_is_load_i, ex1_rd_i,
        mem_valid_i, mem_rd_valid_i, mem_rd_i,
        wb0_valid_i, wb0_rd_i, wb1_valid_i, wb1_rd_i
    );

    assign fwd_l1_rs2_o = pick_fwd(
        u1_rs2_v, u1_rs2,
        ex0_valid_i, ex0_rd_valid_i, ex0_is_load_i, ex0_rd_i,
        ex1_valid_i, ex1_rd_valid_i, ex1_is_load_i, ex1_rd_i,
        mem_valid_i, mem_rd_valid_i, mem_rd_i,
        wb0_valid_i, wb0_rd_i, wb1_valid_i, wb1_rd_i
    );

endmodule
