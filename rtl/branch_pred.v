// =============================================================================
// File: rtl/branch_pred.v
// Owner: Member 1 (Branch: feat/m1-frontend)
// Description:
//   Branch predictor for 1-way / 2-way superscalar fetch frontend.
//   Supports BP_MODE:
//     0 (`BP_ALWAYS_NT):   Always predict not-taken for conditional branches;
//                          unconditional JMP is always predicted taken.
//     1 (`BP_STATIC_BTFN): Backward conditional branches (imm16 < 0) predicted
//                          taken; forward conditional branches predicted
//                          not-taken; unconditional JMP always predicted taken.
//
// STATUS: IMPLEMENTED — LOCKED PORT LIST PRESERVED.
// =============================================================================

`include "cpu_defs.vh"

module branch_pred #(
    parameter BP_MODE = `BP_STATIC_BTFN
) (
    input  wire        clk,
    input  wire        rst,

    // Slot 0 prediction query (combinational from fetched instruction + PC)
    input  wire        valid0_i,
    input  wire [31:0] pc0_i,
    input  wire [31:0] inst0_i,
    output wire        pred_taken0_o,
    output wire [31:0] pred_target0_o,
    output wire        is_ctrl0_o,

    // Slot 1 prediction query (combinational from fetched instruction + PC)
    input  wire        valid1_i,
    input  wire [31:0] pc1_i,
    input  wire [31:0] inst1_i,
    output wire        pred_taken1_o,
    output wire [31:0] pred_target1_o,
    output wire        is_ctrl1_o,

    // Optional branch resolution feedback (for dynamic extensions / stats)
    input  wire        upd_valid_i,
    input  wire [31:0] upd_pc_i,
    input  wire        upd_taken_i,
    input  wire [31:0] upd_target_i
);

    // -------------------------------------------------------------------------
    // Slot 0 Combinational Branch Prediction
    // -------------------------------------------------------------------------
    wire [5:0]  op0          = inst0_i[31:26];
    wire [15:0] imm16_0      = inst0_i[15:0];
    wire [25:0] target26_0   = inst0_i[25:0];
    wire [31:0] fall0        = pc0_i + 32'd4;
    wire [31:0] sext_imm0    = {{16{imm16_0[15]}}, imm16_0};
    wire [31:0] br_target0   = fall0 + (sext_imm0 << 2);
    wire [31:0] jmp_target0  = {4'b0000, target26_0, 2'b00};

    wire        is_jmp0      = (op0 == `OP_JMP);
    wire        is_cond_br0  = (op0 == `OP_BEQ)  || (op0 == `OP_BNE) ||
                               (op0 == `OP_BLT)  || (op0 == `OP_BLE) ||
                               (op0 == `OP_BGEZ);

    reg         pred_taken0_r;
    reg  [31:0] pred_target0_r;
    reg         is_ctrl0_r;

    always @(*) begin
        is_ctrl0_r     = 1'b0;
        pred_taken0_r  = 1'b0;
        pred_target0_r = fall0;

        if (valid0_i) begin
            if (is_jmp0) begin
                is_ctrl0_r     = 1'b1;
                pred_taken0_r  = 1'b1;
                pred_target0_r = jmp_target0;
            end else if (is_cond_br0) begin
                is_ctrl0_r = 1'b1;
                if (BP_MODE == `BP_STATIC_BTFN) begin
                    pred_taken0_r  = imm16_0[15];
                    pred_target0_r = imm16_0[15] ? br_target0 : fall0;
                end else begin
                    pred_taken0_r  = 1'b0;
                    pred_target0_r = fall0;
                end
            end
        end
    end

    assign pred_taken0_o  = pred_taken0_r;
    assign pred_target0_o = pred_target0_r;
    assign is_ctrl0_o     = is_ctrl0_r;

    // -------------------------------------------------------------------------
    // Slot 1 Combinational Branch Prediction
    // -------------------------------------------------------------------------
    wire [5:0]  op1          = inst1_i[31:26];
    wire [15:0] imm16_1      = inst1_i[15:0];
    wire [25:0] target26_1   = inst1_i[25:0];
    wire [31:0] fall1        = pc1_i + 32'd4;
    wire [31:0] sext_imm1    = {{16{imm16_1[15]}}, imm16_1};
    wire [31:0] br_target1   = fall1 + (sext_imm1 << 2);
    wire [31:0] jmp_target1  = {4'b0000, target26_1, 2'b00};

    wire        is_jmp1      = (op1 == `OP_JMP);
    wire        is_cond_br1  = (op1 == `OP_BEQ)  || (op1 == `OP_BNE) ||
                               (op1 == `OP_BLT)  || (op1 == `OP_BLE) ||
                               (op1 == `OP_BGEZ);

    reg         pred_taken1_r;
    reg  [31:0] pred_target1_r;
    reg         is_ctrl1_r;

    always @(*) begin
        is_ctrl1_r     = 1'b0;
        pred_taken1_r  = 1'b0;
        pred_target1_r = fall1;

        if (valid1_i) begin
            if (is_jmp1) begin
                is_ctrl1_r     = 1'b1;
                pred_taken1_r  = 1'b1;
                pred_target1_r = jmp_target1;
            end else if (is_cond_br1) begin
                is_ctrl1_r = 1'b1;
                if (BP_MODE == `BP_STATIC_BTFN) begin
                    pred_taken1_r  = imm16_1[15];
                    pred_target1_r = imm16_1[15] ? br_target1 : fall1;
                end else begin
                    pred_taken1_r  = 1'b0;
                    pred_target1_r = fall1;
                end
            end
        end
    end

    assign pred_taken1_o  = pred_taken1_r;
    assign pred_target1_o = pred_target1_r;
    assign is_ctrl1_o     = is_ctrl1_r;

endmodule
