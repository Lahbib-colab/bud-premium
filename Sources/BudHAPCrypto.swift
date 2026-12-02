import Foundation
import CryptoKit
import Security

// ═══════════════════════════════════════════════════════════
//  HomeKit Accessory Protocol : la cryptographie
//
//  Ce fichier n'utilise que Foundation, CryptoKit et Security :
//  il est compilé tel quel par le test de bout en bout de la CI,
//  qui appaire BUD à un vrai accessoire HAP (HAP-python).
//
//  • SRP-6a, groupe 3072 bits de la RFC 5054, SHA-512, comme
//    l'exige Pair-Setup. CryptoKit n'a pas de grands entiers :
//    BigNum en fournit le strict nécessaire (multiplication,
//    réduction, exponentiation de Montgomery).
//  • TLV8 : le format des messages d'appairage.
//  • HKDF-SHA512, ChaCha20-Poly1305, Ed25519, X25519 : CryptoKit.
//  • Les trames chiffrées de la session HAP (2 octets de
//    longueur en données associées, compteur en nonce).
// ═══════════════════════════════════════════════════════════

// ─────────────────────────────────────────────────────────
//  Grands entiers (non signés, mots de 32 bits petit-boutistes)
// ─────────────────────────────────────────────────────────

struct BigNum: Equatable {
    private(set) var limbs: [UInt32]

    init(limbs: [UInt32]) {
        self.limbs = limbs
        trim()
    }
    init(_ v: UInt32) { self.init(limbs: [v]) }

    /// Depuis des octets gros-boutistes.
    init(bytes: [UInt8]) {
        var l = [UInt32](repeating: 0, count: (bytes.count + 3) / 4)
        for (i, b) in bytes.reversed().enumerated() {
            l[i / 4] |= UInt32(b) << (8 * UInt32(i % 4))
        }
        self.init(limbs: l)
    }
    init?(hex: String) {
        var bytes: [UInt8] = []
        var s = hex.filter { !$0.isWhitespace }
        if s.count % 2 == 1 { s = "0" + s }
        var i = s.startIndex
        while i < s.endIndex {
            let j = s.index(i, offsetBy: 2)
            guard let b = UInt8(s[i..<j], radix: 16) else { return nil }
            bytes.append(b)
            i = j
        }
        self.init(bytes: bytes)
    }

    private mutating func trim() {
        while let last = limbs.last, last == 0 { limbs.removeLast() }
    }

    var isZero: Bool { limbs.isEmpty }
    var bitWidth: Int {
        guard let top = limbs.last else { return 0 }
        return (limbs.count - 1) * 32 + (32 - top.leadingZeroBitCount)
    }
    func bit(_ i: Int) -> Bool {
        let w = i / 32
        return w < limbs.count && (limbs[w] >> UInt32(i % 32)) & 1 == 1
    }

    /// En octets gros-boutistes, complétés à gauche jusqu'à `pad` octets.
    func bytes(pad: Int = 0) -> [UInt8] {
        var out: [UInt8] = []
        out.reserveCapacity(limbs.count * 4)
        for l in limbs.reversed() {
            out += [UInt8(truncatingIfNeeded: l >> 24), UInt8(truncatingIfNeeded: l >> 16),
                    UInt8(truncatingIfNeeded: l >> 8), UInt8(truncatingIfNeeded: l)]
        }
        if let first = out.firstIndex(where: { $0 != 0 }) { out.removeFirst(first) } else { out = [] }
        if out.count < pad { out = [UInt8](repeating: 0, count: pad - out.count) + out }
        return out
    }

    static func compare(_ a: [UInt32], _ b: [UInt32]) -> Int {
        var na = a.count, nb = b.count
        while na > 0 && a[na - 1] == 0 { na -= 1 }
        while nb > 0 && b[nb - 1] == 0 { nb -= 1 }
        if na != nb { return na < nb ? -1 : 1 }
        var i = na - 1
        while i >= 0 {
            if a[i] != b[i] { return a[i] < b[i] ? -1 : 1 }
            i -= 1
        }
        return 0
    }

