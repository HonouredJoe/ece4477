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

    reg [31:0] mem [0:DEPTH-1];

    wire [29:0] ridx   = raddr_i[31:2];
    wire [29:0] widx   = waddr_i[31:2];
    wire [29:0] dbgidx = dbg_addr_i[31:2];

    integer i_init;
    integer i_rst;

    initial begin
        for (i_init = 0; i_init < DEPTH; i_init = i_init + 1) begin
            mem[i_init] = 32'h0000_0000;
        end
        if (INIT_HEX != "") begin
            $readmemh(INIT_HEX, mem);
        end
    end

    always @(posedge clk) begin
        if (rst) begin
            // Use blocking assignment before $readmemh so zeroing finishes
            // before the hex image is loaded into mem.
            for (i_rst = 0; i_rst < DEPTH; i_rst = i_rst + 1) begin
                mem[i_rst] = 32'h0000_0000;
            end
            if (INIT_HEX != "") begin
                $readmemh(INIT_HEX, mem);
            end
        end else if (we_i && ({2'b00, widx} < DEPTH)) begin
            mem[widx] <= wdata_i;
        end
    end

    assign rdata_o     = (re_i && ({2'b00, ridx} < DEPTH)) ? mem[ridx]   : 32'h0000_0000;
    assign dbg_rdata_o = ({2'b00, dbgidx} < DEPTH)         ? mem[dbgidx] : 32'h0000_0000;

endmodule
