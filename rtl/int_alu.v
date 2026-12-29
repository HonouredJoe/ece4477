// =============================================================================
// File: rtl/int_alu.v
// Owner: Member 2 (Branch: feat/m2-exec-mem)
// Description:
//   Purely combinational 32-bit Integer ALU & Branch Evaluator.
//   - When is_branch_i == 0: executes `INT_OP_* (ADD, SUB, AND, OR, XOR, SLL,
//     SRL, SRA, SLLV, SRLV, MUL low-32) on op_a_i and op_b_i.
//   - When is_branch_i == 1: evaluates `BR_OP_* (BEQ, BNE, BLT signed, BLE
//     signed, BGEZ signed, JMP) and drives branch_taken_o.
//
// STATUS: LOCKED STUB — DO NOT MODIFY PORT LIST WITHOUT TEAM APPROVAL.
// =============================================================================

`include "cpu_defs.vh"

module int_alu (
    input  wire                 is_branch_i,
    input  wire [`ALU_OP_W-1:0] alu_op_i,
    input  wire [31:0]          op_a_i,
    input  wire [31:0]          op_b_i,

    output wire [31:0]          result_o,
    output wire                 branch_taken_o
);

    // -------------------------------------------------------------------------
    // STUB PLACEHOLDER (Member 2 replaces with full implementation)
    // -------------------------------------------------------------------------
    assign result_o       = 32'h0000_0000;
    assign branch_taken_o = 1'b0;

endmodule
