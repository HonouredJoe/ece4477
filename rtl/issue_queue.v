// =============================================================================
// File: rtl/issue_queue.v
// Owner: Member 6 (Branch: feat/m6-ooo-sched-lsq)
// Description:
//   Policy C Out-of-Order Issue Queue (IQ_SIZE = 8 or 16, default 16).
//   - 2-wide dispatch from Rename stage (accepts uop + ps1/ps2/pd + rob_idx +
//     lsq_idx + ckpt_id; initial readiness taken from prf_ready_vec_i, which
//     already includes Member 5's same-cycle CDB wakeup bypass, plus intra-
//     bundle masking when lane 0 allocates a physical destination read by
//     lane 1).
//   - Only FU_INT, FU_BR, FU_FP, and FU_LSU enter the IQ (NOP and HALT do not
//     consume IQ slots).
//   - Wakeup: snoops all NUM_CDB CDB channels every posedge clk to mark waiting
//     source physical registers ready. Registered wakeup keeps the critical
//     select->PRF->ALU->CDB path strictly loop-free with 1-cycle back-to-back
//     integer latency.
//   - Select (Oldest-First by circular distance from rob_head_i): selects up to
//       * NUM_INT_ALU ready Integer/Branch ops (NUM_INT_ALU = 1, 2, or 4),
//       * 1 ready FP op,
//       * 1 ready LSU op (address generation / store data readiness).
//   - Recovery: on recover_valid_i, squashes all entries younger than
//     recover_rob_idx_i (relative to rob_head_i); flush_all_i clears all.
//   - CRITICAL: R0 IS WRITABLE — always gate on rs1_valid/rs2_valid/rd_valid,
//     never test reg != 0.
//
// STATUS: IMPLEMENTED — LOCKED PORT LIST PRESERVED.
// =============================================================================

