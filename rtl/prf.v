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
    // Storage: Physical Register Array + Ready Bit Vector
    // -------------------------------------------------------------------------
    reg [31:0]          regs [0:NUM_PREGS-1];
    reg [NUM_PREGS-1:0] ready_q;

    // Packed mirror of regs for reliable always @* sensitivity in Verilog-2005
    wire [NUM_PREGS*32-1:0] regs_flat_w;
    genvar gr;
    generate
        for (gr = 0; gr < NUM_PREGS; gr = gr + 1) begin : gen_regs_flat
            assign regs_flat_w[gr*32 +: 32] = regs[gr];
        end
    endgenerate

    // -------------------------------------------------------------------------
    // Sequential Update (synchronous active-high reset)
    // -------------------------------------------------------------------------
    integer i;
    integer c;
    reg [`CDB_W-1:0] cdb_pkt;

    always @(posedge clk) begin
        if (rst) begin
            // Use blocking zero before $readmemh so $readmemh is never
            // overwritten by end-of-timestep NBA updates.
            for (i = 0; i < NUM_PREGS; i = i + 1)
                regs[i] = 32'h0000_0000;
            if (REG_INIT_HEX != "")
                $readmemh(REG_INIT_HEX, regs, 0, 31);
            ready_q <= {{(NUM_PREGS-32){1'b0}}, 32'hFFFF_FFFF};
        end else begin
            // Multi-CDB writeback updates
            for (c = 0; c < NUM_CDB; c = c + 1) begin
                cdb_pkt = cdb_flat_i[c * `CDB_W +: `CDB_W];
                if (cdb_pkt[`CDB_VALID_BIT] && cdb_pkt[`CDB_RD_VALID_BIT]) begin
                    regs[cdb_pkt[`CDB_PD_RNG]]    <= cdb_pkt[`CDB_VALUE_RNG];
                    ready_q[cdb_pkt[`CDB_PD_RNG]] <= 1'b1;
                end
            end

            // Newly allocated destination physical registers start not-ready
            if (alloc0_valid_i)
                ready_q[alloc0_pd_i] <= 1'b0;
            if (alloc1_valid_i)
                ready_q[alloc1_pd_i] <= 1'b0;
        end
    end

    // -------------------------------------------------------------------------
    // Combinational Ready Vector with Same-Cycle CDB Wakeup Bypass
    // -------------------------------------------------------------------------
    reg [NUM_PREGS-1:0] ready_vec_r;
    integer rc;
    reg [`CDB_W-1:0] rcdb_pkt;

    always @* begin
        ready_vec_r = ready_q;
        for (rc = 0; rc < NUM_CDB; rc = rc + 1) begin
            rcdb_pkt = cdb_flat_i[rc * `CDB_W +: `CDB_W];
            if (rcdb_pkt[`CDB_VALID_BIT] && rcdb_pkt[`CDB_RD_VALID_BIT])
                ready_vec_r[rcdb_pkt[`CDB_PD_RNG]] = 1'b1;
        end
    end

    assign ready_vec_o = ready_vec_r;

    // -------------------------------------------------------------------------
    // Flattened Combinational Multi-Read Ports with Same-Cycle CDB Bypass
    // -------------------------------------------------------------------------
    reg [NUM_READ_PORTS*32-1:0] rdata_flat_r;
    integer p;
    integer wc;
    reg [`PREG_W-1:0] raddr_p;
    reg [31:0]        rval_p;
    reg [`CDB_W-1:0]  wcdb_pkt;

    always @* begin
        for (p = 0; p < NUM_READ_PORTS; p = p + 1) begin
            raddr_p = raddr_flat_i[p * `PREG_W +: `PREG_W];
            rval_p  = regs_flat_w[raddr_p * 32 +: 32];
            for (wc = 0; wc < NUM_CDB; wc = wc + 1) begin
                wcdb_pkt = cdb_flat_i[wc * `CDB_W +: `CDB_W];
                if (wcdb_pkt[`CDB_VALID_BIT] && wcdb_pkt[`CDB_RD_VALID_BIT] &&
                    (wcdb_pkt[`CDB_PD_RNG] == raddr_p)) begin
                    rval_p = wcdb_pkt[`CDB_VALUE_RNG];
                end
            end
            rdata_flat_r[p*32 +: 32] = rval_p;
        end
    end

    assign rdata_flat_o = rdata_flat_r;

    // -------------------------------------------------------------------------
    // Debug Read Port (committed value indexed via RRAT physical tag)
    // -------------------------------------------------------------------------
    assign dbg_pdata_o = regs_flat_w[dbg_paddr_i * 32 +: 32];

endmodule
