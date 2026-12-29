// =============================================================================
// File: rtl/decoder.v
// Owner: Member 1 (Branch: feat/m1-frontend)
// Description:
//   Purely combinational 32-bit instruction decoder. Instantiated twice in
//   cpu_top (once per fetch lane) to produce packed `UOP_W-bit micro-ops.
//   CRITICAL RULES:
//     - R0 IS WRITABLE: rd_valid MUST be set based solely on opcode (never
//       masked by rd != 0).
//     - rs1 is ALWAYS bits [20:16].
//     - For STORE, BEQ, BNE, BLT, BLE: rs2 is in bits [25:21], rd_valid = 0.
//     - For ADDI, MULI, LOAD: imm is sign-extended imm16 (`SEXT16).
//     - For ANDI, ORI: imm is zero-extended imm16 (`ZEXT16).
//     - For SLL, SRL, SRA: imm is {27'b0, shamt}, use_imm = 1.
//     - For BEQ..BGEZ: imm is precomputed branch target = pc + 4 + (sext(imm16) << 2).
//     - For JMP: imm is {4'b0, target26, 2'b00}.
//
// STATUS: LOCKED STUB — DO NOT MODIFY PORT LIST WITHOUT TEAM APPROVAL.
// =============================================================================

`include "cpu_defs.vh"

module decoder (
    input  wire                valid_i,
    input  wire [31:0]         pc_i,
    input  wire [31:0]         inst_i,
    input  wire                pred_taken_i,
    input  wire [31:0]         pred_target_i,

    output wire [`UOP_W-1:0]   uop_o,
    output wire                illegal_inst_o
);

    // -------------------------------------------------------------------------
    // STUB PLACEHOLDER (Member 1 replaces with full implementation)
    // -------------------------------------------------------------------------
    assign uop_o          = {`UOP_W{1'b0}};
    assign illegal_inst_o = 1'b0;

endmodule
