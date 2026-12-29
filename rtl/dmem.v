// =============================================================================
// File: rtl/dmem.v
// Owner: Member 2 (Branch: feat/m2-exec-mem)
// Description:
//   Behavioral Data Memory (word-aligned byte addressing, 4-byte words,
//   default DEPTH = 1024 words = 4 KB).
//   - Combinational read on raddr_i (word index = raddr_i[31:2]).
//   - Synchronous active-high write on posedge clk when we_i && !rst.
//   - Separate combinational debug read port (dbg_addr_i -> dbg_rdata_o) for
//     testbench verification against golden ISS without hierarchical hacks.
//   - Supports optional INIT_HEX parameter loaded via $readmemh on reset.
//
// STATUS: LOCKED STUB — DO NOT MODIFY PORT LIST WITHOUT TEAM APPROVAL.
// =============================================================================

`include "cpu_defs.vh"

module dmem #(
    parameter DEPTH    = 1024,
    parameter INIT_HEX = ""
) (
    input  wire        clk,
    input  wire        rst,

    // Core data access ports
    input  wire        re_i,
    input  wire [31:0] raddr_i,
    output wire [31:0] rdata_o,

    input  wire        we_i,
    input  wire [31:0] waddr_i,
    input  wire [31:0] wdata_i,

    // Debug / verification read port (word-aligned byte address)
    input  wire [31:0] dbg_addr_i,
    output wire [31:0] dbg_rdata_o
);

    // -------------------------------------------------------------------------
    // STUB PLACEHOLDER (Member 2 replaces with full implementation)
    // -------------------------------------------------------------------------
    reg [31:0] mem [0:DEPTH-1];

    assign rdata_o     = 32'h0000_0000;
    assign dbg_rdata_o = 32'h0000_0000;

endmodule
