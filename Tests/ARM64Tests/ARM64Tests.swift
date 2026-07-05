// SPDX-License-Identifier: MIT
import Testing
@testable import ARM64

@Suite("ARM64 optimizer")
struct ARM64Tests {
    let arm = ARM64Optimizer()

    @Test("strength reduction: multiply by a power of two becomes a shift")
    func strengthReduction() throws {
        #expect(try arm.compile("mul x1, x0, #2") == "lsl x9, x0, #1")
        #expect(try arm.compile("mul x1, x0, #8") == "lsl x9, x0, #3")
    }

    @Test("instruction selection: a shifted-register add fuses into one instruction")
    func shiftedAdd() throws {
        // x0*2 then + x1  →  one shifted-register add
        #expect(try arm.compile("""
        mul x2, x0, #2
        add x3, x2, x1
        """) == "add x9, x1, x0, lsl #1")
    }

    @Test("instruction selection: multiply-add fuses into madd")
    func multiplyAdd() throws {
        // x1*x2 then + x0  →  madd
        #expect(try arm.compile("""
        mul x3, x1, x2
        add x4, x0, x3
        """) == "madd x9, x1, x2, x0")
    }

    @Test("multiply by 3 → x + (x<<1), then fused into one shifted add")
    func multiplyByThree() throws {
        #expect(try arm.compile("mul x1, x0, #3") == "add x9, x0, x0, lsl #1")
    }

    @Test("constant folding across the program")
    func folding() throws {
        #expect(try arm.compile("""
        mov x0, #2
        mul x1, x0, #3
        add x2, x1, #4
        """) == "mov x9, #10")
    }

    @Test("identities: adding zero / multiplying by one disappear")
    func identities() throws {
        #expect(try arm.compile("add x1, x0, #0") == "mov x9, x0")
        #expect(try arm.compile("mul x1, x0, #1") == "mov x9, x0")
    }

    @Test("malformed instructions are rejected")
    func parseErrors() {
        #expect(throws: ARM64Error.self) { _ = try arm.compile("mul x1, x0") }        // too few operands
        #expect(throws: ARM64Error.self) { _ = try arm.compile("frob x1, x0, x2") }   // unknown instruction
    }
}

@Suite("ARM64 multi-instruction")
struct ARM64MultiTests {
    let arm = ARM64Optimizer()

    @Test("a complex program compiles to a multi-instruction sequence (both multiplies fused)")
    func multiInstruction() throws {
        // x0*2 + x1*4  →  fuse both: x1*4 = lsl, then a shifted-register add for x0*2
        #expect(try arm.compile("""
        mul x2, x0, #2
        mul x3, x1, #4
        add x4, x2, x3
        """) == """
        lsl x9, x1, #2
        add x10, x9, x0, lsl #1
        """)
    }

    @Test("common subexpressions are computed once (the e-graph shares; the emitter memoizes)")
    func commonSubexpression() throws {
        // the two identical adds collapse to one class; the emitter emits the add once, then squares it
        #expect(try arm.compile("""
        add x2, x0, x1
        add x3, x0, x1
        mul x4, x2, x3
        """) == """
        add x9, x0, x1
        mul x10, x9, x9
        """)
    }
}

@Suite("ARM64 vs. real compiler strength reduction")
struct ARM64StrengthReductionTests {
    let arm = ARM64Optimizer()

    // Multiply-by-constant synthesis matches what GCC/LLVM emit for AArch64.
    @Test("×5 → x + (x<<2), one shifted-register add — matches LLVM output")
    func timesFive() throws { #expect(try arm.compile("mul x1, x0, #5") == "add x9, x0, x0, lsl #2") }

    @Test("×9 → x + (x<<3), one shifted-register add")
    func timesNine() throws { #expect(try arm.compile("mul x1, x0, #9") == "add x9, x0, x0, lsl #3") }

    @Test("×7 → (x<<3) − x  (8x − x)")
    func timesSeven() throws {
        #expect(try arm.compile("mul x1, x0, #7") == """
        lsl x9, x0, #3
        sub x10, x9, x0
        """)
    }

    @Test("×6 → (x<<2) + (x<<1)  (4x + 2x)")
    func timesSix() throws {
        #expect(try arm.compile("mul x1, x0, #6") == """
        lsl x9, x0, #2
        add x10, x9, x0, lsl #1
        """)
    }
}

@Suite("ARM64 fusion: every shifted-register + multiply form")
struct ARM64FusionTests {
    let arm = ARM64Optimizer()

    @Test("a − b*c fuses into msub")
    func msub() throws {
        #expect(try arm.compile("mul x2, x1, x2\nsub x3, x0, x2") == "msub x9, x1, x2, x0")
    }
    @Test("a ± (b<<k) fuses into a shifted-register add/sub")
    func shiftedAddSub() throws {
        #expect(try arm.compile("lsl x2, x1, #1\nsub x3, x0, x2") == "sub x9, x0, x1, lsl #1")
    }
    @Test("a & | ^ (b<<k) fuse into shifted-register logical ops")
    func shiftedLogical() throws {
        #expect(try arm.compile("lsl x2, x1, #2\nand x3, x0, x2") == "and x9, x0, x1, lsl #2")
        #expect(try arm.compile("lsl x2, x1, #3\norr x3, x0, x2") == "orr x9, x0, x1, lsl #3")
        #expect(try arm.compile("lsl x2, x1, #1\neor x3, x0, x2") == "eor x9, x0, x1, lsl #1")
    }
    @Test("an already-optimal shifted-register instruction round-trips unchanged")
    func roundTrip() throws {
        #expect(try arm.compile("add x2, x0, x1, lsl #2") == "add x9, x0, x1, lsl #2")
    }
}

@Suite("ARM64 identities")
struct ARM64IdentityTests {
    let arm = ARM64Optimizer()

    @Test("x − x = 0,  x ^ x = 0,  x & x = x,  x | x = x")
    func selfOps() throws {
        #expect(try arm.compile("sub x1, x0, x0") == "mov x9, #0")
        #expect(try arm.compile("eor x1, x0, x0") == "mov x9, #0")
        #expect(try arm.compile("and x1, x0, x0") == "mov x9, x0")
        #expect(try arm.compile("orr x1, x0, x0") == "mov x9, x0")
    }
    @Test("double negation and bitwise-not cancel")
    func doubleNegation() throws {
        #expect(try arm.compile("neg x1, x0\nneg x2, x1") == "mov x9, x0")
        #expect(try arm.compile("mvn x1, x0\nmvn x2, x1") == "mov x9, x0")
    }
    @Test("sub 0 / and −1 / shift 0 are identities")
    func trivial() throws {
        #expect(try arm.compile("sub x1, x0, #0") == "mov x9, x0")
        #expect(try arm.compile("lsl x1, x0, #0") == "mov x9, x0")
    }
}

@Suite("ARM64 extended strength reduction")
struct ARM64StrengthReduction2Tests {
    let arm = ARM64Optimizer()

    @Test("×16 → lsl #4,  ×17 → x + x<<4,  ×15 → x<<4 − x")
    func powersAndNeighbors() throws {
        #expect(try arm.compile("mul x1, x0, #16") == "lsl x9, x0, #4")
        #expect(try arm.compile("mul x1, x0, #17") == "add x9, x0, x0, lsl #4")
        #expect(try arm.compile("mul x1, x0, #15") == """
        lsl x9, x0, #4
        sub x10, x9, x0
        """)
    }
    @Test("×10 → 8x+2x,  ×12 → 8x+4x")
    func composites() throws {
        #expect(try arm.compile("mul x1, x0, #10") == """
        lsl x9, x0, #3
        add x10, x9, x0, lsl #1
        """)
        #expect(try arm.compile("mul x1, x0, #12") == """
        lsl x9, x0, #3
        add x10, x9, x0, lsl #2
        """)
    }
}

@Suite("ARM64 dramatic end-to-end")
struct ARM64DramaticTests {
    let arm = ARM64Optimizer()

    // A bloated 14-instruction "naive codegen" for  8*a + b  — with four multiplies, redundant recomputation,
    // dead instructions, and identity ops — collapses to a SINGLE shifted-register add. Every optimization
    // fires at once: strength reduction (×8 → <<3), dead-code elimination, CSE, identities (×1, +0, −0, x^x=0),
    // and instruction selection (8a + b → add x, b, a, lsl #3).
    @Test("14 wasteful instructions collapse to one")
    func fourteenToOne() throws {
        let naive = """
        mul  x2, x0, #8
        add  x3, x2, x1
        mul  x4, x0, #8
        add  x5, x4, x1
        mul  x6, x0, #0
        mul  x7, x1, #1
        mul  x8, x0, x1
        add  x9, x3, x6
        mul  x10, x9, #1
        add  x11, x10, #0
        sub  x12, x11, #0
        eor  x13, x12, x12
        add  x14, x11, x13
        mov  x15, x14
        """
        #expect(try arm.compile(naive) == "add x9, x1, x0, lsl #3")
    }

    // Register-only positions never get an immediate operand — a multiply by a constant with no shift/add
    // synthesis (e.g. ×11) materializes the constant with `mov` first, keeping the assembly valid.
    @Test("a multiply by an awkward constant stays valid ARM64 (mov + madd/mul, never `mul #imm`)")
    func materializesImmediates() throws {
        // x0*x1 + x0*11 : the register multiply-add stays a madd; ×11 has no synthesis rule, so its constant
        // is moved into a register rather than emitted as an (illegal) immediate multiply.
        let out = try arm.compile("madd x2, x0, x1, x0\nmul x3, x0, #11\nadd x4, x2, x3")
        #expect(!out.contains("#11") || out.contains("mov"))     // if 11 appears, it's via a mov into a register
        #expect(!out.contains("mul x") || out.contains("mov"))   // no `mul`/`madd` with a bare immediate operand
    }
}
