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
//         plus pending-read tracking (for WAR) so faster younger ops may
//         complete out of order while stalling on true RAW, WAW, or WAR.
//   - CRITICAL: R0 is writable! Always gate register comparisons with
//     *_valid signals, NEVER with (reg != 5'd0).
//
// STATUS: LOCKED STUB — DO NOT MODIFY PORT LIST WITHOUT TEAM APPROVAL.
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
    // STUB PLACEHOLDER (Member 4 replaces with full implementation)
    // -------------------------------------------------------------------------
    assign issue0_ok_o    = 1'b0;
    assign issue1_ok_o    = 1'b0;
    assign stall_fetch_o  = 1'b0;
    assign stall_data_o   = 1'b0;
    assign stall_struct_o = 1'b0;

    assign fwd_l0_rs1_o   = 3'd0;
    assign fwd_l0_rs2_o   = 3'd0;
    assign fwd_l1_rs1_o   = 3'd0;
    assign fwd_l1_rs2_o   = 3'd0;

endmodule
