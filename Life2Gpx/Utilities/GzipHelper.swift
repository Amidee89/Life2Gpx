import Foundation
import zlib

enum GzipError: LocalizedError {
    case invalidHeader
    case initFailed(Int32)
    case inflateFailed(Int32)
    case deflateFailed(Int32)

    var errorDescription: String? {
        switch self {
        case .invalidHeader:
            return "Invalid gzip header"
        case .initFailed(let code):
            return "zlib initialization failed (code \(code))"
        case .inflateFailed(let code):
            return "zlib decompression failed (code \(code))"
        case .deflateFailed(let code):
            return "zlib compression failed (code \(code))"
        }
    }
}

extension Data {
    /// Returns true if the data starts with the standard gzip magic bytes (0x1f, 0x8b).
    var isGzipped: Bool {
        count >= 2 && self[startIndex] == 0x1f && self[startIndex + 1] == 0x8b
    }

    /// Decompresses gzip-encoded data using iOS's built-in zlib library.
    /// If the data is not gzipped, throws `GzipError.invalidHeader`.
    func gunzipped() throws -> Data {
        guard !isEmpty else { return Data() }
        guard isGzipped else { throw GzipError.invalidHeader }

        var stream = z_stream()
        let initStatus = inflateInit2_(
            &stream,
            MAX_WBITS + 16,
            ZLIB_VERSION,
            Int32(MemoryLayout<z_stream>.size)
        )
        guard initStatus == Z_OK else {
            throw GzipError.initFailed(initStatus)
        }
        defer { inflateEnd(&stream) }

        let chunkSize = 65_536
        var output = Data(capacity: Swift.max(count * 4, chunkSize))
        var status: Int32 = Z_OK

        withUnsafeBytes { rawInputBuffer in
            guard let inputBase = rawInputBuffer.bindMemory(to: Bytef.self).baseAddress else {
                return
            }
            stream.next_in = UnsafeMutablePointer(mutating: inputBase)
            stream.avail_in = uInt(rawInputBuffer.count)

            var outBuffer = [UInt8](repeating: 0, count: chunkSize)
            repeat {
                status = outBuffer.withUnsafeMutableBytes { rawOutBuffer in
                    guard let outBase = rawOutBuffer.bindMemory(to: Bytef.self).baseAddress else {
                        return Z_MEM_ERROR
                    }
                    stream.next_out = outBase
                    stream.avail_out = uInt(chunkSize)
                    return inflate(&stream, Z_NO_FLUSH)
                }

                let produced = chunkSize - Int(stream.avail_out)
                if produced > 0 {
                    output.append(contentsOf: outBuffer[0..<produced])
                }

                if status == Z_STREAM_END {
                    // Handle concatenated gzip streams if present
                    if stream.avail_in > 0 {
                        let resetStatus = inflateReset(&stream)
                        if resetStatus != Z_OK {
                            status = resetStatus
                            break
                        }
                        status = Z_OK
                    } else {
                        break
                    }
                } else if status != Z_OK {
                    break
                }
            } while status == Z_OK
        }

        guard status == Z_STREAM_END else {
            throw GzipError.inflateFailed(status)
        }
        return output
    }

    /// Compresses data into gzip format using zlib (primarily useful for testing and export fixtures).
    func gzipped(level: Int32 = Z_DEFAULT_COMPRESSION) throws -> Data {
        guard !isEmpty else { return Data() }

        var stream = z_stream()
        let initStatus = deflateInit2_(
            &stream,
            level,
            Z_DEFLATED,
            MAX_WBITS + 16,
            MAX_MEM_LEVEL,
            Z_DEFAULT_STRATEGY,
            ZLIB_VERSION,
            Int32(MemoryLayout<z_stream>.size)
        )
        guard initStatus == Z_OK else {
            throw GzipError.initFailed(initStatus)
        }
        defer { deflateEnd(&stream) }

        let chunkSize = 65_536
        var output = Data(capacity: Swift.max(count / 2, 1024))
        var status: Int32 = Z_OK

        withUnsafeBytes { rawInputBuffer in
            guard let inputBase = rawInputBuffer.bindMemory(to: Bytef.self).baseAddress else {
                return
            }
            stream.next_in = UnsafeMutablePointer(mutating: inputBase)
            stream.avail_in = uInt(rawInputBuffer.count)

            var outBuffer = [UInt8](repeating: 0, count: chunkSize)
            repeat {
                status = outBuffer.withUnsafeMutableBytes { rawOutBuffer in
                    guard let outBase = rawOutBuffer.bindMemory(to: Bytef.self).baseAddress else {
                        return Z_MEM_ERROR
                    }
                    stream.next_out = outBase
                    stream.avail_out = uInt(chunkSize)
                    return deflate(&stream, Z_FINISH)
                }

                let produced = chunkSize - Int(stream.avail_out)
                if produced > 0 {
                    output.append(contentsOf: outBuffer[0..<produced])
                }
            } while status == Z_OK
        }

        guard status == Z_STREAM_END else {
            throw GzipError.deflateFailed(status)
        }
        return output
    }
}
