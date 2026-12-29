// =============================================================================
// File: rtl/rename_unit.v
// Owner: Member 5 (Branch: feat/m5-ooo-rename-rob)
// Description:
//   Policy C Register Renaming Unit (2-wide):
//     - Speculative RAT (32 x 6-bit): maps R0..R31 -> P0..P63 (reset R[i]=P[i]).
//     - Committed RRAT  (32 x 6-bit): updated strictly at ROB commit.
//     - Free List (NUM_PREGS - 32 = 32 free regs initially: P32..P63):
//         * Allocates up to 2 physical regs/cycle at rename.
//         * Reclaims up to 2 old_pd physical regs/cycle at ROB commit.
//     - 4-Entry Branch Checkpoint Table:
//         * Snapshots Speculative RAT + Free List head when a branch renames.
//         * Enables 1-cycle recovery on branch misprediction via recover_ckpt_id_i.
//         * Frees checkpoint slot when branch commits or is squashed.
//     - Intra-bundle bypass: if lane 0 writes rd and lane 1 reads that same
//       architectural reg (or also writes it), lane 1 sees lane 0's new pd0
//       (and lane 1's old_pd1 = pd0!).
//     - CRITICAL: R0 IS WRITABLE — always check rd_valid, NEVER rd != 0.
//
// STATUS: LOCKED STUB — DO NOT MODIFY PORT LIST WITHOUT TEAM APPROVAL.
// =============================================================================

