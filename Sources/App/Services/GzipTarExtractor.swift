import Foundation

enum TarError: Error {
    case message(String)

    var messageText: String {
        switch self {
        case .message(let text): return text
        }
    }
}

// MARK: - Bit reader (LSB-first, как в DEFLATE)

private final class BitReader {
    private let data: [UInt8]
    private var byteIndex: Int = 0
    private var bitIndex: Int = 0

    init(data: [UInt8]) {
        self.data = data
    }

    func readBit() throws -> Int {
        guard byteIndex < data.count else {
            throw TarError.message("Unexpected end of DEFLATE stream")
        }
        let value = Int((data[byteIndex] >> UInt8(bitIndex)) & 1)
        bitIndex += 1
        if bitIndex == 8 {
            bitIndex = 0
            byteIndex += 1
        }
        return value
    }

    func readBits(_ count: Int) throws -> Int {
        var result = 0
        if count > 0 {
            for i in 0..<count {
                result |= try readBit() << i
            }
        }
        return result
    }

    func alignToByte() {
        if bitIndex != 0 {
            bitIndex = 0
            byteIndex += 1
        }
    }

    /// Индекс следующего непрочитанного байта с округлением вверх до границы байта.
    var alignedByteIndex: Int { bitIndex == 0 ? byteIndex : byteIndex + 1 }

    func readAlignedByte() throws -> UInt8 {
        guard byteIndex < data.count else {
            throw TarError.message("Unexpected end of stored DEFLATE block")
        }
        let byte = data[byteIndex]
        byteIndex += 1
        return byte
    }
}

// MARK: - Canonical Huffman (алгоритм из zlib puff.c)

private struct Huffman {
    private let counts: [Int]
    private let symbols: [Int]

    init(lengths: [Int]) throws {
        var counts = [Int](repeating: 0, count: 16)
        for length in lengths {
            guard length >= 0 && length <= 15 else {
                throw TarError.message("Invalid Huffman code length")
            }
            if length > 0 { counts[length] += 1 }
        }
        var left = 1
        for len in 1...15 {
            left <<= 1
            left -= counts[len]
            if left < 0 {
                throw TarError.message("Over-subscribed Huffman code")
            }
        }
        let total = counts.reduce(0, +)
        var symbols = [Int](repeating: 0, count: total)
        var offsets = [Int](repeating: 0, count: 16)
        for len in 1..<15 {
            offsets[len + 1] = offsets[len] + counts[len]
        }
        for (symbol, length) in lengths.enumerated() where length > 0 {
            symbols[offsets[length]] = symbol
            offsets[length] += 1
        }
        self.counts = counts
        self.symbols = symbols
    }

    func decode(_ reader: BitReader) throws -> Int {
        var code = 0
        var first = 0
        var index = 0
        for len in 1...15 {
            code |= try reader.readBit()
            let count = counts[len]
            if code - first < count {
                let position = index + (code - first)
                guard position >= 0 && position < symbols.count else {
                    throw TarError.message("Invalid Huffman symbol")
                }
                return symbols[position]
            }
            index += count
            first = (first + count) << 1
            code <<= 1
        }
        throw TarError.message("Invalid Huffman code in DEFLATE stream")
    }
}

// MARK: - Inflate (RFC 1951)

private final class InflateDecoder {
    private let reader: BitReader
    private var pending: [UInt8] = []
    private let onData: ([UInt8]) throws -> Void

    private static let lengthBase = [3, 4, 5, 6, 7, 8, 9, 10, 11, 13, 15, 17, 19, 23, 27, 31,
                                     35, 43, 51, 59, 67, 83, 99, 115, 131, 163, 195, 227, 258]
    private static let lengthExtra = [0, 0, 0, 0, 0, 0, 0, 0, 1, 1, 1, 1, 2, 2, 2, 2,
                                      3, 3, 3, 3, 4, 4, 4, 4, 5, 5, 5, 5, 0]
    private static let distanceBase = [1, 2, 3, 4, 5, 7, 9, 13, 17, 25, 33, 49, 65, 97, 129, 193,
                                       257, 385, 513, 769, 1025, 1537, 2049, 3073, 4097, 6145,
                                       8193, 12289, 16385, 24577]
    private static let distanceExtra = [0, 0, 0, 0, 1, 1, 2, 2, 3, 3, 4, 4, 5, 5, 6, 6,
                                        7, 7, 8, 8, 9, 9, 10, 10, 11, 11, 12, 12, 13, 13]

