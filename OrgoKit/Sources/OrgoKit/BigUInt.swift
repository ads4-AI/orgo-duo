import Foundation

/// Unsigned integers large enough for the 4096-bit primes macOS Screen Sharing uses in Diffie-Hellman.
struct BigUInt: Equatable, Sendable {
    /// Little-endian 32-bit limbs. Empty is zero.
    private(set) var limbs: [UInt32]

    init(_ value: UInt32 = 0) { limbs = value == 0 ? [] : [value] }

    init(bytes: [UInt8]) {
        var limbs: [UInt32] = []
        var index = bytes.count
        while index > 0 {
            var limb: UInt32 = 0
            var shift = 0
            while shift < 32, index > 0 {
                index -= 1
                limb |= UInt32(bytes[index]) << shift
                shift += 8
            }
            limbs.append(limb)
        }
        self.limbs = limbs
        trim()
    }

    init(limbs: [UInt32]) {
        self.limbs = limbs
        trim()
    }

    var isZero: Bool { limbs.isEmpty }

    func bytes(paddedTo count: Int) -> [UInt8] {
        var raw = [UInt8](repeating: 0, count: max(count, byteCount))
        for (i, limb) in limbs.enumerated() {
            let offset = raw.count - (i + 1) * 4
            if offset >= 0 {
                raw[offset] = UInt8(limb >> 24)
                raw[offset + 1] = UInt8(truncatingIfNeeded: limb >> 16)
                raw[offset + 2] = UInt8(truncatingIfNeeded: limb >> 8)
                raw[offset + 3] = UInt8(truncatingIfNeeded: limb)
            } else {
                for byte in 0..<4 {
                    let at = offset + byte
                    if at >= 0 { raw[at] = UInt8(truncatingIfNeeded: limb >> (8 * (3 - byte))) }
                }
            }
        }
        return Array(raw.suffix(count))
    }

    var byteCount: Int {
        guard let last = limbs.last else { return 0 }
        return (limbs.count - 1) * 4 + (32 - last.leadingZeroBitCount + 7) / 8
    }

    static func + (lhs: BigUInt, rhs: BigUInt) -> BigUInt {
        let count = max(lhs.limbs.count, rhs.limbs.count)
        var limbs = [UInt32](repeating: 0, count: count + 1)
        var carry: UInt64 = 0
        for i in 0..<count {
            let sum = UInt64(i < lhs.limbs.count ? lhs.limbs[i] : 0) + UInt64(i < rhs.limbs.count ? rhs.limbs[i] : 0) + carry
            limbs[i] = UInt32(truncatingIfNeeded: sum)
            carry = sum >> 32
        }
        limbs[count] = UInt32(carry)
        return BigUInt(limbs: limbs)
    }

    static func - (lhs: BigUInt, rhs: BigUInt) -> BigUInt {
        precondition(lhs >= rhs)
        var limbs = lhs.limbs
        var borrow: Int64 = 0
        for i in 0..<limbs.count {
            let diff = Int64(limbs[i]) - Int64(i < rhs.limbs.count ? rhs.limbs[i] : 0) - borrow
            if diff < 0 {
                limbs[i] = UInt32(diff + 0x1_0000_0000)
                borrow = 1
            } else {
                limbs[i] = UInt32(diff)
                borrow = 0
            }
        }
        return BigUInt(limbs: limbs)
    }

    static func * (lhs: BigUInt, rhs: BigUInt) -> BigUInt {
        guard !lhs.isZero, !rhs.isZero else { return BigUInt() }
        var limbs = [UInt32](repeating: 0, count: lhs.limbs.count + rhs.limbs.count)
        for i in 0..<lhs.limbs.count {
            var carry: UInt64 = 0
            for j in 0..<rhs.limbs.count {
                let product = UInt64(lhs.limbs[i]) * UInt64(rhs.limbs[j]) + UInt64(limbs[i + j]) + carry
                limbs[i + j] = UInt32(truncatingIfNeeded: product)
                carry = product >> 32
            }
            var k = i + rhs.limbs.count
            while carry > 0 {
                let sum = UInt64(limbs[k]) + carry
                limbs[k] = UInt32(truncatingIfNeeded: sum)
                carry = sum >> 32
                k += 1
            }
        }
        return BigUInt(limbs: limbs)
    }

    static func < (lhs: BigUInt, rhs: BigUInt) -> Bool {
        if lhs.limbs.count != rhs.limbs.count { return lhs.limbs.count < rhs.limbs.count }
        for i in stride(from: lhs.limbs.count - 1, through: 0, by: -1) where lhs.limbs[i] != rhs.limbs[i] {
            return lhs.limbs[i] < rhs.limbs[i]
        }
        return false
    }

    static func >= (lhs: BigUInt, rhs: BigUInt) -> Bool { !(lhs < rhs) }
    static func > (lhs: BigUInt, rhs: BigUInt) -> Bool { rhs < lhs }

    func modulo(_ modulus: BigUInt) -> BigUInt {
        precondition(!modulus.isZero)
        if self < modulus { return self }
        return divide(by: modulus).remainder
    }

    func divided(by divisor: BigUInt) -> (quotient: BigUInt, remainder: BigUInt) { divide(by: divisor) }

    /// Modular exponentiation: `self` raised to `exponent`, modulo `modulus`.
    func power(_ exponent: BigUInt, modulo modulus: BigUInt) -> BigUInt {
        precondition(!modulus.isZero)
        var result = BigUInt(1)
        var base = modulo(modulus)
        var exp = exponent
        while !exp.isZero {
            if exp.limbs[0] & 1 == 1 { result = (result * base).modulo(modulus) }
            exp = exp.shiftedRight()
            if !exp.isZero { base = (base * base).modulo(modulus) }
        }
        return result
    }

