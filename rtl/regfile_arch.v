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
//       is non-empty, loads initial values via $readmemh(REG_INIT_HEX, regs, 0, 31).
//
// STATUS: IMPLEMENTED — LOCKED PORT LIST PRESERVED.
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
    // Storage: 32 Unified Writable 32-bit Registers (R0 IS WRITABLE)
    // -------------------------------------------------------------------------
    reg [31:0] regs [0:`NUM_AREGS-1];

    // Packed combinational mirror for reliable always @* sensitivity in V2005
    wire [`NUM_AREGS*32-1:0] regs_flat_w;
    genvar gr;
    generate
        for (gr = 0; gr < `NUM_AREGS; gr = gr + 1) begin : gen_regs_flat
            assign regs_flat_w[gr*32 +: 32] = regs[gr];
        end
    endgenerate

    // -------------------------------------------------------------------------
    // Sequential Write & Synchronous Reset (mirrors prf.v reset pattern)
    // -------------------------------------------------------------------------
    integer i;
    always @(posedge clk) begin
        if (rst) begin
            // Blocking zero before $readmemh ensures end-of-timestep NBA
            // updates never overwrite hex-initialized register contents.
            for (i = 0; i < `NUM_AREGS; i = i + 1)
                regs[i] = 32'h0000_0000;
            if (REG_INIT_HEX != "")
                $readmemh(REG_INIT_HEX, regs, 0, 31);
        end else begin
            // Port 0 writes first, port 1 writes second -> port 1 wins on tie.
            if (we0_i)
                regs[waddr0_i] <= wdata0_i;
            if (we1_i)
                regs[waddr1_i] <= wdata1_i;
        end
    end

    // -------------------------------------------------------------------------
    // Combinational Read Ports with Same-Cycle WB-to-ID Bypass
    //   Priority: port 1 (younger) > port 0 (older) > stored register array.
    //   NEVER suppress bypass or writes when register index == 5'd0.
    // -------------------------------------------------------------------------
    assign rdata0_o = (we1_i && (waddr1_i == raddr0_i)) ? wdata1_i :
                      (we0_i && (waddr0_i == raddr0_i)) ? wdata0_i :
                      regs_flat_w[raddr0_i * 32 +: 32];

    assign rdata1_o = (we1_i && (waddr1_i == raddr1_i)) ? wdata1_i :
                      (we0_i && (waddr0_i == raddr1_i)) ? wdata0_i :
                      regs_flat_w[raddr1_i * 32 +: 32];

    assign rdata2_o = (we1_i && (waddr1_i == raddr2_i)) ? wdata1_i :
                      (we0_i && (waddr0_i == raddr2_i)) ? wdata0_i :
                      regs_flat_w[raddr2_i * 32 +: 32];

    assign rdata3_o = (we1_i && (waddr1_i == raddr3_i)) ? wdata1_i :
                      (we0_i && (waddr0_i == raddr3_i)) ? wdata0_i :
                      regs_flat_w[raddr3_i * 32 +: 32];

    // -------------------------------------------------------------------------
    // Debug / Verification Read Port
    // -------------------------------------------------------------------------
    assign dbg_rdata_o = regs_flat_w[dbg_raddr_i * 32 +: 32];

endmodule
