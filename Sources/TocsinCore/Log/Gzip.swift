import Foundation
import zlib

/// gzip files through the zlib that ships with macOS, for compressed journals (plan step 8.3).
public enum Gzip {
    public struct Failure: Error, Sendable, Equatable, CustomStringConvertible {
        public let message: String

        public var description: String { "gzip: \(message)" }
    }

    private static let chunkBytes: Int = 64 << 10

    /// The data as one gzip member.
    public static func compress(_ data: Data) throws(Failure) -> Data {
        var stream: z_stream = z_stream()
        // 15 window bits, plus 16 for a gzip header and trailer
        guard deflateInit2_(&stream, Z_DEFAULT_COMPRESSION, Z_DEFLATED, 15 + 16, 8, Z_DEFAULT_STRATEGY, zlibVersion(),
                            Int32(MemoryLayout<z_stream>.size)) == Z_OK else { throw Failure(message: "cannot start compressing") }
        defer { deflateEnd(&stream) }
        return try run(&stream, input: data, limit: .max) { stream, flush in deflate(&stream, flush) }
    }

    /// The data of a gzip file (or a zlib stream), at most `limit` bytes of it.
    public static func decompress(_ data: Data, limit: Int = 1 << 30) throws(Failure) -> Data {
        var stream: z_stream = z_stream()
        // 15 window bits, plus 32 to read either header
        guard inflateInit2_(&stream, 15 + 32, zlibVersion(), Int32(MemoryLayout<z_stream>.size)) == Z_OK else {
            throw Failure(message: "cannot start decompressing")
        }
        defer { inflateEnd(&stream) }
        return try run(&stream, input: data, limit: limit) { stream, flush in inflate(&stream, flush) }
    }

    /// Feeds all of `input` at once and collects the output until the stream ends.
    private static func run(_ stream: inout z_stream, input: Data, limit: Int,
                            step: (inout z_stream, Int32) -> Int32) throws(Failure) -> Data {
        var output: Data = Data()
        var chunk: [UInt8] = [UInt8](repeating: 0, count: chunkBytes)
        var input: Data = input
        let result: Int32 = input.withUnsafeMutableBytes { (source: UnsafeMutableRawBufferPointer) -> Int32 in
            stream.next_in = source.bindMemory(to: Bytef.self).baseAddress
            stream.avail_in = uInt(source.count)
            while true {
                let status: Int32 = chunk.withUnsafeMutableBytes { (target: UnsafeMutableRawBufferPointer) -> Int32 in
                    stream.next_out = target.bindMemory(to: Bytef.self).baseAddress
                    stream.avail_out = uInt(target.count)
                    return step(&stream, Z_FINISH)
                }
                let produced: Int = chunkBytes - Int(stream.avail_out)
                output.append(contentsOf: chunk[0..<produced])
                if output.count > limit { return Z_MEM_ERROR }
                switch status {
                case Z_STREAM_END: return Z_OK
                // No output and no input left: the data stops short
                case Z_OK where produced == 0 && stream.avail_in == 0: return Z_DATA_ERROR
                case Z_OK: continue
                case Z_BUF_ERROR where produced > 0: continue
                default: return status
                }
            }
        }
        guard result == Z_OK else {
            throw Failure(message: result == Z_MEM_ERROR && output.count > limit ? "more than \(limit) bytes" : "damaged data (\(result))")
        }
        return output
    }
}