    static func + (a: BigNum, b: BigNum) -> BigNum {
        let n = max(a.limbs.count, b.limbs.count)
        var out = [UInt32](repeating: 0, count: n + 1)
        var carry: UInt64 = 0
        for i in 0..<n {
            let s = UInt64(i < a.limbs.count ? a.limbs[i] : 0) + UInt64(i < b.limbs.count ? b.limbs[i] : 0) + carry
            out[i] = UInt32(truncatingIfNeeded: s)
            carry = s >> 32
        }
        out[n] = UInt32(carry)
        return BigNum(limbs: out)
    }

    /// a − b, avec a ≥ b.
    static func - (a: BigNum, b: BigNum) -> BigNum {
        var out = a.limbs
        subInPlace(&out, b.limbs)
        return BigNum(limbs: out)
    }

    /// x −= y (x ≥ y, x assez long).
    static func subInPlace(_ x: inout [UInt32], _ y: [UInt32]) {
        var borrow: Int64 = 0
        for i in 0..<x.count {
            var d = Int64(x[i]) - Int64(i < y.count ? y[i] : 0) - borrow
            if d < 0 { d += 1 << 32; borrow = 1 } else { borrow = 0 }
            x[i] = UInt32(truncatingIfNeeded: d)
        }
    }

    static func * (a: BigNum, b: BigNum) -> BigNum {
        guard !a.isZero && !b.isZero else { return BigNum(limbs: []) }
        var out = [UInt32](repeating: 0, count: a.limbs.count + b.limbs.count)
        for i in 0..<a.limbs.count {
            var carry: UInt64 = 0
            let ai = UInt64(a.limbs[i])
            for j in 0..<b.limbs.count {
                let s = UInt64(out[i + j]) + ai * UInt64(b.limbs[j]) + carry
                out[i + j] = UInt32(truncatingIfNeeded: s)
                carry = s >> 32
            }
            out[i + b.limbs.count] = UInt32(carry)
        }
        return BigNum(limbs: out)
    }

    /// Le reste de la division par m, bit à bit (utilisé hors des boucles chaudes).
    func mod(_ m: BigNum) -> BigNum {
        precondition(!m.isZero)
        if BigNum.compare(limbs, m.limbs) < 0 { return self }
        var r = [UInt32](repeating: 0, count: m.limbs.count + 1)
        for i in stride(from: bitWidth - 1, through: 0, by: -1) {
            // r = r << 1 | bit
            var carry: UInt32 = bit(i) ? 1 : 0
            for k in 0..<r.count {
                let next = r[k] >> 31
                r[k] = (r[k] << 1) | carry
                carry = next
            }
            if BigNum.compare(r, m.limbs) >= 0 { BigNum.subInPlace(&r, m.limbs) }
        }
        return BigNum(limbs: r)
    }
}

/// Exponentiation modulaire de Montgomery, pour un module impair.
struct Montgomery {
    let n: [UInt32]
    let count: Int
    let nInv: UInt32       // −n⁻¹ mod 2³²
    let r2: [UInt32]       // R² mod n, R = 2^(32·count)
    let modulus: BigNum

    init(_ m: BigNum) {
        modulus = m
        n = m.limbs
        count = n.count
        var inv: UInt32 = 1
        for _ in 0..<5 { inv = inv &* (2 &- n[0] &* inv) }
        nInv = 0 &- inv
        var big = [UInt32](repeating: 0, count: 2 * count + 1)
        big[2 * count] = 1
        r2 = Montgomery.pad(BigNum(limbs: big).mod(m).limbs, count)
    }

    static func pad(_ l: [UInt32], _ n: Int) -> [UInt32] {
        l.count >= n ? Array(l.prefix(n)) : l + [UInt32](repeating: 0, count: n - l.count)
    }

