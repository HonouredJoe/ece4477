// Directed Test 09: Nested Loops (BTFN + >4 Dynamic Branches / Checkpoint Reuse)
// Outer loop: i = 0..3 (4 iters); Inner loop: j = 0..3 (4 iters) -> 16 inner iters
// Exercises > 20 dynamic branches to stress Policy C's 4-entry branch checkpoint table.
ADDI R1,  R0,  0          // i = 0
ADDI R2,  R0,  4          // N = 4
ADDI R5,  R0,  0          // total sum
ADDI R6,  R0,  0          // count of pairs where i <= j
ADDI R7,  R0,  0          // count of pairs where i > j

OUTER:
ADDI R3,  R0,  0          // j = 0
INNER:
ADD  R4,  R1,  R3         // R4 = i + j
ADD  R5,  R5,  R4         // sum += (i + j)
BLE  R1,  R3,  LE_CASE    // forward branch (sometimes taken, sometimes not-taken)
ADDI R7,  R7,  1          // i > j
JMP  INNER_NEXT
LE_CASE:
ADDI R6,  R6,  1          // i <= j
INNER_NEXT:
ADDI R3,  R3,  1          // j++
BLT  R3,  R2,  INNER      // backward branch (predicted taken by BTFN)
ADDI R1,  R1,  1          // i++
BLT  R1,  R2,  OUTER      // backward branch (predicted taken by BTFN)

// Expected: R5 = 48, R6 = 10, R7 = 6
STORE R5, 0(R0)
STORE R6, 4(R0)
STORE R7, 8(R0)
HALT
