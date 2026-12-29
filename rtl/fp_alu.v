// =============================================================================
// File: rtl/fp_alu.v
// Owner: Member 2 (Branch: feat/m2-exec-mem)
// Description:
//   Parameterized-latency Simplified IEEE-754 Binary32 Floating-Point ALU.
//   - Operations: `FP_OP_ADD (FADD), `FP_OP_SUB (FSUB), `FP_OP_MUL (FMUL).
//   - Numeric Model (MUST match scripts/golden_iss.py bit-for-bit):
//       * Normal binary32 numbers + signed zero (exp == 8'h00 treated as zero).
//       * Round-toward-zero (truncation).
//       * Underflow -> signed zero (`FP_ZERO(sign)).
//       * Overflow  -> max finite (`FP_MAX_FINITE(sign) = {sign,8'hFE,23'h7FFFFF}).
//   - Timing Contract:
//       * FP_LATENCY == 1: 0 internal register stages (combinational pass-through
//         so execute completes in 1 cycle, matching 1-cycle course sheet tables).
//       * FP_LATENCY > 1 (default 3): pipelined with (FP_LATENCY - 1) internal
//         register stages, accepting 1 new op/cycle (fully pipelined).
//       * Opaque tag_i [`TAG_W-1:0] travels alongside the op to tag_o.
//       * Synchronous active-high rst or flush_i clears all internal valid bits.
//
// STATUS: LOCKED STUB — DO NOT MODIFY PORT LIST WITHOUT TEAM APPROVAL.
// =============================================================================

