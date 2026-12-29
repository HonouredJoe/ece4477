// =============================================================================
// File: rtl/fp_alu.v
// Owner: Member 2 (Branch: feat/m2-exec-mem)
// Description:
//   Parameterized-latency Simplified IEEE-754 Binary32 Floating-Point ALU.
//   - Operations: `FP_OP_ADD (FADD), `FP_OP_SUB (FSUB), `FP_OP_MUL (FMUL).
//   - Numeric Model (MUST match scripts/golden_iss.py bit-for-bit):
//       * Normal binary32 numbers + signed zero (exp == 8'h00 treated as zero).
//       * Round-toward-zero (truncation).
//       * Underflow -> signed zero (`FP_ZERO(sign)).
//       * Overflow  -> max finite (`FP_MAX_FINITE(sign) = {sign,8'hFE,23'h7FFFFF}).
//   - Timing Contract:
//       * FP_LATENCY == 1: 0 internal register stages (combinational pass-through
//         so execute completes in 1 cycle, matching 1-cycle course sheet tables).
//       * FP_LATENCY > 1 (default 3): pipelined with (FP_LATENCY - 1) internal
//         register stages, accepting 1 new op/cycle (fully pipelined).
//       * Opaque tag_i [`TAG_W-1:0] travels alongside the op to tag_o.
//       * Synchronous active-high rst or flush_i clears all internal valid bits.
//
// STATUS: LOCKED STUB — DO NOT MODIFY PORT LIST WITHOUT TEAM APPROVAL.
// =============================================================================

`include "cpu_defs.vh"

module fp_alu #(
    parameter FP_LATENCY = 3
) (
    input  wire                 clk,
    input  wire                 rst,
    input  wire                 flush_i,
    input  wire                 stall_i,

    input  wire                 valid_i,
    input  wire [`ALU_OP_W-1:0] fp_op_i,
    input  wire [31:0]          op_a_i,
    input  wire [31:0]          op_b_i,
    input  wire [`TAG_W-1:0]    tag_i,

    output wire                 valid_o,
    output wire [31:0]          result_o,
    output wire [`TAG_W-1:0]    tag_o
);

    // -------------------------------------------------------------------------
    // STUB PLACEHOLDER (Member 2 replaces with full implementation)
    // -------------------------------------------------------------------------
    assign valid_o  = 1'b0;
    assign result_o = 32'h0000_0000;
    assign tag_o    = {`TAG_W{1'b0}};

endmodule
