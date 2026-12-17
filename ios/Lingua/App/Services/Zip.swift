import Foundation
import Compression

/* Zip reading and writing for the two formats the app handles: lesson
 * packages (.lpkg, written by Python's zipfile) and the flashcard export.
 *
 * Reading streams from disk, so a 500 MB package is never held in memory:
 * the media entry is copied straight to its final location. Stored and
 * deflated entries are both supported, and zip64 for very large files.
 */

enum ZipError: LocalizedError {
    case notZip, damaged(String), unsupported(String)
    var errorDescription: String? {
        switch self {
        case .notZip: return "Not a valid package file"
        case .damaged(let s): return "Damaged package (\(s))"
        case .unsupported(let s): return "Unsupported package (\(s))"
        }
    }
}

struct ZipEntry {
    var name: String
    var method: UInt16
    var compressedSize: UInt64
    var uncompressedSize: UInt64
    var localHeaderOffset: UInt64
}

final class ZipReader {
    private let handle: FileHandle
    let entries: [String: ZipEntry]

    init(url: URL) throws {
        handle = try FileHandle(forReadingFrom: url)
        let size = try handle.seekToEnd()
        entries = try ZipReader.readDirectory(handle, fileSize: size)
    }

    deinit { try? handle.close() }

    private static func readDirectory(_ h: FileHandle, fileSize: UInt64) throws -> [String: ZipEntry] {
        guard fileSize >= 22 else { throw ZipError.notZip }
        // End of central directory: in the last 64 KB + 22 bytes.
        let tailLen = min(fileSize, 65_557)
        try h.seek(toOffset: fileSize - tailLen)
        let tail = try h.read(upToCount: Int(tailLen)) ?? Data()
        let t = [UInt8](tail)

        var eocd = -1
        var i = t.count - 22
        while i >= 0 {
            if t.u32(i) == 0x0605_4b50 { eocd = i; break }
            i -= 1
        }
        guard eocd >= 0 else { throw ZipError.notZip }

        var count = UInt64(t.u16(eocd + 10))
        var cdOffset = UInt64(t.u32(eocd + 16))
        var cdSize = UInt64(t.u32(eocd + 12))

        // zip64 locator sits just before the classic record.
        if eocd >= 20, t.u32(eocd - 20) == 0x0706_4b50 {
            let z64Offset = t.u64(eocd - 20 + 8)
            try h.seek(toOffset: z64Offset)
            let z = [UInt8](try h.read(upToCount: 56) ?? Data())
            guard z.count >= 56, z.u32(0) == 0x0606_4b50 else { throw ZipError.damaged("zip64 record") }
            count = z.u64(32)
            cdSize = z.u64(40)
            cdOffset = z.u64(48)
        }

        try h.seek(toOffset: cdOffset)
        let cd = [UInt8](try h.read(upToCount: Int(cdSize)) ?? Data())
        var out: [String: ZipEntry] = [:]
        var off = 0
        for _ in 0..<count {
            guard off + 46 <= cd.count, cd.u32(off) == 0x0201_4b50 else { throw ZipError.damaged("central directory") }
            let method = cd.u16(off + 10)
            var csize = UInt64(cd.u32(off + 20))
            var usize = UInt64(cd.u32(off + 24))
            let nameLen = Int(cd.u16(off + 28))
            let extraLen = Int(cd.u16(off + 30))
            let cmtLen = Int(cd.u16(off + 32))
            var local = UInt64(cd.u32(off + 42))
            let name = String(decoding: cd[(off + 46)..<(off + 46 + nameLen)], as: UTF8.self)

            // zip64 extended information: only the fields that overflowed are present.
            var e = off + 46 + nameLen
            let eEnd = e + extraLen
            while e + 4 <= eEnd {
                let tag = cd.u16(e), len = Int(cd.u16(e + 2))
                if tag == 0x0001 {
                    var p = e + 4
                    if usize == 0xFFFF_FFFF { usize = cd.u64(p); p += 8 }
                    if csize == 0xFFFF_FFFF { csize = cd.u64(p); p += 8 }
                    if local == 0xFFFF_FFFF { local = cd.u64(p); p += 8 }
                }
                e += 4 + len
            }

            out[name] = ZipEntry(name: name, method: method, compressedSize: csize,
                                 uncompressedSize: usize, localHeaderOffset: local)
            off += 46 + nameLen + extraLen + cmtLen
        }
        return out
    }

