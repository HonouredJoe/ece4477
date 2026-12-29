// =============================================================================
// File: rtl/cpu_defs.vh
// Project: ECE447 Advanced Computer Architecture (Fall 2026, Nile University)
//          2-Way Superscalar 32-bit RISC Processor (Synthesizable Verilog-2005)
// Description:
//   LOCKED shared architectural definitions, opcodes, funct codes, policy and
//   FU enumerations, decoded micro-op (UOP) bit-packing layout, CDB packing
//   layout, and Verilog-2005 helper macros.
//
// WARNING: DO NOT MODIFY THIS FILE ON FEATURE BRANCHES WITHOUT FULL TEAM
//          APPROVAL AND A COORDINATED PR TO `main`.
// =============================================================================

`ifndef CPU_DEFS_VH
`define CPU_DEFS_VH

// -----------------------------------------------------------------------------
// 1. Core Architectural Widths & Constants
// -----------------------------------------------------------------------------
`define XLEN            32      // Word width (32-bit RISC)
`define AREG_W          5       // Architectural register index width (R0..R31)
`define NUM_AREGS       32      // 32 unified writable regs (R0 IS WRITABLE!)
`define PREG_W          6       // Physical register index width (P0..P63)
`define MAX_PREGS       64      // Default Policy C physical register count
`define ROB_IDX_W       5       // Supports ROB_SIZE up to 32
`define IQ_IDX_W        4       // Supports IQ_SIZE up to 16
`define LSQ_IDX_W       4       // Supports LSQ_SIZE up to 16
`define CKPT_IDX_W      2       // 4-entry branch checkpoint table (0..3)
`define NUM_CKPTS       4       // Number of speculative branch checkpoints
`define MAX_INT_ALU     4       // Max supported Integer ALUs (1, 2, or 4)
`define TAG_W           16      // Opaque metadata tag passed through FP/LSU

// -----------------------------------------------------------------------------
// 2. Execution Policy & Branch Predictor Mode Enumerations
// -----------------------------------------------------------------------------
`define POLICY_A        0       // In-order issue / in-order commit
`define POLICY_B        1       // In-order issue / OoO completion (WAW/WAR SB)
`define POLICY_C        2       // OoO issue + register renaming + ROB

`define BP_ALWAYS_NT    0       // Predict always not-taken
`define BP_STATIC_BTFN  1       // Static Backward-Taken Forward-Not-Taken

// -----------------------------------------------------------------------------
// 3. Instruction Word Field Extraction Macros (32-bit fixed length)
//    R-Type: [31:26] op | [25:21] rd       | [20:16] rs1 | [15:11] rs2 | [10:6] shamt | [5:0] funct
//    I-Type: [31:26] op | [25:21] rd/rs2   | [20:16] rs1 | [15:0] imm16
//    J-Type: [31:26] op | [25:0]  target26
// -----------------------------------------------------------------------------
`define INST_OPCODE(i)   ((i)[31:26])
`define INST_RD(i)       ((i)[25:21])
`define INST_RS1(i)      ((i)[20:16])
`define INST_RS2_R(i)    ((i)[15:11])
`define INST_RS2_I(i)    ((i)[25:21])
`define INST_SHAMT(i)    ((i)[10:6])
`define INST_FUNCT(i)    ((i)[5:0])
`define INST_IMM16(i)    ((i)[15:0])
`define INST_TARGET26(i) ((i)[25:0])