`include "cpu_defs.vh"

module rename_unit #(
    parameter NUM_PREGS = `MAX_PREGS
) (
    input  wire                   clk,
    input  wire                   rst,

    // Rename request (2 lanes from Decode; dispatch_ok_i commits the rename)
    input  wire                   dispatch_ok_i,
    input  wire                   v0_i,
    input  wire [4:0]             rs1_0_i,
    input  wire [4:0]             rs2_0_i,
    input  wire [4:0]             rd_0_i,
    input  wire                   rd_valid_0_i,
    input  wire                   is_branch_0_i,

    input  wire                   v1_i,
    input  wire [4:0]             rs1_1_i,
    input  wire [4:0]             rs2_1_i,
    input  wire [4:0]             rd_1_i,
    input  wire                   rd_valid_1_i,
    input  wire                   is_branch_1_i,

    // Renamed physical register outputs (combinational for current bundle)
    output wire [`PREG_W-1:0]     ps1_0_o,
    output wire [`PREG_W-1:0]     ps2_0_o,
    output wire [`PREG_W-1:0]     pd_0_o,
    output wire [`PREG_W-1:0]     old_pd_0_o,
    output wire [`CKPT_IDX_W-1:0] ckpt_id_0_o,

    output wire [`PREG_W-1:0]     ps1_1_o,
    output wire [`PREG_W-1:0]     ps2_1_o,
    output wire [`PREG_W-1:0]     pd_1_o,
    output wire [`PREG_W-1:0]     old_pd_1_o,
    output wire [`CKPT_IDX_W-1:0] ckpt_id_1_o,

    // Resource stall indicators
    output wire                   stall_freelist_o,
    output wire                   stall_ckpt_o,

    // ROB commit updates (2-wide in-order retirement)
    input  wire                   cmt0_valid_i,
    input  wire                   cmt0_rd_valid_i,
    input  wire [4:0]             cmt0_ard_i,
    input  wire [`PREG_W-1:0]     cmt0_pd_i,
    input  wire [`PREG_W-1:0]     cmt0_old_pd_i,
    input  wire                   cmt0_is_branch_i,
    input  wire [`CKPT_IDX_W-1:0] cmt0_ckpt_id_i,

    input  wire                   cmt1_valid_i,
    input  wire                   cmt1_rd_valid_i,
    input  wire [4:0]             cmt1_ard_i,
    input  wire [`PREG_W-1:0]     cmt1_pd_i,
    input  wire [`PREG_W-1:0]     cmt1_old_pd_i,
    input  wire                   cmt1_is_branch_i,
    input  wire [`CKPT_IDX_W-1:0] cmt1_ckpt_id_i,

    // 1-cycle branch misprediction recovery (restore from checkpoint)
    input  wire                   recover_valid_i,
    input  wire [`CKPT_IDX_W-1:0] recover_ckpt_id_i,
    input  wire                   flush_all_i,        // Fallback: restore RAT from RRAT

    // Debug read: translate architectural reg -> committed physical reg (RRAT)
    input  wire [4:0]             dbg_areg_i,
    output wire [`PREG_W-1:0]     dbg_preg_o
);

    // -------------------------------------------------------------------------
    // Local Parameters (strict Verilog-2005)
    // -------------------------------------------------------------------------
    localparam NUM_AREGS  = `NUM_AREGS;               // 32 writable architectural regs
    localparam PREG_W     = `PREG_W;                  // 6
    localparam NUM_CKPTS  = `NUM_CKPTS;               // 4
    localparam CKPT_IDX_W = `CKPT_IDX_W;              // 2
    localparam FL_SIZE    = NUM_PREGS - NUM_AREGS;    // 32 free physical regs at reset
    localparam FL_IDX_W   = 5;                        // log2(32)
    localparam FL_PTR_W   = FL_IDX_W + 1;             // +1 wrap bit -> exact count in 0..32
    localparam RAT_W      = NUM_AREGS * PREG_W;       // 192 bits packed

    localparam [FL_PTR_W-1:0] FL_SIZE_V   = FL_SIZE;
    localparam [PREG_W-1:0]   NUM_AREGS_V = NUM_AREGS;

    // -------------------------------------------------------------------------
    // Sequential State (packed vectors for reliable always @* sensitivity)
    // -------------------------------------------------------------------------
    reg [RAT_W-1:0]                 rat_q;
    reg [RAT_W-1:0]                 rrat_q;

    reg [FL_SIZE*PREG_W-1:0]        fl_flat_q;
    reg [FL_PTR_W-1:0]              fl_head_q;
    reg [FL_PTR_W-1:0]              fl_tail_q;

    reg [NUM_CKPTS-1:0]             ckpt_used_q;
    reg [NUM_CKPTS*RAT_W-1:0]       ckpt_rat_flat_q;
    reg [NUM_CKPTS*FL_PTR_W-1:0]    ckpt_fl_head_flat_q;
    reg [NUM_CKPTS*NUM_CKPTS-1:0]   ckpt_saved_used_flat_q;

    // -------------------------------------------------------------------------
    // Free List Allocation & Stall Logic (combinational)
    // -------------------------------------------------------------------------
    // With 1 extra wrap bit on fl_head_q and fl_tail_q (FL_SIZE = 32, mod-64 ptrs),
    // the unsigned difference is unambiguously in [0, 32] with no full/empty alias.
    wire [FL_PTR_W-1:0] fl_count = fl_tail_q - fl_head_q;

    wire need0 = v0_i && rd_valid_0_i;
    wire need1 = v1_i && rd_valid_1_i;
    wire [1:0] need_total = {1'b0, need0} + {1'b0, need1};

    assign stall_freelist_o = (fl_count < {{(FL_PTR_W-2){1'b0}}, need_total});

    wire [FL_IDX_W-1:0] fl_idx0 = fl_head_q[FL_IDX_W-1:0];
    wire [FL_IDX_W-1:0] fl_idx1 = fl_head_q[FL_IDX_W-1:0] + (need0 ? 5'd1 : 5'd0);

    assign pd_0_o = need0 ? fl_flat_q[fl_idx0 * PREG_W +: PREG_W] : {PREG_W{1'b0}};
    assign pd_1_o = need1 ? fl_flat_q[fl_idx1 * PREG_W +: PREG_W] : {PREG_W{1'b0}};

    // -------------------------------------------------------------------------
    // Speculative RAT Read + Intra-Bundle RAW/WAW Bypass (Lane 0 -> Lane 1)
    // CRITICAL: R0 is writable — never gate bypass or allocation on rd != 0.
    // -------------------------------------------------------------------------
    wire [PREG_W-1:0] rat_rs1_0 = rat_q[rs1_0_i * PREG_W +: PREG_W];
    wire [PREG_W-1:0] rat_rs2_0 = rat_q[rs2_0_i * PREG_W +: PREG_W];
    wire [PREG_W-1:0] rat_rd_0  = rat_q[rd_0_i  * PREG_W +: PREG_W];

    wire [PREG_W-1:0] rat_rs1_1 = rat_q[rs1_1_i * PREG_W +: PREG_W];
    wire [PREG_W-1:0] rat_rs2_1 = rat_q[rs2_1_i * PREG_W +: PREG_W];
    wire [PREG_W-1:0] rat_rd_1  = rat_q[rd_1_i  * PREG_W +: PREG_W];

    assign ps1_0_o    = rat_rs1_0;
    assign ps2_0_o    = rat_rs2_0;
    assign old_pd_0_o = rat_rd_0;

    assign ps1_1_o    = (need0 && (rs1_1_i == rd_0_i)) ? pd_0_o : rat_rs1_1;
    assign ps2_1_o    = (need0 && (rs2_1_i == rd_0_i)) ? pd_0_o : rat_rs2_1;
    assign old_pd_1_o = (need0 && (rd_1_i  == rd_0_i)) ? pd_0_o : rat_rd_1;

    // Intermediate RAT and Free List head snapshots for intra-bundle ordering
    reg  [RAT_W-1:0]    rat_after_0;
    reg  [RAT_W-1:0]    rat_after_1;

    always @* begin
        rat_after_0 = rat_q;
        if (need0)
            rat_after_0[rd_0_i * PREG_W +: PREG_W] = pd_0_o;

        rat_after_1 = rat_after_0;
        if (need1)
            rat_after_1[rd_1_i * PREG_W +: PREG_W] = pd_1_o;
    end

    wire [FL_PTR_W-1:0] fl_head_after_0 = fl_head_q + {{(FL_PTR_W-1){1'b0}}, need0};
    wire [FL_PTR_W-1:0] fl_head_after_1 = fl_head_after_0 + {{(FL_PTR_W-1){1'b0}}, need1};

    // -------------------------------------------------------------------------
    // 4-Entry Branch Checkpoint Allocation & Stall Logic
    // -------------------------------------------------------------------------
    wire need_ckpt0 = v0_i && is_branch_0_i;
    wire need_ckpt1 = v1_i && is_branch_1_i;
    wire [1:0] need_ckpt_total = {1'b0, need_ckpt0} + {1'b0, need_ckpt1};

    wire [2:0] free_ckpt_cnt = {2'b00, ~ckpt_used_q[0]}
                             + {2'b00, ~ckpt_used_q[1]}
                             + {2'b00, ~ckpt_used_q[2]}
                             + {2'b00, ~ckpt_used_q[3]};

    assign stall_ckpt_o = (free_ckpt_cnt < {1'b0, need_ckpt_total});

    reg [CKPT_IDX_W-1:0] ckpt_id_0_r;
    reg [CKPT_IDX_W-1:0] ckpt_id_1_r;
    reg [NUM_CKPTS-1:0]  ckpt_mask_after_0;

    always @* begin
        if (!ckpt_used_q[0])      ckpt_id_0_r = 2'd0;
        else if (!ckpt_used_q[1]) ckpt_id_0_r = 2'd1;
        else if (!ckpt_used_q[2]) ckpt_id_0_r = 2'd2;
        else                      ckpt_id_0_r = 2'd3;

        ckpt_mask_after_0 = ckpt_used_q;
        if (need_ckpt0)
            ckpt_mask_after_0[ckpt_id_0_r] = 1'b1;

        if (!ckpt_mask_after_0[0])      ckpt_id_1_r = 2'd0;
        else if (!ckpt_mask_after_0[1]) ckpt_id_1_r = 2'd1;
        else if (!ckpt_mask_after_0[2]) ckpt_id_1_r = 2'd2;
        else                            ckpt_id_1_r = 2'd3;
    end

    assign ckpt_id_0_o = need_ckpt0 ? ckpt_id_0_r : {CKPT_IDX_W{1'b0}};
    assign ckpt_id_1_o = need_ckpt1 ? ckpt_id_1_r : {CKPT_IDX_W{1'b0}};

    // -------------------------------------------------------------------------
    // Commit Next-State Helpers (applied atomically even with recover/flush)
    // -------------------------------------------------------------------------
    wire cmt0_free = cmt0_valid_i && cmt0_rd_valid_i;
    wire cmt1_free = cmt1_valid_i && cmt1_rd_valid_i;
    wire [1:0] cmt_free_cnt = {1'b0, cmt0_free} + {1'b0, cmt1_free};

    wire [FL_IDX_W-1:0] fl_tail_idx0 = fl_tail_q[FL_IDX_W-1:0];
    wire [FL_IDX_W-1:0] fl_tail_idx1 = fl_tail_q[FL_IDX_W-1:0] + (cmt0_free ? 5'd1 : 5'd0);
    wire [FL_PTR_W-1:0] fl_tail_next = fl_tail_q + {{(FL_PTR_W-2){1'b0}}, cmt_free_cnt};

    wire [NUM_CKPTS-1:0] cmt0_ckpt_mask = (cmt0_valid_i && cmt0_is_branch_i)
                                        ? (4'b0001 << cmt0_ckpt_id_i)
                                        : 4'b0000;
    wire [NUM_CKPTS-1:0] cmt1_ckpt_mask = (cmt1_valid_i && cmt1_is_branch_i)
                                        ? (4'b0001 << cmt1_ckpt_id_i)
                                        : 4'b0000;
    wire [NUM_CKPTS-1:0] cmt_free_ckpt_mask = cmt0_ckpt_mask | cmt1_ckpt_mask;
    wire [NUM_CKPTS-1:0] ckpt_used_after_cmt = ckpt_used_q & ~cmt_free_ckpt_mask;

    wire [NUM_CKPTS-1:0] alloc0_ckpt_mask = need_ckpt0 ? (4'b0001 << ckpt_id_0_r) : 4'b0000;
    wire [NUM_CKPTS-1:0] alloc1_ckpt_mask = need_ckpt1 ? (4'b0001 << ckpt_id_1_r) : 4'b0000;

    reg [RAT_W-1:0] rrat_next;
    always @* begin
        rrat_next = rrat_q;
        if (cmt0_free)
            rrat_next[cmt0_ard_i * PREG_W +: PREG_W] = cmt0_pd_i;
        if (cmt1_free)
            rrat_next[cmt1_ard_i * PREG_W +: PREG_W] = cmt1_pd_i;
    end

    // Recovery checkpoint slices
    wire [RAT_W-1:0]     rec_rat        = ckpt_rat_flat_q[recover_ckpt_id_i * RAT_W +: RAT_W];
    wire [FL_PTR_W-1:0]  rec_fl_head    = ckpt_fl_head_flat_q[recover_ckpt_id_i * FL_PTR_W +: FL_PTR_W];
    wire [NUM_CKPTS-1:0] rec_saved_used = ckpt_saved_used_flat_q[recover_ckpt_id_i * NUM_CKPTS +: NUM_CKPTS];

    // -------------------------------------------------------------------------
    // Debug Port (Committed Architectural -> Physical Register via RRAT)
    // -------------------------------------------------------------------------
    assign dbg_preg_o = rrat_q[dbg_areg_i * PREG_W +: PREG_W];

    // -------------------------------------------------------------------------
    // Sequential Update (synchronous active-high reset)
    // -------------------------------------------------------------------------
    integer i;
    integer k;
    integer p;
    integer w;
    reg [NUM_PREGS-1:0] in_rrat;
    reg [PREG_W-1:0]    p_val;
    reg [PREG_W-1:0]    fl_init_val;
    reg [PREG_W-1:0]    rat_init_val;

    always @(posedge clk) begin
        if (rst) begin
            for (i = 0; i < NUM_AREGS; i = i + 1) begin
                rat_init_val = i[PREG_W-1:0];
                rat_q[i * PREG_W +: PREG_W]  <= rat_init_val;
                rrat_q[i * PREG_W +: PREG_W] <= rat_init_val;
            end
            for (i = 0; i < FL_SIZE; i = i + 1) begin
                fl_init_val = i[PREG_W-1:0] + NUM_AREGS_V;
                fl_flat_q[i * PREG_W +: PREG_W] <= fl_init_val;
            end
            fl_head_q              <= {FL_PTR_W{1'b0}};
            fl_tail_q              <= FL_SIZE_V;
            ckpt_used_q            <= {NUM_CKPTS{1'b0}};
            ckpt_rat_flat_q        <= {(NUM_CKPTS*RAT_W){1'b0}};
            ckpt_fl_head_flat_q    <= {(NUM_CKPTS*FL_PTR_W){1'b0}};
            ckpt_saved_used_flat_q <= {(NUM_CKPTS*NUM_CKPTS){1'b0}};
        end else begin
            // 1. Committed RRAT always advances strictly in order.
            rrat_q <= rrat_next;

            // 2. Fallback flush: restore RAT from committed RRAT and rebuild Free List.
            if (flush_all_i) begin
                rat_q                  <= rrat_next;
                ckpt_used_q            <= {NUM_CKPTS{1'b0}};
                ckpt_saved_used_flat_q <= {(NUM_CKPTS*NUM_CKPTS){1'b0}};

                in_rrat = {NUM_PREGS{1'b0}};
                for (i = 0; i < NUM_AREGS; i = i + 1) begin
                    in_rrat[rrat_next[i * PREG_W +: PREG_W]] = 1'b1;
                end

                w = 0;
                for (p = 0; p < NUM_PREGS; p = p + 1) begin
                    if (!in_rrat[p]) begin
                        p_val = p[PREG_W-1:0];
                        fl_flat_q[w * PREG_W +: PREG_W] <= p_val;
                        w = w + 1;
                    end
                end
                fl_head_q <= {FL_PTR_W{1'b0}};
                fl_tail_q <= FL_SIZE_V;
            end else begin
                // Reclaim committed old physical registers into Free List tail
                // (applies atomically even if recover_valid_i is asserted).
                if (cmt0_free)
                    fl_flat_q[fl_tail_idx0 * PREG_W +: PREG_W] <= cmt0_old_pd_i;
                if (cmt1_free)
                    fl_flat_q[fl_tail_idx1 * PREG_W +: PREG_W] <= cmt1_old_pd_i;
                fl_tail_q <= fl_tail_next;

                // Clear any checkpoints retired on commit from saved-used masks
                // so later reuse of a freed checkpoint ID never leaks on rollback.
                for (k = 0; k < NUM_CKPTS; k = k + 1) begin
                    ckpt_saved_used_flat_q[k * NUM_CKPTS +: NUM_CKPTS] <=
                        ckpt_saved_used_flat_q[k * NUM_CKPTS +: NUM_CKPTS] & ~cmt_free_ckpt_mask;
                end

                if (recover_valid_i) begin
                    // 3. 1-cycle branch misprediction recovery (overrides dispatch).
                    rat_q       <= rec_rat;
                    fl_head_q   <= rec_fl_head;
                    ckpt_used_q <= ckpt_used_after_cmt & rec_saved_used;
                end else if (dispatch_ok_i) begin
                    // 4. Normal 2-wide rename commit & intra-bundle checkpoint capture.
                    rat_q       <= rat_after_1;
                    fl_head_q   <= fl_head_after_1;
                    ckpt_used_q <= ckpt_used_after_cmt | alloc0_ckpt_mask | alloc1_ckpt_mask;

                    // Lane 0 branch snapshots state AFTER lane 0, BEFORE lane 1.
                    if (need_ckpt0) begin
                        ckpt_rat_flat_q[ckpt_id_0_r * RAT_W +: RAT_W]                   <= rat_after_0;
                        ckpt_fl_head_flat_q[ckpt_id_0_r * FL_PTR_W +: FL_PTR_W]         <= fl_head_after_0;
                        ckpt_saved_used_flat_q[ckpt_id_0_r * NUM_CKPTS +: NUM_CKPTS]    <= ckpt_used_after_cmt | alloc0_ckpt_mask;
                    end

                    // Lane 1 branch snapshots state AFTER lane 1.
                    if (need_ckpt1) begin
                        ckpt_rat_flat_q[ckpt_id_1_r * RAT_W +: RAT_W]                   <= rat_after_1;
                        ckpt_fl_head_flat_q[ckpt_id_1_r * FL_PTR_W +: FL_PTR_W]         <= fl_head_after_1;
                        ckpt_saved_used_flat_q[ckpt_id_1_r * NUM_CKPTS +: NUM_CKPTS]    <= ckpt_used_after_cmt | alloc0_ckpt_mask | alloc1_ckpt_mask;
                    end
                end else begin
                    // No dispatch, no recovery: apply commit checkpoint releases only.
                    ckpt_used_q <= ckpt_used_after_cmt;
                end
            end
        end
    end

endmodule