    init(data: [UInt8], onData: @escaping ([UInt8]) throws -> Void) {
        reader = BitReader(data: data)
        self.onData = onData
    }

    /// Сколько входных байт потребил декодер (до границы байта после финального блока).
    var consumedBytes: Int { reader.alignedByteIndex }

    func decode() throws {
        var finalBlock = false
        while !finalBlock {
            finalBlock = try reader.readBit() == 1
            let type = try reader.readBits(2)
            switch type {
            case 0:
                try decodeStoredBlock()
            case 1:
                let tables = try Self.fixedTables()
                try decodeCompressedBlock(literals: tables.0, distances: tables.1)
            case 2:
                let tables = try dynamicTables()
                try decodeCompressedBlock(literals: tables.0, distances: tables.1)
            default:
                throw TarError.message("Invalid DEFLATE block type")
            }
        }
        try flushAll()
    }

    private func appendByte(_ byte: UInt8) throws {
        pending.append(byte)
        if pending.count >= 65536 {
            let sendCount = pending.count - 32768
            let chunk = Array(pending[0..<sendCount])
            pending.removeFirst(sendCount)
            try onData(chunk)
        }
    }

    private func flushAll() throws {
        if !pending.isEmpty {
            let chunk = pending
            pending.removeAll(keepingCapacity: true)
            try onData(chunk)
        }
    }

    private func decodeStoredBlock() throws {
        reader.alignToByte()
        let len = Int(try reader.readAlignedByte()) | Int(try reader.readAlignedByte()) << 8
        let nlen = Int(try reader.readAlignedByte()) | Int(try reader.readAlignedByte()) << 8
        guard (len ^ 0xFFFF) == nlen else {
            throw TarError.message("Stored DEFLATE block length check failed")
        }
        for _ in 0..<len {
            try appendByte(try reader.readAlignedByte())
        }
    }

    private func decodeCompressedBlock(literals: Huffman, distances: Huffman) throws {
        while true {
            let symbol = try literals.decode(reader)
            if symbol < 256 {
                try appendByte(UInt8(symbol))
            } else if symbol == 256 {
                return
            } else {
                let index = symbol - 257
                guard index >= 0 && index < Self.lengthBase.count else {
                    throw TarError.message("Invalid length symbol in DEFLATE stream")
                }
                var length = Self.lengthBase[index]
                let lengthBits = Self.lengthExtra[index]
                if lengthBits > 0 {
                    length += try reader.readBits(lengthBits)
                }
                let distanceSymbol = try distances.decode(reader)
                guard distanceSymbol < Self.distanceBase.count else {
                    throw TarError.message("Invalid distance symbol in DEFLATE stream")
                }
                var distance = Self.distanceBase[distanceSymbol]
                let distanceBits = Self.distanceExtra[distanceSymbol]
                if distanceBits > 0 {
                    distance += try reader.readBits(distanceBits)
                }
                guard distance >= 1 && distance <= pending.count else {
                    throw TarError.message("Invalid back-reference distance in DEFLATE stream")
                }
                for _ in 0..<length {
                    let byte = pending[pending.count - distance]
                    try appendByte(byte)
                }
            }
        }
    }

    private static func fixedTables() throws -> (Huffman, Huffman) {
        var literalLengths = [Int](repeating: 8, count: 288)
        for i in 144...255 { literalLengths[i] = 9 }
        for i in 256...279 { literalLengths[i] = 7 }
        let distanceLengths = [Int](repeating: 5, count: 32)
        return (try Huffman(lengths: literalLengths), try Huffman(lengths: distanceLengths))
    }

