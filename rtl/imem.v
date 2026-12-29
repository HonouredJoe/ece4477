// =============================================================================
// File: rtl/imem.v
// Owner: Member 2 (Branch: feat/m2-exec-mem)
// Description:
//   Behavioral dual-read Instruction Memory (word-aligned byte addressing,
//   4-byte words, default DEPTH = 1024 words = 4 KB).
//   - Combinational reads at addr0_i and addr1_i (word index = addr[31:2]).
//   - Out-of-bounds addresses return `NOP_INST (32'h0000_0000).
//   - Supports optional INIT_HEX parameter loaded via $readmemh.
//
// STATUS: LOCKED STUB — DO NOT MODIFY PORT LIST WITHOUT TEAM APPROVAL.
// =============================================================================

`include "cpu_defs.vh"

module imem #(
    parameter DEPTH    = 1024,
    parameter INIT_HEX = ""
) (
    input  wire [31:0] addr0_i,
    input  wire [31:0] addr1_i,
    output wire [31:0] rdata0_o,
    output wire [31:0] rdata1_o
);

    // -------------------------------------------------------------------------
    // STUB PLACEHOLDER (Member 2 replaces with full implementation)
    // -------------------------------------------------------------------------
    reg [31:0] mem [0:DEPTH-1];

    assign rdata0_o = `NOP_INST;
    assign rdata1_o = `NOP_INST;

endmodule
