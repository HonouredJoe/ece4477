// =============================================================================
// File: rtl/lsq.v
// Owner: Member 6 (Branch: feat/m6-ooo-sched-lsq)
// Description:
//   Policy C In-Order Load/Store Queue & Store Buffer (LSQ_SIZE = 16).
//   - Circular FIFO allocating up to 2 memory ops (LOAD/STORE) per cycle in
//     program order at dispatch.
//   - Receives effective addresses & store data from the LSU/AGU issue port
//     and notifies ROB (`store_done_*`) when a store's address & data are ready.
//   - Memory disambiguation & store-to-load forwarding:
//       * Scans from head to tail for the oldest ready, uncompleted LOAD that
//         has NO older STORE with an unresolved address (`addr_ready == 0`).
//       * If one or more older STOREs match the LOAD word address, forwards
//         the YOUNGEST matching older store's data directly onto `cdb_lsu_o`
//         without reading `dmem`.
//       * Otherwise reads `dmem` combinationally and broadcasts `dmem_rdata_i`
//         on `cdb_lsu_o`.
//   - Strict in-order store commit: writes `dmem` ONLY when authorized by ROB
//     head commit (`rob_store_cmt_valid_i` matching head store's `rob_idx`).
//     Speculative stores NEVER corrupt `dmem`!
//   - Pops completed LOADs and committed STOREs from `head`.
//   - Recovery: on `recover_valid_i`, rolls `tail` back past every entry
//     younger than `recover_rob_idx_i` (relative to `rob_head_i`) while
//     preserving any simultaneous ROB-head store commit or completed load pop.
//
// STATUS: IMPLEMENTED — LOCKED PORT LIST PRESERVED.
// =============================================================================

