import Foundation
#if canImport(FoundationNetworking)
import FoundationNetworking
#endif

/// Security and resource limits for repository-level route-search metadata.
/// These are deliberately independent of UI types so this file remains portable.
enum RepositoryRouteSearchLimits {
    static let catalogMaximumBytes = 1_048_576
    static let compressedMinimumBytes = 32
    static let compressedMaximumBytes = 2_097_152
    static let decompressedMaximumBytes = 8_388_608
    static let maximumPacks = 512
    static let maximumRoutesPerPack = 2_000
    static let maximumRoutesTotal = 20_000
    static let maximumProjectedRows = 60_000
    static let maximumProjectedDecompressedBytes = 24 * 1_048_576
    static let maximumCachedCompressedBytes = 32 * 1_048_576
}

enum RepositoryRouteSearchError: Error, Equatable, CustomStringConvertible, Sendable {
    case invalidDescriptor(String)
    case unsupportedSchema(Int)
    case invalidCatalog(String)
    case compressedBytesOutOfRange(Int)
    case compressedSizeMismatch(expected: Int, actual: Int)
    case digestMismatch
    case invalidGzip(String)
    case decompressedTooLarge(limit: Int)
    case invalidUTF8
    case invalidJSON(String)
    case invalidArtifact(String)
    case catalogMismatch(String)
    case invalidHTTPStatus(Int)
    case invalidFinalURL
    case cacheCorrupt(String)

    var description: String {
        switch self {
        case .invalidDescriptor(let reason): return "invalid route-index descriptor: \(reason)"
        case .unsupportedSchema(let version): return "unsupported route-index schema \(version)"
        case .invalidCatalog(let reason): return "invalid repository catalog: \(reason)"
        case .compressedBytesOutOfRange(let count): return "compressed route-index size \(count) is outside the supported range"
        case .compressedSizeMismatch(let expected, let actual): return "compressed route-index size mismatch: expected \(expected), got \(actual)"
        case .digestMismatch: return "compressed route-index digest mismatch"
        case .invalidGzip(let reason): return "invalid gzip route index: \(reason)"
        case .decompressedTooLarge(let limit): return "decompressed route index exceeds \(limit) bytes"
        case .invalidUTF8: return "route index is not valid UTF-8"
        case .invalidJSON(let reason): return "invalid route-index JSON: \(reason)"
        case .invalidArtifact(let reason): return "invalid route-index artifact: \(reason)"
        case .catalogMismatch(let reason): return "route index does not match its repository catalog: \(reason)"
        case .invalidHTTPStatus(let status): return "route-index request returned HTTP \(status)"
        case .invalidFinalURL: return "route-index request did not end at a trusted HTTPS URL"
        case .cacheCorrupt(let reason): return "route-search cache is corrupt: \(reason)"
        }
    }
}

// MARK: - Small portable cryptographic/checksum primitives

/// SHA-256 implemented in pure Swift so validation does not depend on CryptoKit
/// when this file is compiled by host or cross-platform toolchains. Inputs here
/// are capped at 2 MiB, so the straightforward implementation is appropriate.
enum RepositoryRouteSearchSHA256 {
    private static let roundConstants: [UInt32] = [
        0x428a2f98, 0x71374491, 0xb5c0fbcf, 0xe9b5dba5, 0x3956c25b, 0x59f111f1, 0x923f82a4, 0xab1c5ed5,
        0xd807aa98, 0x12835b01, 0x243185be, 0x550c7dc3, 0x72be5d74, 0x80deb1fe, 0x9bdc06a7, 0xc19bf174,
        0xe49b69c1, 0xefbe4786, 0x0fc19dc6, 0x240ca1cc, 0x2de92c6f, 0x4a7484aa, 0x5cb0a9dc, 0x76f988da,
        0x983e5152, 0xa831c66d, 0xb00327c8, 0xbf597fc7, 0xc6e00bf3, 0xd5a79147, 0x06ca6351, 0x14292967,
        0x27b70a85, 0x2e1b2138, 0x4d2c6dfc, 0x53380d13, 0x650a7354, 0x766a0abb, 0x81c2c92e, 0x92722c85,
        0xa2bfe8a1, 0xa81a664b, 0xc24b8b70, 0xc76c51a3, 0xd192e819, 0xd6990624, 0xf40e3585, 0x106aa070,
        0x19a4c116, 0x1e376c08, 0x2748774c, 0x34b0bcb5, 0x391c0cb3, 0x4ed8aa4a, 0x5b9cca4f, 0x682e6ff3,
        0x748f82ee, 0x78a5636f, 0x84c87814, 0x8cc70208, 0x90befffa, 0xa4506ceb, 0xbef9a3f7, 0xc67178f2
    ]

    private static func rotateRight(_ value: UInt32, by count: UInt32) -> UInt32 {
        (value >> count) | (value << (32 - count))
    }

    static func digest(_ data: Data) -> [UInt8] {
        var message = [UInt8](data)
        let bitLength = UInt64(message.count) &* 8
        message.append(0x80)
        while message.count % 64 != 56 { message.append(0) }
        for shift in stride(from: 56, through: 0, by: -8) {
            message.append(UInt8((bitLength >> UInt64(shift)) & 0xff))
        }

        var h: [UInt32] = [0x6a09e667, 0xbb67ae85, 0x3c6ef372, 0xa54ff53a,
                           0x510e527f, 0x9b05688c, 0x1f83d9ab, 0x5be0cd19]
        var words = [UInt32](repeating: 0, count: 64)

        for chunkStart in stride(from: 0, to: message.count, by: 64) {
            for index in 0..<16 {
                let offset = chunkStart + index * 4
                words[index] = (UInt32(message[offset]) << 24) |
                    (UInt32(message[offset + 1]) << 16) |
                    (UInt32(message[offset + 2]) << 8) |
                    UInt32(message[offset + 3])
            }
            for index in 16..<64 {
                let s0 = rotateRight(words[index - 15], by: 7) ^ rotateRight(words[index - 15], by: 18) ^ (words[index - 15] >> 3)
                let s1 = rotateRight(words[index - 2], by: 17) ^ rotateRight(words[index - 2], by: 19) ^ (words[index - 2] >> 10)
                words[index] = words[index - 16] &+ s0 &+ words[index - 7] &+ s1
            }

            var a = h[0], b = h[1], c = h[2], d = h[3]
            var e = h[4], f = h[5], g = h[6], hh = h[7]
            for index in 0..<64 {
                let s1 = rotateRight(e, by: 6) ^ rotateRight(e, by: 11) ^ rotateRight(e, by: 25)
                let choose = (e & f) ^ ((~e) & g)
                let temporary1 = hh &+ s1 &+ choose &+ roundConstants[index] &+ words[index]
                let s0 = rotateRight(a, by: 2) ^ rotateRight(a, by: 13) ^ rotateRight(a, by: 22)
                let majority = (a & b) ^ (a & c) ^ (b & c)
                let temporary2 = s0 &+ majority
                hh = g
                g = f
                f = e
                e = d &+ temporary1
                d = c
                c = b
                b = a
                a = temporary1 &+ temporary2
            }
            h[0] = h[0] &+ a
            h[1] = h[1] &+ b
            h[2] = h[2] &+ c
            h[3] = h[3] &+ d
            h[4] = h[4] &+ e
            h[5] = h[5] &+ f
            h[6] = h[6] &+ g
            h[7] = h[7] &+ hh
        }

        var digest: [UInt8] = []
        digest.reserveCapacity(32)
        for word in h {
            digest.append(UInt8((word >> 24) & 0xff))
            digest.append(UInt8((word >> 16) & 0xff))
            digest.append(UInt8((word >> 8) & 0xff))
            digest.append(UInt8(word & 0xff))
        }
        return digest
    }

    static func hexDigest(_ data: Data) -> String {
        digest(data).map { String(format: "%02x", $0) }.joined()
    }
}

private enum RepositoryRouteSearchCRC32 {
    private static let table: [UInt32] = (0..<256).map { value in
        var crc = UInt32(value)
        for _ in 0..<8 {
            crc = (crc & 1) != 0 ? (crc >> 1) ^ 0xedb88320 : crc >> 1
        }
        return crc
    }

    static func checksum(_ bytes: [UInt8]) -> UInt32 {
        var crc: UInt32 = 0xffffffff
        for byte in bytes {
            crc = table[Int((crc ^ UInt32(byte)) & 0xff)] ^ (crc >> 8)
        }
        return crc ^ 0xffffffff
    }

    static func checksum(_ data: Data) -> UInt32 {
        checksum([UInt8](data))
    }
}

// MARK: - Bounded gzip/inflate decoder

/// A small gzip decoder with a hard output allocation cap. It accepts exactly
/// one gzip member, validates its CRC-32 and input-size trailer, and rejects
/// trailing garbage or concatenated members. It intentionally has no streaming
/// interface outside this module; the 2 MiB compressed input cap keeps memory
/// bounded while the 8 MiB output cap stops gzip bombs before allocation.
enum RepositoryRouteSearchGzip {
    private struct BitReader {
        let bytes: [UInt8]
        var bitPosition = 0

        mutating func bit() throws -> Int {
            let byteIndex = bitPosition / 8
            guard byteIndex < bytes.count else {
                throw RepositoryRouteSearchError.invalidGzip("deflate stream ended early")
            }
            let value = Int((bytes[byteIndex] >> UInt8(bitPosition % 8)) & 1)
            bitPosition += 1
            return value
        }

        /// Reads up to 16 bits in deflate's least-significant-bit-first order.
        mutating func bits(_ count: Int) throws -> Int {
            var value = 0
            for shift in 0..<count {
                value |= (try bit()) << shift
            }
            return value
        }

