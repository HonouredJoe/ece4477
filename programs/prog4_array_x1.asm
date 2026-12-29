// Program 4 (x1): Plain Array Loop x[i] = x[i] + s over 64 elements
// Companion init: prog4_array_x1.reg.hex, prog4_array_x1.dmem.hex
// R1 = base byte addr (0), R2 = end byte addr (256 = 64*4), R3 = scalar s (7)
LOOP: LOAD  R4, 0(R1)
      ADD   R4, R4, R3
      STORE R4, 0(R1)
      ADDI  R1, R1, 4
      BLT   R1, R2, LOOP
      HALT