    private func dynamicTables() throws -> (Huffman, Huffman) {
        let hlit = try reader.readBits(5) + 257
        let hdist = try reader.readBits(5) + 1
        let hclen = try reader.readBits(4) + 4
        let order = [16, 17, 18, 0, 8, 7, 9, 6, 10, 5, 11, 4, 12, 3, 13, 2, 14, 1, 15]
        var codeLengths = [Int](repeating: 0, count: 19)
        for i in 0..<hclen {
            codeLengths[order[i]] = try reader.readBits(3)
        }
        let codeHuffman = try Huffman(lengths: codeLengths)
        let total = hlit + hdist
        var lengths: [Int] = []
        lengths.reserveCapacity(total)
        while lengths.count < total {
            let symbol = try codeHuffman.decode(reader)
            if symbol < 16 {
                lengths.append(symbol)
            } else if symbol == 16 {
                guard let previous = lengths.last else {
                    throw TarError.message("DEFLATE repeat without previous length")
                }
                let repeatCount = try 3 + reader.readBits(2)
                lengths.append(contentsOf: Array(repeating: previous, count: repeatCount))
            } else if symbol == 17 {
                let repeatCount = try 3 + reader.readBits(3)
                lengths.append(contentsOf: Array(repeating: 0, count: repeatCount))
            } else if symbol == 18 {
                let repeatCount = try 11 + reader.readBits(7)
                lengths.append(contentsOf: Array(repeating: 0, count: repeatCount))
            } else {
                throw TarError.message("Invalid code-length symbol")
            }
        }
        guard lengths.count == total else {
            throw TarError.message("Code lengths overflow DEFLATE dynamic block")
        }
        let literalLengths = Array(lengths[0..<hlit])
        guard literalLengths.count > 256 && literalLengths[256] > 0 else {
            throw TarError.message("Missing end-of-block code in DEFLATE stream")
        }
        let distanceLengths = Array(lengths[hlit..<total])
        return (try Huffman(lengths: literalLengths), try Huffman(lengths: distanceLengths))
    }
}

// MARK: - Tar sink: принимает распакованный поток и пишет файлы

private final class TarSink {
    enum SinkMode { case header, discard, file, memory }
    enum MemoryKind { case none, pax, longName, longLink }

    let root: URL
    private let fm = FileManager.default
    private var buffer: [UInt8] = []
    private var start: Int = 0
    var mode: SinkMode = .header
    private var memoryKind: MemoryKind = .none
    private var remaining: Int64 = 0
    private var padding: Int = 0
    private var memory: [UInt8] = []
    private var stream: OutputStream?
    private var currentFileURL: URL?
    private var currentModeBits: Int = 0
    private var currentExpectedSize: Int64 = 0
    private var pendingName: String?
    private var pendingLink: String?

    var entryCount: Int = 0
    var extractedBytes: Int64 = 0

    var isMidEntry: Bool { mode != .header }

    private var available: Int { buffer.count - start }

    init(root: URL) {
        self.root = root
        try? fm.createDirectory(at: root, withIntermediateDirectories: true, attributes: nil)
    }

    private func take(_ count: Int) -> [UInt8] {
        let end = start + count
        let slice = Array(buffer[start..<end])
        start = end
        if start == buffer.count {
            buffer.removeAll(keepingCapacity: true)
            start = 0
        } else if start > 65536 {
            buffer.removeFirst(start)
            start = 0
        }
        return slice
    }

    func feed(_ chunk: [UInt8]) throws {
        buffer.append(contentsOf: chunk)
        while true {
            switch mode {
            case .header:
                if available < 512 { return }
                let header = take(512)
                if header.allSatisfy({ $0 == 0 }) { continue }
                try beginEntry(header)
            case .discard, .file, .memory:
                if remaining > 0 {
                    if available == 0 { return }
                    let count = min(Int(remaining), available)
                    let slice = take(count)
                    remaining -= Int64(count)
                    if mode == .file {
                        if let stream = stream {
                            try write(stream, slice)
                            extractedBytes += Int64(count)
                        }
                    } else if mode == .memory {
                        memory.append(contentsOf: slice)
                    }
                    continue
                }
                if padding > 0 {
                    if available == 0 { return }
                    let count = min(padding, available)
                    _ = take(count)
                    padding -= count
                    continue
                }
                try finishEntryData()
            }
        }
    }

    private func write(_ stream: OutputStream, _ bytes: [UInt8]) throws {
        guard !bytes.isEmpty else { return }
        try bytes.withUnsafeBufferPointer { pointer in
            guard let base = pointer.baseAddress else { return }
            var written = 0
            while written < bytes.count {
                let count = stream.write(base.advanced(by: written), maxLength: bytes.count - written)
                if count <= 0 {
                    throw TarError.message("Failed to write extracted file")
                }
                written += count
            }
        }
    }

