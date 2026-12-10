import Compression
import Foundation

/// Unpacks a ZIP archive (stored and deflated entries, as Chrome extension packages use) into a folder,
/// with nothing but Foundation and Compression: the iPhone has no `ditto`.
nonisolated enum ZipReader {
    enum Failure: LocalizedError {
        case corrupt, unsupported(Int), unsafePath(String)
        var errorDescription: String? {
            switch self {
            case .corrupt: "The archive is damaged."
            case .unsupported(let method): "The archive uses an unsupported compression method (\(method))."
            case .unsafePath(let name): "The archive has a file outside its folder (\(name))."
            }
        }
    }

    static func extract(_ data: Data, to folder: URL) throws {
        let b = [UInt8](data)
        func u16(_ o: Int) -> Int { Int(b[o]) | Int(b[o + 1]) << 8 }
        func u32(_ o: Int) -> Int { u16(o) | u16(o + 2) << 16 }
        guard b.count >= 22 else { throw Failure.corrupt }

        // The end-of-central-directory record, within the last 64 KiB (it may be followed by a comment).
        var end = -1
        var i = b.count - 22
        let stop = max(0, b.count - 22 - 65_535)
        while i >= stop {
            if b[i] == 0x50, b[i + 1] == 0x4B, b[i + 2] == 0x05, b[i + 3] == 0x06 { end = i; break }
            i -= 1
        }
        guard end >= 0 else { throw Failure.corrupt }
        let count = u16(end + 10)
        var p = u32(end + 16)

        let files = FileManager.default
        let root = folder.standardizedFileURL
        try files.createDirectory(at: root, withIntermediateDirectories: true)
        for _ in 0..<count {
            guard p + 46 <= b.count, u32(p) == 0x0201_4B50 else { throw Failure.corrupt }
            let method = u16(p + 10), packed = u32(p + 20), size = u32(p + 24)
            let nameLength = u16(p + 28), extraLength = u16(p + 30), commentLength = u16(p + 32)
            let local = u32(p + 42)
            guard p + 46 + nameLength <= b.count else { throw Failure.corrupt }
            let name = String(decoding: b[(p + 46)..<(p + 46 + nameLength)], as: UTF8.self)
            p += 46 + nameLength + extraLength + commentLength

            // macOS metadata that archivers add: not part of the extension.
            if name.hasPrefix("__MACOSX/") || name.split(separator: "/").last?.hasPrefix("._") == true { continue }
            let target = root.appendingPathComponent(name).standardizedFileURL
            guard target.path.hasPrefix(root.path + "/") else { throw Failure.unsafePath(name) }
            if name.hasSuffix("/") {
                try files.createDirectory(at: target, withIntermediateDirectories: true)
                continue
            }

            guard local + 30 <= b.count, u32(local) == 0x0403_4B50 else { throw Failure.corrupt }
            let start = local + 30 + u16(local + 26) + u16(local + 28)
            guard start + packed <= b.count else { throw Failure.corrupt }
            let raw = Data(b[start..<(start + packed)])
            let contents: Data
            switch method {
            case 0: contents = raw
            case 8: contents = try inflate(raw, size: size)
            default: throw Failure.unsupported(method)
            }
            try files.createDirectory(at: target.deletingLastPathComponent(), withIntermediateDirectories: true)
            try contents.write(to: target)
        }
    }

    /// Raw DEFLATE (what ZIP stores), which is Compression's ZLIB algorithm.
    private static func inflate(_ input: Data, size: Int) throws -> Data {
        guard size > 0 else { return Data() }
        var output = Data(count: size)
        let written = output.withUnsafeMutableBytes { dst in
            input.withUnsafeBytes { src in
                compression_decode_buffer(dst.bindMemory(to: UInt8.self).baseAddress!, size,
                                          src.bindMemory(to: UInt8.self).baseAddress!, input.count,
                                          nil, COMPRESSION_ZLIB)
            }
        }
        guard written == size else { throw Failure.corrupt }
        return output
    }
}