`define NOP_INST         32'h0000_0000

// -----------------------------------------------------------------------------
// 4. Opcodes (6-bit, LOCKED)
// -----------------------------------------------------------------------------
`define OP_NOP          6'h00   // NOP (32'h0000_0000)
`define OP_ALU_R        6'h01   // Register-register Integer ALU (uses funct)
`define OP_FP_R         6'h02   // Register-register FP ALU (uses funct)
`define OP_ADDI         6'h08   // rd = rs1 + sext(imm16)
`define OP_MULI         6'h09   // rd = low32(rs1 * sext(imm16))
`define OP_ANDI         6'h0A   // rd = rs1 & zext(imm16)
`define OP_ORI          6'h0B   // rd = rs1 | zext(imm16)
`define OP_LOAD         6'h10   // rd = DMEM[rs1 + sext(imm16)]
`define OP_STORE        6'h11   // DMEM[rs1 + sext(imm16)] = rs2 (rs2 in [25:21])
`define OP_BEQ          6'h18   // if (rs1 == rs2) branch
`define OP_BNE          6'h19   // if (rs1 != rs2) branch
`define OP_BLT          6'h1A   // if ($signed(rs1) <  $signed(rs2)) branch
`define OP_BLE          6'h1B   // if ($signed(rs1) <= $signed(rs2)) branch
`define OP_BGEZ         6'h1C   // if ($signed(rs1) >= 0) branch
`define OP_JMP          6'h20   // PC = {4'b0, target26, 2'b00}
`define OP_HALT         6'h3F   // Drain pipeline and assert halted = 1

// -----------------------------------------------------------------------------
// 5. R-Type Function Codes (6-bit, LOCKED)
// -----------------------------------------------------------------------------
// OP_ALU_R (6'h01) funct codes:
`define FUNCT_ADD       6'h00   // rd = rs1 + rs2
`define FUNCT_SUB       6'h01   // rd = rs1 - rs2
`define FUNCT_AND       6'h02   // rd = rs1 & rs2
`define FUNCT_OR        6'h03   // rd = rs1 | rs2
`define FUNCT_XOR       6'h04   // rd = rs1 ^ rs2
`define FUNCT_SLL       6'h05   // rd = rs1 << shamt
`define FUNCT_SRL       6'h06   // rd = rs1 >> shamt (logical)
`define FUNCT_SRA       6'h07   // rd = $signed(rs1) >>> shamt (arithmetic)
`define FUNCT_SLLV      6'h08   // rd = rs1 << rs2[4:0]
`define FUNCT_SRLV      6'h09   // rd = rs1 >> rs2[4:0] (logical)
`define FUNCT_MUL       6'h0A   // rd = low32(rs1 * rs2)

// OP_FP_R (6'h02) funct codes:
`define FUNCT_FADD      6'h00   // rd = fadd(rs1, rs2)
`define FUNCT_FSUB      6'h01   // rd = fsub(rs1, rs2)
`define FUNCT_FMUL      6'h02   // rd = fmul(rs1, rs2)

// -----------------------------------------------------------------------------
// 6. Functional Unit Types (3-bit) & Internal Execution Op Codes (4-bit)
// -----------------------------------------------------------------------------
`define FU_W            3
`define FU_NONE         3'd0    // NOP / bubble
`define FU_INT          3'd1    // Integer ALU
`define FU_FP           3'd2    // Floating-Point ALU
`define FU_LSU          3'd3    // Load/Store Unit
`define FU_BR           3'd4    // Branch / Jump (evaluated on Int ALU / Br unit)
`define FU_SYS          3'd5    // System control (HALT)

`define ALU_OP_W        4
// Integer ALU op codes (valid when fu_type == FU_INT):
`define INT_OP_ADD      4'd0
`define INT_OP_SUB      4'd1
`define INT_OP_AND      4'd2
`define INT_OP_OR       4'd3
`define INT_OP_XOR      4'd4
`define INT_OP_SLL      4'd5
`define INT_OP_SRL      4'd6
`define INT_OP_SRA      4'd7
`define INT_OP_SLLV     4'd8
`define INT_OP_SRLV     4'd9
`define INT_OP_MUL      4'd10

// Branch op codes (valid when fu_type == FU_BR):
`define BR_OP_BEQ       4'd0
`define BR_OP_BNE       4'd1
`define BR_OP_BLT       4'd2
`define BR_OP_BLE       4'd3
`define BR_OP_BGEZ      4'd4
`define BR_OP_JMP       4'd5