        mutating func alignToByte() {
            bitPosition = (bitPosition + 7) & ~7
        }

        var bytePosition: Int { bitPosition / 8 }

        mutating func readAlignedByte() throws -> UInt8 {
            guard bitPosition % 8 == 0, bytePosition < bytes.count else {
                throw RepositoryRouteSearchError.invalidGzip("stored deflate block ended early")
            }
            let value = bytes[bytePosition]
            bitPosition += 8
            return value
        }
    }

    private struct Huffman {
        let maximumBits: Int
        private let table: [[Int: Int]]

        init(lengths: [Int], allowIncompleteSingleBitTree: Bool = false) throws {
            guard let maximum = lengths.max(), maximum > 0 else {
                throw RepositoryRouteSearchError.invalidGzip("empty Huffman tree")
            }
            guard maximum <= 15 else {
                throw RepositoryRouteSearchError.invalidGzip("oversized Huffman code length")
            }
            maximumBits = maximum
            var counts = [Int](repeating: 0, count: maximumBits + 1)
            for length in lengths where length > 0 {
                guard length <= maximumBits else {
                    throw RepositoryRouteSearchError.invalidGzip("inconsistent Huffman code length")
                }
                counts[length] += 1
            }

            // Reject oversubscribed trees. Incomplete trees are also invalid
            // except for deflate's degenerate one-bit single-symbol case; an
            // unused bit pattern in that case still fails during decode.
            var left = 1
            for bits in 1...maximumBits {
                left <<= 1
                left -= counts[bits]
                if left < 0 {
                    throw RepositoryRouteSearchError.invalidGzip("oversubscribed Huffman tree")
                }
            }
            if left > 0 && !(allowIncompleteSingleBitTree && maximumBits == 1) {
                throw RepositoryRouteSearchError.invalidGzip("incomplete Huffman tree")
            }

            var nextCode = [Int](repeating: 0, count: maximumBits + 1)
            var code = 0
            for bits in 1...maximumBits {
                code = (code + (bits > 1 ? counts[bits - 1] : 0)) << 1
                nextCode[bits] = code
            }

            var builtTable = [[Int: Int]](repeating: [:], count: maximumBits + 1)
            for (symbol, length) in lengths.enumerated() where length > 0 {
                let assigned = nextCode[length]
                nextCode[length] += 1
                builtTable[length][assigned] = symbol
            }
            table = builtTable
        }

        func decode(from reader: inout BitReader) throws -> Int {
            var code = 0
            for length in 1...maximumBits {
                code = (code << 1) | (try reader.bit())
                if let symbol = table[length][code] { return symbol }
            }
            throw RepositoryRouteSearchError.invalidGzip("invalid Huffman code")
        }
    }

    private static let lengthBase = [
        3, 4, 5, 6, 7, 8, 9, 10, 11, 13, 15, 17, 19, 23, 27, 31,
        35, 43, 51, 59, 67, 83, 99, 115, 131, 163, 195, 227, 258
    ]
    private static let lengthExtra = [
        0, 0, 0, 0, 0, 0, 0, 0, 1, 1, 1, 1, 2, 2, 2, 2,
        3, 3, 3, 3, 4, 4, 4, 4, 5, 5, 5, 5, 0
    ]
    private static let distanceBase = [
        1, 2, 3, 4, 5, 7, 9, 13, 17, 25, 33, 49, 65, 97, 129, 193,
        257, 385, 513, 769, 1025, 1537, 2049, 3073, 4097, 6145,
        8193, 12289, 16385, 24577
    ]
    private static let distanceExtra = [
        0, 0, 0, 0, 1, 1, 2, 2, 3, 3, 4, 4, 5, 5, 6, 6,
        7, 7, 8, 8, 9, 9, 10, 10, 11, 11, 12, 12, 13, 13
    ]
    private static let codeLengthOrder = [16, 17, 18, 0, 8, 7, 9, 6, 10, 5, 11, 4, 12, 3, 13, 2, 14, 1, 15]

    private static func fixedTrees() throws -> (Huffman, Huffman) {
        var literalLengths = [Int](repeating: 0, count: 288)
        for index in 0...143 { literalLengths[index] = 8 }
        for index in 144...255 { literalLengths[index] = 9 }
        for index in 256...279 { literalLengths[index] = 7 }
        for index in 280...287 { literalLengths[index] = 8 }
        let distanceLengths = [Int](repeating: 5, count: 32)
        return (try Huffman(lengths: literalLengths), try Huffman(lengths: distanceLengths))
    }

    private static func dynamicTrees(from reader: inout BitReader) throws -> (Huffman, Huffman?) {
        let literalCount = try reader.bits(5) + 257
        let distanceCount = try reader.bits(5) + 1
        let codeLengthCount = try reader.bits(4) + 4
        guard literalCount <= 286, distanceCount <= 30 else {
            throw RepositoryRouteSearchError.invalidGzip("dynamic Huffman counts are out of range")
        }

        var codeLengths = [Int](repeating: 0, count: 19)
        for index in 0..<codeLengthCount {
            codeLengths[codeLengthOrder[index]] = try reader.bits(3)
        }
        let codeLengthTree = try Huffman(lengths: codeLengths)
        let totalCount = literalCount + distanceCount
        var lengths = [Int](repeating: 0, count: totalCount)
        var index = 0
        while index < totalCount {
            let symbol = try codeLengthTree.decode(from: &reader)
            switch symbol {
            case 0...15:
                lengths[index] = symbol
                index += 1
            case 16:
                guard index > 0 else {
                    throw RepositoryRouteSearchError.invalidGzip("repeat length has no predecessor")
                }
                let repeated = lengths[index - 1]
                let count = 3 + (try reader.bits(2))
                guard index + count <= totalCount else {
                    throw RepositoryRouteSearchError.invalidGzip("repeat length overruns dynamic tree")
                }
                for _ in 0..<count {
                    lengths[index] = repeated
                    index += 1
                }
            case 17:
                let count = 3 + (try reader.bits(3))
                guard index + count <= totalCount else {
                    throw RepositoryRouteSearchError.invalidGzip("zero repeat overruns dynamic tree")
                }
                index += count
            case 18:
                let count = 11 + (try reader.bits(7))
                guard index + count <= totalCount else {
                    throw RepositoryRouteSearchError.invalidGzip("long zero repeat overruns dynamic tree")
                }
                index += count
            default:
                throw RepositoryRouteSearchError.invalidGzip("invalid code-length symbol")
            }
        }
        guard lengths[256] != 0 else {
            throw RepositoryRouteSearchError.invalidGzip("end-of-block symbol has no code")
        }

        let literalTree = try Huffman(lengths: Array(lengths[..<literalCount]),
                                      allowIncompleteSingleBitTree: true)
        let distanceLengths = Array(lengths[literalCount..<totalCount])
        let distanceTree = distanceLengths.allSatisfy { $0 == 0 } ? nil : try Huffman(lengths: distanceLengths,
                                                                                       allowIncompleteSingleBitTree: true)
        return (literalTree, distanceTree)
    }

    private static func appendByte(_ byte: UInt8, to output: inout [UInt8], maximumOutputBytes: Int) throws {
        guard output.count < maximumOutputBytes else {
            throw RepositoryRouteSearchError.decompressedTooLarge(limit: maximumOutputBytes)
        }
        output.append(byte)
    }

    private static func inflate(_ bytes: [UInt8], maximumOutputBytes: Int) throws -> (output: [UInt8], compressedBytesConsumed: Int) {
        var reader = BitReader(bytes: bytes)
        var output: [UInt8] = []
        output.reserveCapacity(min(maximumOutputBytes, 1_048_576))

        while true {
            let isFinal = try reader.bits(1) == 1
            let blockType = try reader.bits(2)
            switch blockType {
            case 0:
                reader.alignToByte()
                let lengthLow = Int(try reader.readAlignedByte())
                let lengthHigh = Int(try reader.readAlignedByte())
                let inverseLow = Int(try reader.readAlignedByte())
                let inverseHigh = Int(try reader.readAlignedByte())
                let length = lengthLow | (lengthHigh << 8)
                let inverse = inverseLow | (inverseHigh << 8)
                guard length ^ inverse == 0xffff else {
                    throw RepositoryRouteSearchError.invalidGzip("stored block length complement mismatch")
                }
                guard output.count + length <= maximumOutputBytes else {
                    throw RepositoryRouteSearchError.decompressedTooLarge(limit: maximumOutputBytes)
                }
                for _ in 0..<length {
                    output.append(try reader.readAlignedByte())
                }
            case 1, 2:
                let literalTree: Huffman
                let distanceTree: Huffman?
                if blockType == 1 {
                    let trees = try fixedTrees()
                    literalTree = trees.0
                    distanceTree = trees.1
                } else {
                    let trees = try dynamicTrees(from: &reader)
                    literalTree = trees.0
                    distanceTree = trees.1
                }

                while true {
                    let symbol = try literalTree.decode(from: &reader)
                    if symbol < 256 {
                        try appendByte(UInt8(symbol), to: &output, maximumOutputBytes: maximumOutputBytes)
                    } else if symbol == 256 {
                        break
                    } else {
                        guard symbol <= 285 else {
                            throw RepositoryRouteSearchError.invalidGzip("invalid literal/length symbol")
                        }
                        let lengthIndex = symbol - 257
                        let length = lengthBase[lengthIndex] + (try reader.bits(lengthExtra[lengthIndex]))
                        guard let distances = distanceTree else {
                            throw RepositoryRouteSearchError.invalidGzip("distance used with no distance tree")
                        }
                        let distanceSymbol = try distances.decode(from: &reader)
                        guard distanceSymbol < 30 else {
                            throw RepositoryRouteSearchError.invalidGzip("invalid distance symbol")
                        }
                        let distance = distanceBase[distanceSymbol] + (try reader.bits(distanceExtra[distanceSymbol]))
                        guard distance <= output.count, distance <= 32_768 else {
                            throw RepositoryRouteSearchError.invalidGzip("back-reference distance is too far")
                        }
                        guard output.count + length <= maximumOutputBytes else {
                            throw RepositoryRouteSearchError.decompressedTooLarge(limit: maximumOutputBytes)
                        }
                        for _ in 0..<length {
                            output.append(output[output.count - distance])
                        }
                    }
                }
            default:
                throw RepositoryRouteSearchError.invalidGzip("reserved deflate block type")
            }
            if isFinal { break }
        }

        reader.alignToByte()
        return (output, reader.bytePosition)
    }

