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

    wire signed [31:0] op_a_s  = op_a_i;
    wire signed [31:0] op_b_s  = op_b_i;
    wire signed [31:0] sra_res = op_a_s >>> op_b_i[4:0];

    reg [31:0] result_r;
    reg        branch_taken_r;

    always @* begin
        result_r       = 32'h0000_0000;
        branch_taken_r = 1'b0;

        if (!is_branch_i) begin
            case (alu_op_i)
                `INT_OP_ADD:  result_r = op_a_i + op_b_i;
                `INT_OP_SUB:  result_r = op_a_i - op_b_i;
                `INT_OP_AND:  result_r = op_a_i & op_b_i;
                `INT_OP_OR:   result_r = op_a_i | op_b_i;
                `INT_OP_XOR:  result_r = op_a_i ^ op_b_i;
                `INT_OP_SLL:  result_r = op_a_i << op_b_i[4:0];
                `INT_OP_SRL:  result_r = op_a_i >> op_b_i[4:0];
                `INT_OP_SRA:  result_r = sra_res;
                `INT_OP_SLLV: result_r = op_a_i << op_b_i[4:0];
                `INT_OP_SRLV: result_r = op_a_i >> op_b_i[4:0];
                `INT_OP_MUL:  result_r = op_a_i * op_b_i;
                default:      result_r = 32'h0000_0000;
            endcase
        end else begin
            case (alu_op_i)
                `BR_OP_BEQ:  branch_taken_r = (op_a_i == op_b_i);
                `BR_OP_BNE:  branch_taken_r = (op_a_i != op_b_i);
                `BR_OP_BLT:  branch_taken_r = (op_a_s <  op_b_s);
                `BR_OP_BLE:  branch_taken_r = (op_a_s <= op_b_s);
                `BR_OP_BGEZ: branch_taken_r = (op_a_s >= 32'sd0);
                `BR_OP_JMP:  branch_taken_r = 1'b1;
                default:     branch_taken_r = 1'b0;
            endcase
        end
    end

    assign result_o       = result_r;
    assign branch_taken_o = branch_taken_r;

endmodule
