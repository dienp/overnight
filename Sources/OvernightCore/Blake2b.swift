import Foundation

private typealias Row = SIMD4<UInt64>

/// BLAKE2b-512 (RFC 7693) of everything `fill` yields. `fill` writes the next
/// bytes into the buffer and returns how many, or 0 at the end, so a file of
/// any size is hashed in 64 KB.
func blake2b512(_ fill: (UnsafeMutableRawBufferPointer) throws -> Int) rethrows -> Data {
    let buffer = UnsafeMutableRawBufferPointer.allocate(byteCount: 64 * 1024, alignment: 8)
    defer { buffer.deallocate() }
    // The parameter block: a 64-byte digest, no key, sequential mode.
    var h = (iv.0, iv.1)
    h.0[0] ^= 0x0101_0040
    var count: UInt64 = 0
    var have = 0
    while true {
        let n = try fill(UnsafeMutableRawBufferPointer(rebasing: buffer[have...]))
        if n == 0 { break }
        have += n
        // The last block is compressed differently, so one always stays behind.
        let whole = (have - 1) / 128 * 128
        for at in stride(from: 0, to: whole, by: 128) {
            count += 128
            compress(&h, UnsafeRawPointer(buffer.baseAddress! + at), count, last: false)
        }
        have -= whole
        memmove(buffer.baseAddress!, buffer.baseAddress! + whole, have)
    }
    memset(buffer.baseAddress! + have, 0, 128 - have)
    compress(&h, UnsafeRawPointer(buffer.baseAddress!), count + UInt64(have), last: true)
    // Every Mac is little-endian, as BLAKE2b's words are.
    return withUnsafeBytes(of: h) { Data($0) }
}

private let iv: (Row, Row) = (
    Row(0x6a09_e667_f3bc_c908, 0xbb67_ae85_84ca_a73b, 0x3c6e_f372_fe94_f82b, 0xa54f_f53a_5f1d_36f1),
    Row(0x510e_527f_ade6_82d1, 0x9b05_688c_2b3e_6c1f, 0x1f83_d9ab_fb41_bd6b, 0x5be0_cd19_137e_2179)
)

/// The message word order of each round, a hex digit per word. Rounds 11 and
/// 12 repeat the first two.
private let sigma: [UInt64] = [
    0x0123_4567_89ab_cdef, 0xea48_9fd6_1c02_b753, 0xb8c0_52fd_ae36_7194, 0x7931_dcbe_265a_40f8,
    0x9057_24af_e1bc_683d, 0x2c6a_0b83_4d75_fe19, 0xc51f_ed4a_0763_928b, 0xdb7e_c139_50f4_862a,
    0x6fe9_b308_c2d7_14a5, 0xa284_7615_fb9e_3cd0, 0x0123_4567_89ab_cdef, 0xea48_9fd6_1c02_b753,
]

private func compress(_ h: inout (Row, Row), _ block: UnsafeRawPointer, _ count: UInt64, last: Bool) {
    var (a, b) = h
    var (c, d) = iv
    d[0] ^= count
    if last { d[2] = ~d[2] }
    for order in sigma {
        @inline(__always) func words(_ first: UInt64) -> Row {
            @inline(__always) func word(_ i: UInt64) -> UInt64 {
                block.load(fromByteOffset: Int(order >> (60 - 4 * i) & 15) * 8, as: UInt64.self)
            }
            return Row(word(first), word(first + 2), word(first + 4), word(first + 6))
        }
        // The columns, then the diagonals, turned into columns and back.
        mix(&a, &b, &c, &d, words(0), words(1))
        b = Row(b[1], b[2], b[3], b[0]); c = Row(c[2], c[3], c[0], c[1]); d = Row(d[3], d[0], d[1], d[2])
        mix(&a, &b, &c, &d, words(8), words(9))
        b = Row(b[3], b[0], b[1], b[2]); c = Row(c[2], c[3], c[0], c[1]); d = Row(d[1], d[2], d[3], d[0])
    }
    h.0 ^= a ^ c
    h.1 ^= b ^ d
}

@inline(__always)
private func mix(_ a: inout Row, _ b: inout Row, _ c: inout Row, _ d: inout Row, _ x: Row, _ y: Row) {
    @inline(__always) func rotate(_ v: Row, _ n: UInt64) -> Row { v &>> Row(repeating: n) | v &<< Row(repeating: 64 - n) }
    a = a &+ b &+ x; d = rotate(d ^ a, 32)
    c = c &+ d;      b = rotate(b ^ c, 24)
    a = a &+ b &+ y; d = rotate(d ^ a, 16)
    c = c &+ d;      b = rotate(b ^ c, 63)
}