    static func decompress(_ compressed: Data, maximumOutputBytes: Int) throws -> Data {
        let bytes = [UInt8](compressed)
        guard bytes.count >= 18 else {
            throw RepositoryRouteSearchError.invalidGzip("input is too short")
        }
        guard bytes[0] == 0x1f, bytes[1] == 0x8b else {
            throw RepositoryRouteSearchError.invalidGzip("bad gzip magic")
        }
        guard bytes[2] == 8 else {
            throw RepositoryRouteSearchError.invalidGzip("unsupported compression method")
        }
        let flags = bytes[3]
        guard flags & 0xe0 == 0 else {
            throw RepositoryRouteSearchError.invalidGzip("reserved gzip flags are set")
        }

        var index = 10
        func requireHeaderBytes(_ count: Int) throws {
            guard index + count <= bytes.count else {
                throw RepositoryRouteSearchError.invalidGzip("gzip header ended early")
            }
        }
        if flags & 0x04 != 0 {
            try requireHeaderBytes(2)
            let extraLength = Int(bytes[index]) | (Int(bytes[index + 1]) << 8)
            index += 2
            try requireHeaderBytes(extraLength)
            index += extraLength
        }
        if flags & 0x08 != 0 {
            while true {
                try requireHeaderBytes(1)
                let byte = bytes[index]
                index += 1
                if byte == 0 { break }
            }
        }
        if flags & 0x10 != 0 {
            while true {
                try requireHeaderBytes(1)
                let byte = bytes[index]
                index += 1
                if byte == 0 { break }
            }
        }
        if flags & 0x02 != 0 {
            try requireHeaderBytes(2)
            let expected = Int(bytes[index]) | (Int(bytes[index + 1]) << 8)
            let actual = Int(RepositoryRouteSearchCRC32.checksum(Array(bytes[..<index])) & 0xffff)
            guard expected == actual else {
                throw RepositoryRouteSearchError.invalidGzip("gzip header CRC mismatch")
            }
            index += 2
        }

        let compressedStart = index
        let inflated = try inflate(Array(bytes[compressedStart...]), maximumOutputBytes: maximumOutputBytes)
        let trailerIndex = compressedStart + inflated.compressedBytesConsumed
        guard trailerIndex + 8 == bytes.count else {
            throw RepositoryRouteSearchError.invalidGzip("trailing garbage, concatenated member, or missing gzip trailer")
        }
        let trailer = Array(bytes[trailerIndex..<(trailerIndex + 8)])
        let expectedCRC = UInt32(trailer[0]) | (UInt32(trailer[1]) << 8) | (UInt32(trailer[2]) << 16) | (UInt32(trailer[3]) << 24)
        let expectedSize = UInt32(trailer[4]) | (UInt32(trailer[5]) << 8) | (UInt32(trailer[6]) << 16) | (UInt32(trailer[7]) << 24)
        guard RepositoryRouteSearchCRC32.checksum(inflated.output) == expectedCRC else {
            throw RepositoryRouteSearchError.invalidGzip("gzip payload CRC mismatch")
        }
        guard UInt32(inflated.output.count & 0xffffffff) == expectedSize else {
            throw RepositoryRouteSearchError.invalidGzip("gzip uncompressed-size mismatch")
        }
        return Data(inflated.output)
    }
}

// MARK: - Text, URL, digest, and timestamp validation