    private func beginEntry(_ header: [UInt8]) throws {
        entryCount += 1
        let rawName = Self.stringField(header, offset: 0, length: 100)
        let prefix = Self.stringField(header, offset: 345, length: 155)
        let nameFromHeader = prefix.isEmpty ? rawName : prefix + "/" + rawName
        let effectiveName = pendingName ?? nameFromHeader
        pendingName = nil
        let rawLink = Self.stringField(header, offset: 157, length: 100)
        let effectiveLink = pendingLink ?? rawLink
        pendingLink = nil

        let size = Self.numberField(header, offset: 124, length: 12)
        currentModeBits = Int(Self.numberField(header, offset: 100, length: 8))
        let type = header[156]
        remaining = size
        currentExpectedSize = size
        padding = size == 0 ? 0 : Int((512 - (size % 512)) % 512)
        memory.removeAll(keepingCapacity: true)
        memoryKind = .none
        currentFileURL = nil

        switch type {
        case 120: // 'x' — pax extended header
            memoryKind = .pax
            mode = .memory
        case 103: // 'g' — pax global header (игнорируем)
            mode = .discard
        case 76: // 'L' — GNU long name
            memoryKind = .longName
            mode = .memory
        case 75: // 'K' — GNU long link
            memoryKind = .longLink
            mode = .memory
        case 53: // '5' — directory
            if let url = safeURL(effectiveName) {
                ensureDirectory(url)
                setPermissions(url, currentModeBits == 0 ? 0o755 : currentModeBits)
            }
            mode = .discard
        case 48, 0: // '0' или '\0' — regular file
            if effectiveName.hasSuffix("/") {
                if let url = safeURL(effectiveName) { ensureDirectory(url) }
                mode = .discard
            } else if let url = safeURL(effectiveName) {
                ensureParent(url)
                if fm.fileExists(atPath: url.path) {
                    try? fm.removeItem(at: url)
                }
                guard fm.createFile(atPath: url.path, contents: nil, attributes: nil) else {
                    throw TarError.message("Не удалось создать файл при распаковке: \(effectiveName)")
                }
                guard let output = OutputStream(url: url, append: false) else {
                    throw TarError.message("Не удалось открыть файл при распаковке: \(effectiveName)")
                }
                output.open()
                guard output.streamStatus != .error else {
                    throw TarError.message("Поток записи недоступен: \(effectiveName)")
                }
                stream = output
                currentFileURL = url
                mode = .file
            } else {
                mode = .discard
            }
        case 49: // '1' — hard link
            if let url = safeURL(effectiveName), let target = safeURL(effectiveLink) {
                ensureParent(url)
                if fm.fileExists(atPath: url.path) { try? fm.removeItem(at: url) }
                try? fm.linkItem(at: target, to: url)
            }
            mode = .discard
        case 50: // '2' — symlink
            if let url = safeURL(effectiveName) {
                ensureParent(url)
                if fm.fileExists(atPath: url.path) { try? fm.removeItem(at: url) }
                try? fm.createSymbolicLink(atPath: url.path, withDestinationPath: effectiveLink)
            }
            mode = .discard
        default: // устройства, fifo и прочее пропускаем
            mode = .discard
        }
    }

    private func finishEntryData() throws {
        switch mode {
        case .file:
            stream?.close()
            stream = nil
            if let url = currentFileURL {
                if let attrs = try? fm.attributesOfItem(atPath: url.path),
                   let actual = attrs[.size] as? NSNumber,
                   actual.int64Value != currentExpectedSize {
                    throw TarError.message("Файл записан не полностью: \(url.lastPathComponent) (\(actual.int64Value) из \(currentExpectedSize) байт)")
                }
                setPermissions(url, currentModeBits == 0 ? 0o644 : currentModeBits)
            }
            currentFileURL = nil
        case .memory:
            let text = String(decoding: memory, as: UTF8.self)
            switch memoryKind {
            case .pax:
                let values = Self.parsePax(text)
                if let path = values["path"] { pendingName = path }
                if let link = values["linkpath"] { pendingLink = link }
            case .longName:
                pendingName = Self.stringUntilNull(memory)
            case .longLink:
                pendingLink = Self.stringUntilNull(memory)
            case .none:
                break
            }
            memory.removeAll(keepingCapacity: true)
        case .header, .discard:
            break
        }
        memoryKind = .none
        remaining = 0
        padding = 0
        currentExpectedSize = 0
        mode = .header
    }

    // MARK: Пути и права

    private func safeURL(_ path: String) -> URL? {
        var parts: [String] = []
        for rawPart in path.split(separator: "/", omittingEmptySubsequences: true) {
            let part = String(rawPart)
            if part == "." { continue }
            if part == ".." { return nil }
            parts.append(part)
        }
        guard !parts.isEmpty else { return nil }
        var url = root
        for part in parts {
            url.appendPathComponent(part)
        }
        let rootPath = root.standardizedFileURL.path
        let finalPath = url.standardizedFileURL.path
        guard finalPath == rootPath || finalPath.hasPrefix(rootPath + "/") else { return nil }
        return url
    }

