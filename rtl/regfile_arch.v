// =============================================================================
// File: rtl/regfile_arch.v
// Owner: Member 4 (Branch: feat/m4-inorder-core)
// Description:
//   32 x 32-bit Unified Writable Architectural Register File (Policies A & B).
//   CRITICAL RULES:
//     - R0 IS WRITABLE (NOT hardwired to 0!). Mandatory tests write R0 and
//       verify WAR hazards on R0.
//     - 4 combinational read ports (2 lanes x 2 sources) + 1 debug read port.
//     - 2 synchronous write ports (posedge clk). If both ports write the same
//       register in the same cycle, port 1 (younger instruction) wins.
//     - Internal WB-to-ID bypass: reading a register written in the same cycle
//       returns the newly written value.
//     - Synchronous active-high rst clears R0..R31 to 0, then if REG_INIT_HEX
//       is non-empty, loads initial values via $readmemh(REG_INIT_HEX, regs).
//
// STATUS: LOCKED STUB — DO NOT MODIFY PORT LIST WITHOUT TEAM APPROVAL.
// =============================================================================

`include "cpu_defs.vh"

module regfile_arch #(
    parameter REG_INIT_HEX = ""
) (
    input  wire        clk,
    input  wire        rst,

    // Read ports (Lane 0: rs1, rs2; Lane 1: rs1, rs2)
    input  wire [4:0]  raddr0_i,
    output wire [31:0] rdata0_o,
    input  wire [4:0]  raddr1_i,
    output wire [31:0] rdata1_o,
    input  wire [4:0]  raddr2_i,
    output wire [31:0] rdata2_o,
    input  wire [4:0]  raddr3_i,
    output wire [31:0] rdata3_o,

    // Write ports (Lane 0 older, Lane 1 younger — port 1 wins on collision)
    input  wire        we0_i,
    input  wire [4:0]  waddr0_i,
    input  wire [31:0] wdata0_i,

    input  wire        we1_i,
    input  wire [4:0]  waddr1_i,
    input  wire [31:0] wdata1_i,

    // Debug / verification read port
    input  wire [4:0]  dbg_raddr_i,
    output wire [31:0] dbg_rdata_o
);

    // -------------------------------------------------------------------------
    // STUB PLACEHOLDER (Member 4 replaces with full implementation)
    // -------------------------------------------------------------------------
    reg [31:0] regs [0:`NUM_AREGS-1];

    assign rdata0_o    = 32'h0000_0000;
    assign rdata1_o    = 32'h0000_0000;
    assign rdata2_o    = 32'h0000_0000;
    assign rdata3_o    = 32'h0000_0000;
    assign dbg_rdata_o = 32'h0000_0000;

endmodule
