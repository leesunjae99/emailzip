import Foundation

/// Incremental CRC-32 (IEEE 802.3, as used by zip), slice-by-8.
public struct CRC32: Sendable {
    private var state: UInt32 = 0xFFFF_FFFF

    public init() {}

    /// 8 tables of 256 entries, flattened.
    private static let tables: [UInt32] = {
        var t = [UInt32](repeating: 0, count: 256 * 8)
        for i in 0..<256 {
            var c = UInt32(i)
            for _ in 0..<8 { c = (c & 1) != 0 ? (0xEDB8_8320 ^ (c >> 1)) : (c >> 1) }
            t[i] = c
        }
        for i in 0..<256 {
            for k in 1..<8 {
                let prev = t[(k - 1) * 256 + i]
                t[k * 256 + i] = (prev >> 8) ^ t[Int(prev & 0xFF)]
            }
        }
        return t
    }()

    public mutating func update(_ data: Data) {
        data.withUnsafeBytes { update($0) }
    }

    public mutating func update(_ bytes: UnsafeRawBufferPointer) {
        guard var p = bytes.baseAddress else { return }
        var n = bytes.count
        var crc = state
        Self.tables.withUnsafeBufferPointer { (t: UnsafeBufferPointer<UInt32>) -> Void in
            while n >= 8 {
                let lo: UInt32 = UInt32(littleEndian: p.loadUnaligned(as: UInt32.self)) ^ crc
                let hi: UInt32 = UInt32(littleEndian: p.loadUnaligned(fromByteOffset: 4, as: UInt32.self))
                let i0 = 7 * 256 + Int(lo & 0xFF)
                let i1 = 6 * 256 + Int((lo >> 8) & 0xFF)
                let i2 = 5 * 256 + Int((lo >> 16) & 0xFF)
                let i3 = 4 * 256 + Int(lo >> 24)
                let i4 = 3 * 256 + Int(hi & 0xFF)
                let i5 = 2 * 256 + Int((hi >> 8) & 0xFF)
                let i6 = 1 * 256 + Int((hi >> 16) & 0xFF)
                let i7 = Int(hi >> 24)
                var r: UInt32 = t[i0] ^ t[i1]
                r ^= t[i2] ^ t[i3]
                r ^= t[i4] ^ t[i5]
                r ^= t[i6] ^ t[i7]
                crc = r
                p += 8
                n -= 8
            }
            while n > 0 {
                crc = (crc >> 8) ^ t[Int((crc ^ UInt32(p.load(as: UInt8.self))) & 0xFF)]
                p += 1
                n -= 1
            }
        }
        state = crc
    }

    public var checksum: UInt32 { ~state }
}
