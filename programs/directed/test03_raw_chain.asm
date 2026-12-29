// Directed Test 03: Back-to-Back RAW Dependency Chains & Multi-Stage Forwarding
// Exercises intra-bundle RAW (lane 0 -> lane 1), EX->EX, MEM->EX, and WB->ID forwarding.
ADDI R1,  R0,  1          // R1  = 1
ADD  R2,  R1,  R1         // R2  = 2   (dist 1, same-bundle RAW)
ADD  R3,  R2,  R1         // R3  = 3   (dist 1 & dist 2)
ADD  R4,  R3,  R2         // R4  = 5   (dist 1 & dist 2)
ADD  R5,  R4,  R3         // R5  = 8
ADD  R6,  R5,  R4         // R6  = 13
ADD  R7,  R6,  R5         // R7  = 21
ADD  R8,  R7,  R6         // R8  = 34
MUL  R9,  R8,  R7         // R9  = 34 * 21 = 714
SUB  R10, R9,  R8         // R10 = 680
SLL  R11, R10, 2          // R11 = 2720
XOR  R12, R11, R9         // R12 = 2720 ^ 714
ADDI R13, R12, -100       // R13 = R12 - 100
SRA  R14, R13, 3          // R14 = R13 >>> 3
// Independent pair interspersed with dependent chain (tests dual-issue + forwarding):
ADDI R15, R0,  1000
ADD  R16, R14, R15
SUB  R17, R16, R12
ADDI R18, R17, 77
HALT
