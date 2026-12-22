import CryptoKit
import Foundation

/// Proves that both Macs know the same PIN without giving it away: CPace over X25519.
/// A plain hash of a short PIN could be cracked at once by whoever receives it. Here an impostor gets exactly
/// one guess per exchange. CryptoKit does the curve arithmetic; only the mapping of a PIN to a point is ours.
struct PINExchange {
    private let secret = Curve25519.KeyAgreement.PrivateKey()
    let share: Data

    /// `session` ties the exchange to one encrypted connection, so it cannot be relayed into another.
    init(pin: String, session: Data) throws {
        let seed = SHA512.hash(data: Data("catapult-pin-1:\(pin.utf8.count):\(pin):".utf8) + session)
        share = try Self.multiply(secret, Field.elligator2(Data(seed.prefix(32))))
    }

    /// The key both sides get if, and only if, they used the same PIN.
    func key(with other: Data, senderShare: Data, receiverShare: Data, session: Data) throws -> SymmetricKey {
        let shared = try Self.multiply(secret, other)
        return HKDF<SHA256>.deriveKey(inputKeyMaterial: SymmetricKey(data: shared), salt: session,
                                      info: Data("catapult-pin-key".utf8) + senderShare + receiverShare, outputByteCount: 32)
    }

    private static func multiply(_ secret: Curve25519.KeyAgreement.PrivateKey, _ point: Data) throws -> Data {
        // CryptoKit refuses points that would give an all-zero result.
        guard point.count == 32, let key = try? Curve25519.KeyAgreement.PublicKey(rawRepresentation: point),
              let product = try? secret.sharedSecretFromKeyAgreement(with: key) else { throw FreeportError.insecure }
        return product.withUnsafeBytes { Data($0) }
    }
}

/// Numbers modulo 2^255 - 19: just enough to map a hash to a point of Curve25519.
struct Field: Equatable {
    /// Four 64-bit limbs, lowest first. Kept below 2^256, brought below the prime by `canonical`.
    private var limbs: (UInt64, UInt64, UInt64, UInt64)

    init(_ small: UInt64) { limbs = (small, 0, 0, 0) }

    /// Little-endian, top bit ignored, as in RFC 7748.
    init(_ data: Data) {
        var words = [UInt64](repeating: 0, count: 4)
        for (index, byte) in data.prefix(32).enumerated() { words[index / 8] |= UInt64(byte) << (8 * UInt64(index % 8)) }
        limbs = (words[0], words[1], words[2], words[3] & 0x7fff_ffff_ffff_ffff)
    }

    private init(words: [UInt64]) { limbs = (words[0], words[1], words[2], words[3]) }
    private var words: [UInt64] { [limbs.0, limbs.1, limbs.2, limbs.3] }

    private var canonical: [UInt64] {
        let prime: [UInt64] = [0xffff_ffff_ffff_ffed, .max, .max, 0x7fff_ffff_ffff_ffff]
        var value = words
        for _ in 0..<2 {
            var less = [UInt64](repeating: 0, count: 4), borrow: UInt64 = 0
            for i in 0..<4 {
                let (a, b1) = value[i].subtractingReportingOverflow(prime[i])
                let (b, b2) = a.subtractingReportingOverflow(borrow)
                less[i] = b
                borrow = b1 || b2 ? 1 : 0
            }
            if borrow == 0 { value = less }
        }
        return value
    }

    var data: Data { Data(canonical.flatMap { word in (0..<8).map { UInt8(truncatingIfNeeded: word >> (8 * UInt64($0))) } }) }

    static func == (a: Field, b: Field) -> Bool { a.canonical == b.canonical }

    /// Adds a small number, folding what overflows 2^256 back in as 38.
    private static func fold(_ words: [UInt64], adding extra: UInt64) -> Field {
        var words = words, carry = extra
        while carry != 0 {
            for i in 0..<4 {
                let (sum, overflow) = words[i].addingReportingOverflow(carry)
                words[i] = sum
                carry = overflow ? 1 : 0
            }
            carry *= 38
        }
        return Field(words: words)
    }

    static func + (a: Field, b: Field) -> Field {
        let x = a.words, y = b.words
        var out = [UInt64](repeating: 0, count: 4), carry: UInt64 = 0
        for i in 0..<4 {
            let (s, o1) = x[i].addingReportingOverflow(y[i])
            let (t, o2) = s.addingReportingOverflow(carry)
            out[i] = t
            carry = o1 || o2 ? 1 : 0
        }
        return fold(out, adding: carry * 38)
    }

    static prefix func - (a: Field) -> Field {
        // prime - canonical(a) never underflows.
        let prime: [UInt64] = [0xffff_ffff_ffff_ffed, .max, .max, 0x7fff_ffff_ffff_ffff], x = a.canonical
        var out = [UInt64](repeating: 0, count: 4), borrow: UInt64 = 0
        for i in 0..<4 {
            let (s, b1) = prime[i].subtractingReportingOverflow(x[i])
            let (t, b2) = s.subtractingReportingOverflow(borrow)
            out[i] = t
            borrow = b1 || b2 ? 1 : 0
        }
        return Field(words: out)
    }

    static func * (a: Field, b: Field) -> Field {
        let x = a.words, y = b.words
        var wide = [UInt64](repeating: 0, count: 8)
        for i in 0..<4 {
            var carry: UInt64 = 0
            for j in 0..<4 { (carry, wide[i + j]) = multiplyAdd(x[i], y[j], wide[i + j], carry) }
            wide[i + 4] = carry
        }
        var out = [UInt64](repeating: 0, count: 4), carry: UInt64 = 0
        for i in 0..<4 { (carry, out[i]) = multiplyAdd(wide[i + 4], 38, wide[i], carry) }
        return fold(out, adding: carry * 38)
    }

    /// a * b + c + d, which always fits in two words.
    private static func multiplyAdd(_ a: UInt64, _ b: UInt64, _ c: UInt64, _ d: UInt64) -> (high: UInt64, low: UInt64) {
        var (high, low) = a.multipliedFullWidth(by: b)
        for extra in [c, d] {
            let (sum, overflow) = low.addingReportingOverflow(extra)
            low = sum
            if overflow { high += 1 }
        }
        return (high, low)
    }

    private func power(_ exponent: [UInt64]) -> Field {
        var result = Field(1)
        for bit in (0..<256).reversed() {
            result = result * result
            if exponent[bit / 64] >> UInt64(bit % 64) & 1 == 1 { result = result * self }
        }
        return result
    }

    /// To the power of p - 2.
    var inverse: Field { power([0xffff_ffff_ffff_ffeb, .max, .max, 0x7fff_ffff_ffff_ffff]) }
    /// Whether it has a square root: to the power of (p - 1) / 2 it is then 1 (or 0).
    var isSquare: Bool { power([0xffff_ffff_ffff_fff6, .max, .max, 0x3fff_ffff_ffff_ffff]) != -Field(1) }

    /// Elligator 2 for Curve25519 (RFC 9380, section 6.7.1): every input gives a point on the curve itself.
    static func elligator2(_ input: Data) -> Data {
        let r = Field(input), a = Field(486_662)
        let v = -a * (Field(1) + Field(2) * r * r).inverse
        return (isOnCurve(v) ? v : -v + -a).data
    }

    static func isOnCurve(_ u: Field) -> Bool { (u * u * u + Field(486_662) * u * u + u).isSquare }
}