    func mul(_ a: [UInt32], _ b: [UInt32]) -> [UInt32] {
        var t = [UInt32](repeating: 0, count: count + 2)
        for i in 0..<count {
            var c: UInt64 = 0
            let bi = UInt64(b[i])
            for j in 0..<count {
                let s = UInt64(t[j]) + UInt64(a[j]) * bi + c
                t[j] = UInt32(truncatingIfNeeded: s)
                c = s >> 32
            }
            var s = UInt64(t[count]) + c
            t[count] = UInt32(truncatingIfNeeded: s)
            t[count + 1] = UInt32(truncatingIfNeeded: s >> 32)
            let m = t[0] &* nInv
            s = UInt64(t[0]) + UInt64(m) * UInt64(n[0])
            c = s >> 32
            for j in 1..<count {
                s = UInt64(t[j]) + UInt64(m) * UInt64(n[j]) + c
                t[j - 1] = UInt32(truncatingIfNeeded: s)
                c = s >> 32
            }
            s = UInt64(t[count]) + c
            t[count - 1] = UInt32(truncatingIfNeeded: s)
            c = s >> 32
            t[count] = t[count + 1] &+ UInt32(truncatingIfNeeded: c)
            t[count + 1] = 0
        }
        var r = Array(t.prefix(count + 1))
        if r[count] != 0 || BigNum.compare(Array(r.prefix(count)), n) >= 0 {
            BigNum.subInPlace(&r, n)
        }
        return Array(r.prefix(count))
    }

    func pow(_ base: BigNum, _ exp: BigNum) -> BigNum {
        var one = [UInt32](repeating: 0, count: count)
        one[0] = 1
        let bm = mul(Montgomery.pad(base.mod(modulus).limbs, count), r2)
        var acc = mul(one, r2)
        var i = exp.bitWidth - 1
        while i >= 0 {
            acc = mul(acc, acc)
            if exp.bit(i) { acc = mul(acc, bm) }
            i -= 1
        }
        return BigNum(limbs: mul(acc, one))
    }
}

// ─────────────────────────────────────────────────────────
//  SRP-6a côté contrôleur (Pair-Setup)
// ─────────────────────────────────────────────────────────

func sha512(_ parts: [UInt8]...) -> [UInt8] {
    var h = SHA512()
    for p in parts { h.update(data: p) }
    return Array(h.finalize())
}

func secureRandom(_ n: Int) -> [UInt8] {
    var b = [UInt8](repeating: 0, count: n)
    if SecRandomCopyBytes(kSecRandomDefault, n, &b) != errSecSuccess {
        // Repli : le générateur système de Swift est lui aussi cryptographique.
        var g = SystemRandomNumberGenerator()
        for i in 0..<n { b[i] = UInt8.random(in: 0...255, using: &g) }
    }
    return b
}

struct SRPClient {
    static let N = BigNum(hex: """
        FFFFFFFFFFFFFFFFC90FDAA22168C234C4C6628B80DC1CD129024E088A67CC74020BBEA63B139B22514A08798E3404DD\
        EF9519B3CD3A431B302B0A6DF25F14374FE1356D6D51C245E485B576625E7EC6F44C42E9A637ED6B0BFF5CB6F406B7ED\
        EE386BFB5A899FA5AE9F24117C4B1FE649286651ECE45B3DC2007CB8A163BF0598DA48361C55D39A69163FA8FD24CF5F\
        83655D23DCA3AD961C62F356208552BB9ED529077096966D670C354E4ABC9804F1746C08CA18217C32905E462E36CE3B\
        E39E772C180E86039B2783A2EC07A28FB5C55DF06F4C52C9DE2BCBF6955817183995497CEA956AE515D2261898FA0510\
        15728E5A8AAAC42DAD33170D04507A33A85521ABDF1CBA64ECFB850458DBEF0A8AEA71575D060C7DB3970F85A6E1E4C7\
        ABF5AE8CDB0933D71E8C94E04A25619DCEE3D2261AD2EE6BF12FFA06D98A0864D87602733EC86A64521F2B18177B200C\
        BBE117577A615D6C770988C0BAD946E208E24FA074E5AB3143DB5BFCE0FD108E4B82D120A93AD2CAFFFFFFFFFFFFFFFF
        """)!
    static let g = BigNum(5)
    static let len = 384
    static let mont = Montgomery(SRPClient.N)

