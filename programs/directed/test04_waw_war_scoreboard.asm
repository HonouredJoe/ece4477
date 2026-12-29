// Directed Test 04: WAW & WAR Hazards with Long-Latency FP Ops
// Companion init: programs/directed/test04_waw_war_scoreboard.reg.hex
// Stresses Policy B WAW/WAR scoreboard and Policy C register renaming.
// Initial: R1=2.0f, R2=3.0f, R3=4.0f, R4=10, R10=100, R11=200
FMUL R5,  R1,  R2         // Slow FP write to R5 (6.0f = 0x40C00000)
ADDI R6,  R4,  1          // Independent fast int op (can complete OoO in Policy B/C!)
ADDI R7,  R4,  2          // Independent fast int op
ADDI R5,  R10, 5          // WAW on R5 with in-flight FMUL! Must end up 105 (0x69)
FMUL R8,  R2,  R3         // Slow FP op reading R2, R3 -> 12.0f (0x41400000)
ADDI R2,  R11, 1          // WAR on R2 with older FMUL! Must NOT corrupt FMUL operand
ADDI R3,  R11, 2          // WAR on R3 with older FMUL!
FADD R9,  R8,  R1         // RAW on R8 (12.0f + 2.0f = 14.0f = 0x41600000)
ADDI R8,  R10, 99         // WAW on R8 + WAR on R8 (after FADD reads R8)! Final R8 = 199
ADD  R12, R5,  R8         // R12 = 105 + 199 = 304
ADD  R13, R2,  R3         // R13 = 201 + 202 = 403
HALT