`include "cpu_defs.vh"

module lsq #(
    parameter LSQ_SIZE = 16,
    parameter ROB_SIZE = 32
) (
    input  wire                   clk,
    input  wire                   rst,

    // Recovery / flush control
    input  wire                   flush_all_i,
    input  wire                   recover_valid_i,
    input  wire [`ROB_IDX_W-1:0]  recover_rob_idx_i,
    input  wire [`ROB_IDX_W-1:0]  rob_head_i,

    // 2-wide dispatch allocation (only for is_load or is_store ops)
    input  wire                   dispatch_ok_i,
    input  wire                   alloc0_valid_i,
    input  wire                   alloc0_is_store_i,
    input  wire [`PREG_W-1:0]     alloc0_pd_i,
    input  wire [`ROB_IDX_W-1:0]  alloc0_rob_idx_i,

    input  wire                   alloc1_valid_i,
    input  wire                   alloc1_is_store_i,
    input  wire [`PREG_W-1:0]     alloc1_pd_i,
    input  wire [`ROB_IDX_W-1:0]  alloc1_rob_idx_i,

    output wire [`LSQ_IDX_W-1:0]  alloc0_idx_o,
    output wire [`LSQ_IDX_W-1:0]  alloc1_idx_o,
    output wire                   lsq_full_o,

    // Address/data update from issued LSU/AGU execution
    input  wire                   exec_valid_i,
    input  wire [`LSQ_IDX_W-1:0]  exec_lsq_idx_i,
    input  wire [31:0]            exec_addr_i,
    input  wire [31:0]            exec_store_data_i,

    // Store ready notification to ROB
    output wire                   store_done_valid_o,
    output wire [`ROB_IDX_W-1:0]  store_done_rob_idx_o,

    // Strict ROB-head store commit authorization
    input  wire                   rob_store_cmt_valid_i,
    input  wire [`ROB_IDX_W-1:0]  rob_store_cmt_rob_idx_i,

    // Data Memory (dmem) interface
    output wire                   dmem_re_o,
    output wire [31:0]            dmem_raddr_o,
    input  wire [31:0]            dmem_rdata_i,
    output wire                   dmem_we_o,
    output wire [31:0]            dmem_waddr_o,
    output wire [31:0]            dmem_wdata_o,

    // Load completion CDB channel output & activity flag
    output wire [`CDB_W-1:0]      cdb_lsu_o,
    output wire                   lsu_active_o
);

    // -------------------------------------------------------------------------
    // Local Parameters (strict Verilog-2005)
    // -------------------------------------------------------------------------
    localparam PREG_W    = `PREG_W;
    localparam ROB_IDX_W = `ROB_IDX_W;
    localparam LSQ_IDX_W = `LSQ_IDX_W;
    localparam CNT_W     = LSQ_IDX_W + 1;

    localparam [LSQ_IDX_W-1:0] LSQ_MASK   = LSQ_SIZE - 1;
    localparam [CNT_W-1:0]     LSQ_SIZE_V = LSQ_SIZE;
    localparam [ROB_IDX_W-1:0] ROB_MASK   = ROB_SIZE - 1;

    // -------------------------------------------------------------------------
    // Circular Queue Storage (packed vectors for reliable always @* sensitivity)
    // -------------------------------------------------------------------------
    reg [LSQ_SIZE-1:0]           valid_q;
    reg [LSQ_SIZE-1:0]           is_store_q;
    reg [LSQ_SIZE*PREG_W-1:0]    pd_q;
    reg [LSQ_SIZE*ROB_IDX_W-1:0] rob_idx_q;
    reg [LSQ_SIZE*32-1:0]        addr_q;
    reg [LSQ_SIZE*32-1:0]        store_data_q;
    reg [LSQ_SIZE-1:0]           addr_ready_q;
    reg [LSQ_SIZE-1:0]           done_q;

    reg [LSQ_IDX_W-1:0] head_q;
    reg [LSQ_IDX_W-1:0] tail_q;
    reg [CNT_W-1:0]     count_q;

    // -------------------------------------------------------------------------
    // 2-Wide Dispatch Allocation Indices & Full Check
    // -------------------------------------------------------------------------
    wire [1:0]       alloc_cnt  = {1'b0, alloc0_valid_i} + {1'b0, alloc1_valid_i};
    wire [CNT_W-1:0] free_slots = LSQ_SIZE_V - count_q;

    assign alloc0_idx_o = tail_q;
    assign alloc1_idx_o = (tail_q + {{(LSQ_IDX_W-1){1'b0}}, alloc0_valid_i}) & LSQ_MASK;
    assign lsq_full_o   = (free_slots < {{(CNT_W-2){1'b0}}, alloc_cnt});

    // -------------------------------------------------------------------------
    // Recovery Age Reference
    // -------------------------------------------------------------------------
    wire [ROB_IDX_W-1:0] rec_age = (recover_rob_idx_i - rob_head_i) & ROB_MASK;

    // -------------------------------------------------------------------------
    // AGU Store-Done Notification to ROB (combinational on exec_valid_i)
    // -------------------------------------------------------------------------
    wire [LSQ_IDX_W-1:0] exec_idx_m     = exec_lsq_idx_i & LSQ_MASK;
    wire [ROB_IDX_W-1:0] exec_rob_idx   = rob_idx_q[exec_idx_m*ROB_IDX_W +: ROB_IDX_W];
    wire [ROB_IDX_W-1:0] exec_age       = (exec_rob_idx - rob_head_i) & ROB_MASK;
    wire                 exec_not_sqsh  = !(recover_valid_i && (exec_age > rec_age));

    assign store_done_valid_o   = exec_valid_i && valid_q[exec_idx_m] &&
                                  is_store_q[exec_idx_m] && exec_not_sqsh;
    assign store_done_rob_idx_o = exec_rob_idx;

    // -------------------------------------------------------------------------
    // Strict ROB-Head Store Commit & Completed-Load Pop
    //   Handles 2-wide ROB commit patterns such as (cmt0=LOAD, cmt1=STORE) or
    //   (cmt0=STORE, cmt1=LOAD) followed by (cmt0=LOAD, cmt1=STORE): skips over
    //   leading completed LOADs (which are already in PRF/ROB) to find the
    //   committing STORE authorized by `rob_store_cmt_valid_i` and pops the
    //   matched prefix in one cycle.
    // -------------------------------------------------------------------------
    reg                  store_cmt_hit_r;
    reg [LSQ_IDX_W-1:0]  store_cmt_idx_r;
    reg [CNT_W-1:0]      pop_cnt_r;

    integer              poff;
    reg [LSQ_IDX_W-1:0]  pidx;
    reg [ROB_IDX_W-1:0]  p_rob;
    reg                  p_scan;
    reg [CNT_W-1:0]      lead_done_loads;

    always @* begin
        store_cmt_hit_r = 1'b0;
        store_cmt_idx_r = {LSQ_IDX_W{1'b0}};
        pop_cnt_r       = {CNT_W{1'b0}};
        pidx            = {LSQ_IDX_W{1'b0}};
        p_rob           = {ROB_IDX_W{1'b0}};
        p_scan          = 1'b1;
        lead_done_loads = {CNT_W{1'b0}};

        for (poff = 0; poff < LSQ_SIZE; poff = poff + 1) begin
            if (p_scan && (poff < count_q)) begin
                pidx  = (head_q + poff[LSQ_IDX_W-1:0]) & LSQ_MASK;
                p_rob = rob_idx_q[pidx*ROB_IDX_W +: ROB_IDX_W];
                if (valid_q[pidx] && !is_store_q[pidx] && done_q[pidx]) begin
                    lead_done_loads = lead_done_loads + {{(CNT_W-1){1'b0}}, 1'b1};
                end else if (valid_q[pidx] && is_store_q[pidx]) begin
                    p_scan = 1'b0;
                    if (rob_store_cmt_valid_i && (p_rob == rob_store_cmt_rob_idx_i)) begin
                        store_cmt_hit_r = 1'b1;
                        store_cmt_idx_r = pidx;
                        pop_cnt_r       = lead_done_loads + {{(CNT_W-1){1'b0}}, 1'b1};
                    end
                end else begin
                    p_scan = 1'b0;
                end
            end
        end

        if (!store_cmt_hit_r) begin
            pop_cnt_r = lead_done_loads;
        end
    end

    assign dmem_we_o    = store_cmt_hit_r;
    assign dmem_waddr_o = addr_q[store_cmt_idx_r*32 +: 32];
    assign dmem_wdata_o = store_data_q[store_cmt_idx_r*32 +: 32];

    // -------------------------------------------------------------------------
    // Load Disambiguation & Store-to-Load Forwarding (head -> tail scan)
    // -------------------------------------------------------------------------
    reg                  load_sel_r;
    reg [LSQ_IDX_W-1:0]  load_sel_idx_r;
    reg                  fwd_hit_r;
    reg [31:0]           fwd_data_r;
    reg [31:0]           load_addr_r;
    reg [PREG_W-1:0]     load_pd_r;
    reg [ROB_IDX_W-1:0]  load_rob_idx_r;
    reg                  seen_unres_store_r;
    reg [CNT_W-1:0]      rec_keep_cnt_r;

    integer              off;
    integer              k;
    reg [LSQ_IDX_W-1:0]  idx;
    reg [LSQ_IDX_W-1:0]  sidx;
    reg [31:0]           cand_addr;
    reg [31:0]           store_addr;
    reg [ROB_IDX_W-1:0]  cand_rob;
    reg [ROB_IDX_W-1:0]  cand_age;
    reg                  cand_alive;
    reg                  keep_open;

    always @* begin
        load_sel_r         = 1'b0;
        load_sel_idx_r     = {LSQ_IDX_W{1'b0}};
        fwd_hit_r          = 1'b0;
        fwd_data_r         = 32'h0000_0000;
        load_addr_r        = 32'h0000_0000;
        load_pd_r          = {PREG_W{1'b0}};
        load_rob_idx_r     = {ROB_IDX_W{1'b0}};
        seen_unres_store_r = 1'b0;
        rec_keep_cnt_r     = {CNT_W{1'b0}};
        keep_open          = 1'b1;

        idx        = {LSQ_IDX_W{1'b0}};
        sidx       = {LSQ_IDX_W{1'b0}};
        cand_addr  = 32'h0000_0000;
        store_addr = 32'h0000_0000;
        cand_rob   = {ROB_IDX_W{1'b0}};
        cand_age   = {ROB_IDX_W{1'b0}};
        cand_alive = 1'b0;

        for (off = 0; off < LSQ_SIZE; off = off + 1) begin
            if (off < count_q) begin
                idx      = (head_q + off[LSQ_IDX_W-1:0]) & LSQ_MASK;
                cand_rob = rob_idx_q[idx*ROB_IDX_W +: ROB_IDX_W];
                cand_age = (cand_rob - rob_head_i) & ROB_MASK;

                // Track surviving prefix count on recovery rollback
                if (keep_open && valid_q[idx] && (cand_age <= rec_age)) begin
                    rec_keep_cnt_r = rec_keep_cnt_r + {{(CNT_W-1){1'b0}}, 1'b1};
                end else begin
                    keep_open = 1'b0;
                end

                cand_alive = valid_q[idx] && !(recover_valid_i && (cand_age > rec_age));

                if (valid_q[idx] && is_store_q[idx]) begin
                    if (!addr_ready_q[idx]) begin
                        seen_unres_store_r = 1'b1;
                    end
                end else if (cand_alive && !is_store_q[idx]) begin
                    if (!done_q[idx] && addr_ready_q[idx] && !seen_unres_store_r && !load_sel_r) begin
                        load_sel_r     = 1'b1;
                        load_sel_idx_r = idx;
                        load_addr_r    = addr_q[idx*32 +: 32];
                        load_pd_r      = pd_q[idx*PREG_W +: PREG_W];
                        load_rob_idx_r = cand_rob;

                        // Scan older stores oldest -> youngest so the youngest
                        // matching older store overwrites fwd_data_r last.
                        fwd_hit_r  = 1'b0;
                        fwd_data_r = 32'h0000_0000;
                        cand_addr  = addr_q[idx*32 +: 32];
                        for (k = 0; k < LSQ_SIZE; k = k + 1) begin
                            if (k < off) begin
                                sidx = (head_q + k[LSQ_IDX_W-1:0]) & LSQ_MASK;
                                if (valid_q[sidx] && is_store_q[sidx] && addr_ready_q[sidx]) begin
                                    store_addr = addr_q[sidx*32 +: 32];
                                    if (store_addr[31:2] == cand_addr[31:2]) begin
                                        fwd_hit_r  = 1'b1;
                                        fwd_data_r = store_data_q[sidx*32 +: 32];
                                    end
                                end
                            end
                        end
                    end
                end
            end
        end
    end

    assign dmem_re_o    = load_sel_r && !fwd_hit_r;
    assign dmem_raddr_o = load_addr_r;

    wire [31:0] load_result_w = fwd_hit_r ? fwd_data_r : dmem_rdata_i;

    reg [`CDB_W-1:0] cdb_lsu_r;
    always @* begin
        cdb_lsu_r                       = {`CDB_W{1'b0}};
        cdb_lsu_r[`CDB_VALID_BIT]       = load_sel_r;
        cdb_lsu_r[`CDB_PD_RNG]          = load_pd_r;
        cdb_lsu_r[`CDB_RD_VALID_BIT]    = load_sel_r;
        cdb_lsu_r[`CDB_ROB_IDX_RNG]     = load_rob_idx_r;
        cdb_lsu_r[`CDB_VALUE_RNG]       = load_result_w;
        cdb_lsu_r[`CDB_MISPRED_BIT]     = 1'b0;
        cdb_lsu_r[`CDB_REDIRECT_PC_RNG] = 32'h0000_0000;
        cdb_lsu_r[`CDB_CKPT_ID_RNG]     = 2'd0;
    end
    assign cdb_lsu_o    = cdb_lsu_r;
    assign lsu_active_o = load_sel_r || exec_valid_i || store_cmt_hit_r;

    // -------------------------------------------------------------------------
    // Sequential Update (synchronous active-high reset)
    // -------------------------------------------------------------------------
    wire [LSQ_IDX_W-1:0] head_next = (head_q + pop_cnt_r[LSQ_IDX_W-1:0]) & LSQ_MASK;

    integer             qoff;
    integer             pp;
    reg [LSQ_IDX_W-1:0] qidx;
    reg [LSQ_IDX_W-1:0] ppidx;

    always @(posedge clk) begin
        if (rst || flush_all_i) begin
            valid_q      <= {LSQ_SIZE{1'b0}};
            is_store_q   <= {LSQ_SIZE{1'b0}};
            pd_q         <= {(LSQ_SIZE*PREG_W){1'b0}};
            rob_idx_q    <= {(LSQ_SIZE*ROB_IDX_W){1'b0}};
            addr_q       <= {(LSQ_SIZE*32){1'b0}};
            store_data_q <= {(LSQ_SIZE*32){1'b0}};
            addr_ready_q <= {LSQ_SIZE{1'b0}};
            done_q       <= {LSQ_SIZE{1'b0}};
            head_q       <= {LSQ_IDX_W{1'b0}};
            tail_q       <= {LSQ_IDX_W{1'b0}};
            count_q      <= {CNT_W{1'b0}};
        end else begin
            // 1. Apply AGU execution address/data update for surviving entry.
            if (exec_valid_i && valid_q[exec_idx_m] && exec_not_sqsh) begin
                addr_q[exec_idx_m*32 +: 32]       <= exec_addr_i;
                store_data_q[exec_idx_m*32 +: 32] <= exec_store_data_i;
                addr_ready_q[exec_idx_m]          <= 1'b1;
            end

            // 2. Mark selected load completed (broadcast on cdb_lsu_o this cycle).
            if (load_sel_r) begin
                done_q[load_sel_idx_r] <= 1'b1;
            end

            // 3. Pop leading completed loads and optional committed store.
            for (pp = 0; pp < LSQ_SIZE; pp = pp + 1) begin
                if (pp < pop_cnt_r) begin
                    ppidx               = (head_q + pp[LSQ_IDX_W-1:0]) & LSQ_MASK;
                    valid_q[ppidx]      <= 1'b0;
                    addr_ready_q[ppidx] <= 1'b0;
                    done_q[ppidx]       <= 1'b0;
                end
            end
            head_q <= head_next;

            // 4. Recovery rollback (overrides dispatch) vs normal 2-wide alloc.
            if (recover_valid_i) begin
                for (qoff = 0; qoff < LSQ_SIZE; qoff = qoff + 1) begin
                    if ((qoff < count_q) && (qoff >= rec_keep_cnt_r)) begin
                        qidx               = (head_q + qoff[LSQ_IDX_W-1:0]) & LSQ_MASK;
                        valid_q[qidx]      <= 1'b0;
                        addr_ready_q[qidx] <= 1'b0;
                        done_q[qidx]       <= 1'b0;
                    end
                end
                if (rec_keep_cnt_r > pop_cnt_r) begin
                    tail_q  <= (head_q + rec_keep_cnt_r[LSQ_IDX_W-1:0]) & LSQ_MASK;
                    count_q <= rec_keep_cnt_r - pop_cnt_r;
                end else begin
                    tail_q  <= head_next;
                    count_q <= {CNT_W{1'b0}};
                end
            end else if (dispatch_ok_i) begin
                if (alloc0_valid_i) begin
                    valid_q[alloc0_idx_o]                        <= 1'b1;
                    is_store_q[alloc0_idx_o]                     <= alloc0_is_store_i;
                    pd_q[alloc0_idx_o*PREG_W +: PREG_W]          <= alloc0_pd_i;
                    rob_idx_q[alloc0_idx_o*ROB_IDX_W +: ROB_IDX_W] <= alloc0_rob_idx_i;
                    addr_q[alloc0_idx_o*32 +: 32]                <= 32'h0000_0000;
                    store_data_q[alloc0_idx_o*32 +: 32]          <= 32'h0000_0000;
                    addr_ready_q[alloc0_idx_o]                   <= 1'b0;
                    done_q[alloc0_idx_o]                         <= 1'b0;
                end
                if (alloc1_valid_i) begin
                    valid_q[alloc1_idx_o]                        <= 1'b1;
                    is_store_q[alloc1_idx_o]                     <= alloc1_is_store_i;
                    pd_q[alloc1_idx_o*PREG_W +: PREG_W]          <= alloc1_pd_i;
                    rob_idx_q[alloc1_idx_o*ROB_IDX_W +: ROB_IDX_W] <= alloc1_rob_idx_i;
                    addr_q[alloc1_idx_o*32 +: 32]                <= 32'h0000_0000;
                    store_data_q[alloc1_idx_o*32 +: 32]          <= 32'h0000_0000;
                    addr_ready_q[alloc1_idx_o]                   <= 1'b0;
                    done_q[alloc1_idx_o]                         <= 1'b0;
                end
                tail_q  <= (tail_q + {{(LSQ_IDX_W-2){1'b0}}, alloc_cnt}) & LSQ_MASK;
                count_q <= count_q + {{(CNT_W-2){1'b0}}, alloc_cnt} - pop_cnt_r;
            end else begin
                count_q <= count_q - pop_cnt_r;
            end
        end
    end

endmodule