    private func ensureDirectory(_ url: URL) {
        // Симлинк на каталог: создаём целевой каталог, а не каталог по пути симлинка.
        if let target = try? fm.destinationOfSymbolicLink(atPath: url.path) {
            let targetURL: URL = target.hasPrefix("/")
                ? URL(fileURLWithPath: target)
                : url.deletingLastPathComponent().appendingPathComponent(target)
            try? fm.createDirectory(at: targetURL.standardizedFileURL, withIntermediateDirectories: true, attributes: nil)
            return
        }
        if fm.fileExists(atPath: url.path) {
            var isDir: ObjCBool = false
            if fm.fileExists(atPath: url.path, isDirectory: &isDir), !isDir.boolValue {
                try? fm.removeItem(at: url)
            } else {
                return
            }
        }
        try? fm.createDirectory(at: url, withIntermediateDirectories: true, attributes: nil)
    }

    private func ensureParent(_ url: URL) {
        ensureDirectory(url.deletingLastPathComponent())
    }

    private func setPermissions(_ url: URL, _ modeBits: Int) {
        let value = modeBits & 0o7777
        guard value > 0 else { return }
        try? fm.setAttributes([.posixPermissions: NSNumber(value: value)], ofItemAtPath: url.path)
    }

    // MARK: Парсинг полей tar

    private static func stringField(_ header: [UInt8], offset: Int, length: Int) -> String {
        guard offset >= 0 && offset + length <= header.count else { return "" }
        var end = offset
        let limit = offset + length
        while end < limit && header[end] != 0 {
            end += 1
        }
        return String(decoding: header[offset..<end], as: UTF8.self)
    }

    private static func stringUntilNull(_ bytes: [UInt8]) -> String {
        var end = 0
        while end < bytes.count && bytes[end] != 0 {
            end += 1
        }
        return String(decoding: bytes[0..<end], as: UTF8.self)
    }

    private static func numberField(_ header: [UInt8], offset: Int, length: Int) -> Int64 {
        guard offset >= 0 && offset + length <= header.count && length > 0 else { return 0 }
        let slice = header[offset..<(offset + length)]
        if let first = slice.first, (first & 0x80) != 0 {
            // base-256 (бинарная кодировка GNU tar)
            var value: Int64 = Int64(first & 0x7F)
            for byte in slice.dropFirst() {
                value = (value << 8) | Int64(byte)
            }
            return value
        }
        let text = String(decoding: slice, as: UTF8.self)
            .trimmingCharacters(in: CharacterSet(charactersIn: " \0"))
        if text.isEmpty { return 0 }
        return Int64(text, radix: 8) ?? 0
    }

    private static func parsePax(_ text: String) -> [String: String] {
        var result: [String: String] = [:]
        var position = text.startIndex
        while position < text.endIndex {
            guard let spacePosition = text[position...].firstIndex(of: " ") else { break }
            guard let recordLength = Int(text[position..<spacePosition]) else { break }
            guard let endPosition = text.index(position, offsetBy: recordLength, limitedBy: text.endIndex),
                  endPosition > spacePosition else { break }
            let bodyStart = text.index(after: spacePosition)
            let bodyEnd = text.index(before: endPosition)
            guard bodyEnd >= bodyStart else { break }
            let body = text[bodyStart..<bodyEnd]
            if let equalPosition = body.firstIndex(of: "=") {
                let key = String(body[..<equalPosition])
                let value = String(body[body.index(after: equalPosition)...])
                result[key] = value
            }
            position = endPosition
        }
        return result
    }
}

// MARK: - Gzip + Tar

final class GzipTarExtractor {
    struct ExtractionResult {
        let entries: Int
        let bytes: Int64
    }