    private func dataStart(_ e: ZipEntry) throws -> UInt64 {
        try handle.seek(toOffset: e.localHeaderOffset)
        let lh = [UInt8](try handle.read(upToCount: 30) ?? Data())
        guard lh.count == 30, lh.u32(0) == 0x0403_4b50 else { throw ZipError.damaged("local header") }
        return e.localHeaderOffset + 30 + UInt64(lh.u16(26)) + UInt64(lh.u16(28))
    }

    /// Whole entry in memory. For the small JSON files only.
    func data(_ name: String) throws -> Data {
        guard let e = entries[name] else { throw ZipError.damaged("missing \(name)") }
        if e.method == 8 {
            // Read the compressed bytes whole and let Foundation inflate them
            // (raw DEFLATE, as the PWA's DecompressionStream("deflate-raw")).
            // The streaming inflater is kept as a second try.
            try handle.seek(toOffset: try dataStart(e))
            let raw = try handle.read(upToCount: Int(e.compressedSize)) ?? Data()
            guard raw.count == Int(e.compressedSize) else {
                throw ZipError.damaged("\(name) is cut short: \(raw.count) of \(e.compressedSize) bytes")
            }
            if let d = try? (raw as NSData).decompressed(using: .zlib) as Data,
               d.count == Int(e.uncompressedSize) {
                return d
            }
        }
        var out = Data()
        try stream(e) { out.append($0) }
        if out.count != Int(e.uncompressedSize) {
            throw ZipError.damaged("\(name) unpacked to \(out.count) bytes, expected \(e.uncompressedSize)")
        }
        return out
    }

    /// Copy an entry to a file, chunk by chunk.
    func extract(_ name: String, to url: URL) throws {
        guard let e = entries[name] else { throw ZipError.damaged("missing \(name)") }
        FileManager.default.createFile(atPath: url.path, contents: nil)
        let out = try FileHandle(forWritingTo: url)
        defer { try? out.close() }
        try stream(e) { try out.write(contentsOf: $0) }
    }

    private func stream(_ e: ZipEntry, _ sink: (Data) throws -> Void) throws {
        let start = try dataStart(e)
        try handle.seek(toOffset: start)
        var remaining = e.compressedSize
        let chunk = 4 << 20

        switch e.method {
        case 0:
            while remaining > 0 {
                let n = Int(min(UInt64(chunk), remaining))
                guard let d = try handle.read(upToCount: n), !d.isEmpty else { throw ZipError.damaged("truncated") }
                try sink(d)
                remaining -= UInt64(d.count)
            }
        case 8:
            let inflater = try Inflater()
            while remaining > 0 {
                let n = Int(min(UInt64(chunk), remaining))
                guard let d = try handle.read(upToCount: n), !d.isEmpty else { throw ZipError.damaged("truncated") }
                remaining -= UInt64(d.count)
                try inflater.feed(d, final: remaining == 0, sink)
            }
        default:
            throw ZipError.unsupported("compression method \(e.method)")
        }
    }
}

/// Raw DEFLATE (RFC 1951), which is what Apple's COMPRESSION_ZLIB decodes.
private final class Inflater {
    private var stream: compression_stream
    private let dstSize = 1 << 20
    private let dst: UnsafeMutablePointer<UInt8>

    init() throws {
        dst = UnsafeMutablePointer<UInt8>.allocate(capacity: dstSize)
        let placeholder = UnsafeMutablePointer<UInt8>.allocate(capacity: 1)
        stream = compression_stream(dst_ptr: placeholder, dst_size: 0, src_ptr: placeholder, src_size: 0, state: nil)
        placeholder.deallocate()
        guard compression_stream_init(&stream, COMPRESSION_STREAM_DECODE, COMPRESSION_ZLIB) == COMPRESSION_STATUS_OK else {
            dst.deallocate()
            throw ZipError.unsupported("inflate")
        }
    }

