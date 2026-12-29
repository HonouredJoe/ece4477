// Directed Test 06: Simplified IEEE-754 Binary32 FP Edge Cases (RTZ)
// Companion init: programs/directed/test06_fp_edge_cases.reg.hex
// Exercises: FADD, FSUB, FMUL, signed zero, cancellation, subnormal FTZ,
//            RTZ truncation, underflow -> signed zero, overflow -> max finite.
FADD R16, R1,  R2         //  1.5f + 2.5f  =  4.0f (0x40800000)
FSUB R17, R3,  R4         //  5.0f - 2.0f  =  3.0f (0x40400000)
FSUB R18, R4,  R3         //  2.0f - 5.0f  = -3.0f (0xC0400000)
FMUL R19, R5,  R6         // -1.5f * -3.0f =  4.5f (0x40900000)
FSUB R20, R7,  R7         //  pi - pi      = +0.0f (0x00000000, exact cancellation)
FADD R21, R8,  R8         // -0.0f + -0.0f = -0.0f (0x80000000, signed zero)
FSUB R22, R8,  R8         // -0.0f - -0.0f = +0.0f (0x00000000)
FMUL R23, R8,  R3         // -0.0f *  5.0f = -0.0f (0x80000000)
FADD R24, R9,  R10        // subnormal(0x007FFFFF) + 1.0f -> 1.0f (0x3F800000, FTZ)
FMUL R25, R11, R11        // 0x3FFFFFFF * 0x3FFFFFFF -> 0x407FFFFE (RTZ truncation!)
FMUL R26, R12, R13        // min_norm(0x00800000) * 0.5f -> +0.0f (underflow)
FADD R27, R14, R14        // max_fin + max_fin -> 0x7F7FFFFF (overflow clamp)
FMUL R28, R15, R4         // -max_fin * 2.0f   -> 0xFF7FFFFF (neg overflow clamp)
FSUB R29, R10, R11        // 1.0f - (2.0f - ulp) -> -1.0f + ulp (LZC norm)
FADD R0,  R16, R17        // 4.0f + 3.0f = 7.0f (0x40E00000, FP write to R0!)
HALT
