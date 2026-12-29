// Directed Test 07: All Branches (BEQ, BNE, signed BLT, signed BLE, BGEZ) & JMP
// Records a unique bitmask in R20 proving every taken/not-taken path was accurate.
ADDI R1,  R0,  -10        // R1 = -10 (signed negative)
ADDI R2,  R0,  -10        // R2 = -10
ADDI R3,  R0,  5          // R3 = +5  (signed positive)
ADDI R4,  R0,  0          // R4 = 0
ADDI R20, R0,  0          // R20 = result bitmask

// 1. BEQ taken
BEQ  R1,  R2,  L_BEQ_OK
ORI  R20, R20, 0x8000     // ERROR bit if BEQ failed
L_BEQ_OK:
ORI  R20, R20, 0x0001

// 2. BEQ not-taken
BEQ  R1,  R3,  L_FAIL
ORI  R20, R20, 0x0002

// 3. BNE taken
BNE  R1,  R3,  L_BNE_OK
ORI  R20, R20, 0x8000
L_BNE_OK:
ORI  R20, R20, 0x0004

// 4. BNE not-taken
BNE  R1,  R2,  L_FAIL
ORI  R20, R20, 0x0008

// 5. BLT signed taken (-10 < +5; unsigned would be FALSE!)
BLT  R1,  R3,  L_BLT_OK
ORI  R20, R20, 0x8000
L_BLT_OK:
ORI  R20, R20, 0x0010

// 6. BLT not-taken (equal: -10 < -10 is false, and +5 < -10 is false)
BLT  R1,  R2,  L_FAIL
BLT  R3,  R1,  L_FAIL
ORI  R20, R20, 0x0020

// 7. BLE signed taken (-10 <= -10 equal, and -10 <= +5 less)
BLE  R1,  R2,  L_BLE1_OK
ORI  R20, R20, 0x8000
L_BLE1_OK:
BLE  R1,  R3,  L_BLE2_OK
ORI  R20, R20, 0x8000
L_BLE2_OK:
ORI  R20, R20, 0x0040

// 8. BLE not-taken (+5 <= -10 is false)
BLE  R3,  R1,  L_FAIL
ORI  R20, R20, 0x0080

// 9. BGEZ taken (+5 >= 0 and 0 >= 0) and not-taken (-10 >= 0 is false)
BGEZ R3,  L_BGEZ1_OK
ORI  R20, R20, 0x8000
L_BGEZ1_OK:
BGEZ R4,  L_BGEZ2_OK
ORI  R20, R20, 0x8000
L_BGEZ2_OK:
BGEZ R1,  L_FAIL
ORI  R20, R20, 0x0100

// 10. JMP unconditional forward over L_FAIL
JMP  L_DONE

L_FAIL:
ORI  R20, R20, 0x4000     // Must NEVER execute!

L_DONE:
ORI  R20, R20, 0x0200     // Expected R20 = 0x000003FF
HALT
