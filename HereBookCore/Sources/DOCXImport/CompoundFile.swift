import Foundation

/// Just enough of the OLE compound file format ([MS-CFB], public) to tell why a Word file
/// that is no ZIP cannot be read: an old binary `.doc`, or a password-protected (encrypted)
/// Office Open XML package, which Office stores as a compound file holding an
/// "EncryptedPackage" stream ([MS-OFFCRYPTO] 2.3.4.4).
///
/// Only the directory is looked at, following its sector chain through the FAT, with every
/// read bounds-checked and the chain's length capped: the bytes are the file's to choose.
enum CompoundFile {
    static let signature: [UInt8] = [0xD0, 0xCF, 0x11, 0xE0, 0xA1, 0xB1, 0x1A, 0xE1]
    /// Directory sectors read at most (an encrypted package needs one or two).
    static let maxDirectorySectors = 256
    /// DIFAT sectors followed at most to find a FAT sector.
    static let maxDIFATSectors = 64

    static func isCompoundFile(head: Data) -> Bool {
        head.starts(with: signature)
    }

    /// Whether the compound file's directory names an "EncryptedPackage" stream. False for
    /// anything unreadable.
    static func holdsEncryptedPackage(_ url: URL) -> Bool {
        guard let handle = try? FileHandle(forReadingFrom: url) else { return false }
        defer { try? handle.close() }
        guard let size = try? handle.seekToEnd(), size >= 512 else { return false }
        let reader = SectorReader(handle: handle, fileSize: size)
        return reader.directoryNames(limit: maxDirectorySectors).contains("EncryptedPackage")
    }

    private static let endOfChain: UInt32 = 0xFFFF_FFFE
    private static let maxRegularSector: UInt32 = 0xFFFF_FFFA

    private struct SectorReader {
        let handle: FileHandle
        let fileSize: UInt64

        func read(at offset: UInt64, count: Int) -> Data? {
            guard count > 0, offset <= fileSize, UInt64(count) <= fileSize - offset else { return nil }
            do {
                try handle.seek(toOffset: offset)
                let data = try handle.read(upToCount: count) ?? Data()
                return data.count == count ? data : nil
            } catch {
                return nil
            }
        }

        func directoryNames(limit: Int) -> [String] {
            guard let header = read(at: 0, count: 512), header.starts(with: CompoundFile.signature) else { return [] }
            let shift = Int(header.littleEndianUInt16(at: 30))
            guard shift == 9 || shift == 12 else { return [] }
            let sectorSize = 1 << shift
            let firstDirectorySector = header.littleEndianUInt32(at: 48)
            let firstDIFATSector = header.littleEndianUInt32(at: 68)
            let headerDIFAT = (0..<109).map { header.littleEndianUInt32(at: 76 + 4 * $0) }
            let entriesPerSector = sectorSize / 4

            func sector(_ index: UInt32) -> Data? {
                guard index < CompoundFile.maxRegularSector else { return nil }
                return read(at: (UInt64(index) + 1) * UInt64(sectorSize), count: sectorSize)
            }
            /// The FAT sector holding the entries from `fatIndex * entriesPerSector` on.
            func fatSector(_ fatIndex: Int) -> UInt32? {
                if fatIndex < headerDIFAT.count { return headerDIFAT[fatIndex] }
                var remaining = fatIndex - headerDIFAT.count
                var difat = firstDIFATSector
                for _ in 0..<CompoundFile.maxDIFATSectors {
                    guard let data = sector(difat) else { return nil }
                    let perSector = entriesPerSector - 1
                    if remaining < perSector { return data.littleEndianUInt32(at: 4 * remaining) }
                    remaining -= perSector
                    difat = data.littleEndianUInt32(at: 4 * perSector)
                }
                return nil
            }
            func next(after index: UInt32) -> UInt32? {
                guard let fat = fatSector(Int(index) / entriesPerSector), let data = sector(fat) else { return nil }
                return data.littleEndianUInt32(at: 4 * (Int(index) % entriesPerSector))
            }

            var names: [String] = []
            var current = firstDirectorySector
            var visited: Set<UInt32> = []
            while current != CompoundFile.endOfChain, visited.count < limit, visited.insert(current).inserted,
                  let data = sector(current) {
                for entry in stride(from: 0, to: sectorSize, by: 128) {
                    let length = Int(data.littleEndianUInt16(at: entry + 64))
                    guard length >= 2, length <= 64, length % 2 == 0 else { continue }
                    let units = (0..<(length / 2 - 1)).map { data.littleEndianUInt16(at: entry + 2 * $0) }
                    names.append(String(decoding: units, as: UTF16.self))
                }
                guard let following = next(after: current) else { break }
                current = following
            }
            return names
        }
    }
}

private extension Data {
    /// Little-endian integers at an offset from the start; 0 past the end.
    func littleEndianUInt16(at offset: Int) -> UInt16 {
        guard offset >= 0, offset + 2 <= count else { return 0 }
        return UInt16(self[startIndex + offset]) | UInt16(self[startIndex + offset + 1]) << 8
    }

    func littleEndianUInt32(at offset: Int) -> UInt32 {
        guard offset >= 0, offset + 4 <= count else { return 0 }
        return (0..<4).reduce(UInt32(0)) { $0 | UInt32(self[startIndex + offset + $1]) << (8 * UInt32($1)) }
    }
}
