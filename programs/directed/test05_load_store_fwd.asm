// Directed Test 05: Load-Use Hazard, Store-to-Load Forwarding & Non-Aliasing Memory Ops
ADDI R1,  R0,  64         // Base pointer = 64 (word index 16)
ADDI R2,  R0,  111
ADDI R3,  R0,  222
ADDI R4,  R0,  333
ADDI R5,  R0,  444

// Store-to-load forwarding (same address, back-to-back)
STORE R2, 0(R1)           // DMEM[16] = 111
LOAD  R6, 0(R1)           // R6 = 111 (immediate forwarding)
ADD   R7, R6, R2          // R7 = 222 (load-use stall!)

// Overwrite same address twice, then load (must get latest store!)
STORE R3, 0(R1)           // DMEM[16] = 222
STORE R4, 0(R1)           // DMEM[16] = 333
LOAD  R8, 0(R1)           // R8 = 333

// Non-aliasing stores and loads + negative offset
STORE R5, 16(R1)          // DMEM[20] = 444
STORE R2, -4(R1)          // DMEM[15] = 111 (negative signed offset!)
LOAD  R9,  16(R1)         // R9  = 444
LOAD  R10, -4(R1)         // R10 = 111
LOAD  R11, 0(R1)          // R11 = 333 (non-aliasing with DMEM[20] & DMEM[15])

// Address computed dynamically just before store, followed by load to same address
ADDI  R12, R1, 8          // R12 = 72 (word index 18)
ADD   R13, R8, R9         // R13 = 333 + 444 = 777
STORE R13, 0(R12)         // DMEM[18] = 777
LOAD  R14, 8(R1)          // R14 = 777 (same physical addr via different base+offset!)
ADD   R15, R14, R10       // R15 = 888 (load-use RAW)
HALT
