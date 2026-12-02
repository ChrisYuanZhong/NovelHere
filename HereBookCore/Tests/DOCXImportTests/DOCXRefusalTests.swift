import CoreModel
import Foundation
import Testing
@testable import DOCXImport

/// Old binary Word files and password-protected documents are OLE compound files.
@Suite struct DOCXRefusalTests {
    static let freeSector: UInt32 = 0xFFFF_FFFF
    static let endOfChain: UInt32 = 0xFFFF_FFFE
    static let fatSector: UInt32 = 0xFFFF_FFFD

    /// A version 3 compound file (512-byte sectors): the header, one FAT sector (sector 0),
    /// then the directory in `directory` sectors chained through the FAT in order. `names`
    /// are the directory entries' names, four to a sector.
    static func compoundFile(names: [String], fat: [UInt32]? = nil, firstDirectorySector: UInt32 = 1) -> Data {
        let sectorCount = max(1, (names.count + 3) / 4)
        var header = Data(CompoundFile.signature)
        header += Data(count: 16)                                  // CLSID
        header += le16(0x3E) + le16(3) + le16(0xFFFE) + le16(9) + le16(6)
        header += Data(count: 6)
        header += le32(0) + le32(1) + le32(firstDirectorySector)   // directory sectors, FAT sectors, first directory sector
        header += le32(0) + le32(4096) + le32(endOfChain) + le32(0) + le32(endOfChain) + le32(0)
        header += le32(0)                                          // DIFAT[0]: the FAT is sector 0
        for _ in 1..<109 { header += le32(freeSector) }

        let chain = (0..<sectorCount).map { index in index + 1 < sectorCount ? UInt32(index + 2) : endOfChain }
        var fatEntries = fat ?? [fatSector] + chain
        while fatEntries.count < 128 { fatEntries.append(freeSector) }
        var data = header
        for entry in fatEntries.prefix(128) { data += le32(entry) }

        for index in 0..<(sectorCount * 4) {
            var entry = Data(count: 128)
            if index < names.count {
                let units = Array(names[index].utf16.prefix(31))
                for (position, unit) in units.enumerated() {
                    entry[2 * position] = UInt8(unit & 0xFF)
                    entry[2 * position + 1] = UInt8(unit >> 8)
                }
                let length = UInt16((units.count + 1) * 2)
                entry[64] = UInt8(length & 0xFF)
                entry[65] = UInt8(length >> 8)
                entry[66] = index == 0 ? 5 : 2
            }
            data += entry
        }
        return data
    }

    static func le16(_ value: UInt16) -> Data {
        Data([UInt8(value & 0xFF), UInt8(value >> 8)])
    }

    static func le32(_ value: UInt32) -> Data {
        Data((0..<4).map { UInt8((value >> (8 * UInt32($0))) & 0xFF) })
    }

    @Test func oldBinaryDocIsUnsupported() {
        let doc = Self.compoundFile(names: ["Root Entry", "WordDocument", "1Table", "\u{05}SummaryInformation"])
        #expect(DOCXBook.isCompoundFile(head: doc.prefix(8)))
        #expect(throws: BookImportError.unsupportedFormat) { try DOCXFixture.open(doc, fileName: "old.doc") }
    }

    /// Office encrypts a document with a password: locked, not DRM (PLAN 4.9).
    @Test func encryptedPackageNeedsAPassword() {
        let encrypted = Self.compoundFile(names: [
            "Root Entry", "\u{06}DataSpaces", "Version", "DataSpaceMap", "DataSpaceInfo", "TransformInfo",
            "EncryptionInfo", "EncryptedPackage",
        ])
        #expect(throws: BookImportError.passwordProtected) { try DOCXFixture.open(encrypted, fileName: "locked.docx") }
    }

    @Test func brokenCompoundFilesAreUnsupported() {
        let names = ["Root Entry", "EncryptionInfo", "Other", "Another", "Fifth", "EncryptedPackage"]
        let cases = [
            // The directory chain loops on itself before reaching the sector that names the package.
            Self.compoundFile(names: names, fat: [Self.fatSector, 1, Self.endOfChain]),
            // The directory starts past the end of the file.
            Self.compoundFile(names: names, firstDirectorySector: 4000),
            // Cut short inside the directory.
            Self.compoundFile(names: names).prefix(1100),
            // Only the signature.
            Data(CompoundFile.signature),
        ]
        for data in cases {
            #expect(throws: BookImportError.unsupportedFormat) { try DOCXFixture.open(data) }
        }
        // Followed correctly, the same chain does reach it.
        #expect(throws: BookImportError.passwordProtected) { try DOCXFixture.open(Self.compoundFile(names: names)) }
    }

    @Test func mutatedCompoundFilesNeverCrash() {
        let original = Self.compoundFile(names: ["Root Entry", "EncryptionInfo", "Other", "Another", "Fifth", "EncryptedPackage"])
        var generator = SeededGenerator(seed: 0xD0CF)
        for _ in 0..<200 {
            var data = original
            for _ in 0..<Int.random(in: 1...8, using: &generator) {
                // Header fields and FAT entries are where a reader goes wrong.
                let index = Int.random(in: 8..<min(data.count, 1100), using: &generator)
                data[index] = UInt8.random(in: 0...255, using: &generator)
            }
            #expect(throws: BookImportError.self) { try DOCXFixture.open(data) }
        }
    }
}
