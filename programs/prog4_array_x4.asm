// Program 4 (x4): Unrolled x4 Array Loop x[i] = x[i] + s over 64 elements
// Companion init: prog4_array_x4.reg.hex, prog4_array_x4.dmem.hex
// Must produce bit-identical final DMEM[0..63] to prog4_array_x1 and prog4_array_x2.
LOOP: LOAD  R4, 0(R1)
      LOAD  R5, 4(R1)
      LOAD  R6, 8(R1)
      LOAD  R7, 12(R1)
      ADD   R4, R4, R3
      ADD   R5, R5, R3
      ADD   R6, R6, R3
      ADD   R7, R7, R3
      STORE R4, 0(R1)
      STORE R5, 4(R1)
      STORE R6, 8(R1)
      STORE R7, 12(R1)
      ADDI  R1, R1, 16
      BLT   R1, R2, LOOP
      HALT
