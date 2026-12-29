// =============================================================================
// File: rtl/rob.v
// Owner: Member 5 (Branch: feat/m5-ooo-rename-rob)
// Description:
//   Policy C Reorder Buffer (ROB_SIZE = 16 or 32, default 32).
//   - Circular FIFO supporting 2-wide in-order allocation at dispatch and
//     2-wide in-order retirement (commit) from head.
//   - Marks entries complete via CDB channels (NUM_CDB) and store-ready signal.
//   - Authorizes at most 1 store commit to DMEM per cycle (strictly at ROB head
//     so speculative stores NEVER corrupt DMEM!).
//   - Asserts halted_o when a HALT instruction reaches ROB head and retires.
//   - Supports 1-cycle branch misprediction tail rollback via recover_valid_i
//     + recover_rob_idx_i (sets tail = recover_rob_idx + 1).
//
// STATUS: LOCKED STUB — DO NOT MODIFY PORT LIST WITHOUT TEAM APPROVAL.
// =============================================================================

`include "cpu_defs.vh"

module rob #(
    parameter ROB_SIZE    = 32,
    parameter NUM_INT_ALU = 2,
    parameter NUM_CDB     = NUM_INT_ALU + 2
) (
    input  wire                      clk,
    input  wire                      rst,

    // Recovery / flush control
    input  wire                      flush_all_i,
    input  wire                      recover_valid_i,
    input  wire [`ROB_IDX_W-1:0]     recover_rob_idx_i,

    // 2-wide allocation at dispatch
    input  wire                      dispatch_ok_i,
    input  wire                      alloc0_valid_i,
    input  wire [31:0]               alloc0_pc_i,
    input  wire                      alloc0_rd_valid_i,
    input  wire [4:0]                alloc0_ard_i,
    input  wire [`PREG_W-1:0]        alloc0_pd_i,
    input  wire [`PREG_W-1:0]        alloc0_old_pd_i,
    input  wire                      alloc0_is_store_i,
    input  wire                      alloc0_is_branch_i,
    input  wire [`CKPT_IDX_W-1:0]    alloc0_ckpt_id_i,
    input  wire                      alloc0_is_halt_i,
    input  wire                      alloc0_ready_init_i, // 1 for NOP/HALT

    input  wire                      alloc1_valid_i,
    input  wire [31:0]               alloc1_pc_i,
    input  wire                      alloc1_rd_valid_i,
    input  wire [4:0]                alloc1_ard_i,
    input  wire [`PREG_W-1:0]        alloc1_pd_i,
    input  wire [`PREG_W-1:0]        alloc1_old_pd_i,
    input  wire                      alloc1_is_store_i,
    input  wire                      alloc1_is_branch_i,
    input  wire [`CKPT_IDX_W-1:0]    alloc1_ckpt_id_i,
    input  wire                      alloc1_is_halt_i,
    input  wire                      alloc1_ready_init_i,

    // Allocated ROB indices & head/full status
    output wire [`ROB_IDX_W-1:0]     alloc0_idx_o,
    output wire [`ROB_IDX_W-1:0]     alloc1_idx_o,
    output wire [`ROB_IDX_W-1:0]     rob_head_o,
    output wire                      rob_full_o,

    // Completion inputs (CDB channels + LSQ store-address/data ready)
    input  wire [NUM_CDB*`CDB_W-1:0] cdb_flat_i,
    input  wire                      store_done_valid_i,
    input  wire [`ROB_IDX_W-1:0]     store_done_rob_idx_i,

    // 2-wide in-order commit outputs (to rename_unit, lsq, perf_counters)
    output wire                      cmt0_valid_o,
    output wire                      cmt0_rd_valid_o,
    output wire [4:0]                cmt0_ard_o,
    output wire [`PREG_W-1:0]        cmt0_pd_o,
    output wire [`PREG_W-1:0]        cmt0_old_pd_o,
    output wire                      cmt0_is_store_o,
    output wire                      cmt0_is_branch_o,
    output wire [`CKPT_IDX_W-1:0]    cmt0_ckpt_id_o,
    output wire [`ROB_IDX_W-1:0]     cmt0_rob_idx_o,

    output wire                      cmt1_valid_o,
    output wire                      cmt1_rd_valid_o,
    output wire [4:0]                cmt1_ard_o,
    output wire [`PREG_W-1:0]        cmt1_pd_o,
    output wire [`PREG_W-1:0]        cmt1_old_pd_o,
    output wire                      cmt1_is_store_o,
    output wire                      cmt1_is_branch_o,
    output wire [`CKPT_IDX_W-1:0]    cmt1_ckpt_id_o,
    output wire [`ROB_IDX_W-1:0]     cmt1_rob_idx_o,

    output wire                      halted_o
);

    // -------------------------------------------------------------------------
    // Local Parameters (supports power-of-2 ROB_SIZE = 16 or 32)
    // -------------------------------------------------------------------------
    localparam ROB_IDX_W  = `ROB_IDX_W;               // 5
    localparam CNT_W      = ROB_IDX_W + 1;            // 6 (holds 0..32)
    localparam PREG_W     = `PREG_W;                  // 6
    localparam AREG_W     = `AREG_W;                  // 5
    localparam CKPT_IDX_W = `CKPT_IDX_W;              // 2

    localparam [ROB_IDX_W-1:0] ROB_MASK   = ROB_SIZE - 1;
    localparam [CNT_W-1:0]     ROB_SIZE_V = ROB_SIZE;

    // -------------------------------------------------------------------------
    // ROB Entry Storage (packed vectors for clean Verilog-2005 sensitivity)
    // -------------------------------------------------------------------------
    reg [ROB_SIZE*32-1:0]         rob_pc_q;
    reg [ROB_SIZE-1:0]            rob_rd_valid_q;
    reg [ROB_SIZE*AREG_W-1:0]     rob_ard_q;
    reg [ROB_SIZE*PREG_W-1:0]     rob_pd_q;
    reg [ROB_SIZE*PREG_W-1:0]     rob_old_pd_q;
    reg [ROB_SIZE-1:0]            rob_is_store_q;
    reg [ROB_SIZE-1:0]            rob_is_branch_q;
    reg [ROB_SIZE*CKPT_IDX_W-1:0] rob_ckpt_id_q;
    reg [ROB_SIZE-1:0]            rob_is_halt_q;
    reg [ROB_SIZE-1:0]            rob_done_q;

    reg [ROB_IDX_W-1:0] head_q;
    reg [ROB_IDX_W-1:0] tail_q;
    reg [CNT_W-1:0]     count_q;
    reg                 halted_q;

    // -------------------------------------------------------------------------
    // Combinational Allocation Indices & Full Check
    // -------------------------------------------------------------------------
    wire [1:0] alloc_cnt = {1'b0, alloc0_valid_i} + {1'b0, alloc1_valid_i};
    wire [CNT_W-1:0] free_slots = ROB_SIZE_V - count_q;

    assign alloc0_idx_o = tail_q;
    assign alloc1_idx_o = (tail_q + {{(ROB_IDX_W-1){1'b0}}, alloc0_valid_i}) & ROB_MASK;
    assign rob_head_o   = head_q;
    assign rob_full_o   = (free_slots < {{(CNT_W-2){1'b0}}, alloc_cnt});

    // -------------------------------------------------------------------------
    // Combinational 2-Wide In-Order Commit Outputs (same-cycle handshake)
    //   - At most 1 store commits per cycle.
    //   - HALT always commits alone at head and latches halted_q = 1.
    // -------------------------------------------------------------------------
    wire [ROB_IDX_W-1:0] head_plus_1 = (head_q + {{(ROB_IDX_W-1){1'b0}}, 1'b1}) & ROB_MASK;

    wire head0_is_store = rob_is_store_q[head_q];
    wire head1_is_store = rob_is_store_q[head_plus_1];
    wire head0_is_halt  = rob_is_halt_q[head_q];
    wire head1_is_halt  = rob_is_halt_q[head_plus_1];

    assign cmt0_valid_o = !halted_q
                        && (count_q >= {{(CNT_W-1){1'b0}}, 1'b1})
                        && rob_done_q[head_q];

    assign cmt1_valid_o = cmt0_valid_o
                        && !head0_is_halt
                        && (count_q >= {{(CNT_W-2){1'b0}}, 2'd2})
                        && rob_done_q[head_plus_1]
                        && !(head0_is_store && head1_is_store)
                        && !head1_is_halt;

    assign cmt0_rd_valid_o  = cmt0_valid_o && rob_rd_valid_q[head_q];
    assign cmt0_ard_o       = rob_ard_q[head_q * AREG_W +: AREG_W];
    assign cmt0_pd_o        = rob_pd_q[head_q * PREG_W +: PREG_W];
    assign cmt0_old_pd_o    = rob_old_pd_q[head_q * PREG_W +: PREG_W];
    assign cmt0_is_store_o  = cmt0_valid_o && head0_is_store;
    assign cmt0_is_branch_o = cmt0_valid_o && rob_is_branch_q[head_q];
    assign cmt0_ckpt_id_o   = rob_ckpt_id_q[head_q * CKPT_IDX_W +: CKPT_IDX_W];
    assign cmt0_rob_idx_o   = head_q;

    assign cmt1_rd_valid_o  = cmt1_valid_o && rob_rd_valid_q[head_plus_1];
    assign cmt1_ard_o       = rob_ard_q[head_plus_1 * AREG_W +: AREG_W];
    assign cmt1_pd_o        = rob_pd_q[head_plus_1 * PREG_W +: PREG_W];
    assign cmt1_old_pd_o    = rob_old_pd_q[head_plus_1 * PREG_W +: PREG_W];
    assign cmt1_is_store_o  = cmt1_valid_o && head1_is_store;
    assign cmt1_is_branch_o = cmt1_valid_o && rob_is_branch_q[head_plus_1];
    assign cmt1_ckpt_id_o   = rob_ckpt_id_q[head_plus_1 * CKPT_IDX_W +: CKPT_IDX_W];
    assign cmt1_rob_idx_o   = head_plus_1;

    assign halted_o = halted_q;

    // -------------------------------------------------------------------------
    // Next-State Pointer Helpers (handles simultaneous commit + recovery)
    // -------------------------------------------------------------------------
    wire [1:0] cmt_cnt = {1'b0, cmt0_valid_o} + {1'b0, cmt1_valid_o};
    wire [ROB_IDX_W-1:0] head_next = (head_q + {{(ROB_IDX_W-2){1'b0}}, cmt_cnt}) & ROB_MASK;

    // Distance from head_q to recover_rob_idx_i is in [0, ROB_SIZE-1], so
    // rec_keep = rec_dist + 1 is unambiguously in [1, ROB_SIZE].
    wire [ROB_IDX_W-1:0] rec_dist = (recover_rob_idx_i - head_q) & ROB_MASK;
    wire [CNT_W-1:0]     rec_keep = {1'b0, rec_dist} + {{(CNT_W-1){1'b0}}, 1'b1};
    wire [ROB_IDX_W-1:0] rec_tail = (recover_rob_idx_i + {{(ROB_IDX_W-1){1'b0}}, 1'b1}) & ROB_MASK;
    wire [CNT_W-1:0]     cmt_cnt_ext = {{(CNT_W-2){1'b0}}, cmt_cnt};

    wire do_alloc = dispatch_ok_i && !recover_valid_i;

    // -------------------------------------------------------------------------
    // Sequential Update (synchronous active-high reset)
    // -------------------------------------------------------------------------
    integer c;
    reg [`CDB_W-1:0] cdb_pkt;
    reg [ROB_IDX_W-1:0] cdb_rob_idx;

    always @(posedge clk) begin
        if (rst || flush_all_i) begin
            rob_pc_q        <= {(ROB_SIZE*32){1'b0}};
            rob_rd_valid_q  <= {ROB_SIZE{1'b0}};
            rob_ard_q       <= {(ROB_SIZE*AREG_W){1'b0}};
            rob_pd_q        <= {(ROB_SIZE*PREG_W){1'b0}};
            rob_old_pd_q    <= {(ROB_SIZE*PREG_W){1'b0}};
            rob_is_store_q  <= {ROB_SIZE{1'b0}};
            rob_is_branch_q <= {ROB_SIZE{1'b0}};
            rob_ckpt_id_q   <= {(ROB_SIZE*CKPT_IDX_W){1'b0}};
            rob_is_halt_q   <= {ROB_SIZE{1'b0}};
            rob_done_q      <= {ROB_SIZE{1'b0}};
            head_q          <= {ROB_IDX_W{1'b0}};
            tail_q          <= {ROB_IDX_W{1'b0}};
            count_q         <= {CNT_W{1'b0}};
            halted_q        <= 1'b0;
        end else begin
            // 1. Mark completing entries from CDB channels and LSQ store-ready.
            for (c = 0; c < NUM_CDB; c = c + 1) begin
                cdb_pkt = cdb_flat_i[c * `CDB_W +: `CDB_W];
                if (cdb_pkt[`CDB_VALID_BIT]) begin
                    cdb_rob_idx = cdb_pkt[`CDB_ROB_IDX_RNG] & ROB_MASK;
                    rob_done_q[cdb_rob_idx] <= 1'b1;
                end
            end
            if (store_done_valid_i)
                rob_done_q[store_done_rob_idx_i & ROB_MASK] <= 1'b1;

            // 2. Commit retirement from head (clears done bits and latches HALT).
            if (cmt0_valid_o) begin
                rob_done_q[head_q] <= 1'b0;
                if (head0_is_halt)
                    halted_q <= 1'b1;
            end
            if (cmt1_valid_o) begin
                rob_done_q[head_plus_1] <= 1'b0;
            end
            head_q <= head_next;

            // 3. Recovery rollback (overrides dispatch) vs normal 2-wide allocation.
            if (recover_valid_i) begin
                if (rec_keep > cmt_cnt_ext) begin
                    tail_q  <= rec_tail;
                    count_q <= rec_keep - cmt_cnt_ext;
                end else begin
                    tail_q  <= head_next;
                    count_q <= {CNT_W{1'b0}};
                end
            end else if (do_alloc) begin
                if (alloc0_valid_i) begin
                    rob_pc_q[alloc0_idx_o * 32 +: 32]                    <= alloc0_pc_i;
                    rob_rd_valid_q[alloc0_idx_o]                         <= alloc0_rd_valid_i;
                    rob_ard_q[alloc0_idx_o * AREG_W +: AREG_W]           <= alloc0_ard_i;
                    rob_pd_q[alloc0_idx_o * PREG_W +: PREG_W]            <= alloc0_pd_i;
                    rob_old_pd_q[alloc0_idx_o * PREG_W +: PREG_W]        <= alloc0_old_pd_i;
                    rob_is_store_q[alloc0_idx_o]                         <= alloc0_is_store_i;
                    rob_is_branch_q[alloc0_idx_o]                        <= alloc0_is_branch_i;
                    rob_ckpt_id_q[alloc0_idx_o * CKPT_IDX_W +: CKPT_IDX_W] <= alloc0_ckpt_id_i;
                    rob_is_halt_q[alloc0_idx_o]                          <= alloc0_is_halt_i;
                    rob_done_q[alloc0_idx_o]                             <= alloc0_ready_init_i;
                end
                if (alloc1_valid_i) begin
                    rob_pc_q[alloc1_idx_o * 32 +: 32]                    <= alloc1_pc_i;
                    rob_rd_valid_q[alloc1_idx_o]                         <= alloc1_rd_valid_i;
                    rob_ard_q[alloc1_idx_o * AREG_W +: AREG_W]           <= alloc1_ard_i;
                    rob_pd_q[alloc1_idx_o * PREG_W +: PREG_W]            <= alloc1_pd_i;
                    rob_old_pd_q[alloc1_idx_o * PREG_W +: PREG_W]        <= alloc1_old_pd_i;
                    rob_is_store_q[alloc1_idx_o]                         <= alloc1_is_store_i;
                    rob_is_branch_q[alloc1_idx_o]                        <= alloc1_is_branch_i;
                    rob_ckpt_id_q[alloc1_idx_o * CKPT_IDX_W +: CKPT_IDX_W] <= alloc1_ckpt_id_i;
                    rob_is_halt_q[alloc1_idx_o]                          <= alloc1_is_halt_i;
                    rob_done_q[alloc1_idx_o]                             <= alloc1_ready_init_i;
                end
                tail_q  <= (tail_q + {{(ROB_IDX_W-2){1'b0}}, alloc_cnt}) & ROB_MASK;
                count_q <= count_q + {{(CNT_W-2){1'b0}}, alloc_cnt} - cmt_cnt_ext;
            end else begin
                count_q <= count_q - cmt_cnt_ext;
            end
        end
    end

endmodule
