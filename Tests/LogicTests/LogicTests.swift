// SPDX-License-Identifier: MIT
import Testing
@testable import Logic

@Suite("Logic minimizer")
struct LogicTests {
    let logic = Logic()

    @Test("idempotence + double negation")
    func basics() throws {
        #expect(try logic.minimize("a & a") == "a")
        #expect(try logic.minimize("a | a") == "a")
        #expect(try logic.minimize("!(!a)") == "a")
    }

    @Test("absorption: x | (x & y) = x")
    func absorption() throws {
        #expect(try logic.minimize("a | (a & b)") == "a")
        #expect(try logic.minimize("a & (a | b)") == "a")
    }

    @Test("complement + constants")
    func complement() throws {
        #expect(try logic.minimize("a & !a") == "0")
        #expect(try logic.minimize("a | !a") == "1")
        #expect(try logic.minimize("a & 1") == "a")
        #expect(try logic.minimize("a | 0") == "a")
    }

    @Test("constant folding")
    func folding() throws {
        #expect(try logic.minimize("(1 & 0) | 1") == "1")
        #expect(try logic.minimize("a ^ a") == "0")
    }

    @Test("parse errors are rejected")
    func parseErrors() {
        #expect(throws: LogicError.self) { _ = try logic.minimize("a & & b") }
    }
}
