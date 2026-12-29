// =============================================================================
// File: rtl/perf_counters.v
// Owner: Member 1 (Branch: feat/m1-frontend)
// Description:
//   Hardware Performance Counter Bank.
//   Counts the 8 mandatory architectural metrics while !halted_i (freezes all
//   counters permanently once halted_i == 1 until next synchronous active-high
//   rst):
//     1. total_cycles_o         - Total active execution cycles
//     2. committed_insts_o      - Total retired instructions (+0/+1/+2 per cycle)
//     3. stall_data_cycles_o    - Cycles stalled due to data hazards
//     4. stall_struct_cycles_o  - Cycles stalled due to structural hazards
//     5. stall_branch_cycles_o  - Cycles lost to branch mispredict / control
//     6. fu_int_active_cycles_o - Cycles with >=1 Integer ALU active
//     7. fu_fp_active_cycles_o  - Cycles with FP ALU active
//     8. fu_lsu_active_cycles_o - Cycles with LSU active
//
// STATUS: IMPLEMENTED — LOCKED PORT LIST PRESERVED.
// =============================================================================

`include "cpu_defs.vh"

module perf_counters (
    input  wire        clk,
    input  wire        rst,
    input  wire        halted_i,

    input  wire [1:0]  commit_cnt_i,
    input  wire        stall_data_i,
    input  wire        stall_struct_i,
    input  wire        stall_branch_i,
    input  wire        fu_int_active_i,
    input  wire        fu_fp_active_i,
    input  wire        fu_lsu_active_i,

    output wire [31:0] total_cycles_o,
    output wire [31:0] committed_insts_o,
    output wire [31:0] stall_data_cycles_o,
    output wire [31:0] stall_struct_cycles_o,
    output wire [31:0] stall_branch_cycles_o,
    output wire [31:0] fu_int_active_cycles_o,
    output wire [31:0] fu_fp_active_cycles_o,
    output wire [31:0] fu_lsu_active_cycles_o
);

    // -------------------------------------------------------------------------
    // Counter Registers & Permanent Freeze Latch
    // -------------------------------------------------------------------------
    reg        frozen_q;
    reg [31:0] total_cycles_q;
    reg [31:0] committed_insts_q;
    reg [31:0] stall_data_cycles_q;
    reg [31:0] stall_struct_cycles_q;
    reg [31:0] stall_branch_cycles_q;
    reg [31:0] fu_int_active_cycles_q;
    reg [31:0] fu_fp_active_cycles_q;
    reg [31:0] fu_lsu_active_cycles_q;

    always @(posedge clk) begin
        if (rst) begin
            frozen_q               <= 1'b0;
            total_cycles_q         <= 32'd0;
            committed_insts_q      <= 32'd0;
            stall_data_cycles_q    <= 32'd0;
            stall_struct_cycles_q  <= 32'd0;
            stall_branch_cycles_q  <= 32'd0;
            fu_int_active_cycles_q <= 32'd0;
            fu_fp_active_cycles_q  <= 32'd0;
            fu_lsu_active_cycles_q <= 32'd0;
        end else if (halted_i || frozen_q) begin
            // Freeze all counters permanently once halted_i is seen until next rst
            frozen_q <= 1'b1;
        end else begin
            total_cycles_q         <= total_cycles_q         + 32'd1;
            committed_insts_q      <= committed_insts_q      + {30'd0, commit_cnt_i};
            stall_data_cycles_q    <= stall_data_cycles_q    + {31'd0, stall_data_i};
            stall_struct_cycles_q  <= stall_struct_cycles_q  + {31'd0, stall_struct_i};
            stall_branch_cycles_q  <= stall_branch_cycles_q  + {31'd0, stall_branch_i};
            fu_int_active_cycles_q <= fu_int_active_cycles_q + {31'd0, fu_int_active_i};
            fu_fp_active_cycles_q  <= fu_fp_active_cycles_q  + {31'd0, fu_fp_active_i};
            fu_lsu_active_cycles_q <= fu_lsu_active_cycles_q + {31'd0, fu_lsu_active_i};
        end
    end

    assign total_cycles_o         = total_cycles_q;
    assign committed_insts_o      = committed_insts_q;
    assign stall_data_cycles_o    = stall_data_cycles_q;
    assign stall_struct_cycles_o  = stall_struct_cycles_q;
    assign stall_branch_cycles_o  = stall_branch_cycles_q;
    assign fu_int_active_cycles_o = fu_int_active_cycles_q;
    assign fu_fp_active_cycles_o  = fu_fp_active_cycles_q;
    assign fu_lsu_active_cycles_o = fu_lsu_active_cycles_q;

endmodule
