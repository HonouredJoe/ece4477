// Directed Test 08: Branch Misprediction & Speculative Store Rollback
// Alternating taken/not-taken branches + speculative STOREs behind taken branches
// MUST NEVER corrupt DMEM or architectural registers!
ADDI R1,  R0,  0          // loop index i = 0
ADDI R2,  R0,  8          // limit = 8
ADDI R3,  R0,  0          // accumulator
ADDI R4,  R0,  0x00AA     // sentinel good value (170)
ADDI R5,  R0,  0x0BAD     // poison value (must NEVER appear in DMEM!)
ADDI R6,  R0,  0          // base address for good stores (DMEM[0..7])
ADDI R7,  R0,  128        // poison DMEM address (DMEM[32] = byte 128)

// Initialize sentinel in DMEM[32] = 0x00AA (must remain untouched!)
STORE R4, 0(R7)

LOOP:
ANDI R8,  R1,  1          // alternating 0, 1, 0, 1, ...
BEQ  R8,  R0,  EVEN_PATH  // forward branch: taken on even i (mispredicted by BTFN & NT!)
// Odd path:
ADDI R3,  R3,  10
JMP  NEXT_ITER
// Poison instructions right after JMP (must be squashed!):
STORE R5, 0(R7)
ADDI R3,  R3,  999

EVEN_PATH:
// Compute slow-ish dependency before branch to widen speculation window:
MULI R9,  R1,  3
ADDI R9,  R9,  1
BGEZ R9,  SKIP_POISON     // forward branch ALWAYS taken -> mispredicted!
// Speculative poison store & register clobber directly behind taken branch:
STORE R5, 0(R7)           // MUST NOT corrupt DMEM[32]!
ADDI R4,  R0,  9999       // MUST NOT overwrite R4!
ADDI R3,  R3,  8888       // MUST NOT corrupt R3!

SKIP_POISON:
ADDI R3,  R3,  1

NEXT_ITER:
STORE R3, 0(R6)           // Record clean running sum in DMEM[0..7]
ADDI R6,  R6,  4
ADDI R1,  R1,  1
BLT  R1,  R2,  LOOP       // backward loop branch (last iteration mispredicted by BTFN!)

// Verify sentinel still intact
LOAD R10, 0(R7)           // R10 MUST equal 0x00AA (170), NEVER 0x0BAD!
HALT