`include "cpu_defs.vh"

module fp_alu #(
    parameter FP_LATENCY = 3
) (
    input  wire                 clk,
    input  wire                 rst,
    input  wire                 flush_i,
    input  wire                 stall_i,

    input  wire                 valid_i,
    input  wire [`ALU_OP_W-1:0] fp_op_i,
    input  wire [31:0]          op_a_i,
    input  wire [31:0]          op_b_i,
    input  wire [`TAG_W-1:0]    tag_i,

    output wire                 valid_o,
    output wire [31:0]          result_o,
    output wire [`TAG_W-1:0]    tag_o
);

    // -------------------------------------------------------------------------
    // Combinational Simplified IEEE-754 Binary32 Execution Core (RTZ)
    // -------------------------------------------------------------------------
    wire        sa     = op_a_i[31];
    wire [7:0]  ea     = op_a_i[30:23];
    wire [22:0] fa     = op_a_i[22:0];

    wire        sb     = op_b_i[31];
    wire [7:0]  eb     = op_b_i[30:23];
    wire [22:0] fb     = op_b_i[22:0];

    wire        a_zero = (ea == 8'h00);
    wire        b_zero = (eb == 8'h00);
    wire [23:0] ma     = a_zero ? 24'd0 : {1'b1, fa};
    wire [23:0] mb     = b_zero ? 24'd0 : {1'b1, fb};

    reg [31:0]        comb_res;
    reg               sb_eff;
    reg               res_sign;
    reg               big_s;
    reg               small_s;
    reg [7:0]         big_e;
    reg [7:0]         small_e;
    reg [7:0]         exp_diff;
    reg [23:0]        big_m;
    reg [23:0]        small_m;
    reg [23:0]        small_aligned;
    reg [24:0]        sum_m;
    reg [23:0]        diff_m;
    reg [23:0]        norm_m;
    reg [22:0]        res_frac;
    reg [4:0]         lzc;
    reg [47:0]        prod;
    reg signed [10:0] exp_sum;
    reg signed [10:0] res_e;

    always @* begin
        comb_res      = 32'h0000_0000;
        sb_eff        = sb;
        res_sign      = 1'b0;
        big_s         = 1'b0;
        small_s       = 1'b0;
        big_e         = 8'd0;
        small_e       = 8'd0;
        exp_diff      = 8'd0;
        big_m         = 24'd0;
        small_m       = 24'd0;
        small_aligned = 24'd0;
        sum_m         = 25'd0;
        diff_m        = 24'd0;
        norm_m        = 24'd0;
        res_frac      = 23'd0;
        lzc           = 5'd0;
        prod          = 48'd0;
        exp_sum       = 11'sd0;
        res_e         = 11'sd0;

        case (fp_op_i)
            `FP_OP_ADD,
            `FP_OP_SUB: begin
                sb_eff = (fp_op_i == `FP_OP_SUB) ? ~sb : sb;

                if (a_zero && b_zero) begin
                    // Only (-0) + (-0) or (-0) - (+0) produces -0; all other
                    // zero-zero combinations (including (-0) - (-0)) return +0.
                    comb_res = `FP_ZERO(sa & sb_eff);
                end else if (a_zero) begin
                    comb_res = (eb == 8'hFF) ? `FP_MAX_FINITE(sb_eff) : {sb_eff, eb, fb};
                end else if (b_zero) begin
                    comb_res = (ea == 8'hFF) ? `FP_MAX_FINITE(sa) : {sa, ea, fa};
                end else begin
                    if ({ea, fa} >= {eb, fb}) begin
                        big_s   = sa;
                        big_e   = ea;
                        big_m   = ma;
                        small_s = sb_eff;
                        small_e = eb;
                        small_m = mb;
                    end else begin
                        big_s   = sb_eff;
                        big_e   = eb;
                        big_m   = mb;
                        small_s = sa;
                        small_e = ea;
                        small_m = ma;
                    end

                    exp_diff      = big_e - small_e;
                    small_aligned = (exp_diff >= 8'd25) ? 24'd0 : (small_m >> exp_diff);

                    if (big_s == small_s) begin
                        sum_m = {1'b0, big_m} + {1'b0, small_aligned};
                        if (sum_m[24]) begin
                            res_frac = sum_m[23:1];
                            res_e    = $signed({3'b000, big_e}) + 11'sd1;
                        end else begin
                            res_frac = sum_m[22:0];
                            res_e    = $signed({3'b000, big_e});
                        end

                        if (res_e <= 11'sd0) begin
                            comb_res = `FP_ZERO(big_s);
                        end else if (res_e >= 11'sd255) begin
                            comb_res = `FP_MAX_FINITE(big_s);
                        end else begin
                            comb_res = {big_s, res_e[7:0], res_frac};
                        end
                    end else begin
                        diff_m = big_m - small_aligned;
                        if (diff_m == 24'd0) begin
                            // Exact cancellation always returns +0.
                            comb_res = 32'h0000_0000;
                        end else begin
                            if      (diff_m[23]) lzc = 5'd0;
                            else if (diff_m[22]) lzc = 5'd1;
                            else if (diff_m[21]) lzc = 5'd2;
                            else if (diff_m[20]) lzc = 5'd3;
                            else if (diff_m[19]) lzc = 5'd4;
                            else if (diff_m[18]) lzc = 5'd5;
                            else if (diff_m[17]) lzc = 5'd6;
                            else if (diff_m[16]) lzc = 5'd7;
                            else if (diff_m[15]) lzc = 5'd8;
                            else if (diff_m[14]) lzc = 5'd9;
                            else if (diff_m[13]) lzc = 5'd10;
                            else if (diff_m[12]) lzc = 5'd11;
                            else if (diff_m[11]) lzc = 5'd12;
                            else if (diff_m[10]) lzc = 5'd13;
                            else if (diff_m[9])  lzc = 5'd14;
                            else if (diff_m[8])  lzc = 5'd15;
                            else if (diff_m[7])  lzc = 5'd16;
                            else if (diff_m[6])  lzc = 5'd17;
                            else if (diff_m[5])  lzc = 5'd18;
                            else if (diff_m[4])  lzc = 5'd19;
                            else if (diff_m[3])  lzc = 5'd20;
                            else if (diff_m[2])  lzc = 5'd21;
                            else if (diff_m[1])  lzc = 5'd22;
                            else                 lzc = 5'd23;

                            norm_m = diff_m << lzc;
                            res_e  = $signed({3'b000, big_e}) - $signed({6'b000000, lzc});

                            if (res_e <= 11'sd0) begin
                                comb_res = `FP_ZERO(big_s);
                            end else if (res_e >= 11'sd255) begin
                                comb_res = `FP_MAX_FINITE(big_s);
                            end else begin
                                comb_res = {big_s, res_e[7:0], norm_m[22:0]};
                            end
                        end
                    end
                end
            end

            `FP_OP_MUL: begin
                res_sign = sa ^ sb;

                if (a_zero || b_zero) begin
                    comb_res = `FP_ZERO(res_sign);
                end else begin
                    prod    = {24'd0, ma} * {24'd0, mb};
                    exp_sum = $signed({3'b000, ea}) + $signed({3'b000, eb}) - 11'sd127;

                    if (prod[47]) begin
                        res_frac = prod[46:24];
                        res_e    = exp_sum + 11'sd1;
                    end else begin
                        res_frac = prod[45:23];
                        res_e    = exp_sum;
                    end

                    if (res_e <= 11'sd0) begin
                        comb_res = `FP_ZERO(res_sign);
                    end else if (res_e >= 11'sd255) begin
                        comb_res = `FP_MAX_FINITE(res_sign);
                    end else begin
                        comb_res = {res_sign, res_e[7:0], res_frac};
                    end
                end
            end

            default: begin
                comb_res = 32'h0000_0000;
            end
        endcase
    end

    // -------------------------------------------------------------------------
    // Parameterized Pipeline Stages
    //   FP_LATENCY <= 1: 0 register stages (combinational EX output)
    //   FP_LATENCY >  1: (FP_LATENCY - 1) internal pipeline register stages
    // -------------------------------------------------------------------------
    generate
        if (FP_LATENCY <= 1) begin : gen_fp_comb
            assign valid_o  = valid_i;
            assign result_o = comb_res;
            assign tag_o    = tag_i;
        end else begin : gen_fp_pipe
            localparam STAGES = FP_LATENCY - 1;

            reg              pipe_valid [0:STAGES-1];
            reg [31:0]       pipe_res   [0:STAGES-1];
            reg [`TAG_W-1:0] pipe_tag   [0:STAGES-1];

            integer s;

            always @(posedge clk) begin
                if (rst || flush_i) begin
                    for (s = 0; s < STAGES; s = s + 1) begin
                        pipe_valid[s] <= 1'b0;
                        pipe_res[s]   <= 32'h0000_0000;
                        pipe_tag[s]   <= {`TAG_W{1'b0}};
                    end
                end else if (!stall_i) begin
                    pipe_valid[0] <= valid_i;
                    pipe_res[0]   <= comb_res;
                    pipe_tag[0]   <= tag_i;
                    for (s = 1; s < STAGES; s = s + 1) begin
                        pipe_valid[s] <= pipe_valid[s-1];
                        pipe_res[s]   <= pipe_res[s-1];
                        pipe_tag[s]   <= pipe_tag[s-1];
                    end
                end
            end

            assign valid_o  = pipe_valid[STAGES-1];
            assign result_o = pipe_res[STAGES-1];
            assign tag_o    = pipe_tag[STAGES-1];
        end
    endgenerate

endmodule
