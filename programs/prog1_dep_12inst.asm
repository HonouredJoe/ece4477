// Program 1: 12-Instruction Dependency Test (Course Sheet VERBATIM)
// Companion register init: programs/prog1_dep_12inst.reg.hex
// Exercises integer/FP unified register file (R7, R14), writable R0, and RAW chains.
ADD  R4,  R4,  R7
FADD R5,  R14, R11
MULI R2,  R4,  2
SUBI R0,  R2,  3
FADD R10, R5,  R7
SUBI R3,  R4,  5
ADD  R15, R3,  R1
FMUL R12, R10, R5
ADD  R16, R15, R9
ADD  R6,  R16, R9
ADDI R8,  R14, 8
SUBI R20, R8,  1
HALT
