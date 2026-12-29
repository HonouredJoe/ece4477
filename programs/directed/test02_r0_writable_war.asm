// Directed Test 02: R0 Writability, Forwarding on R0, and WAR/WAW Hazards on R0
// Verifies R0 is NEVER hardwired to 0 and NEVER excluded from bypass/scoreboard/rename.
ADDI R0,  R0,  42         // R0 = 42 (write R0!)
ADDI R1,  R0,  8          // R1 = 50 (immediate back-to-back RAW on R0)
ADD  R2,  R0,  R1         // R2 = 92 (dual source RAW involving R0)
MULI R0,  R0,  3          // R0 = 126 (self-dependent write to R0)
ADDI R3,  R0,  -26        // R3 = 100 (RAW on updated R0)
STORE R0, 0(R3)           // DMEM[25] = 126 (STORE reading R0 as rs2)
LOAD R4,  0(R3)           // R4 = 126
// Tight WAR & WAW stress on R0:
ADDI R5,  R1,  10         // R5 = 60
ADD  R6,  R0,  R5         // R6 = 126 + 60 = 186 (reads old R0=126; WAR with next!)
ADDI R0,  R2,  7          // R0 = 92 + 7 = 99   (overwrites R0; WAW with next!)
ADDI R0,  R3,  55         // R0 = 100 + 55 = 155 (final R0 = 155)
ADD  R7,  R0,  R6         // R7 = 155 + 186 = 341 (0x155)
STORE R0, 4(R3)           // DMEM[26] = 155
LOAD R0,  0(R3)           // R0 = 126 (LOAD writing directly into R0!)
ADDI R8,  R0,  1          // R8 = 127 (load-use RAW on R0!)
HALT
