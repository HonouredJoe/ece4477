// =============================================================================
// File: rtl/prf.v
// Owner: Member 5 (Branch: feat/m5-ooo-rename-rob)
// Description:
//   Policy C Physical Register File (NUM_PREGS x 32-bit, default 64x32) +
//   Ready Bit Vector (ready_vec_o[NUM_PREGS-1:0]).
//   - On synchronous active-high rst:
//       * Clears P0..P63 to 0, then if REG_INIT_HEX != "" loads initial
//         architectural state into P0..P31 via $readmemh(REG_INIT_HEX, regs, 0, 31).
//       * Sets ready[0..31] = 1'b1 and ready[32..NUM_PREGS-1] = 1'b0.
//   - Flattened multi-read ports: NUM_READ_PORTS = 2 * (NUM_INT_ALU + 2)
//     (2 operands for each Int ALU, FP ALU, and LSU) with CDB write-through
//     bypass for same-cycle read/write.
//   - Flattened multi-write CDB ports: NUM_CDB = NUM_INT_ALU + 2.
//   - Allocation clear ports: clears ready[pd0] / ready[pd1] when newly
//     allocated physical registers are dispatched.
//
// STATUS: LOCKED STUB — DO NOT MODIFY PORT LIST WITHOUT TEAM APPROVAL.
// =============================================================================

`include "cpu_defs.vh"

module prf #(
    parameter NUM_PREGS      = `MAX_PREGS,
    parameter NUM_INT_ALU    = 2,
    parameter NUM_READ_PORTS = 2 * (NUM_INT_ALU + 2),
    parameter NUM_CDB        = NUM_INT_ALU + 2,
    parameter REG_INIT_HEX   = ""
) (
    input  wire                                  clk,
    input  wire                                  rst,

    // Clear ready bits for newly allocated physical destination registers
    input  wire                                  alloc0_valid_i,
    input  wire [`PREG_W-1:0]                    alloc0_pd_i,
    input  wire                                  alloc1_valid_i,
    input  wire [`PREG_W-1:0]                    alloc1_pd_i,

    // Flattened CDB writeback channels (NUM_CDB x `CDB_W bits)
    input  wire [NUM_CDB*`CDB_W-1:0]             cdb_flat_i,

    // Flattened combinational read ports
    input  wire [NUM_READ_PORTS*`PREG_W-1:0]     raddr_flat_i,
    output wire [NUM_READ_PORTS*32-1:0]          rdata_flat_o,

    // Global ready bit vector (combinational, includes CDB wakeup bypass)
    output wire [NUM_PREGS-1:0]                  ready_vec_o,

    // Debug / verification read port (indexed by RRAT physical register)
    input  wire [`PREG_W-1:0]                    dbg_paddr_i,
    output wire [31:0]                           dbg_pdata_o
);

    // -------------------------------------------------------------------------
    // STUB PLACEHOLDER (Member 5 replaces with full implementation)
    // -------------------------------------------------------------------------
    reg [31:0] regs [0:NUM_PREGS-1];

    assign rdata_flat_o = {(NUM_READ_PORTS*32){1'b0}};
    assign ready_vec_o  = {NUM_PREGS{1'b0}};
    assign dbg_pdata_o  = 32'h0000_0000;

endmodule