`include "cpu_defs.vh"

module issue_queue #(
    parameter IQ_SIZE     = 16,
    parameter ROB_SIZE    = 32,
    parameter NUM_INT_ALU = 2,
    parameter NUM_PREGS   = `MAX_PREGS,
    parameter NUM_CDB     = NUM_INT_ALU + 2
) (
    input  wire                             clk,
    input  wire                             rst,

    // Recovery / flush control
    input  wire                             flush_all_i,
    input  wire                             recover_valid_i,
    input  wire [`ROB_IDX_W-1:0]            recover_rob_idx_i,
    input  wire [`ROB_IDX_W-1:0]            rob_head_i,

    // Ready vector from PRF (for initial operand readiness at dispatch)
    input  wire [NUM_PREGS-1:0]             prf_ready_vec_i,

    // CDB wakeup broadcast bus
    input  wire [NUM_CDB*`CDB_W-1:0]        cdb_flat_i,

    // 2-wide dispatch inputs (committed when dispatch_ok_i == 1)
    input  wire                             dispatch_ok_i,
    input  wire [`UOP_W-1:0]                disp0_uop_i,
    input  wire [`PREG_W-1:0]               disp0_ps1_i,
    input  wire [`PREG_W-1:0]               disp0_ps2_i,
    input  wire [`PREG_W-1:0]               disp0_pd_i,
    input  wire [`ROB_IDX_W-1:0]            disp0_rob_idx_i,
    input  wire [`LSQ_IDX_W-1:0]            disp0_lsq_idx_i,
    input  wire [`CKPT_IDX_W-1:0]           disp0_ckpt_id_i,

    input  wire [`UOP_W-1:0]                disp1_uop_i,
    input  wire [`PREG_W-1:0]               disp1_ps1_i,
    input  wire [`PREG_W-1:0]               disp1_ps2_i,
    input  wire [`PREG_W-1:0]               disp1_pd_i,
    input  wire [`ROB_IDX_W-1:0]            disp1_rob_idx_i,
    input  wire [`LSQ_IDX_W-1:0]            disp1_lsq_idx_i,
    input  wire [`CKPT_IDX_W-1:0]           disp1_ckpt_id_i,

    // Structural stall (cannot fit incoming bundle)
    output wire                             iq_full_o,

    // Issued Integer / Branch ops (up to NUM_INT_ALU, flattened)
    output wire [NUM_INT_ALU-1:0]           iss_int_valid_o,
    output wire [NUM_INT_ALU*`UOP_W-1:0]    iss_int_uop_flat_o,
    output wire [NUM_INT_ALU*`PREG_W-1:0]   iss_int_ps1_flat_o,
    output wire [NUM_INT_ALU*`PREG_W-1:0]   iss_int_ps2_flat_o,
    output wire [NUM_INT_ALU*`PREG_W-1:0]   iss_int_pd_flat_o,
    output wire [NUM_INT_ALU*`ROB_IDX_W-1:0] iss_int_rob_flat_o,
    output wire [NUM_INT_ALU*`CKPT_IDX_W-1:0] iss_int_ckpt_flat_o,

    // Issued FP op (up to 1)
    output wire                             iss_fp_valid_o,
    output wire [`UOP_W-1:0]                iss_fp_uop_o,
    output wire [`PREG_W-1:0]               iss_fp_ps1_o,
    output wire [`PREG_W-1:0]               iss_fp_ps2_o,
    output wire [`PREG_W-1:0]               iss_fp_pd_o,
    output wire [`ROB_IDX_W-1:0]            iss_fp_rob_idx_o,

    // Issued LSU op (up to 1)
    output wire                             iss_lsu_valid_o,
    output wire [`UOP_W-1:0]                iss_lsu_uop_o,
    output wire [`PREG_W-1:0]               iss_lsu_ps1_o,
    output wire [`PREG_W-1:0]               iss_lsu_ps2_o,
    output wire [`PREG_W-1:0]               iss_lsu_pd_o,
    output wire [`ROB_IDX_W-1:0]            iss_lsu_rob_idx_o,
    output wire [`LSQ_IDX_W-1:0]            iss_lsu_lsq_idx_o
);

    // -------------------------------------------------------------------------
    // Local Parameters (strict Verilog-2005, power-of-2 ROB_SIZE = 16 or 32)
    // -------------------------------------------------------------------------
    localparam UOP_W      = `UOP_W;
    localparam PREG_W     = `PREG_W;
    localparam ROB_IDX_W  = `ROB_IDX_W;
    localparam LSQ_IDX_W  = `LSQ_IDX_W;
    localparam CKPT_IDX_W = `CKPT_IDX_W;
    localparam CNT_W      = `IQ_IDX_W + 1;

    localparam [ROB_IDX_W-1:0] ROB_MASK  = ROB_SIZE - 1;
    localparam [CNT_W-1:0]     IQ_SIZE_V = IQ_SIZE;

    // -------------------------------------------------------------------------
    // Issue Queue Storage (packed vectors for reliable always @* sensitivity)
    // -------------------------------------------------------------------------
    reg [IQ_SIZE-1:0]            iq_valid_q;
    reg [IQ_SIZE*UOP_W-1:0]      iq_uop_q;
    reg [IQ_SIZE*PREG_W-1:0]     iq_ps1_q;
    reg [IQ_SIZE*PREG_W-1:0]     iq_ps2_q;
    reg [IQ_SIZE*PREG_W-1:0]     iq_pd_q;
    reg [IQ_SIZE-1:0]            iq_rdy1_q;
    reg [IQ_SIZE-1:0]            iq_rdy2_q;
    reg [IQ_SIZE*ROB_IDX_W-1:0]  iq_rob_idx_q;
    reg [IQ_SIZE*LSQ_IDX_W-1:0]  iq_lsq_idx_q;
    reg [IQ_SIZE*CKPT_IDX_W-1:0] iq_ckpt_id_q;

    // -------------------------------------------------------------------------
    // Dispatch Eligibility, Free-Slot Allocation, and Full Check
    // -------------------------------------------------------------------------
    wire [`FU_W-1:0] disp0_fu = disp0_uop_i[`UOP_FU_RNG];
    wire [`FU_W-1:0] disp1_fu = disp1_uop_i[`UOP_FU_RNG];

    wire need_iq0 = disp0_uop_i[`UOP_VALID_BIT] &&
                    ((disp0_fu == `FU_INT) || (disp0_fu == `FU_BR) ||
                     (disp0_fu == `FU_FP)  || (disp0_fu == `FU_LSU));
    wire need_iq1 = disp1_uop_i[`UOP_VALID_BIT] &&
                    ((disp1_fu == `FU_INT) || (disp1_fu == `FU_BR) ||
                     (disp1_fu == `FU_FP)  || (disp1_fu == `FU_LSU));

    wire disp0_allocs_pd = need_iq0 && disp0_uop_i[`UOP_RD_VALID_BIT];

    // Initial operand readiness at dispatch (prf_ready_vec_i includes same-cycle
    // CDB wakeup bypass; lane 1 also masks a freshly allocated pd0 from lane 0
    // because prf.ready_q[pd0] is cleared on posedge clk).
    wire disp0_rdy1 = !disp0_uop_i[`UOP_RS1_VALID_BIT] || prf_ready_vec_i[disp0_ps1_i];
    wire disp0_rdy2 = !disp0_uop_i[`UOP_RS2_VALID_BIT] || prf_ready_vec_i[disp0_ps2_i];

    wire disp1_rdy1 = !disp1_uop_i[`UOP_RS1_VALID_BIT] ||
                      (prf_ready_vec_i[disp1_ps1_i] &&
                       !(disp0_allocs_pd && (disp1_ps1_i == disp0_pd_i)));
    wire disp1_rdy2 = !disp1_uop_i[`UOP_RS2_VALID_BIT] ||
                      (prf_ready_vec_i[disp1_ps2_i] &&
                       !(disp0_allocs_pd && (disp1_ps2_i == disp0_pd_i)));

    reg [CNT_W-1:0] free_slots_r;
    reg             found_free0_r;
    reg             found_free1_r;
    integer         free_idx0_r;
    integer         free_idx1_r;
    integer         fi;

    always @* begin
        free_slots_r  = {CNT_W{1'b0}};
        found_free0_r = 1'b0;
        found_free1_r = 1'b0;
        free_idx0_r   = 0;
        free_idx1_r   = 0;
        for (fi = 0; fi < IQ_SIZE; fi = fi + 1) begin
            if (!iq_valid_q[fi]) begin
                free_slots_r = free_slots_r + {{(CNT_W-1){1'b0}}, 1'b1};
                if (!found_free0_r) begin
                    found_free0_r = 1'b1;
                    free_idx0_r   = fi;
                end else if (!found_free1_r) begin
                    found_free1_r = 1'b1;
                    free_idx1_r   = fi;
                end
            end
        end
    end

    wire [1:0] need_total = {1'b0, need_iq0} + {1'b0, need_iq1};
    assign iq_full_o = (free_slots_r < {{(CNT_W-2){1'b0}}, need_total});

    // -------------------------------------------------------------------------
    // Oldest-First Select (purely combinational from registered IQ state)
    // -------------------------------------------------------------------------
    reg [IQ_SIZE-1:0]                picked_mask_r;

    reg [NUM_INT_ALU-1:0]            iss_int_valid_r;
    reg [NUM_INT_ALU*UOP_W-1:0]      iss_int_uop_flat_r;
    reg [NUM_INT_ALU*PREG_W-1:0]     iss_int_ps1_flat_r;
    reg [NUM_INT_ALU*PREG_W-1:0]     iss_int_ps2_flat_r;
    reg [NUM_INT_ALU*PREG_W-1:0]     iss_int_pd_flat_r;
    reg [NUM_INT_ALU*ROB_IDX_W-1:0]  iss_int_rob_flat_r;
    reg [NUM_INT_ALU*CKPT_IDX_W-1:0] iss_int_ckpt_flat_r;

    reg                              iss_fp_valid_r;
    reg [UOP_W-1:0]                  iss_fp_uop_r;
    reg [PREG_W-1:0]                 iss_fp_ps1_r;
    reg [PREG_W-1:0]                 iss_fp_ps2_r;
    reg [PREG_W-1:0]                 iss_fp_pd_r;
    reg [ROB_IDX_W-1:0]              iss_fp_rob_idx_r;

    reg                              iss_lsu_valid_r;
    reg [UOP_W-1:0]                  iss_lsu_uop_r;
    reg [PREG_W-1:0]                 iss_lsu_ps1_r;
    reg [PREG_W-1:0]                 iss_lsu_ps2_r;
    reg [PREG_W-1:0]                 iss_lsu_pd_r;
    reg [ROB_IDX_W-1:0]              iss_lsu_rob_idx_r;
    reg [LSQ_IDX_W-1:0]              iss_lsu_lsq_idx_r;

    integer         lane;
    integer         e;
    integer         best_idx;
    reg             best_found;
    reg [ROB_IDX_W:0] best_age;
    reg [ROB_IDX_W-1:0] entry_rob;
    reg [ROB_IDX_W-1:0] entry_age;
    reg [UOP_W-1:0] entry_uop;
    reg [`FU_W-1:0] entry_fu;

    always @* begin
        picked_mask_r       = {IQ_SIZE{1'b0}};

        iss_int_valid_r     = {NUM_INT_ALU{1'b0}};
        iss_int_uop_flat_r  = {(NUM_INT_ALU*UOP_W){1'b0}};
        iss_int_ps1_flat_r  = {(NUM_INT_ALU*PREG_W){1'b0}};
        iss_int_ps2_flat_r  = {(NUM_INT_ALU*PREG_W){1'b0}};
        iss_int_pd_flat_r   = {(NUM_INT_ALU*PREG_W){1'b0}};
        iss_int_rob_flat_r  = {(NUM_INT_ALU*ROB_IDX_W){1'b0}};
        iss_int_ckpt_flat_r = {(NUM_INT_ALU*CKPT_IDX_W){1'b0}};

        iss_fp_valid_r      = 1'b0;
        iss_fp_uop_r        = {UOP_W{1'b0}};
        iss_fp_ps1_r        = {PREG_W{1'b0}};
        iss_fp_ps2_r        = {PREG_W{1'b0}};
        iss_fp_pd_r         = {PREG_W{1'b0}};
        iss_fp_rob_idx_r    = {ROB_IDX_W{1'b0}};

        iss_lsu_valid_r     = 1'b0;
        iss_lsu_uop_r       = {UOP_W{1'b0}};
        iss_lsu_ps1_r       = {PREG_W{1'b0}};
        iss_lsu_ps2_r       = {PREG_W{1'b0}};
        iss_lsu_pd_r        = {PREG_W{1'b0}};
        iss_lsu_rob_idx_r   = {ROB_IDX_W{1'b0}};
        iss_lsu_lsq_idx_r   = {LSQ_IDX_W{1'b0}};

        // Initialize temps to avoid latch inference warnings
        best_idx   = 0;
        best_found = 1'b0;
        best_age   = {(ROB_IDX_W+1){1'b1}};
        entry_rob  = {ROB_IDX_W{1'b0}};
        entry_age  = {ROB_IDX_W{1'b0}};
        entry_uop  = {UOP_W{1'b0}};
        entry_fu   = {`FU_W{1'b0}};

        // 1. Select up to NUM_INT_ALU oldest ready INT / BR ops
        for (lane = 0; lane < NUM_INT_ALU; lane = lane + 1) begin
            best_found = 1'b0;
            best_idx   = 0;
            best_age   = {(ROB_IDX_W+1){1'b1}};

            for (e = 0; e < IQ_SIZE; e = e + 1) begin
                if (iq_valid_q[e] && !picked_mask_r[e] && iq_rdy1_q[e] && iq_rdy2_q[e]) begin
                    entry_uop = iq_uop_q[e*UOP_W +: UOP_W];
                    entry_fu  = entry_uop[`UOP_FU_RNG];
                    if ((entry_fu == `FU_INT) || (entry_fu == `FU_BR)) begin
                        entry_rob = iq_rob_idx_q[e*ROB_IDX_W +: ROB_IDX_W];
                        entry_age = (entry_rob - rob_head_i) & ROB_MASK;
                        if (!best_found || ({1'b0, entry_age} < best_age)) begin
                            best_found = 1'b1;
                            best_idx   = e;
                            best_age   = {1'b0, entry_age};
                        end
                    end
                end
            end

            if (best_found) begin
                picked_mask_r[best_idx]                              = 1'b1;
                iss_int_valid_r[lane]                                = 1'b1;
                iss_int_uop_flat_r[lane*UOP_W +: UOP_W]              = iq_uop_q[best_idx*UOP_W +: UOP_W];
                iss_int_ps1_flat_r[lane*PREG_W +: PREG_W]            = iq_ps1_q[best_idx*PREG_W +: PREG_W];
                iss_int_ps2_flat_r[lane*PREG_W +: PREG_W]            = iq_ps2_q[best_idx*PREG_W +: PREG_W];
                iss_int_pd_flat_r[lane*PREG_W +: PREG_W]             = iq_pd_q[best_idx*PREG_W +: PREG_W];
                iss_int_rob_flat_r[lane*ROB_IDX_W +: ROB_IDX_W]      = iq_rob_idx_q[best_idx*ROB_IDX_W +: ROB_IDX_W];
                iss_int_ckpt_flat_r[lane*CKPT_IDX_W +: CKPT_IDX_W]   = iq_ckpt_id_q[best_idx*CKPT_IDX_W +: CKPT_IDX_W];
            end
        end

        // 2. Select oldest ready FP op
        best_found = 1'b0;
        best_idx   = 0;
        best_age   = {(ROB_IDX_W+1){1'b1}};
        for (e = 0; e < IQ_SIZE; e = e + 1) begin
            if (iq_valid_q[e] && !picked_mask_r[e] && iq_rdy1_q[e] && iq_rdy2_q[e]) begin
                entry_uop = iq_uop_q[e*UOP_W +: UOP_W];
                entry_fu  = entry_uop[`UOP_FU_RNG];
                if (entry_fu == `FU_FP) begin
                    entry_rob = iq_rob_idx_q[e*ROB_IDX_W +: ROB_IDX_W];
                    entry_age = (entry_rob - rob_head_i) & ROB_MASK;
                    if (!best_found || ({1'b0, entry_age} < best_age)) begin
                        best_found = 1'b1;
                        best_idx   = e;
                        best_age   = {1'b0, entry_age};
                    end
                end
            end
        end
        if (best_found) begin
            picked_mask_r[best_idx] = 1'b1;
            iss_fp_valid_r          = 1'b1;
            iss_fp_uop_r            = iq_uop_q[best_idx*UOP_W +: UOP_W];
            iss_fp_ps1_r            = iq_ps1_q[best_idx*PREG_W +: PREG_W];
            iss_fp_ps2_r            = iq_ps2_q[best_idx*PREG_W +: PREG_W];
            iss_fp_pd_r             = iq_pd_q[best_idx*PREG_W +: PREG_W];
            iss_fp_rob_idx_r        = iq_rob_idx_q[best_idx*ROB_IDX_W +: ROB_IDX_W];
        end

        // 3. Select oldest ready LSU op
        best_found = 1'b0;
        best_idx   = 0;
        best_age   = {(ROB_IDX_W+1){1'b1}};
        for (e = 0; e < IQ_SIZE; e = e + 1) begin
            if (iq_valid_q[e] && !picked_mask_r[e] && iq_rdy1_q[e] && iq_rdy2_q[e]) begin
                entry_uop = iq_uop_q[e*UOP_W +: UOP_W];
                entry_fu  = entry_uop[`UOP_FU_RNG];
                if (entry_fu == `FU_LSU) begin
                    entry_rob = iq_rob_idx_q[e*ROB_IDX_W +: ROB_IDX_W];
                    entry_age = (entry_rob - rob_head_i) & ROB_MASK;
                    if (!best_found || ({1'b0, entry_age} < best_age)) begin
                        best_found = 1'b1;
                        best_idx   = e;
                        best_age   = {1'b0, entry_age};
                    end
                end
            end
        end
        if (best_found) begin
            picked_mask_r[best_idx] = 1'b1;
            iss_lsu_valid_r         = 1'b1;
            iss_lsu_uop_r           = iq_uop_q[best_idx*UOP_W +: UOP_W];
            iss_lsu_ps1_r           = iq_ps1_q[best_idx*PREG_W +: PREG_W];
            iss_lsu_ps2_r           = iq_ps2_q[best_idx*PREG_W +: PREG_W];
            iss_lsu_pd_r            = iq_pd_q[best_idx*PREG_W +: PREG_W];
            iss_lsu_rob_idx_r       = iq_rob_idx_q[best_idx*ROB_IDX_W +: ROB_IDX_W];
            iss_lsu_lsq_idx_r       = iq_lsq_idx_q[best_idx*LSQ_IDX_W +: LSQ_IDX_W];
        end
    end

    assign iss_int_valid_o     = iss_int_valid_r;
    assign iss_int_uop_flat_o  = iss_int_uop_flat_r;
    assign iss_int_ps1_flat_o  = iss_int_ps1_flat_r;
    assign iss_int_ps2_flat_o  = iss_int_ps2_flat_r;
    assign iss_int_pd_flat_o   = iss_int_pd_flat_r;
    assign iss_int_rob_flat_o  = iss_int_rob_flat_r;
    assign iss_int_ckpt_flat_o = iss_int_ckpt_flat_r;

    assign iss_fp_valid_o      = iss_fp_valid_r;
    assign iss_fp_uop_o        = iss_fp_uop_r;
    assign iss_fp_ps1_o        = iss_fp_ps1_r;
    assign iss_fp_ps2_o        = iss_fp_ps2_r;
    assign iss_fp_pd_o         = iss_fp_pd_r;
    assign iss_fp_rob_idx_o    = iss_fp_rob_idx_r;

    assign iss_lsu_valid_o     = iss_lsu_valid_r;
    assign iss_lsu_uop_o       = iss_lsu_uop_r;
    assign iss_lsu_ps1_o       = iss_lsu_ps1_r;
    assign iss_lsu_ps2_o       = iss_lsu_ps2_r;
    assign iss_lsu_pd_o        = iss_lsu_pd_r;
    assign iss_lsu_rob_idx_o   = iss_lsu_rob_idx_r;
    assign iss_lsu_lsq_idx_o   = iss_lsu_lsq_idx_r;

    // -------------------------------------------------------------------------
    // Sequential Update: Wakeup, Issue Free, Recovery Squash & 2-Wide Dispatch
    // -------------------------------------------------------------------------
    wire [ROB_IDX_W-1:0] rec_age = (recover_rob_idx_i - rob_head_i) & ROB_MASK;

    integer         s;
    integer         c;
    integer         slot1_idx;
    reg [`CDB_W-1:0] cdb_pkt;
    reg [PREG_W-1:0] cdb_pd;
    reg [ROB_IDX_W-1:0] s_rob;
    reg [ROB_IDX_W-1:0] s_age;
    reg [PREG_W-1:0]    s_ps1;
    reg [PREG_W-1:0]    s_ps2;
    reg                 w1;
    reg                 w2;

    always @(posedge clk) begin
        if (rst || flush_all_i) begin
            iq_valid_q   <= {IQ_SIZE{1'b0}};
            iq_uop_q     <= {(IQ_SIZE*UOP_W){1'b0}};
            iq_ps1_q     <= {(IQ_SIZE*PREG_W){1'b0}};
            iq_ps2_q     <= {(IQ_SIZE*PREG_W){1'b0}};
            iq_pd_q      <= {(IQ_SIZE*PREG_W){1'b0}};
            iq_rdy1_q    <= {IQ_SIZE{1'b0}};
            iq_rdy2_q    <= {IQ_SIZE{1'b0}};
            iq_rob_idx_q <= {(IQ_SIZE*ROB_IDX_W){1'b0}};
            iq_lsq_idx_q <= {(IQ_SIZE*LSQ_IDX_W){1'b0}};
            iq_ckpt_id_q <= {(IQ_SIZE*CKPT_IDX_W){1'b0}};
        end else begin
            // 1. Update existing valid entries: free issued, squash younger on
            //    recover_valid_i, and apply CDB wakeup to surviving entries.
            for (s = 0; s < IQ_SIZE; s = s + 1) begin
                if (iq_valid_q[s]) begin
                    s_rob = iq_rob_idx_q[s*ROB_IDX_W +: ROB_IDX_W];
                    s_age = (s_rob - rob_head_i) & ROB_MASK;

                    if (picked_mask_r[s] || (recover_valid_i && (s_age > rec_age))) begin
                        iq_valid_q[s] <= 1'b0;
                        iq_rdy1_q[s]  <= 1'b0;
                        iq_rdy2_q[s]  <= 1'b0;
                    end else begin
                        s_ps1 = iq_ps1_q[s*PREG_W +: PREG_W];
                        s_ps2 = iq_ps2_q[s*PREG_W +: PREG_W];
                        w1    = iq_rdy1_q[s];
                        w2    = iq_rdy2_q[s];

                        for (c = 0; c < NUM_CDB; c = c + 1) begin
                            cdb_pkt = cdb_flat_i[c*`CDB_W +: `CDB_W];
                            if (cdb_pkt[`CDB_VALID_BIT] && cdb_pkt[`CDB_RD_VALID_BIT]) begin
                                cdb_pd = cdb_pkt[`CDB_PD_RNG];
                                if (cdb_pd == s_ps1) w1 = 1'b1;
                                if (cdb_pd == s_ps2) w2 = 1'b1;
                            end
                        end

                        iq_rdy1_q[s] <= w1;
                        iq_rdy2_q[s] <= w2;
                    end
                end
            end

            // 2. Dispatch up to 2 new entries (blocked during recovery).
            if (dispatch_ok_i && !recover_valid_i) begin
                if (need_iq0) begin
                    iq_valid_q[free_idx0_r]                            <= 1'b1;
                    iq_uop_q[free_idx0_r*UOP_W +: UOP_W]               <= disp0_uop_i;
                    iq_ps1_q[free_idx0_r*PREG_W +: PREG_W]             <= disp0_ps1_i;
                    iq_ps2_q[free_idx0_r*PREG_W +: PREG_W]             <= disp0_ps2_i;
                    iq_pd_q[free_idx0_r*PREG_W +: PREG_W]              <= disp0_pd_i;
                    iq_rdy1_q[free_idx0_r]                             <= disp0_rdy1;
                    iq_rdy2_q[free_idx0_r]                             <= disp0_rdy2;
                    iq_rob_idx_q[free_idx0_r*ROB_IDX_W +: ROB_IDX_W]   <= disp0_rob_idx_i;
                    iq_lsq_idx_q[free_idx0_r*LSQ_IDX_W +: LSQ_IDX_W]   <= disp0_lsq_idx_i;
                    iq_ckpt_id_q[free_idx0_r*CKPT_IDX_W +: CKPT_IDX_W] <= disp0_ckpt_id_i;
                end

                if (need_iq1) begin
                    slot1_idx = need_iq0 ? free_idx1_r : free_idx0_r;
                    iq_valid_q[slot1_idx]                            <= 1'b1;
                    iq_uop_q[slot1_idx*UOP_W +: UOP_W]               <= disp1_uop_i;
                    iq_ps1_q[slot1_idx*PREG_W +: PREG_W]             <= disp1_ps1_i;
                    iq_ps2_q[slot1_idx*PREG_W +: PREG_W]             <= disp1_ps2_i;
                    iq_pd_q[slot1_idx*PREG_W +: PREG_W]              <= disp1_pd_i;
                    iq_rdy1_q[slot1_idx]                             <= disp1_rdy1;
                    iq_rdy2_q[slot1_idx]                             <= disp1_rdy2;
                    iq_rob_idx_q[slot1_idx*ROB_IDX_W +: ROB_IDX_W]   <= disp1_rob_idx_i;
                    iq_lsq_idx_q[slot1_idx*LSQ_IDX_W +: LSQ_IDX_W]   <= disp1_lsq_idx_i;
                    iq_ckpt_id_q[slot1_idx*CKPT_IDX_W +: CKPT_IDX_W] <= disp1_ckpt_id_i;
                end
            end
        end
    end

endmodule