// FP ALU op codes (valid when fu_type == FU_FP):
`define FP_OP_ADD       4'd0
`define FP_OP_SUB       4'd1
`define FP_OP_MUL       4'd2

// LSU op codes (valid when fu_type == FU_LSU):
`define LSU_OP_LOAD     4'd0
`define LSU_OP_STORE    4'd1

// -----------------------------------------------------------------------------
// 7. Simplified IEEE-754 Binary32 Constants (Round-Toward-Zero)
// -----------------------------------------------------------------------------
`define FP_MAX_FINITE(sign) ({(sign), 8'hFE, 23'h7FFFFF})
`define FP_ZERO(sign)       ({(sign), 31'h0000_0000})

// -----------------------------------------------------------------------------
// 8. Decoded Micro-Op (UOP) Packed Bus Layout (130 bits)
//    Bit layout (LSB to MSB):
//      [0]      valid        (1)  - 1 if valid instruction, 0 if bubble
//      [32:1]   pc           (32) - Instruction PC
//      [35:33]  fu_type      (3)  - FU_* enum
//      [39:36]  alu_op       (4)  - INT_OP_* / FP_OP_* / LSU_OP_* / BR_OP_*
//      [44:40]  rd           (5)  - Architectural destination reg (0..31)
//      [49:45]  rs1          (5)  - Architectural source 1 reg (0..31)
//      [54:50]  rs2          (5)  - Architectural source 2 reg (0..31)
//      [55]     rd_valid     (1)  - 1 if writes rd (MUST NOT test rd!=0; R0 is writable!)
//      [56]     rs1_valid    (1)  - 1 if reads rs1
//      [57]     rs2_valid    (1)  - 1 if reads rs2
//      [58]     use_imm      (1)  - 1 if ALU operand B uses imm instead of rs2
//      [90:59]  imm          (32) - Extended immediate, shamt, or resolved branch/jump target
//      [91]     is_load      (1)  - 1 for LOAD
//      [92]     is_store     (1)  - 1 for STORE
//      [93]     is_branch    (1)  - 1 for conditional branch (BEQ/BNE/BLT/BLE/BGEZ)
//      [94]     is_jump      (1)  - 1 for unconditional JMP
//      [95]     is_fp        (1)  - 1 for FP instruction (FADD/FSUB/FMUL)
//      [96]     is_halt      (1)  - 1 for HALT
//      [97]     pred_taken   (1)  - Branch predictor predicted taken
//      [129:98] pred_target  (32) - Branch predictor predicted target PC
// -----------------------------------------------------------------------------
`define UOP_W                130

`define UOP_VALID_BIT        0
`define UOP_PC_RNG           32:1
`define UOP_FU_RNG           35:33
`define UOP_ALU_OP_RNG       39:36
`define UOP_RD_RNG           44:40
`define UOP_RS1_RNG          49:45
`define UOP_RS2_RNG          54:50
`define UOP_RD_VALID_BIT     55
`define UOP_RS1_VALID_BIT    56
`define UOP_RS2_VALID_BIT    57
`define UOP_USE_IMM_BIT      58
`define UOP_IMM_RNG          90:59
`define UOP_IS_LOAD_BIT      91
`define UOP_IS_STORE_BIT     92
`define UOP_IS_BRANCH_BIT    93
`define UOP_IS_JUMP_BIT      94
`define UOP_IS_FP_BIT        95
`define UOP_IS_HALT_BIT      96
`define UOP_PRED_TAKEN_BIT   97
`define UOP_PRED_TARGET_RNG  129:98

