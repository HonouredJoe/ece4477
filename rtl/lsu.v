// =============================================================================
// File: rtl/lsu.v
// Owner: Member 2 (Branch: feat/m2-exec-mem)
// Description:
//   Load/Store Execution Unit (Address Generation + DMEM interface helper).
//   - Computes effective byte address: eff_addr_o = base_val_i + offset_i.
//   - Drives DMEM read/write control signals when issued by inorder_core or lsq.
//   - Passes opaque tag_i through to tag_o with 1-cycle (combinational DMEM
//     read) completion semantics so both Policies A/B and Policy C can share it.
//
// STATUS: LOCKED STUB — DO NOT MODIFY PORT LIST WITHOUT TEAM APPROVAL.
// =============================================================================

`include "cpu_defs.vh"

module lsu (
    input  wire                 clk,
    input  wire                 rst,

    // Request from core / LSQ
    input  wire                 valid_i,
    input  wire                 is_store_i,    // 0 = LOAD, 1 = STORE
    input  wire [31:0]          base_val_i,    // rs1 value
    input  wire [31:0]          offset_i,      // sext(imm16)
    input  wire [31:0]          store_data_i,  // rs2 value for STORE
    input  wire [`TAG_W-1:0]    tag_i,

    // Computed effective address (combinational)
    output wire [31:0]          eff_addr_o,

    // Data Memory (dmem) interface
    output wire                 dmem_re_o,
    output wire [31:0]          dmem_raddr_o,
    input  wire [31:0]          dmem_rdata_i,
    output wire                 dmem_we_o,
    output wire [31:0]          dmem_waddr_o,
    output wire [31:0]          dmem_wdata_o,

    // Response back to core / LSQ
    output wire                 resp_valid_o,
    output wire [31:0]          load_data_o,
    output wire [`TAG_W-1:0]    tag_o
);

    // -------------------------------------------------------------------------
    // STUB PLACEHOLDER (Member 2 replaces with full implementation)
    // -------------------------------------------------------------------------
    assign eff_addr_o   = 32'h0000_0000;
    assign dmem_re_o    = 1'b0;
    assign dmem_raddr_o = 32'h0000_0000;
    assign dmem_we_o    = 1'b0;
    assign dmem_waddr_o = 32'h0000_0000;
    assign dmem_wdata_o = 32'h0000_0000;
    assign resp_valid_o = 1'b0;
    assign load_data_o  = 32'h0000_0000;
    assign tag_o        = {`TAG_W{1'b0}};

endmodule
