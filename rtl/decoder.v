// =============================================================================
// File: rtl/decoder.v
// Owner: Member 1 (Branch: feat/m1-frontend)
// Description:
//   Purely combinational 32-bit instruction decoder. Instantiated twice in
//   cpu_top (once per fetch lane) to produce packed `UOP_W-bit micro-ops.
//   CRITICAL RULES:
//     - R0 IS WRITABLE: rd_valid MUST be set based solely on opcode (never
//       masked by rd != 0).
//     - rs1 is ALWAYS bits [20:16].
//     - For STORE, BEQ, BNE, BLT, BLE: rs2 is in bits [25:21], rd_valid = 0.
//     - For ADDI, MULI, LOAD: imm is sign-extended imm16 (`SEXT16).
//     - For ANDI, ORI: imm is zero-extended imm16 (`ZEXT16).
//     - For SLL, SRL, SRA: imm is {27'b0, shamt}, use_imm = 1.
//     - For BEQ..BGEZ: imm is precomputed branch target = pc + 4 + (sext(imm16) << 2).
//     - For JMP: imm is {4'b0, target26, 2'b00}.
//
// STATUS: IMPLEMENTED — LOCKED PORT LIST PRESERVED.
// =============================================================================

`include "cpu_defs.vh"

module decoder (
    input  wire                valid_i,
    input  wire [31:0]         pc_i,
    input  wire [31:0]         inst_i,
    input  wire                pred_taken_i,
    input  wire [31:0]         pred_target_i,

    output wire [`UOP_W-1:0]   uop_o,
    output wire                illegal_inst_o
);

    // -------------------------------------------------------------------------
    // Instruction Field Extraction
    // -------------------------------------------------------------------------
    wire [5:0]  opcode     = inst_i[31:26];
    wire [4:0]  rd_f       = inst_i[25:21];
    wire [4:0]  rs1_f      = inst_i[20:16];
    wire [4:0]  rs2_r_f    = inst_i[15:11];
    wire [4:0]  rs2_i_f    = inst_i[25:21];
    wire [4:0]  shamt_f    = inst_i[10:6];
    wire [5:0]  funct_f    = inst_i[5:0];
    wire [15:0] imm16_f    = inst_i[15:0];
    wire [25:0] target26_f = inst_i[25:0];

    wire [31:0] sext_imm16 = {{16{imm16_f[15]}}, imm16_f};
    wire [31:0] zext_imm16 = {16'h0000, imm16_f};
    wire [31:0] br_target  = pc_i + 32'd4 + (sext_imm16 << 2);
    wire [31:0] jmp_target = {4'b0000, target26_f, 2'b00};

    // -------------------------------------------------------------------------
    // Combinational Decode Logic
    // -------------------------------------------------------------------------
    reg [`FU_W-1:0]     fu_type_r;
    reg [`ALU_OP_W-1:0] alu_op_r;
    reg [4:0]           rd_r;
    reg [4:0]           rs1_r;
    reg [4:0]           rs2_r;
    reg                 rd_valid_r;
    reg                 rs1_valid_r;
    reg                 rs2_valid_r;
    reg                 use_imm_r;
    reg [31:0]          imm_r;
    reg                 is_load_r;
    reg                 is_store_r;
    reg                 is_branch_r;
    reg                 is_jump_r;
    reg                 is_fp_r;
    reg                 is_halt_r;
    reg                 illegal_r;

    reg [`UOP_W-1:0]    uop_r;

    always @(*) begin
        fu_type_r   = `FU_NONE;
        alu_op_r    = 4'd0;
        rd_r        = 5'd0;
        rs1_r       = 5'd0;
        rs2_r       = 5'd0;
        rd_valid_r  = 1'b0;
        rs1_valid_r = 1'b0;
        rs2_valid_r = 1'b0;
        use_imm_r   = 1'b0;
        imm_r       = 32'd0;
        is_load_r   = 1'b0;
        is_store_r  = 1'b0;
        is_branch_r = 1'b0;
        is_jump_r   = 1'b0;
        is_fp_r     = 1'b0;
        is_halt_r   = 1'b0;
        illegal_r   = 1'b0;
        uop_r       = {`UOP_W{1'b0}};

        if (valid_i) begin
            case (opcode)
                `OP_NOP: begin
                    fu_type_r = `FU_NONE;
                end

                `OP_ALU_R: begin
                    fu_type_r   = `FU_INT;
                    rd_r        = rd_f;
                    rs1_r       = rs1_f;
                    rs2_r       = rs2_r_f;
                    rd_valid_r  = 1'b1; // R0 is writable: never gate on rd != 0
                    rs1_valid_r = 1'b1;
                    case (funct_f)
                        `FUNCT_ADD: begin
                            alu_op_r    = `INT_OP_ADD;
                            rs2_valid_r = 1'b1;
                        end
                        `FUNCT_SUB: begin
                            alu_op_r    = `INT_OP_SUB;
                            rs2_valid_r = 1'b1;
                        end
                        `FUNCT_AND: begin
                            alu_op_r    = `INT_OP_AND;
                            rs2_valid_r = 1'b1;
                        end
                        `FUNCT_OR: begin
                            alu_op_r    = `INT_OP_OR;
                            rs2_valid_r = 1'b1;
                        end
                        `FUNCT_XOR: begin
                            alu_op_r    = `INT_OP_XOR;
                            rs2_valid_r = 1'b1;
                        end
                        `FUNCT_SLL: begin
                            alu_op_r    = `INT_OP_SLL;
                            rs2_valid_r = 1'b0;
                            use_imm_r   = 1'b1;
                            imm_r       = {27'd0, shamt_f};
                        end
                        `FUNCT_SRL: begin
                            alu_op_r    = `INT_OP_SRL;
                            rs2_valid_r = 1'b0;
                            use_imm_r   = 1'b1;
                            imm_r       = {27'd0, shamt_f};
                        end
                        `FUNCT_SRA: begin
                            alu_op_r    = `INT_OP_SRA;
                            rs2_valid_r = 1'b0;
                            use_imm_r   = 1'b1;
                            imm_r       = {27'd0, shamt_f};
                        end
                        `FUNCT_SLLV: begin
                            alu_op_r    = `INT_OP_SLLV;
                            rs2_valid_r = 1'b1;
                        end
                        `FUNCT_SRLV: begin
                            alu_op_r    = `INT_OP_SRLV;
                            rs2_valid_r = 1'b1;
                        end
                        `FUNCT_MUL: begin
                            alu_op_r    = `INT_OP_MUL;
                            rs2_valid_r = 1'b1;
                        end
                        default: begin
                            illegal_r   = 1'b1;
                            fu_type_r   = `FU_NONE;
                            rd_valid_r  = 1'b0;
                            rs1_valid_r = 1'b0;
                            rs2_valid_r = 1'b0;
                        end
                    endcase
                end

                `OP_FP_R: begin
                    fu_type_r   = `FU_FP;
                    is_fp_r     = 1'b1;
                    rd_r        = rd_f;
                    rs1_r       = rs1_f;
                    rs2_r       = rs2_r_f;
                    rd_valid_r  = 1'b1; // R0 is writable
                    rs1_valid_r = 1'b1;
                    rs2_valid_r = 1'b1;
                    case (funct_f)
                        `FUNCT_FADD: alu_op_r = `FP_OP_ADD;
                        `FUNCT_FSUB: alu_op_r = `FP_OP_SUB;
                        `FUNCT_FMUL: alu_op_r = `FP_OP_MUL;
                        default: begin
                            illegal_r   = 1'b1;
                            fu_type_r   = `FU_NONE;
                            is_fp_r     = 1'b0;
                            rd_valid_r  = 1'b0;
                            rs1_valid_r = 1'b0;
                            rs2_valid_r = 1'b0;
                        end
                    endcase
                end

                `OP_ADDI: begin
                    fu_type_r   = `FU_INT;
                    alu_op_r    = `INT_OP_ADD;
                    rd_r        = rd_f;
                    rs1_r       = rs1_f;
                    rd_valid_r  = 1'b1;
                    rs1_valid_r = 1'b1;
                    rs2_valid_r = 1'b0;
                    use_imm_r   = 1'b1;
                    imm_r       = sext_imm16;
                end

                `OP_MULI: begin
                    fu_type_r   = `FU_INT;
                    alu_op_r    = `INT_OP_MUL;
                    rd_r        = rd_f;
                    rs1_r       = rs1_f;
                    rd_valid_r  = 1'b1;
                    rs1_valid_r = 1'b1;
                    rs2_valid_r = 1'b0;
                    use_imm_r   = 1'b1;
                    imm_r       = sext_imm16;
                end

                `OP_ANDI: begin
                    fu_type_r   = `FU_INT;
                    alu_op_r    = `INT_OP_AND;
                    rd_r        = rd_f;
                    rs1_r       = rs1_f;
                    rd_valid_r  = 1'b1;
                    rs1_valid_r = 1'b1;
                    rs2_valid_r = 1'b0;
                    use_imm_r   = 1'b1;
                    imm_r       = zext_imm16;
                end

                `OP_ORI: begin
                    fu_type_r   = `FU_INT;
                    alu_op_r    = `INT_OP_OR;
                    rd_r        = rd_f;
                    rs1_r       = rs1_f;
                    rd_valid_r  = 1'b1;
                    rs1_valid_r = 1'b1;
                    rs2_valid_r = 1'b0;
                    use_imm_r   = 1'b1;
                    imm_r       = zext_imm16;
                end

                `OP_LOAD: begin
                    fu_type_r   = `FU_LSU;
                    alu_op_r    = `LSU_OP_LOAD;
                    is_load_r   = 1'b1;
                    rd_r        = rd_f;
                    rs1_r       = rs1_f;
                    rd_valid_r  = 1'b1;
                    rs1_valid_r = 1'b1;
                    rs2_valid_r = 1'b0;
                    use_imm_r   = 1'b1;
                    imm_r       = sext_imm16;
                end

                `OP_STORE: begin
                    fu_type_r   = `FU_LSU;
                    alu_op_r    = `LSU_OP_STORE;
                    is_store_r  = 1'b1;
                    rs2_r       = rs2_i_f; // STORE encodes rs2 in [25:21]
                    rs1_r       = rs1_f;
                    rd_valid_r  = 1'b0;
                    rs1_valid_r = 1'b1;
                    rs2_valid_r = 1'b1;
                    use_imm_r   = 1'b1;
                    imm_r       = sext_imm16;
                end

                `OP_BEQ: begin
                    fu_type_r   = `FU_BR;
                    alu_op_r    = `BR_OP_BEQ;
                    is_branch_r = 1'b1;
                    rs2_r       = rs2_i_f; // Conditional branches encode rs2 in [25:21]
                    rs1_r       = rs1_f;
                    rd_valid_r  = 1'b0;
                    rs1_valid_r = 1'b1;
                    rs2_valid_r = 1'b1;
                    imm_r       = br_target;
                end

                `OP_BNE: begin
                    fu_type_r   = `FU_BR;
                    alu_op_r    = `BR_OP_BNE;
                    is_branch_r = 1'b1;
                    rs2_r       = rs2_i_f;
                    rs1_r       = rs1_f;
                    rd_valid_r  = 1'b0;
                    rs1_valid_r = 1'b1;
                    rs2_valid_r = 1'b1;
                    imm_r       = br_target;
                end

                `OP_BLT: begin
                    fu_type_r   = `FU_BR;
                    alu_op_r    = `BR_OP_BLT;
                    is_branch_r = 1'b1;
                    rs2_r       = rs2_i_f;
                    rs1_r       = rs1_f;
                    rd_valid_r  = 1'b0;
                    rs1_valid_r = 1'b1;
                    rs2_valid_r = 1'b1;
                    imm_r       = br_target;
                end

                `OP_BLE: begin
                    fu_type_r   = `FU_BR;
                    alu_op_r    = `BR_OP_BLE;
                    is_branch_r = 1'b1;
                    rs2_r       = rs2_i_f;
                    rs1_r       = rs1_f;
                    rd_valid_r  = 1'b0;
                    rs1_valid_r = 1'b1;
                    rs2_valid_r = 1'b1;
                    imm_r       = br_target;
                end

                `OP_BGEZ: begin
                    fu_type_r   = `FU_BR;
                    alu_op_r    = `BR_OP_BGEZ;
                    is_branch_r = 1'b1;
                    rs1_r       = rs1_f;
                    rd_valid_r  = 1'b0;
                    rs1_valid_r = 1'b1;
                    rs2_valid_r = 1'b0;
                    imm_r       = br_target;
                end

                `OP_JMP: begin
                    fu_type_r   = `FU_BR;
                    alu_op_r    = `BR_OP_JMP;
                    is_jump_r   = 1'b1;
                    rd_valid_r  = 1'b0;
                    rs1_valid_r = 1'b0;
                    rs2_valid_r = 1'b0;
                    imm_r       = jmp_target;
                end

                `OP_HALT: begin
                    fu_type_r   = `FU_SYS;
                    is_halt_r   = 1'b1;
                    rd_valid_r  = 1'b0;
                    rs1_valid_r = 1'b0;
                    rs2_valid_r = 1'b0;
                end

                default: begin
                    illegal_r   = 1'b1;
                    fu_type_r   = `FU_NONE;
                end
            endcase

            // Pack decoded fields into UOP bus (exact bit layout in cpu_defs.vh)
            uop_r[`UOP_VALID_BIT]       = 1'b1;
            uop_r[`UOP_PC_RNG]          = pc_i;
            uop_r[`UOP_FU_RNG]          = fu_type_r;
            uop_r[`UOP_ALU_OP_RNG]      = alu_op_r;
            uop_r[`UOP_RD_RNG]          = rd_r;
            uop_r[`UOP_RS1_RNG]         = rs1_r;
            uop_r[`UOP_RS2_RNG]         = rs2_r;
            uop_r[`UOP_RD_VALID_BIT]    = rd_valid_r;
            uop_r[`UOP_RS1_VALID_BIT]   = rs1_valid_r;
            uop_r[`UOP_RS2_VALID_BIT]   = rs2_valid_r;
            uop_r[`UOP_USE_IMM_BIT]     = use_imm_r;
            uop_r[`UOP_IMM_RNG]         = imm_r;
            uop_r[`UOP_IS_LOAD_BIT]     = is_load_r;
            uop_r[`UOP_IS_STORE_BIT]    = is_store_r;
            uop_r[`UOP_IS_BRANCH_BIT]   = is_branch_r;
            uop_r[`UOP_IS_JUMP_BIT]     = is_jump_r;
            uop_r[`UOP_IS_FP_BIT]       = is_fp_r;
            uop_r[`UOP_IS_HALT_BIT]     = is_halt_r;
            uop_r[`UOP_PRED_TAKEN_BIT]  = pred_taken_i;
            uop_r[`UOP_PRED_TARGET_RNG] = pred_target_i;
        end
    end

    assign uop_o          = uop_r;
    assign illegal_inst_o = illegal_r;

endmodule