    let a: BigNum
    /// La clé publique A, 384 octets.
    let A: [UInt8]

    init(secret: [UInt8]? = nil) {
        a = BigNum(bytes: secret ?? secureRandom(32))
        A = SRPClient.mont.pow(SRPClient.g, a).bytes(pad: SRPClient.len)
    }

    struct Proof {
        let M1: [UInt8]
        let K: [UInt8]
        let M2: [UInt8]
        /// S commence par un octet nul : les implémentations ne s'accordent
        /// pas toutes sur sa longueur ; l'autre forme peut être tentée.
        let sHasLeadingZero: Bool
    }

    /// Les preuves pour le sel et la clé B reçus, avec le code d'installation.
    func proof(salt: [UInt8], B: [UInt8], username: String = "Pair-Setup",
               password: String, padS: Bool = true) -> Proof? {
        let N = SRPClient.N
        let L = SRPClient.len
        let Bn = BigNum(bytes: B)
        guard !Bn.mod(N).isZero else { return nil }
        let u = BigNum(bytes: sha512(A, Bn.bytes(pad: L)))
        guard !u.isZero else { return nil }
        let k = BigNum(bytes: sha512(N.bytes(pad: L), SRPClient.g.bytes(pad: L)))
        let x = BigNum(bytes: sha512(salt, sha512(Array("\(username):\(password)".utf8))))
        let v = SRPClient.mont.pow(SRPClient.g, x)
        let kv = (k * v).mod(N)
        let bm = Bn.mod(N)
        let base = BigNum.compare(bm.limbs, kv.limbs) >= 0 ? bm - kv : (bm + N) - kv
        let S = SRPClient.mont.pow(base, a + u * x)
        let sBytes = padS ? S.bytes(pad: L) : S.bytes()
        let K = sha512(sBytes)
        let hN = sha512(N.bytes(pad: L))
        let hg = sha512(SRPClient.g.bytes())
        let xor = zip(hN, hg).map { $0 ^ $1 }
        let M1 = sha512(xor, sha512(Array(username.utf8)), salt, A, B, K)
        let M2 = sha512(A, M1, K)
        return Proof(M1: M1, K: K, M2: M2, sHasLeadingZero: S.bytes(pad: L).first == 0)
    }
}

// ─────────────────────────────────────────────────────────
//  TLV8
// ─────────────────────────────────────────────────────────

enum TLV8 {
    static let method: UInt8 = 0, identifier: UInt8 = 1, salt: UInt8 = 2, publicKey: UInt8 = 3
    static let proof: UInt8 = 4, encrypted: UInt8 = 5, state: UInt8 = 6, error: UInt8 = 7
    static let retryDelay: UInt8 = 8, signature: UInt8 = 10, permissions: UInt8 = 11
    static let flags: UInt8 = 19, separator: UInt8 = 0xFF

    /// Encode ; une valeur de plus de 255 octets est découpée en fragments
    /// consécutifs du même type.
    static func encode(_ items: [(UInt8, [UInt8])]) -> [UInt8] {
        var out: [UInt8] = []
        for (t, v) in items {
            if v.isEmpty { out += [t, 0]; continue }
            var i = 0
            while i < v.count {
                let n = min(255, v.count - i)
                out += [t, UInt8(n)]
                out += v[i..<(i + n)]
                i += n
            }
        }
        return out
    }

    /// Décode ; les fragments consécutifs d'un même type sont recollés.
    static func decode(_ d: [UInt8]) -> [UInt8: [UInt8]] {
        var out: [UInt8: [UInt8]] = [:]
        var i = 0
        var last: UInt8?
        while i + 2 <= d.count {
            let t = d[i], n = Int(d[i + 1])
            guard i + 2 + n <= d.count else { break }
            let v = Array(d[(i + 2)..<(i + 2 + n)])
            if t == last, out[t] != nil { out[t]! += v } else { out[t] = v }
            last = t
            i += 2 + n
        }
        return out
    }
}