    func extract(data: Data, to destination: URL,
                 progress: @escaping (Double, Int, Int64) -> Void) throws -> ExtractionResult {
        let bytes = [UInt8](data)
        guard bytes.count > 18 else {
            throw TarError.message("Файл архива слишком мал или повреждён")
        }
        let sink = TarSink(root: destination)
        let crcTable = Self.makeCRCTable()
        var totalOut: Int64 = 0
        var offset = 0
        var memberCount = 0

        // gzip-файл может состоять из нескольких склеенных членов: так собирается
        // Alpine .apk (control.tar.gz + data.tar.gz) и некоторые tar.gz вообще.
        // Идём по членам подряд и кормим tar-парсер единым потоком; TarSink сам
        // пропускает нуль-блоки конца каждого под-архива.
        while offset < bytes.count {
            if bytes[offset...].allSatisfy({ $0 == 0 }) { break }
            guard offset + 18 < bytes.count, bytes[offset] == 0x1F, bytes[offset + 1] == 0x8B, bytes[offset + 2] == 8 else {
                throw TarError.message(memberCount == 0
                    ? "Это не gzip-архив"
                    : "Битый gzip-член №\(memberCount + 1) (смещение \(offset))")
            }
            let flags = bytes[offset + 3]
            var pos = offset + 10
            if (flags & 0x04) != 0 {
                guard pos + 2 <= bytes.count else { throw TarError.message("Битый заголовок gzip") }
                let extraLength = Int(bytes[pos]) | Int(bytes[pos + 1]) << 8
                pos += 2 + extraLength
            }
            if (flags & 0x08) != 0 {
                while pos < bytes.count && bytes[pos] != 0 { pos += 1 }
                pos += 1
            }
            if (flags & 0x10) != 0 {
                while pos < bytes.count && bytes[pos] != 0 { pos += 1 }
                pos += 1
            }
            if (flags & 0x02) != 0 {
                pos += 2
            }
            guard pos < bytes.count - 8 else {
                throw TarError.message("В gzip-архиве нет данных")
            }

            let payload = Array(bytes[pos...])
            var memberCRC: UInt32 = 0xFFFF_FFFF
            var memberOut: Int64 = 0
            let inflater = InflateDecoder(data: payload) { chunk in
                for byte in chunk {
                    memberCRC = crcTable[Int((memberCRC ^ UInt32(byte)) & 0xFF)] ^ (memberCRC >> 8)
                }
                memberOut += Int64(chunk.count)
                totalOut += Int64(chunk.count)
                try sink.feed(chunk)
                let value = min(1.0, Double(totalOut) / Double(max(1, bytes.count) * 4))
                progress(value, sink.entryCount, totalOut)
            }
            try inflater.decode()

            let memberEnd = pos + inflater.consumedBytes
            guard memberEnd + 8 <= bytes.count else {
                throw TarError.message("Оборванный gzip-член №\(memberCount + 1): нет трейлера CRC")
            }
            func trailerValid(_ trailer: Int) -> Bool {
                guard trailer + 8 <= bytes.count else { return false }
                return (memberCRC ^ 0xFFFF_FFFF) == Self.le32(bytes, trailer)
            }
            var nextOffset = memberEnd + 8
            if !trailerValid(memberEnd) {
                // consumedBytes мог ошибиться на несколько байт: ищем начало следующего
                // члена и пробуем трейлер прямо перед ним.
                var found: Int? = nil
                var scan = memberEnd + 1
                while scan + 2 < bytes.count && scan <= memberEnd + 65536 {
                    if bytes[scan] == 0x1F && bytes[scan + 1] == 0x8B && bytes[scan + 2] == 8 {
                        found = scan
                        break
                    }
                    scan += 1
                }
                if let found = found, trailerValid(found - 8) {
                    nextOffset = found
                } else {
                    throw TarError.message("Контрольная сумма архива не совпала (CRC32, член №\(memberCount + 1))")
                }
            }
            let expectedSize = Self.le32(bytes, nextOffset - 4)
            if expectedSize > 0 && memberOut != Int64(expectedSize) {
                throw TarError.message("Размер распакованного архива не совпал с ожидаемым (член №\(memberCount + 1))")
            }
            offset = nextOffset
            memberCount += 1
        }

        guard memberCount > 0 else {
            throw TarError.message("В gzip-архиве нет данных")
        }
        guard !sink.isMidEntry else {
            throw TarError.message("Архив оборвался на середине файла")
        }
        return ExtractionResult(entries: sink.entryCount, bytes: sink.extractedBytes)
    }

    private static func le32(_ bytes: [UInt8], _ offset: Int) -> UInt32 {
        guard offset >= 0 && offset + 4 <= bytes.count else { return 0 }
        return UInt32(bytes[offset])
            | UInt32(bytes[offset + 1]) << 8
            | UInt32(bytes[offset + 2]) << 16
            | UInt32(bytes[offset + 3]) << 24
    }

    private static func makeCRCTable() -> [UInt32] {
        var table = [UInt32](repeating: 0, count: 256)
        for i in 0..<256 {
            var crc = UInt32(i)
            for _ in 0..<8 {
                crc = (crc & 1) != 0 ? (0xEDB8_8320 ^ (crc >> 1)) : (crc >> 1)
            }
            table[i] = crc
        }
        return table
    }
}
