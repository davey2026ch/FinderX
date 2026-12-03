import Foundation
import zlib

/// 轻量 zip 读取器（只读，足够解析 pptx / docx / xlsx）。
///
/// 不引入第三方库：直接按 ZIP 规范读中央目录，再用 zlib 解压。
/// 只支持 store(0) 和 deflate(8) 两种压缩方式 —— Office 文档只用这两种。
struct ZipLite {
    private let handle: FileHandle
    private let entries: [String: Entry]

    struct Entry {
        let name: String
        let compressionMethod: UInt16
        let compressedSize: Int
        let uncompressedSize: Int
        let localHeaderOffset: Int
    }

    /// 包里所有条目名
    var entryNames: [String] { Array(entries.keys) }

    init?(url: URL) {
        guard let h = try? FileHandle(forReadingFrom: url) else { return nil }
        handle = h
        guard let parsed = Self.readCentralDirectory(handle: h) else {
            try? h.close()
            return nil
        }
        entries = parsed
    }

    /// 读取某个条目的解压后数据
    func data(for name: String) -> Data? {
        guard let e = entries[name] else { return nil }

        // 定位到本地文件头，读出文件名和扩展区长度，跳过它们拿到数据
        guard (try? handle.seek(toOffset: UInt64(e.localHeaderOffset))) != nil,
              let local = try? handle.read(upToCount: 30),
              local.count == 30 else { return nil }

        let nameLen = Int(Self.u16(local, 26))
        let extraLen = Int(Self.u16(local, 28))
        let dataStart = UInt64(e.localHeaderOffset + 30 + nameLen + extraLen)

        guard (try? handle.seek(toOffset: dataStart)) != nil,
              let raw = try? handle.read(upToCount: e.compressedSize),
              raw.count == e.compressedSize else { return nil }

        switch e.compressionMethod {
        case 0:
            return raw
        case 8:
            return Self.rawInflate(raw, expectedSize: e.uncompressedSize)
        default:
            return nil
        }
    }

    // MARK: - 中央目录

    private static func readCentralDirectory(handle: FileHandle) -> [String: Entry]? {
        guard let size = try? handle.seekToEnd(), size > 22 else { return nil }

        // 从文件尾往前找 EOCD 签名 0x06054b50（最多回退 64KB，兼容有注释的 zip）
        let maxBack: UInt64 = min(size, 65557)
        guard (try? handle.seek(toOffset: size - maxBack)) != nil,
              let tail = try? handle.read(upToCount: Int(maxBack)),
              tail.count >= 22 else { return nil }

        var eocdIndex: Int?
        var i = tail.count - 22
        while i >= 0 {
            if tail[i] == 0x50, tail[i+1] == 0x4b, tail[i+2] == 0x05, tail[i+3] == 0x06 {
                eocdIndex = i
                break
            }
            i -= 1
        }
        guard let eocd = eocdIndex else { return nil }

        let entryCount = Int(u16(tail, eocd + 10))
        let cdOffset = Int(u32(tail, eocd + 16))
        let cdSize = Int(u32(tail, eocd + 12))
        guard cdSize > 0, entryCount > 0 else { return nil }

        guard (try? handle.seek(toOffset: UInt64(cdOffset))) != nil,
              let cd = try? handle.read(upToCount: cdSize) else { return nil }

        var out: [String: Entry] = [:]
        var p = 0
        for _ in 0..<entryCount {
            guard p + 46 <= cd.count else { break }
            guard cd[p] == 0x50, cd[p+1] == 0x4b, cd[p+2] == 0x01, cd[p+3] == 0x02 else { break }

            let method = u16(cd, p + 10)
            let compSize = Int(u32(cd, p + 20))
            let uncompSize = Int(u32(cd, p + 24))
            let nameLen = Int(u16(cd, p + 28))
            let extraLen = Int(u16(cd, p + 30))
            let commentLen = Int(u16(cd, p + 32))
            let localOffset = Int(u32(cd, p + 42))

            guard p + 46 + nameLen <= cd.count else { break }
            let nameData = cd.subdata(in: (p + 46)..<(p + 46 + nameLen))
            let name = String(data: nameData, encoding: .utf8) ?? ""

            if !name.isEmpty {
                out[name] = Entry(name: name,
                                  compressionMethod: method,
                                  compressedSize: compSize,
                                  uncompressedSize: uncompSize,
                                  localHeaderOffset: localOffset)
            }
            p += 46 + nameLen + extraLen + commentLen
        }
        return out
    }

    // MARK: - 字节读取（小端）

    private static func u16(_ d: Data, _ o: Int) -> UInt16 {
        guard o + 1 < d.count else { return 0 }
        return UInt16(d[o]) | (UInt16(d[o+1]) << 8)
    }

    private static func u32(_ d: Data, _ o: Int) -> UInt32 {
        guard o + 3 < d.count else { return 0 }
        return UInt32(d[o]) | (UInt32(d[o+1]) << 8) | (UInt32(d[o+2]) << 16) | (UInt32(d[o+3]) << 24)
    }

    // MARK: - deflate 解压

    /// 用 zlib 的 raw inflate 解压（zip 用的是无 zlib 头的 raw deflate）
    static func rawInflate(_ data: Data, expectedSize: Int) -> Data? {
        guard expectedSize > 0, expectedSize < 200 * 1024 * 1024 else { return nil }

        var out = Data(count: expectedSize)
        var stream = z_stream()
        var status: Int32 = Z_OK

        // -MAX_WBITS 表示 raw deflate
        status = zlib.inflateInit2_(&stream, -MAX_WBITS, ZLIB_VERSION, Int32(MemoryLayout<z_stream>.size))
        guard status == Z_OK else { return nil }
        defer { zlib.inflateEnd(&stream) }

        status = data.withUnsafeBytes { (srcRaw: UnsafeRawBufferPointer) -> Int32 in
            guard let src = srcRaw.bindMemory(to: Bytef.self).baseAddress else { return Z_DATA_ERROR }
            return out.withUnsafeMutableBytes { (dstRaw: UnsafeMutableRawBufferPointer) -> Int32 in
                guard let dst = dstRaw.bindMemory(to: Bytef.self).baseAddress else { return Z_DATA_ERROR }
                stream.next_in = UnsafeMutablePointer<Bytef>(mutating: src)
                stream.avail_in = uInt(data.count)
                stream.next_out = dst
                stream.avail_out = uInt(expectedSize)
                return zlib.inflate(&stream, Z_FINISH)
            }
        }

        guard status == Z_STREAM_END || status == Z_OK else { return nil }
        let produced = Int(stream.total_out)
        guard produced > 0 else { return nil }
        return out.prefix(produced)
    }
}