    deinit {
        compression_stream_destroy(&stream)
        dst.deallocate()
    }

    func feed(_ input: Data, final: Bool, _ sink: (Data) throws -> Void) throws {
        try input.withUnsafeBytes { (raw: UnsafeRawBufferPointer) in
            guard let base = raw.bindMemory(to: UInt8.self).baseAddress else { return }
            stream.src_ptr = base
            stream.src_size = input.count
            let flags = final ? Int32(COMPRESSION_STREAM_FINALIZE.rawValue) : 0
            while true {
                stream.dst_ptr = dst
                stream.dst_size = dstSize
                let status = compression_stream_process(&stream, flags)
                let produced = dstSize - stream.dst_size
                if produced > 0 { try sink(Data(bytes: dst, count: produced)) }
                switch status {
                case COMPRESSION_STATUS_OK:
                    if stream.src_size == 0 && produced < dstSize { return }
                case COMPRESSION_STATUS_END:
                    return
                default:
                    throw ZipError.damaged("inflate failed")
                }
            }
        }
    }
}

/* ---- writing: everything STORED --------------------------------------------
 * mp3 does not compress and the rest is tiny, so storing costs nothing and
 * needs no compressor. Same layout the PWA's Anki export produced.
 */
enum ZipWriter {
    static func store(_ files: [(name: String, data: Data)]) -> Data {
        var out = Data()
        var central = Data()
        for f in files {
            let name = Data(f.name.utf8)
            let crc = CRC32.checksum(f.data)
            let size = UInt32(f.data.count)
            let offset = UInt32(out.count)

            out.le32(0x0403_4b50); out.le16(20); out.le16(0x0800); out.le16(0)
            out.le16(0); out.le16(0x21)                      // time, date (1980-01-01)
            out.le32(crc); out.le32(size); out.le32(size)
            out.le16(UInt16(name.count)); out.le16(0)
            out.append(name); out.append(f.data)

            central.le32(0x0201_4b50); central.le16(20); central.le16(20); central.le16(0x0800); central.le16(0)
            central.le16(0); central.le16(0x21)
            central.le32(crc); central.le32(size); central.le32(size)
            central.le16(UInt16(name.count)); central.le16(0); central.le16(0)
            central.le16(0); central.le16(0); central.le32(0); central.le32(offset)
            central.append(name)
        }
        let cdOffset = UInt32(out.count)
        out.append(central)
        out.le32(0x0605_4b50); out.le16(0); out.le16(0)
        out.le16(UInt16(files.count)); out.le16(UInt16(files.count))
        out.le32(UInt32(central.count)); out.le32(cdOffset); out.le16(0)
        return out
    }
}

enum CRC32 {
    static let table: [UInt32] = (0..<256).map { i -> UInt32 in
        var c = UInt32(i)
        for _ in 0..<8 { c = (c & 1) != 0 ? (0xEDB8_8320 ^ (c >> 1)) : (c >> 1) }
        return c
    }
    static func checksum(_ d: Data) -> UInt32 {
        var c: UInt32 = 0xFFFF_FFFF
        for b in d { c = table[Int((c ^ UInt32(b)) & 0xFF)] ^ (c >> 8) }
        return c ^ 0xFFFF_FFFF
    }
}

private extension Array where Element == UInt8 {
    func u16(_ i: Int) -> UInt16 { UInt16(self[i]) | UInt16(self[i + 1]) << 8 }
    func u32(_ i: Int) -> UInt32 {
        UInt32(self[i]) | UInt32(self[i + 1]) << 8 | UInt32(self[i + 2]) << 16 | UInt32(self[i + 3]) << 24
    }
    func u64(_ i: Int) -> UInt64 { UInt64(u32(i)) | UInt64(u32(i + 4)) << 32 }
}

private extension Data {
    mutating func le16(_ v: UInt16) { var x = v.littleEndian; Swift.withUnsafeBytes(of: &x) { append(contentsOf: $0) } }
    mutating func le32(_ v: UInt32) { var x = v.littleEndian; Swift.withUnsafeBytes(of: &x) { append(contentsOf: $0) } }
}