// ─────────────────────────────────────────────────────────
//  Primitives
// ─────────────────────────────────────────────────────────

enum HAPCrypto {
    static func hkdf(_ ikm: [UInt8], salt: String, info: String) -> SymmetricKey {
        HKDF<SHA512>.deriveKey(inputKeyMaterial: SymmetricKey(data: ikm), salt: Data(salt.utf8),
                               info: Data(info.utf8), outputByteCount: 32)
    }
    static func bytes(_ k: SymmetricKey) -> [UInt8] { k.withUnsafeBytes { Array($0) } }

    /// Nonce d'appairage : 4 octets nuls puis « PS-Msg05 », etc.
    static func nonce(_ label: String) -> [UInt8] { [0, 0, 0, 0] + Array(label.utf8) }
    /// Nonce de session : 4 octets nuls puis le compteur sur 8 octets petit-boutistes.
    static func nonce(_ counter: UInt64) -> [UInt8] {
        var c = counter.littleEndian
        return [0, 0, 0, 0] + withUnsafeBytes(of: &c) { Array($0) }
    }

    /// Chiffre ; rend chiffré ‖ étiquette (16 octets).
    static func seal(_ plain: [UInt8], key: SymmetricKey, nonce: [UInt8], aad: [UInt8] = []) throws -> [UInt8] {
        let box = try ChaChaPoly.seal(plain, using: key, nonce: ChaChaPoly.Nonce(data: nonce), authenticating: aad)
        return Array(box.ciphertext) + Array(box.tag)
    }
    static func open(_ sealed: [UInt8], key: SymmetricKey, nonce: [UInt8], aad: [UInt8] = []) throws -> [UInt8] {
        guard sealed.count >= 16 else { throw CryptoKitError.incorrectParameterSize }
        let box = try ChaChaPoly.SealedBox(nonce: ChaChaPoly.Nonce(data: nonce),
                                           ciphertext: sealed.prefix(sealed.count - 16),
                                           tag: sealed.suffix(16))
        return Array(try ChaChaPoly.open(box, using: key, authenticating: aad))
    }
}

/// Le chiffrement d'une session vérifiée : trames d'au plus 1024 octets,
/// longueur en clair (données associées), un compteur par sens.
final class HAPFrameCipher {
    private let writeKey: SymmetricKey
    private let readKey: SymmetricKey
    private var writeCount: UInt64 = 0
    private var readCount: UInt64 = 0

    init(writeKey: SymmetricKey, readKey: SymmetricKey) {
        self.writeKey = writeKey
        self.readKey = readKey
    }

    func seal(_ plain: [UInt8]) throws -> [UInt8] {
        var out: [UInt8] = []
        var i = 0
        repeat {
            let n = min(1024, plain.count - i)
            let len: [UInt8] = [UInt8(n & 0xFF), UInt8(n >> 8)]
            out += len
            out += try HAPCrypto.seal(Array(plain[i..<(i + n)]), key: writeKey,
                                      nonce: HAPCrypto.nonce(writeCount), aad: len)
            writeCount += 1
            i += n
        } while i < plain.count
        return out
    }

    /// Consomme les trames complètes du tampon et rend leur clair.
    func open(_ buffer: inout [UInt8]) throws -> [UInt8] {
        var out: [UInt8] = []
        while buffer.count >= 2 {
            let n = Int(buffer[0]) | Int(buffer[1]) << 8
            guard buffer.count >= 2 + n + 16 else { break }
            let len = Array(buffer[0..<2])
            out += try HAPCrypto.open(Array(buffer[2..<(2 + n + 16)]), key: readKey,
                                      nonce: HAPCrypto.nonce(readCount), aad: len)
            readCount += 1
            buffer.removeFirst(2 + n + 16)
        }
        return out
    }
}
