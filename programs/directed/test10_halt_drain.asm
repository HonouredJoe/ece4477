// Directed Test 10: Pipeline Drain Before HALT
// Companion init: programs/directed/test10_halt_drain.reg.hex
// Multi-cycle FP ops and STOREs immediately precede HALT with zero trailing NOPs.
// Verifies HALT waits for ALL older FP writes and pending DMEM stores to commit!
FMUL  R5,  R1,  R2        // 3.0f * 4.0f = 12.0f (0x41400000)
FADD  R6,  R5,  R3        // 12.0f + 2.5f = 14.5f (0x41680000)
FMUL  R7,  R6,  R1        // 14.5f * 3.0f = 43.5f (0x422E0000)
STORE R5,  0(R4)          // DMEM[0] = 0x41400000
STORE R6,  4(R4)          // DMEM[1] = 0x41680000
STORE R7,  8(R4)          // DMEM[2] = 0x422E0000
ADDI  R0,  R4,  99        // R0 = 99 right before HALT
HALT
