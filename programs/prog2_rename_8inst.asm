// Program 2: 8-Instruction Renaming Test (Course Sheet VERBATIM)
// Companion register init: programs/prog2_rename_8inst.reg.hex
// Benchmarked with NUM_INT_ALU=2 and NUM_INT_ALU=4 across Policies A, B, C.
// Exercises WAW on R7 (inst 2 & 4) and WAR on R0 (inst 3 & 8).
ADDI R5,  R1,  3
ADDI R7,  R5,  1
ADD  R8,  R0,  R7
MULI R7,  R3,  2
ADDI R11, R1,  7
ADD  R12, R11, R10
ADD  R6,  R12, R7
ADDI R0,  R2,  66
HALT