// Field accessor macros (pass a wire/reg vector of width `UOP_W):
`define UOP_VALID(u)         ((u)[`UOP_VALID_BIT])
`define UOP_PC(u)            ((u)[`UOP_PC_RNG])
`define UOP_FU(u)            ((u)[`UOP_FU_RNG])
`define UOP_ALU_OP(u)        ((u)[`UOP_ALU_OP_RNG])
`define UOP_RD(u)            ((u)[`UOP_RD_RNG])
`define UOP_RS1(u)           ((u)[`UOP_RS1_RNG])
`define UOP_RS2(u)           ((u)[`UOP_RS2_RNG])
`define UOP_RD_VALID(u)      ((u)[`UOP_RD_VALID_BIT])
`define UOP_RS1_VALID(u)     ((u)[`UOP_RS1_VALID_BIT])
`define UOP_RS2_VALID(u)     ((u)[`UOP_RS2_VALID_BIT])
`define UOP_USE_IMM(u)       ((u)[`UOP_USE_IMM_BIT])
`define UOP_IMM(u)           ((u)[`UOP_IMM_RNG])
`define UOP_IS_LOAD(u)       ((u)[`UOP_IS_LOAD_BIT])
`define UOP_IS_STORE(u)      ((u)[`UOP_IS_STORE_BIT])
`define UOP_IS_BRANCH(u)     ((u)[`UOP_IS_BRANCH_BIT])
`define UOP_IS_JUMP(u)       ((u)[`UOP_IS_JUMP_BIT])
`define UOP_IS_FP(u)         ((u)[`UOP_IS_FP_BIT])
`define UOP_IS_HALT(u)       ((u)[`UOP_IS_HALT_BIT])
`define UOP_PRED_TAKEN(u)    ((u)[`UOP_PRED_TAKEN_BIT])
`define UOP_PRED_TARGET(u)   ((u)[`UOP_PRED_TARGET_RNG])

// -----------------------------------------------------------------------------
// 9. Common Data Bus (CDB) Broadcast Packet Layout (Policy C, 80 bits)
//    Bit layout (LSB to MSB):
//      [0]      valid        (1)  - 1 if broadcast is active this cycle
//      [6:1]    pd           (6)  - Physical destination register tag
//      [7]      rd_valid     (1)  - 1 if result writes PRF[pd]
//      [12:8]   rob_idx      (5)  - ROB entry index completing
//      [44:13]  value        (32) - Result value
//      [45]     mispred      (1)  - 1 if branch mispredicted
//      [77:46]  redirect_pc  (32) - Corrected target/fall-through PC
//      [79:78]  ckpt_id      (2)  - Branch checkpoint ID for recovery
// -----------------------------------------------------------------------------
`define CDB_W                80

`define CDB_VALID_BIT        0
`define CDB_PD_RNG           6:1
`define CDB_RD_VALID_BIT     7
`define CDB_ROB_IDX_RNG      12:8
`define CDB_VALUE_RNG        44:13
`define CDB_MISPRED_BIT      45
`define CDB_REDIRECT_PC_RNG  77:46
`define CDB_CKPT_ID_RNG      79:78

`define CDB_VALID(c)         ((c)[`CDB_VALID_BIT])
`define CDB_PD(c)            ((c)[`CDB_PD_RNG])
`define CDB_RD_VALID(c)      ((c)[`CDB_RD_VALID_BIT])
`define CDB_ROB_IDX(c)       ((c)[`CDB_ROB_IDX_RNG])
`define CDB_VALUE(c)         ((c)[`CDB_VALUE_RNG])
`define CDB_MISPRED(c)       ((c)[`CDB_MISPRED_BIT])
`define CDB_REDIRECT_PC(c)   ((c)[`CDB_REDIRECT_PC_RNG])
`define CDB_CKPT_ID(c)       ((c)[`CDB_CKPT_ID_RNG])

// -----------------------------------------------------------------------------
// 10. Verilog-2005 Flattened Bus & Extension Helper Macros
// -----------------------------------------------------------------------------
`define BUS_SLICE(bus, idx, width) ((bus)[((idx)*(width)) +: (width)])
`define SEXT16(imm16)              ({{16{(imm16)[15]}}, (imm16)})
`define ZEXT16(imm16)              ({16'h0000, (imm16)})

`endif // CPU_DEFS_VH
