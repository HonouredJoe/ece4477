// Directed Test 01: All R-type & I-type Integer ALU ops + pseudo-ops + NOP
// Exercises: ADDI, MULI, ANDI, ORI, MOVE, SUBI, ADD, SUB, AND, OR, XOR,
//            SLL, SRL, SRA (negative), SLLV, SRLV, MUL, NOP.
ADDI R1,  R0,  15         // R1  = 0x0000000F (15)
ADDI R2,  R0,  -6         // R2  = 0xFFFFFFFA (-6)
ORI  R3,  R0,  0xA55A     // R3  = 0x0000A55A (zext)
ANDI R4,  R3,  0x0FF0     // R4  = 0x00000550 (zext)
MULI R5,  R1,  -3         // R5  = -45 = 0xFFFFFFD3
MOVE R6,  R3              // R6  = 0x0000A55A (pseudo: ADDI R6, R3, 0)
SUBI R7,  R1,  20         // R7  = -5  = 0xFFFFFFFB (pseudo: ADDI R7, R1, -20)
NOP
ADD  R8,  R1,  R2         // R8  = 9
SUB  R9,  R2,  R1         // R9  = -21 = 0xFFFFFFEB
AND  R10, R3,  R4         // R10 = 0x00000550
OR   R11, R1,  R4         // R11 = 0x0000055F
XOR  R12, R3,  R4         // R12 = 0x0000A00A
SLL  R13, R3,  16         // R13 = 0xA55A0000 (MSB=1 for SRA test)
SRL  R14, R13, 4          // R14 = 0x0A55A000 (logical right shift)
SRA  R15, R13, 4          // R15 = 0xFA55A000 (arithmetic sign-preserving shift)
ADDI R16, R0,  3          // R16 = 3 (shift amount)
SLLV R17, R1,  R16        // R17 = 15 << 3 = 120 (0x78)
SRLV R18, R13, R16        // R18 = 0xA55A0000 >> 3 = 0x14AB4000
MUL  R19, R2,  R7         // R19 = (-6) * (-5) = 30 (0x1E)
ADDI R20, R0,  35         // R20 = 35 -> rs2[4:0] = 3 (masked to 5 bits)
SLLV R21, R1,  R20        // R21 = 15 << (35 & 31) = 15 << 3 = 120 (0x78)
SRLV R22, R13, R20        // R22 = 0xA55A0000 >> 3 = 0x14AB4000
HALT
