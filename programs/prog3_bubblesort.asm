// Program 3: Bubble-Sort Inner Loop (Slide 21 VERBATIM)
// Companion init: programs/prog3_bubblesort.reg.hex, programs/prog3_bubblesort.dmem.hex
// R4 = 15 (N-1 for 16-element array), R5 = swap count (0), R6 = i (0), R7 = &arr[0] (0)
L2: MOVE  r3, r7
    LOAD  r8, 0(r3)
    ADDI  r3, r3, 4
    LOAD  r9, 0(r3)
    BLE   r8, r9, L3
    MOVE  r3, r7
    STORE r9, 0(r3)
    ADDI  r3, r3, 4
    STORE r8, 0(r3)
    ADDI  r5, r5, 1
L3: ADDI  r6, r6, 1
    ADDI  r7, r7, 4
    BLT   r6, r4, L2
    HALT