    private func shiftedRight() -> BigUInt {
        guard !isZero else { return self }
        var limbs = self.limbs
        var carry: UInt32 = 0
        for i in stride(from: limbs.count - 1, through: 0, by: -1) {
            let next = limbs[i] & 1
            limbs[i] = limbs[i] >> 1 | carry << 31
            carry = next
        }
        return BigUInt(limbs: limbs)
    }

    private func divide(by divisor: BigUInt) -> (quotient: BigUInt, remainder: BigUInt) {
        if self < divisor { return (BigUInt(), self) }
        if divisor.limbs.count == 1 { return divide(byLimb: divisor.limbs[0]) }

        // Knuth algorithm D, limb by limb.
        let n = divisor.limbs.count
        let m = limbs.count - n
        let shift = divisor.limbs[n - 1].leadingZeroBitCount
        let v = divisor.shiftedLeft(shift)
        var u = shiftedLeft(shift).limbs
        if u.count == limbs.count + (shift == 0 ? 0 : 1) { u.append(0) }
        while u.count < limbs.count + 1 { u.append(0) }

        var quotient = [UInt32](repeating: 0, count: m + 1)
        let vn1 = UInt64(v.limbs[n - 1])
        let vn2 = UInt64(n > 1 ? v.limbs[n - 2] : 0)

        for j in stride(from: m, through: 0, by: -1) {
            let ujn = UInt64(j + n < u.count ? u[j + n] : 0)
            let ujn1 = UInt64(u[j + n - 1])
            var qhat = ujn == vn1 ? 0xFFFF_FFFF : UInt32((ujn << 32 | ujn1) / vn1)
            var rhat = (ujn << 32 | ujn1) - UInt64(qhat) * vn1
            while rhat <= 0xFFFF_FFFF, UInt64(qhat) * vn2 > (rhat << 32 | UInt64(u[j + n - 2])) {
                qhat -= 1
                rhat += vn1
            }

            var borrow: Int64 = 0
            var carry: UInt64 = 0
            for i in 0..<n {
                let product = UInt64(qhat) * UInt64(v.limbs[i]) + carry
                carry = product >> 32
                let diff = Int64(u[j + i]) - Int64(UInt32(truncatingIfNeeded: product)) - borrow
                if diff < 0 {
                    u[j + i] = UInt32(diff + 0x1_0000_0000)
                    borrow = 1
                } else {
                    u[j + i] = UInt32(diff)
                    borrow = 0
                }
            }
            let top = Int64(j + n < u.count ? u[j + n] : 0) - Int64(carry) - borrow
            if top < 0 {
                qhat -= 1
                var addCarry: UInt64 = 0
                for i in 0..<n {
                    let sum = UInt64(u[j + i]) + UInt64(v.limbs[i]) + addCarry
                    u[j + i] = UInt32(truncatingIfNeeded: sum)
                    addCarry = sum >> 32
                }
                if j + n < u.count { u[j + n] = UInt32(truncatingIfNeeded: UInt64(u[j + n]) + addCarry) }
            } else if j + n < u.count {
                u[j + n] = UInt32(top)
            }
            quotient[j] = qhat
        }

        var remainder = BigUInt(limbs: Array(u.prefix(n + 1))).shiftedRight(shift)
        remainder.trim()
        return (BigUInt(limbs: quotient), remainder)
    }

    private func divide(byLimb divisor: UInt32) -> (quotient: BigUInt, remainder: BigUInt) {
        var quotient = [UInt32](repeating: 0, count: limbs.count)
        var remainder: UInt64 = 0
        for i in stride(from: limbs.count - 1, through: 0, by: -1) {
            let value = remainder << 32 | UInt64(limbs[i])
            quotient[i] = UInt32(value / UInt64(divisor))
            remainder = value % UInt64(divisor)
        }
        return (BigUInt(limbs: quotient), BigUInt(UInt32(remainder)))
    }

    private func shiftedLeft(_ bits: Int) -> BigUInt {
        guard bits > 0, !isZero else { return self }
        let limbShift = bits / 32
        let bitShift = bits % 32
        var limbs = [UInt32](repeating: 0, count: limbShift) + self.limbs
        if bitShift > 0 {
            var carry: UInt32 = 0
            for i in limbShift..<limbs.count {
                let next = limbs[i] >> (32 - bitShift)
                limbs[i] = limbs[i] << bitShift | carry
                carry = next
            }
            if carry > 0 { limbs.append(carry) }
        }
        return BigUInt(limbs: limbs)
    }

    private func shiftedRight(_ bits: Int) -> BigUInt {
        guard bits > 0, !isZero else { return self }
        let limbShift = bits / 32
        let bitShift = bits % 32
        guard limbShift < limbs.count else { return BigUInt() }
        var limbs = Array(self.limbs.dropFirst(limbShift))
        if bitShift > 0 {
            var carry: UInt32 = 0
            for i in stride(from: limbs.count - 1, through: 0, by: -1) {
                let next = limbs[i] << (32 - bitShift)
                limbs[i] = limbs[i] >> bitShift | carry
                carry = next
            }
        }
        return BigUInt(limbs: limbs)
    }

    private mutating func trim() {
        while limbs.last == 0 { limbs.removeLast() }
    }
}
