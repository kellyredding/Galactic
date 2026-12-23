import Foundation

/// A corpus as one contiguous block of bytes, which this owns and frees.
public final class FileCorpusImage: @unchecked Sendable {

    /// Sections start on a 16-byte boundary, enough for every element type here.
    static let sectionAlignment = 16

    /// Fixed-size prefix, before the first aligned section.
    struct Header {
        var entryCount: UInt32
        var restartCount: UInt32
        var maxEntryLength: UInt32
        var rootByteCount: UInt32
        var blobByteCount: UInt64
        var blobOffset: UInt64
        var restartsOffset: UInt64
        var bagsOffset: UInt64
        var modifiedOffset: UInt64
        var directoryBitsOffset: UInt64
        var rootOffset: UInt64
    }

    let base: UnsafeRawPointer
    private let memory: UnsafeMutableRawPointer

    private init(owning memory: UnsafeMutableRawPointer) {
        self.memory = memory
        base = UnsafeRawPointer(memory)
    }

    deinit { memory.deallocate() }

    var header: Header {
        base.loadUnaligned(fromByteOffset: 0, as: Header.self)
    }

    // MARK: - Building

    /// Assemble an image from the parts a writer produced.
    static func build(
        blob: [UInt8],
        restarts: [UInt32],
        bags: [UInt64],
        modifiedDays: [UInt16],
        directoryBits: [UInt64],
        maxEntryLength: Int,
        entryCount: Int,
        root: String
    ) -> FileCorpusImage {
        let rootBytes = Array(root.utf8)
        func align(_ value: Int) -> Int {
            let alignment = sectionAlignment
            return (value + alignment - 1) / alignment * alignment
        }

        var cursor = align(MemoryLayout<Header>.size)
        let blobOffset = cursor
        cursor = align(cursor + blob.count)
        let restartsOffset = cursor
        cursor = align(cursor + restarts.count * 4)
        let bagsOffset = cursor
        cursor = align(cursor + bags.count * 8)
        let modifiedOffset = cursor
        cursor = align(cursor + modifiedDays.count * 2)
        let directoryBitsOffset = cursor
        cursor = align(cursor + directoryBits.count * 8)
        let rootOffset = cursor
        cursor = align(cursor + rootBytes.count)
        let total = max(cursor, sectionAlignment)

        let memory = UnsafeMutableRawPointer.allocate(
            byteCount: total, alignment: sectionAlignment
        )
        memory.initializeMemory(as: UInt8.self, repeating: 0, count: total)

        var header = Header(
            entryCount: UInt32(entryCount),
            restartCount: UInt32(restarts.count),
            maxEntryLength: UInt32(maxEntryLength),
            rootByteCount: UInt32(rootBytes.count),
            blobByteCount: UInt64(blob.count),
            blobOffset: UInt64(blobOffset),
            restartsOffset: UInt64(restartsOffset),
            bagsOffset: UInt64(bagsOffset),
            modifiedOffset: UInt64(modifiedOffset),
            directoryBitsOffset: UInt64(directoryBitsOffset),
            rootOffset: UInt64(rootOffset)
        )
        Swift.withUnsafeBytes(of: &header) { bytes in
            memory.copyMemory(from: bytes.baseAddress!, byteCount: bytes.count)
        }
        blob.withUnsafeBytes {
            if $0.count > 0 {
                (memory + blobOffset).copyMemory(
                    from: $0.baseAddress!, byteCount: $0.count
                )
            }
        }
        restarts.withUnsafeBytes {
            if $0.count > 0 {
                (memory + restartsOffset).copyMemory(
                    from: $0.baseAddress!, byteCount: $0.count
                )
            }
        }
        bags.withUnsafeBytes {
            if $0.count > 0 {
                (memory + bagsOffset).copyMemory(
                    from: $0.baseAddress!, byteCount: $0.count
                )
            }
        }
        modifiedDays.withUnsafeBytes {
            if $0.count > 0 {
                (memory + modifiedOffset).copyMemory(
                    from: $0.baseAddress!, byteCount: $0.count
                )
            }
        }
        directoryBits.withUnsafeBytes {
            if $0.count > 0 {
                (memory + directoryBitsOffset).copyMemory(
                    from: $0.baseAddress!, byteCount: $0.count
                )
            }
        }
        rootBytes.withUnsafeBytes {
            if $0.count > 0 {
                (memory + rootOffset).copyMemory(
                    from: $0.baseAddress!, byteCount: $0.count
                )
            }
        }

        return FileCorpusImage(owning: memory)
    }
}