private enum RepositoryRouteSearchText {
    private static let htmlPattern = try? NSRegularExpression(pattern: #"<\s*/?\s*[A-Za-z][^>]*>"#)
    private static let urlPattern = try? NSRegularExpression(pattern: #"\b[A-Za-z][A-Za-z0-9+.-]*://"#)

    static func containsControlCharacters(_ value: String) -> Bool {
        value.unicodeScalars.contains { scalar in
            scalar.value < 0x20 || (0x7f...0x9f).contains(scalar.value)
        }
    }

    static func validLength(_ value: String, range: ClosedRange<Int>, allowsEmpty: Bool = false) -> Bool {
        (allowsEmpty || !value.isEmpty) && range.contains(value.count) && !containsControlCharacters(value)
    }

    static func isLowercaseHex64(_ value: String) -> Bool {
        value.count == 64 && value.allSatisfy { character in
            character.isASCII && (character.isNumber || ("a"..."f").contains(character))
        }
    }

    static func matches(_ value: String, pattern: String) -> Bool {
        value.range(of: pattern, options: .regularExpression) != nil
    }

    static func containsURLLikeText(_ value: String) -> Bool {
        guard let pattern = urlPattern else { return value.contains("://") }
        let range = NSRange(value.startIndex..<value.endIndex, in: value)
        return pattern.firstMatch(in: value, range: range) != nil
    }

    static func containsHTMLLikeMarkup(_ value: String) -> Bool {
        guard let pattern = htmlPattern else { return value.contains("<") && value.contains(">") }
        let range = NSRange(value.startIndex..<value.endIndex, in: value)
        return pattern.firstMatch(in: value, range: range) != nil
    }

    static func validRFC3339UTC(_ value: String) -> Bool {
        let shape = #"^\d{4}-\d{2}-\d{2}T\d{2}:\d{2}:\d{2}(?:\.\d{1,9})?Z$"#
        guard matches(value, pattern: shape) else { return false }
        let string = value as NSString
        func integer(_ location: Int, _ length: Int) -> Int? {
            Int(string.substring(with: NSRange(location: location, length: length)))
        }
        guard let year = integer(0, 4), let month = integer(5, 2), let day = integer(8, 2),
              let hour = integer(11, 2), let minute = integer(14, 2), let second = integer(17, 2),
              (0...23).contains(hour), (0...59).contains(minute), (0...59).contains(second) else { return false }
        var calendar = Calendar(identifier: .gregorian)
        calendar.timeZone = TimeZone(secondsFromGMT: 0) ?? .current
        var components = DateComponents()
        components.year = year
        components.month = month
        components.day = day
        components.hour = hour
        components.minute = minute
        components.second = second
        guard let date = calendar.date(from: components) else { return false }
        let roundTrip = calendar.dateComponents([.year, .month, .day, .hour, .minute, .second], from: date)
        return roundTrip.year == year && roundTrip.month == month && roundTrip.day == day &&
            roundTrip.hour == hour && roundTrip.minute == minute && roundTrip.second == second
    }
}

// MARK: - Catalog descriptor and portable catalog snapshot

struct RepositoryRouteIndexDescriptor: Codable, Equatable, Sendable {
    let url: URL
    let schemaVersion: Int
    let encoding: String
    let bytes: Int
    let sha256: String
}

enum RepositoryRouteIndexDescriptorStatus: Equatable, Sendable {
    case absent
    case usable(RepositoryRouteIndexDescriptor)
    case unsupported(schemaVersion: Int)
    case invalid(String)

    var usableDescriptor: RepositoryRouteIndexDescriptor? {
        guard case .usable(let descriptor) = self else { return nil }
        return descriptor
    }
}

enum RepositoryRouteIndexDescriptorValidator {
    static func normalizedHTTPSURL(_ url: URL, maximumBytes: Int = 2_048) -> URL? {
        guard url.baseURL == nil,
              url.absoluteString.utf8.count <= maximumBytes,
              var components = URLComponents(url: url, resolvingAgainstBaseURL: false),
              components.scheme?.lowercased() == "https",
              let host = components.host, !host.isEmpty,
              components.user == nil, components.password == nil, components.fragment == nil else { return nil }
        components.scheme = "https"
        components.host = host.lowercased()
        if components.port == 443 { components.port = nil }
        guard let normalized = components.url,
              normalized.absoluteString.utf8.count <= maximumBytes else { return nil }
        return normalized
    }

    private static func validEncodingToken(_ encoding: String) -> Bool {
        !encoding.isEmpty && encoding.count <= 32 && encoding.unicodeScalars.allSatisfy { scalar in
            scalar.value < 0x80 && scalar.value >= 0x21 && scalar.value != 0x7f
        }
    }

    static func status(for descriptor: RepositoryRouteIndexDescriptor) -> RepositoryRouteIndexDescriptorStatus {
        guard descriptor.schemaVersion > 0 else {
            return .invalid("schemaVersion must be a positive integer")
        }
        guard let normalizedURL = normalizedHTTPSURL(descriptor.url) else {
            return .invalid("url must be an absolute HTTPS URL at most 2048 bytes without credentials or a fragment")
        }
        guard validEncodingToken(descriptor.encoding) else {
            return .invalid("encoding must be a nonempty ASCII token of at most 32 characters")
        }
        guard (RepositoryRouteSearchLimits.compressedMinimumBytes...RepositoryRouteSearchLimits.compressedMaximumBytes).contains(descriptor.bytes) else {
            return .invalid("bytes must be in 32...2097152")
        }
        guard RepositoryRouteSearchText.isLowercaseHex64(descriptor.sha256) else {
            return .invalid("sha256 must be exactly 64 lowercase hexadecimal characters")
        }

        let normalized = RepositoryRouteIndexDescriptor(url: normalizedURL,
                                                        schemaVersion: descriptor.schemaVersion,
                                                        encoding: descriptor.encoding,
                                                        bytes: descriptor.bytes,
                                                        sha256: descriptor.sha256)
        guard descriptor.schemaVersion == 2 else {
            return .unsupported(schemaVersion: descriptor.schemaVersion)
        }
        guard descriptor.encoding == "gzip" else {
            return .invalid("schema v2 encoding must be exactly gzip")
        }
        return .usable(normalized)
    }

    static func consumableSchema2(_ descriptor: RepositoryRouteIndexDescriptor) throws -> RepositoryRouteIndexDescriptor {
        switch status(for: descriptor) {
        case .usable(let normalized): return normalized
        case .unsupported(let version): throw RepositoryRouteSearchError.unsupportedSchema(version)
        case .invalid(let reason): throw RepositoryRouteSearchError.invalidDescriptor(reason)
        case .absent: throw RepositoryRouteSearchError.invalidDescriptor("descriptor is absent")
        }
    }
}

enum RepositoryRouteSearchPackKind: String, Codable, Equatable, Sendable {
    case standard
    case ultralight
    case thruHike = "thru-hike"
}

/// Portable projection of the schema-v1 repository pack catalog. The artifact
/// validator needs only identity fields, but retaining the integrity/download
/// shape keeps this decoder faithful to the existing catalog contract and lets
/// tests exercise real catalog bytes without depending on OfflinePacks.swift.
struct RepositoryRouteSearchCatalogPack: Codable, Equatable, Sendable {
    let regionID: String
    let name: String
    let revision: String
    let replaces: [String]?
    let bytes: Int64
    let sha256: String
    let downloadURL: URL
    let generationDate: String?
    let packKind: RepositoryRouteSearchPackKind?

    var effectivePackKind: RepositoryRouteSearchPackKind { packKind ?? .standard }
}

struct RepositoryRouteSearchCatalog: Equatable, Sendable {
    let schemaVersion: Int
    let packs: [RepositoryRouteSearchCatalogPack]
    let routesIndex: RepositoryRouteIndexDescriptorStatus

    private struct Wire: Decodable {
        let schemaVersion: Int
        let packs: [RepositoryRouteSearchCatalogPack]
    }

    static func decode(_ data: Data) throws -> RepositoryRouteSearchCatalog {
        guard data.count <= RepositoryRouteSearchLimits.catalogMaximumBytes else {
            throw RepositoryRouteSearchError.invalidCatalog("catalog exceeds 1 MiB")
        }
        let wire: Wire
        do {
            wire = try JSONDecoder().decode(Wire.self, from: data)
        } catch {
            throw RepositoryRouteSearchError.invalidCatalog("schema or field types could not be decoded")
        }
        guard wire.schemaVersion == 1 else {
            throw RepositoryRouteSearchError.invalidCatalog("schemaVersion must be 1")
        }
        var seen = Set<String>()
        for pack in wire.packs {
            guard seen.insert(pack.regionID).inserted else {
                throw RepositoryRouteSearchError.invalidCatalog("duplicate pack regionID \(pack.regionID)")
            }
            guard validPack(pack) else {
                throw RepositoryRouteSearchError.invalidCatalog("pack \(pack.regionID) has invalid fields")
            }
        }
        return RepositoryRouteSearchCatalog(schemaVersion: wire.schemaVersion,
                                            packs: wire.packs,
                                            routesIndex: descriptorStatus(in: data))
    }

    private static func validPack(_ pack: RepositoryRouteSearchCatalogPack) -> Bool {
        guard RepositoryRouteSearchText.matches(pack.regionID, pattern: "^[A-Za-z0-9_-]+$"),
              !pack.name.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty,
              !pack.revision.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty,
              (22...1_073_741_824).contains(pack.bytes),
              RepositoryRouteSearchText.matches(pack.sha256, pattern: "^[A-Fa-f0-9]{64}$"),
              pack.downloadURL.scheme?.lowercased() == "https",
              pack.downloadURL.host?.isEmpty == false else { return false }
        return true
    }

    /// Decode the root descriptor separately and lossily. A malformed root value
    /// becomes an index status, never a catalog/pack failure.
    private static func descriptorStatus(in data: Data) -> RepositoryRouteIndexDescriptorStatus {
        guard let root = try? JSONSerialization.jsonObject(with: data),
              let object = root as? [String: Any],
              let raw = object["routesIndex"] else { return .absent }
        if raw is NSNull { return .absent }
        guard let descriptorObject = raw as? [String: Any],
              JSONSerialization.isValidJSONObject(descriptorObject),
              let descriptorData = try? JSONSerialization.data(withJSONObject: descriptorObject) else {
            return .invalid("routesIndex must be an object")
        }
        if let rawURL = descriptorObject["url"] as? String, rawURL.utf8.count > 2_048 {
            return .invalid("url exceeds 2048 bytes")
        }
        do {
            let descriptor = try JSONDecoder().decode(RepositoryRouteIndexDescriptor.self, from: descriptorData)
            return RepositoryRouteIndexDescriptorValidator.status(for: descriptor)
        } catch {
            return .invalid("routesIndex fields could not be decoded")
        }
    }
}

// MARK: - Schema-v2 artifact Codable models

struct RepositoryRouteIndexProducer: Codable, Equatable, Sendable {
    let name: String
    let version: String
}

struct RepositoryRouteIndexBounds: Codable, Equatable, Sendable {
    let west: Double
    let south: Double
    let east: Double
    let north: Double
}

enum RepositoryRouteIndexTripType: String, Codable, Equatable, Sendable {
    case outAndBack = "out-and-back"
    case loop
    case pointToPoint = "point-to-point"
}

struct RepositoryRouteIndexRoute: Codable, Equatable, Sendable {
    let id: String
    let name: String
    let normalizedName: String
    let tripType: RepositoryRouteIndexTripType
    let distanceMeters: Double
    let gainMeters: Double
    let lossMeters: Double?
    let bounds: RepositoryRouteIndexBounds
    let startCoordinate: [Double]?
    let startName: String?
    let endName: String?
    let routeRevision: Int
    let updatedAt: String
    let aliases: [String]?
    let difficulty: String?
    let difficultySource: String?
    let area: String?
    let areaSource: String?
}

struct RepositoryRouteIndexPack: Codable, Equatable, Sendable {
    let regionID: String
    let packRevision: String
    let packName: String
    let packKind: RepositoryRouteSearchPackKind
    let routeCatalogRevision: String?
    let routeCatalogSha256: String?
    let routes: [RepositoryRouteIndexRoute]
}

struct RepositoryRouteIndexArtifact: Codable, Equatable, Sendable {
    let format: String
    let schemaVersion: Int
    let indexRevision: String
    let generatedAt: String
    let producer: RepositoryRouteIndexProducer
    let packs: [RepositoryRouteIndexPack]
}

struct ValidatedRepositoryRouteIndexArtifact: Equatable, Sendable {
    let descriptor: RepositoryRouteIndexDescriptor
    let artifact: RepositoryRouteIndexArtifact
    let compressedSHA256: String
    let compressedBytes: Int
    let decompressedBytes: Int

    var routeCount: Int {
        artifact.packs.reduce(0) { $0 + $1.routes.count }
    }
}

// MARK: - Strict schema/catalog validation pipeline

enum RepositoryRouteSearchPipeline {
    static func validateCompressedArtifact(_ compressed: Data,
                                           descriptor proposedDescriptor: RepositoryRouteIndexDescriptor,
                                           catalog: RepositoryRouteSearchCatalog) throws -> ValidatedRepositoryRouteIndexArtifact {
        let descriptor = try RepositoryRouteIndexDescriptorValidator.consumableSchema2(proposedDescriptor)
        guard (RepositoryRouteSearchLimits.compressedMinimumBytes...RepositoryRouteSearchLimits.compressedMaximumBytes).contains(compressed.count) else {
            throw RepositoryRouteSearchError.compressedBytesOutOfRange(compressed.count)
        }
        guard compressed.count == descriptor.bytes else {
            throw RepositoryRouteSearchError.compressedSizeMismatch(expected: descriptor.bytes, actual: compressed.count)
        }
        let compressedDigest = RepositoryRouteSearchSHA256.hexDigest(compressed)
        guard compressedDigest == descriptor.sha256 else {
            throw RepositoryRouteSearchError.digestMismatch
        }
        let json = try RepositoryRouteSearchGzip.decompress(
            compressed,
            maximumOutputBytes: RepositoryRouteSearchLimits.decompressedMaximumBytes
        )
        let artifact = try validateArtifactJSON(json, catalog: catalog)
        return ValidatedRepositoryRouteIndexArtifact(descriptor: descriptor,
                                                     artifact: artifact,
                                                     compressedSHA256: compressedDigest,
                                                     compressedBytes: compressed.count,
                                                     decompressedBytes: json.count)
    }

    /// Validates uncompressed JSON. Production artifact consumption should use
    /// validateCompressedArtifact; this entry point exists so focused tests can
    /// mutate schema-fixture JSON without needing a gzip encoder in Swift.
    static func validateArtifactJSON(_ json: Data,
                                     catalog: RepositoryRouteSearchCatalog) throws -> RepositoryRouteIndexArtifact {
        guard json.count <= RepositoryRouteSearchLimits.decompressedMaximumBytes else {
            throw RepositoryRouteSearchError.decompressedTooLarge(limit: RepositoryRouteSearchLimits.decompressedMaximumBytes)
        }
        guard !json.starts(with: Data([0xef, 0xbb, 0xbf])),
              String(data: json, encoding: .utf8) != nil else {
            throw RepositoryRouteSearchError.invalidUTF8
        }
        let rootObject: Any
        do {
            rootObject = try JSONSerialization.jsonObject(with: json)
        } catch {
            throw RepositoryRouteSearchError.invalidJSON("top-level parse failed")
        }
        guard let root = rootObject as? [String: Any] else {
            throw RepositoryRouteSearchError.invalidJSON("top-level value must be an object")
        }
        try rejectForbiddenFields(root: root)

        let artifact: RepositoryRouteIndexArtifact
        do {
            artifact = try JSONDecoder().decode(RepositoryRouteIndexArtifact.self, from: json)
        } catch {
            throw RepositoryRouteSearchError.invalidArtifact("schema field types could not be decoded")
        }
        try validateArtifactSemantics(artifact)
        try validateCatalogConsistency(artifact, catalog: catalog)
        return artifact
    }

    private static func fail(_ reason: String) throws -> Never {
        throw RepositoryRouteSearchError.invalidArtifact(reason)
    }

    private static func rejectForbiddenFields(root: [String: Any]) throws {
        guard let packs = root["packs"] as? [Any] else { return }
        for packValue in packs {
            guard let pack = packValue as? [String: Any] else { continue }
            try rejectForbiddenKeysAndUnsafeStrings(in: pack, scope: "pack section")
            if let routes = pack["routes"] as? [Any] {
                for routeValue in routes {
                    guard let route = routeValue as? [String: Any] else { continue }
                    try rejectForbiddenKeysAndUnsafeStrings(in: route, scope: "route object")
                }
            }
        }
    }

    private static func rejectForbiddenKeysAndUnsafeStrings(in object: [String: Any], scope: String) throws {
        let forbiddenKeys: Set<String> = ["geometry", "geometryblob", "profile", "profileblob", "provenance", "user", "custom"]
        for key in object.keys {
            let lowercaseKey = key.lowercased()
            if forbiddenKeys.contains(lowercaseKey) || lowercaseKey.contains("url") || lowercaseKey.contains("html") {
                throw RepositoryRouteSearchError.invalidArtifact("forbidden field \(key) in \(scope)")
            }
        }
        try rejectUnsafeStringValues(in: object, scope: scope)
    }

    private static func rejectUnsafeStringValues(in value: Any, scope: String) throws {
        if let string = value as? String {
            if RepositoryRouteSearchText.containsURLLikeText(string) {
                throw RepositoryRouteSearchError.invalidArtifact("URL-bearing string in \(scope)")
            }
            if RepositoryRouteSearchText.containsHTMLLikeMarkup(string) {
                throw RepositoryRouteSearchError.invalidArtifact("HTML-bearing string in \(scope)")
            }
        } else if let array = value as? [Any] {
            for element in array { try rejectUnsafeStringValues(in: element, scope: scope) }
        } else if let dictionary = value as? [String: Any] {
            let forbiddenKeys: Set<String> = ["geometry", "geometryblob", "profile", "profileblob", "provenance", "user", "custom"]
            for (nestedKey, element) in dictionary {
                let lowercaseKey = nestedKey.lowercased()
                if forbiddenKeys.contains(lowercaseKey) || lowercaseKey.contains("url") || lowercaseKey.contains("html") {
                    throw RepositoryRouteSearchError.invalidArtifact("forbidden field \(nestedKey) in \(scope)")
                }
                try rejectUnsafeStringValues(in: element, scope: scope)
            }
        }
    }

    private static func validateArtifactSemantics(_ artifact: RepositoryRouteIndexArtifact) throws {
        guard artifact.format == "trailmap-routes-index" else { try fail("format must be trailmap-routes-index") }
        guard artifact.schemaVersion == 2 else { try fail("schemaVersion must be 2") }
        guard RepositoryRouteSearchText.validLength(artifact.indexRevision, range: 1...128) else {
            try fail("indexRevision must be 1...128 characters without controls")
        }
        guard RepositoryRouteSearchText.validRFC3339UTC(artifact.generatedAt) else {
            try fail("generatedAt must be an RFC 3339 UTC timestamp ending in Z")
        }
        guard RepositoryRouteSearchText.validLength(artifact.producer.name, range: 1...80),
              RepositoryRouteSearchText.validLength(artifact.producer.version, range: 1...80) else {
            try fail("producer name/version must be 1...80 characters without controls")
        }
        guard artifact.packs.count <= RepositoryRouteSearchLimits.maximumPacks else {
            try fail("artifact has more than 512 packs")
        }

        var packIDs = Set<String>()
        var totalRoutes = 0
        for pack in artifact.packs {
            try validatePackSemantics(pack)
            guard packIDs.insert(pack.regionID).inserted else {
                throw RepositoryRouteSearchError.invalidArtifact("duplicate pack section for \(pack.regionID)")
            }
            totalRoutes += pack.routes.count
        }
        guard totalRoutes <= RepositoryRouteSearchLimits.maximumRoutesTotal else {
            try fail("artifact has more than 20000 routes")
        }
    }

    private static func validatePackSemantics(_ pack: RepositoryRouteIndexPack) throws {
        guard RepositoryRouteSearchText.matches(pack.regionID, pattern: "^[A-Za-z0-9][A-Za-z0-9_-]{0,79}$") else {
            try fail("pack regionID has an invalid shape")
        }
        guard RepositoryRouteSearchText.validLength(pack.packRevision, range: 1...128),
              RepositoryRouteSearchText.validLength(pack.packName, range: 1...160) else {
            try fail("pack revision/name length or control characters are invalid")
        }
        if pack.packKind == .ultralight && !pack.routes.isEmpty {
            try fail("ultralight pack sections must not contain routes")
        }
        guard pack.routes.count <= RepositoryRouteSearchLimits.maximumRoutesPerPack else {
            try fail("pack has more than 2000 routes")
        }

        let hasRevision = pack.routeCatalogRevision != nil
        let hasDigest = pack.routeCatalogSha256 != nil
        guard hasRevision == hasDigest else {
            try fail("routeCatalogRevision and routeCatalogSha256 must be null or present together")
        }
        if let revision = pack.routeCatalogRevision {
            guard RepositoryRouteSearchText.validLength(revision, range: 1...128) else {
                try fail("routeCatalogRevision must be 1...128 characters without controls")
            }
        }
        if let digest = pack.routeCatalogSha256 {
            guard RepositoryRouteSearchText.isLowercaseHex64(digest) else {
                try fail("routeCatalogSha256 must be exactly 64 lowercase hexadecimal characters")
            }
        }
        if !pack.routes.isEmpty && (!hasRevision || !hasDigest) {
            try fail("nonempty routes require routeCatalogRevision and routeCatalogSha256")
        }

        var routeIDs = Set<String>()
        for route in pack.routes {
            try validateRouteSemantics(route)
            guard routeIDs.insert(route.id).inserted else {
                throw RepositoryRouteSearchError.invalidArtifact("duplicate route ID \(route.id) in \(pack.regionID)")
            }
        }
    }

    private static func validateRouteSemantics(_ route: RepositoryRouteIndexRoute) throws {
        guard RepositoryRouteSearchText.matches(route.id, pattern: "^[a-z0-9]+(?:-[a-z0-9]+)*$"), route.id.count <= 128 else {
            try fail("route ID \(route.id) has an invalid shape")
        }
        guard RepositoryRouteSearchText.validLength(route.name, range: 1...160),
              RepositoryRouteSearchText.validLength(route.normalizedName, range: 1...256) else {
            try fail("route name/normalizedName length or control characters are invalid")
        }
        guard route.distanceMeters.isFinite, (0...10_000_000).contains(route.distanceMeters),
              route.gainMeters.isFinite, (0...1_000_000).contains(route.gainMeters) else {
            try fail("route distance/gain is nonfinite or out of range")
        }
        if let loss = route.lossMeters {
            guard loss.isFinite, (0...1_000_000).contains(loss) else {
                try fail("route loss is nonfinite or out of range")
            }
        }
        let bounds = route.bounds
        guard [bounds.west, bounds.south, bounds.east, bounds.north].allSatisfy(\.isFinite),
              (-180...180).contains(bounds.west), (-180...180).contains(bounds.east),
              (-85...85).contains(bounds.south), (-85...85).contains(bounds.north),
              bounds.west < bounds.east, bounds.south < bounds.north else {
            try fail("route bounds are nonfinite, inverted, or out of range")
        }
        if let coordinate = route.startCoordinate {
            guard coordinate.count == 2,
                  coordinate.allSatisfy(\.isFinite),
                  (-180...180).contains(coordinate[0]),
                  (-85...85).contains(coordinate[1]) else {
                try fail("startCoordinate must be [longitude, latitude] in range")
            }
        }
        if let startName = route.startName {
            guard RepositoryRouteSearchText.validLength(startName, range: 0...160, allowsEmpty: true) else {
                try fail("startName is too long or contains controls")
            }
        }
        if let endName = route.endName {
            guard RepositoryRouteSearchText.validLength(endName, range: 0...160, allowsEmpty: true) else {
                try fail("endName is too long or contains controls")
            }
        }
        guard (1...2_147_483_647).contains(route.routeRevision) else {
            try fail("routeRevision is out of range")
        }
        guard RepositoryRouteSearchText.validRFC3339UTC(route.updatedAt) else {
            try fail("route updatedAt must be an RFC 3339 UTC timestamp ending in Z")
        }
        if let aliases = route.aliases {
            guard aliases.count <= 8, Set(aliases).count == aliases.count else {
                try fail("aliases must be unique and at most 8")
            }
            for alias in aliases {
                guard RepositoryRouteSearchText.validLength(alias, range: 1...120) else {
                    try fail("alias length or control characters are invalid")
                }
            }
        }
        try validatePair(primary: route.difficulty, source: route.difficultySource,
                         primaryLimit: 80, sourceLimit: 160, label: "difficulty")
        try validatePair(primary: route.area, source: route.areaSource,
                         primaryLimit: 120, sourceLimit: 160, label: "area")
    }

    private static func validatePair(primary: String?, source: String?, primaryLimit: Int, sourceLimit: Int, label: String) throws {
        switch (primary, source) {
        case (nil, nil):
            return
        case (.some(let value), .some(let sourceValue)):
            guard RepositoryRouteSearchText.validLength(value, range: 1...primaryLimit),
                  RepositoryRouteSearchText.validLength(sourceValue, range: 1...sourceLimit) else {
                try fail("\(label) pair has invalid length or control characters")
            }
        default:
            try fail("\(label) and \(label)Source must be null or present together")
        }
    }

    private static func validateCatalogConsistency(_ artifact: RepositoryRouteIndexArtifact,
                                                   catalog: RepositoryRouteSearchCatalog) throws {
        let catalogPacks = Dictionary(uniqueKeysWithValues: catalog.packs.map { ($0.regionID, $0) })
        for section in artifact.packs {
            guard let pack = catalogPacks[section.regionID] else {
                throw RepositoryRouteSearchError.catalogMismatch("artifact references absent region \(section.regionID)")
            }
            guard pack.revision == section.packRevision else {
                throw RepositoryRouteSearchError.catalogMismatch("revision mismatch for \(section.regionID)")
            }
            guard pack.name == section.packName else {
                throw RepositoryRouteSearchError.catalogMismatch("name mismatch for \(section.regionID)")
            }
            guard pack.effectivePackKind == section.packKind else {
                throw RepositoryRouteSearchError.catalogMismatch("pack kind mismatch for \(section.regionID)")
            }
        }
    }
}

// MARK: - Artifact transport and content-addressed cache

protocol RepositoryRouteSearchArtifactTransport: Sendable {
    func fetchArtifact(url: URL, maximumBytes: Int) async throws -> Data
}

/// Minimal HTTPS transport. It uses an ephemeral session, disables cookies and
/// URLCache, requests identity encoding, requires HTTP 200 and an HTTPS final
/// URL, and fails as soon as streamed bytes cross the small artifact cap.
final class RepositoryRouteSearchURLSessionTransport: RepositoryRouteSearchArtifactTransport, @unchecked Sendable {
    private let session: URLSession

    init(session: URLSession? = nil) {
        if let session {
            self.session = session
        } else {
            let configuration = URLSessionConfiguration.ephemeral
            configuration.urlCache = nil
            configuration.httpCookieStorage = nil
            configuration.httpShouldSetCookies = false
            configuration.requestCachePolicy = .reloadIgnoringLocalAndRemoteCacheData
            self.session = URLSession(configuration: configuration)
        }
    }

    func fetchArtifact(url: URL, maximumBytes: Int) async throws -> Data {
        var request = URLRequest(url: url)
        request.setValue("identity", forHTTPHeaderField: "Accept-Encoding")
        #if canImport(FoundationNetworking)
        // Corelibs Foundation (used by Windows host validation) does not yet
        // expose URLSession.AsyncBytes. The production Apple path below streams
        // with an in-flight cap; this compatibility path is deliberately only a
        // minimal testable fallback and validates the same postconditions.
        let (received, response) = try await session.data(for: request)
        let http = try validatedHTTPResponse(response)
        if http.expectedContentLength > Int64(maximumBytes) || received.count > maximumBytes {
            throw RepositoryRouteSearchError.compressedBytesOutOfRange(max(received.count, Int(max(0, http.expectedContentLength))))
        }
        return received
        #else
        let (stream, response) = try await session.bytes(for: request)
        let http = try validatedHTTPResponse(response)
        if http.expectedContentLength > Int64(maximumBytes) {
            throw RepositoryRouteSearchError.compressedBytesOutOfRange(Int(http.expectedContentLength))
        }
        var data = Data()
        data.reserveCapacity(min(maximumBytes, Int(max(0, http.expectedContentLength))))
        for try await byte in stream {
            data.append(byte)
            if data.count > maximumBytes {
                throw RepositoryRouteSearchError.compressedBytesOutOfRange(data.count)
            }
        }
        return data
        #endif
    }

    private func validatedHTTPResponse(_ response: URLResponse) throws -> HTTPURLResponse {
        guard let http = response as? HTTPURLResponse else {
            throw RepositoryRouteSearchError.invalidFinalURL
        }
        guard http.statusCode == 200 else {
            throw RepositoryRouteSearchError.invalidHTTPStatus(http.statusCode)
        }
        guard let finalURL = http.url,
              RepositoryRouteIndexDescriptorValidator.normalizedHTTPSURL(finalURL) != nil else {
            throw RepositoryRouteSearchError.invalidFinalURL
        }
        return http
    }
}

struct RepositoryRouteSearchCatalogCacheRecord: Equatable, Sendable {
    let repositoryID: String
    let catalogData: Data
    let catalogSha256: String
    let routesIndexSha256: String?
    let fetchedAt: Date
}

/// Disposable cache rooted in a caller-selected directory. All writes are
/// atomic, artifact filenames are content-addressed, catalog sidecars re-bind a
/// snapshot to its repository, and corrupt entries are deleted rather than
/// repaired. Correctness never depends on this cache being retained.
struct RepositoryRouteSearchCache {
    private struct CatalogMetadata: Codable {
        let schemaVersion: Int
        let repositoryID: String
        let fetchedAt: Date
        let catalogSha256: String
        let routesIndexSha256: String?
    }

    let rootDirectory: URL
    private let fileManager: FileManager

    init(rootDirectory: URL, fileManager: FileManager = .default) {
        self.rootDirectory = rootDirectory
        self.fileManager = fileManager
    }

    /// Production cache location required by the architecture. Tests should
    /// continue to inject a temporary root rather than touching user storage.
    static func applicationSupportCache(fileManager: FileManager = .default) -> RepositoryRouteSearchCache {
        var base: URL
        #if os(iOS) || os(macOS)
        if let applicationSupport = fileManager.urls(for: .applicationSupportDirectory, in: .userDomainMask).first {
            base = applicationSupport
        } else {
            base = fileManager.temporaryDirectory
        }
        #else
        base = fileManager.temporaryDirectory
        #endif
        let root = base.appendingPathComponent("TrailMap", isDirectory: true)
            .appendingPathComponent("RouteSearch", isDirectory: true)
            .appendingPathComponent("v1", isDirectory: true)
        return RepositoryRouteSearchCache(rootDirectory: root, fileManager: fileManager)
    }

    private var artifactsDirectory: URL { rootDirectory.appendingPathComponent("artifacts", isDirectory: true) }
    private var catalogsDirectory: URL { rootDirectory.appendingPathComponent("catalogs", isDirectory: true) }

    private func prepareDirectories() throws {
        try fileManager.createDirectory(at: artifactsDirectory, withIntermediateDirectories: true)
        try fileManager.createDirectory(at: catalogsDirectory, withIntermediateDirectories: true)
        applyPlatformAttributes(to: rootDirectory)
    }

    private func applyPlatformAttributes(to url: URL) {
        #if os(iOS) || os(macOS)
        var values = URLResourceValues()
        values.isExcludedFromBackup = true
        var mutableURL = url
        try? mutableURL.setResourceValues(values)
        #endif
        #if os(iOS)
        try? fileManager.setAttributes([.protectionKey: FileProtectionType.completeUntilFirstUserAuthentication], ofItemAtPath: url.path)
        #endif
    }

    static func validSHA256Key(_ value: String) -> Bool {
        RepositoryRouteSearchText.isLowercaseHex64(value)
    }

    func artifactURL(sha256: String) throws -> URL {
        guard Self.validSHA256Key(sha256) else {
            throw RepositoryRouteSearchError.cacheCorrupt("artifact key is not lowercase SHA-256 hex")
        }
        return artifactsDirectory.appendingPathComponent("\(sha256).json.gz")
    }

    @discardableResult
    func storeArtifact(_ data: Data, sha256: String) throws -> URL {
        try prepareDirectories()
        guard RepositoryRouteSearchSHA256.hexDigest(data) == sha256 else {
            throw RepositoryRouteSearchError.digestMismatch
        }
        let url = try artifactURL(sha256: sha256)
        if fileManager.fileExists(atPath: url.path),
           let existing = try? Data(contentsOf: url),
           RepositoryRouteSearchSHA256.hexDigest(existing) == sha256 {
            try? fileManager.setAttributes([.modificationDate: Date()], ofItemAtPath: url.path)
            return url
        }
        try data.write(to: url, options: .atomic)
        applyPlatformAttributes(to: url)
        return url
    }

    /// Returns nil for a missing or corrupt object. Corrupt bytes are removed;
    /// they are disposable cache entries, never recoverable user data.
    func loadValidArtifact(sha256: String) throws -> Data? {
        let url = try artifactURL(sha256: sha256)
        guard fileManager.fileExists(atPath: url.path) else { return nil }
        guard let data = try? Data(contentsOf: url),
              (RepositoryRouteSearchLimits.compressedMinimumBytes...RepositoryRouteSearchLimits.compressedMaximumBytes).contains(data.count),
              RepositoryRouteSearchSHA256.hexDigest(data) == sha256 else {
            try? fileManager.removeItem(at: url)
            return nil
        }
        try? fileManager.setAttributes([.modificationDate: Date()], ofItemAtPath: url.path)
        return data
    }

    @discardableResult
    func storeCatalogSnapshot(_ catalogData: Data,
                              repositoryID: String,
                              routesIndexSha256: String?,
                              fetchedAt: Date = Date()) throws -> RepositoryRouteSearchCatalogCacheRecord {
        try prepareDirectories()
        _ = try RepositoryRouteSearchCatalog.decode(catalogData)
        let catalogDigest = RepositoryRouteSearchSHA256.hexDigest(catalogData)
        let key = RepositoryRouteSearchSHA256.hexDigest(Data(repositoryID.utf8))
        let catalogURL = catalogsDirectory.appendingPathComponent("\(key).json")
        let metadataURL = catalogsDirectory.appendingPathComponent("\(key).meta.json")
        let metadata = CatalogMetadata(schemaVersion: 1,
                                       repositoryID: repositoryID,
                                       fetchedAt: fetchedAt,
                                       catalogSha256: catalogDigest,
                                       routesIndexSha256: routesIndexSha256)
        try catalogData.write(to: catalogURL, options: .atomic)
        try JSONEncoder().encode(metadata).write(to: metadataURL, options: .atomic)
        applyPlatformAttributes(to: catalogURL)
        applyPlatformAttributes(to: metadataURL)
        return RepositoryRouteSearchCatalogCacheRecord(repositoryID: repositoryID,
                                                       catalogData: catalogData,
                                                       catalogSha256: catalogDigest,
                                                       routesIndexSha256: routesIndexSha256,
                                                       fetchedAt: fetchedAt)
    }

    func loadCatalogSnapshot(repositoryID: String) -> RepositoryRouteSearchCatalogRecordResult {
        let key = RepositoryRouteSearchSHA256.hexDigest(Data(repositoryID.utf8))
        let catalogURL = catalogsDirectory.appendingPathComponent("\(key).json")
        let metadataURL = catalogsDirectory.appendingPathComponent("\(key).meta.json")
        func removeCorruptPair() {
            try? fileManager.removeItem(at: catalogURL)
            try? fileManager.removeItem(at: metadataURL)
        }
        guard let metadataData = try? Data(contentsOf: metadataURL),
              let metadata = try? JSONDecoder().decode(CatalogMetadata.self, from: metadataData),
              metadata.schemaVersion == 1,
              metadata.repositoryID == repositoryID,
              Self.validSHA256Key(metadata.catalogSha256),
              let catalogData = try? Data(contentsOf: catalogURL),
              catalogData.count <= RepositoryRouteSearchLimits.catalogMaximumBytes,
              RepositoryRouteSearchSHA256.hexDigest(catalogData) == metadata.catalogSha256,
              (try? RepositoryRouteSearchCatalog.decode(catalogData)) != nil else {
            removeCorruptPair()
            return .missing
        }
        if let artifactDigest = metadata.routesIndexSha256, !Self.validSHA256Key(artifactDigest) {
            removeCorruptPair()
            return .missing
        }
        return .valid(RepositoryRouteSearchCatalogCacheRecord(repositoryID: repositoryID,
                                                              catalogData: catalogData,
                                                              catalogSha256: metadata.catalogSha256,
                                                              routesIndexSha256: metadata.routesIndexSha256,
                                                              fetchedAt: metadata.fetchedAt))
    }

    /// Evicts least-recently-used artifacts after preferring unreferenced files.
    /// If referenced files still exceed the budget they too are evicted; callers
    /// must treat that as a cache miss because integrity is content-addressed.
    func pruneArtifacts(maximumBytes: Int = RepositoryRouteSearchLimits.maximumCachedCompressedBytes,
                        referenced: Set<String> = []) throws {
        guard let names = try? fileManager.contentsOfDirectory(atPath: artifactsDirectory.path) else { return }
        struct FileInfo {
            let url: URL
            let digest: String?
            let size: Int
            let modified: Date
        }
        var files: [FileInfo] = []
        for name in names where name.hasSuffix(".json.gz") {
            let url = artifactsDirectory.appendingPathComponent(name)
            let digest = String(name.dropLast(".json.gz".count))
            guard Self.validSHA256Key(digest) else {
                try? fileManager.removeItem(at: url)
                continue
            }
            let attributes = try? fileManager.attributesOfItem(atPath: url.path)
            let size = (attributes?[.size] as? NSNumber)?.intValue ?? 0
            let modified = (attributes?[.modificationDate] as? Date) ?? .distantPast
            files.append(FileInfo(url: url, digest: digest, size: size, modified: modified))
        }
        var total = files.reduce(0) { $0 + $1.size }
        guard total > maximumBytes else { return }
        func evictionOrder(unreferencedFirst: Bool) -> [FileInfo] {
            files.sorted { lhs, rhs in
                if unreferencedFirst {
                    let lhsReferenced = lhs.digest.map(referenced.contains) ?? false
                    let rhsReferenced = rhs.digest.map(referenced.contains) ?? false
                    if lhsReferenced != rhsReferenced { return !lhsReferenced }
                }
                if lhs.modified != rhs.modified { return lhs.modified < rhs.modified }
                return lhs.url.lastPathComponent < rhs.url.lastPathComponent
            }
        }
        for file in evictionOrder(unreferencedFirst: true) {
            if total <= maximumBytes { break }
            try? fileManager.removeItem(at: file.url)
            total -= file.size
        }
    }
}

enum RepositoryRouteSearchCatalogRecordResult: Equatable, Sendable {
    case missing
    case valid(RepositoryRouteSearchCatalogCacheRecord)
}

// MARK: - Refresh state owner (portable, non-UI)

struct RepositoryRouteSearchSnapshot: Equatable, Sendable {
    let repositoryID: String
    let repositoryOrder: Int
    let catalogSha256: String
    let validatedArtifact: ValidatedRepositoryRouteIndexArtifact

    var routeCount: Int { validatedArtifact.routeCount }
    var decompressedBytes: Int { validatedArtifact.decompressedBytes }
}

enum RepositoryRouteIndexRepositoryStatus: Equatable, Sendable {
    case notRefreshed
    case checking
    case noIndex
    case ready(indexRevision: String, artifactSha256: String, routeCount: Int, usedCachedArtifact: Bool)
    case unsupported(schemaVersion: Int)
    case invalid(String)
    case unavailable(String)
    case overBudget(String)
}

/// MainActor-owned state coordinator with all expensive validation detached.
/// It consumes catalog bytes supplied by the existing repository catalog layer;
/// it does not start pack downloads, perform query-time IO, or authorize installs.
@MainActor
final class RepositoryRouteSearchStore {
    private let cache: RepositoryRouteSearchCache
    private let transport: RepositoryRouteSearchArtifactTransport
    private(set) var statuses: [String: RepositoryRouteIndexRepositoryStatus] = [:]
    private(set) var snapshots: [String: RepositoryRouteSearchSnapshot] = [:]

    init(cache: RepositoryRouteSearchCache, transport: RepositoryRouteSearchArtifactTransport) {
        self.cache = cache
        self.transport = transport
    }

    func refresh(repositoryID: String,
                 repositoryOrder: Int,
                 catalogData: Data) async {
        statuses[repositoryID] = .checking
        do {
            let catalog = try RepositoryRouteSearchCatalog.decode(catalogData)
            var artifactDigest: String?
            if case .usable(let descriptor) = catalog.routesIndex {
                artifactDigest = descriptor.sha256
            }
            // Catalog persistence is best-effort and disposable; a cache write
            // failure must not turn a valid online refresh into a failure.
            _ = try? cache.storeCatalogSnapshot(catalogData,
                                                repositoryID: repositoryID,
                                                routesIndexSha256: artifactDigest)
            switch catalog.routesIndex {
            case .absent:
                snapshots[repositoryID] = nil
                statuses[repositoryID] = .noIndex
            case .invalid(let reason):
                snapshots[repositoryID] = nil
                statuses[repositoryID] = .invalid(reason)
            case .unsupported(let schemaVersion):
                snapshots[repositoryID] = nil
                statuses[repositoryID] = .unsupported(schemaVersion: schemaVersion)
            case .usable(let descriptor):
                do {
                    try await refreshArtifact(repositoryID: repositoryID,
                                              repositoryOrder: repositoryOrder,
                                              catalogData: catalogData,
                                              catalog: catalog,
                                              descriptor: descriptor)
                } catch {
                    // Artifact transport, integrity, gzip, schema, and catalog
                    // consistency failures invalidate only this repository's
                    // remote rows. They never poison pack installation state.
                    snapshots[repositoryID] = nil
                    statuses[repositoryID] = .unavailable(String(describing: error))
                }
            }
        } catch {
            snapshots[repositoryID] = nil
            statuses[repositoryID] = .invalid(String(describing: error))
        }
    }

    private func refreshArtifact(repositoryID: String,
                                 repositoryOrder: Int,
                                 catalogData: Data,
                                 catalog: RepositoryRouteSearchCatalog,
                                 descriptor: RepositoryRouteIndexDescriptor) async throws {
        var usedCache = false
        let compressed: Data
        if let cached = try cache.loadValidArtifact(sha256: descriptor.sha256) {
            compressed = cached
            usedCache = true
        } else {
            compressed = try await transport.fetchArtifact(url: descriptor.url,
                                                           maximumBytes: RepositoryRouteSearchLimits.compressedMaximumBytes)
            // Cache retention is explicitly optional. A cache-write failure must
            // not invalidate otherwise verified network bytes.
            _ = try? cache.storeArtifact(compressed, sha256: descriptor.sha256)
        }

        let validated = try await Task.detached(priority: .utility) {
            try RepositoryRouteSearchPipeline.validateCompressedArtifact(compressed,
                                                                         descriptor: descriptor,
                                                                         catalog: catalog)
        }.value
        let catalogDigest = RepositoryRouteSearchSHA256.hexDigest(catalogData)
        snapshots[repositoryID] = RepositoryRouteSearchSnapshot(repositoryID: repositoryID,
                                                                repositoryOrder: repositoryOrder,
                                                                catalogSha256: catalogDigest,
                                                                validatedArtifact: validated)
        statuses[repositoryID] = .ready(indexRevision: validated.artifact.indexRevision,
                                        artifactSha256: validated.compressedSHA256,
                                        routeCount: validated.routeCount,
                                        usedCachedArtifact: usedCache)

        // Enforce the compressed-artifact disk budget opportunistically. This
        // cache is disposable, so pruning failure never invalidates a snapshot.
        var referenced = Set(snapshots.values.map { $0.validatedArtifact.compressedSHA256 })
        referenced.insert(validated.compressedSHA256)
        try? cache.pruneArtifacts(referenced: referenced)
    }
}

// MARK: - Resource budget and deterministic identity/merge primitives

enum RepositoryRouteSearchBudget {
    /// Deterministically admits repositories in configured order, then ID. This
    /// is a pure projection guardrail; eviction or hiding UI state is a caller's
    /// responsibility. Local installed/custom rows are never part of the budget.
    static func overBudgetRepositoryIDs(snapshots: [RepositoryRouteSearchSnapshot],
                                        rowLimit: Int = RepositoryRouteSearchLimits.maximumProjectedRows,
                                        byteLimit: Int = RepositoryRouteSearchLimits.maximumProjectedDecompressedBytes) -> Set<String> {
        var rows = 0
        var bytes = 0
        var overBudget = Set<String>()
        for snapshot in snapshots.sorted(by: { lhs, rhs in
            if lhs.repositoryOrder != rhs.repositoryOrder { return lhs.repositoryOrder < rhs.repositoryOrder }
            return lhs.repositoryID < rhs.repositoryID
        }) {
            let nextRows = rows + snapshot.routeCount
            let nextBytes = bytes + snapshot.decompressedBytes
            if nextRows <= rowLimit && nextBytes <= byteLimit {
                rows = nextRows
                bytes = nextBytes
            } else {
                overBudget.insert(snapshot.repositoryID)
            }
        }
        return overBudget
    }
}

struct RepositoryRouteSearchPackIdentity: Hashable, Sendable {
    let repositoryID: String
    let regionID: String
    let packRevision: String
}

struct RepositoryRouteSearchRouteReference: Hashable, Sendable {
    let repositoryID: String
    let regionID: String
    let packRevision: String
    let routeID: String
}

/// Exact mirror grouping deliberately excludes repository identity but includes
/// pack revision. It never uses display name or normalized display name.
struct RepositoryRouteSearchMirrorKey: Hashable, Comparable, Sendable {
    let regionID: String
    let packRevision: String
    let routeID: String

    static func < (lhs: Self, rhs: Self) -> Bool {
        if lhs.regionID != rhs.regionID { return lhs.regionID < rhs.regionID }
        if lhs.packRevision != rhs.packRevision { return lhs.packRevision < rhs.packRevision }
        return lhs.routeID < rhs.routeID
    }
}

struct RepositoryRouteSearchRemoteCandidate: Equatable, Hashable, Sendable {
    let reference: RepositoryRouteSearchRouteReference
    let repositoryName: String
    let repositoryIsOfficial: Bool
    let repositoryOrder: Int
    let packName: String
    let routeCatalogRevision: String?
    let name: String
    let normalizedName: String
    let aliases: [String]
    let area: String?
    let startName: String?
    let endName: String?
    let distanceMeters: Double
    let gainMeters: Double

    var packIdentity: RepositoryRouteSearchPackIdentity {
        RepositoryRouteSearchPackIdentity(repositoryID: reference.repositoryID,
                                          regionID: reference.regionID,
                                          packRevision: reference.packRevision)
    }

    var mirrorKey: RepositoryRouteSearchMirrorKey {
        RepositoryRouteSearchMirrorKey(regionID: reference.regionID,
                                       packRevision: reference.packRevision,
                                       routeID: reference.routeID)
    }
}

struct RepositoryRouteSearchMergedRow: Equatable, Sendable {
    let primary: RepositoryRouteSearchRemoteCandidate
    let alternateCandidates: [RepositoryRouteSearchRemoteCandidate]

    var alternateSourceCount: Int { alternateCandidates.count }
}

enum RepositoryRouteSearchMerge {
    static func candidates(for snapshot: RepositoryRouteSearchSnapshot,
                           repositoryName: String,
                           repositoryIsOfficial: Bool) -> [RepositoryRouteSearchRemoteCandidate] {
        snapshot.validatedArtifact.artifact.packs.flatMap { pack in
            pack.routes.map { route in
                RepositoryRouteSearchRemoteCandidate(
                    reference: RepositoryRouteSearchRouteReference(repositoryID: snapshot.repositoryID,
                                                                   regionID: pack.regionID,
                                                                   packRevision: pack.packRevision,
                                                                   routeID: route.id),
                    repositoryName: repositoryName,
                    repositoryIsOfficial: repositoryIsOfficial,
                    repositoryOrder: snapshot.repositoryOrder,
                    packName: pack.packName,
                    routeCatalogRevision: pack.routeCatalogRevision,
                    name: route.name,
                    normalizedName: route.normalizedName,
                    aliases: route.aliases ?? [],
                    area: route.area,
                    startName: route.startName,
                    endName: route.endName,
                    distanceMeters: route.distanceMeters,
                    gainMeters: route.gainMeters
                )
            }
        }
    }

    /// Preference is exact installed source first, official repositories in
    /// configured order, custom repositories in insertion order, then normalized
    /// repository URL/ID. No revision ordering is guessed.
    static func isPreferred(_ lhs: RepositoryRouteSearchRemoteCandidate,
                            over rhs: RepositoryRouteSearchRemoteCandidate,
                            installedPacks: Set<RepositoryRouteSearchPackIdentity>) -> Bool {
        let lhsInstalled = installedPacks.contains(lhs.packIdentity)
        let rhsInstalled = installedPacks.contains(rhs.packIdentity)
        if lhsInstalled != rhsInstalled { return lhsInstalled }
        if lhs.repositoryIsOfficial != rhs.repositoryIsOfficial { return lhs.repositoryIsOfficial }
        if lhs.repositoryOrder != rhs.repositoryOrder { return lhs.repositoryOrder < rhs.repositoryOrder }
        return lhs.reference.repositoryID < rhs.reference.repositoryID
    }

    static func deterministicOrder(_ candidates: [RepositoryRouteSearchRemoteCandidate],
                                   installedPacks: Set<RepositoryRouteSearchPackIdentity>) -> [RepositoryRouteSearchRemoteCandidate] {
        candidates.sorted { lhs, rhs in
            if isPreferred(lhs, over: rhs, installedPacks: installedPacks) { return true }
            if isPreferred(rhs, over: lhs, installedPacks: installedPacks) { return false }
            return lhs.reference.routeID < rhs.reference.routeID
        }
    }

    /// Collapses only exact mirror copies. Equal names in different regions,
    /// revisions, or route IDs remain separate because the grouping key does not
    /// contain any display text.
    static func mergeMirrors(_ candidates: [RepositoryRouteSearchRemoteCandidate],
                             installedPacks: Set<RepositoryRouteSearchPackIdentity> = []) -> [RepositoryRouteSearchMergedRow] {
        var grouped: [RepositoryRouteSearchMirrorKey: [RepositoryRouteSearchRemoteCandidate]] = [:]
        for candidate in candidates {
            grouped[candidate.mirrorKey, default: []].append(candidate)
        }
        return grouped.keys.sorted().map { key in
            let ordered = deterministicOrder(grouped[key] ?? [], installedPacks: installedPacks)
            let primary = ordered[0]
            return RepositoryRouteSearchMergedRow(primary: primary,
                                                  alternateCandidates: ordered.filter { $0 != primary })
        }
        .sorted { lhs, rhs in
            if lhs.primary.normalizedName != rhs.primary.normalizedName {
                return lhs.primary.normalizedName < rhs.primary.normalizedName
            }
            if lhs.primary.name != rhs.primary.name { return lhs.primary.name < rhs.primary.name }
            return lhs.primary.mirrorKey < rhs.primary.mirrorKey
        }
    }

    /// Query-time filtering is pure/local. It accepts no callback or transport
    /// and therefore cannot perform network IO per keystroke.
    static func normalizedSearchText(_ input: String) -> String {
        let compatibility = input.precomposedStringWithCompatibilityMapping
        let folded = compatibility.folding(options: [.caseInsensitive, .diacriticInsensitive], locale: nil)
        return folded.split(whereSeparator: { $0.isWhitespace }).joined(separator: " ")
    }

    static func matches(_ candidate: RepositoryRouteSearchRemoteCandidate, normalizedQuery: String) -> Bool {
        guard !normalizedQuery.isEmpty else { return false }
        func matchesField(_ field: String?) -> Bool {
            guard let field else { return false }
            return normalizedSearchText(field).contains(normalizedQuery) ||
                field.lowercased().contains(normalizedQuery)
        }
        return matchesField(candidate.name) || matchesField(candidate.normalizedName) ||
            candidate.aliases.contains(where: matchesField) || matchesField(candidate.area) ||
            matchesField(candidate.startName) || matchesField(candidate.endName) ||
            matchesField(candidate.packName) || matchesField(candidate.repositoryName)
    }
}
