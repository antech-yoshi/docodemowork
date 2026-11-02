import Foundation

/// リトルエンディアンの単純なバイナリ書き込み。高頻度メッセージ（ポインター移動・映像）用。
public struct ByteWriter {
    public private(set) var data: Data

    public init(capacity: Int = 32) {
        data = Data()
        data.reserveCapacity(capacity)
    }

    public mutating func u8(_ v: UInt8) { data.append(v) }
    public mutating func bool(_ v: Bool) { data.append(v ? 1 : 0) }

    public mutating func u16(_ v: UInt16) { appendLE(v) }
    public mutating func u32(_ v: UInt32) { appendLE(v) }
    public mutating func u64(_ v: UInt64) { appendLE(v) }
    public mutating func f32(_ v: Float) { appendLE(v.bitPattern) }
    public mutating func f64(_ v: Double) { appendLE(v.bitPattern) }

    /// 長さを持たない生バイト（固定長フィールドや末尾ペイロード用）
    public mutating func raw(_ d: Data) { data.append(d) }

    /// u32 長さ + バイト列
    public mutating func bytes(_ d: Data) {
        u32(UInt32(d.count))
        data.append(d)
    }

    public mutating func string(_ s: String) { bytes(Data(s.utf8)) }

    private mutating func appendLE<T: FixedWidthInteger>(_ v: T) {
        withUnsafeBytes(of: v.littleEndian) { data.append(contentsOf: $0) }
    }
}

public enum ByteReaderError: Error, Equatable {
    case outOfBounds
    case invalidString
    case invalidValue(String)
}

/// `ByteWriter` の対になる読み取り。Data のスライス（startIndex ≠ 0）にも対応する。
public struct ByteReader {
    public let data: Data
    public private(set) var offset: Int

    public init(_ data: Data) {
        self.data = data
        offset = data.startIndex
    }

    public var remainingCount: Int { data.endIndex - offset }
    public var isAtEnd: Bool { offset >= data.endIndex }

    public mutating func u8() throws -> UInt8 {
        guard remainingCount >= 1 else { throw ByteReaderError.outOfBounds }
        defer { offset += 1 }
        return data[offset]
    }

    public mutating func bool() throws -> Bool { try u8() != 0 }
    public mutating func u16() throws -> UInt16 { try readLE() }
    public mutating func u32() throws -> UInt32 { try readLE() }
    public mutating func u64() throws -> UInt64 { try readLE() }
    public mutating func f32() throws -> Float { Float(bitPattern: try readLE()) }
    public mutating func f64() throws -> Double { Double(bitPattern: try readLE()) }

    public mutating func raw(count: Int) throws -> Data {
        guard count >= 0, remainingCount >= count else { throw ByteReaderError.outOfBounds }
        defer { offset += count }
        return data.subdata(in: offset..<(offset + count))
    }

    public mutating func bytes() throws -> Data {
        let count = Int(try u32())
        return try raw(count: count)
    }

    public mutating func string() throws -> String {
        guard let s = String(data: try bytes(), encoding: .utf8) else { throw ByteReaderError.invalidString }
        return s
    }

    /// 残り全部（映像フレーム本体など）。コピーを避けるためスライスで返す。
    public mutating func rest() -> Data {
        defer { offset = data.endIndex }
        return data[offset..<data.endIndex]
    }

    private mutating func readLE<T: FixedWidthInteger>() throws -> T {
        let size = MemoryLayout<T>.size
        guard remainingCount >= size else { throw ByteReaderError.outOfBounds }
        var value: T = 0
        withUnsafeMutableBytes(of: &value) { dst in
            data.copyBytes(to: dst.bindMemory(to: UInt8.self), from: offset..<(offset + size))
        }
        offset += size
        return T(littleEndian: value)
    }
}
