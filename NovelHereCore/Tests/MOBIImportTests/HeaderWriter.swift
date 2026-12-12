import CoreGraphics
import Foundation
import ImageIO

/// Record 0 of a fixture: the PalmDOC header, a MOBI header of `mobiHeaderLength` bytes, the
/// EXTH records and the full name. Offsets in comments are from the start of the record.
struct HeaderWriter {
    var compression = 2
    var textLength = 0
    var textRecordCount = 0
    var encryption = 0
    var encoding = 65001
    var version = 6
    var fullName = "Test Book"
    var locale = 0x804
    var firstImage: Int?
    var huffRecord: Int?
    var huffRecordCount = 0
    var extraDataFlags = 0x3
    var ncxIndex: Int?
    var fdstRecord: Int?
    var fdstCount = 0
    var fragmentIndex: Int?
    var skeletonIndex: Int?
    var guideIndex: Int?
    var drmOffset: Int?
    var drmCount = 0
    var exth: [(type: Int, value: [UInt8])] = []
    var mobiHeaderLength = 264

    mutating func addEXTH(_ type: Int, _ string: String) {
        exth.append((type, Array(string.utf8)))
    }

    mutating func addEXTH(_ type: Int, integer: Int) {
        var bytes: [UInt8] = []
        bytes.appendUInt32(integer)
        exth.append((type, bytes))
    }

    func record() -> [UInt8] {
        var record: [UInt8] = []
        record.appendUInt16(compression)
        record.appendUInt16(0)
        record.appendUInt32(textLength)
        record.appendUInt16(textRecordCount)
        record.appendUInt16(4096)
        record.appendUInt16(encryption)
        record.appendUInt16(0)

        var mobi = [UInt8](repeating: 0, count: mobiHeaderLength)
        func set(_ offset: Int, _ value: Int) {
            guard offset - 16 + 4 <= mobi.count else { return }
            mobi.setUInt32(value, at: offset - 16)
        }
        let none = 0xFFFF_FFFF
        mobi[0..<4] = ArraySlice("MOBI".utf8)
        set(20, mobiHeaderLength)
        set(24, 2)
        set(28, encoding)
        set(32, 0x1234_5678)
        set(36, version)
        for offset in stride(from: 40, through: 76, by: 4) { set(offset, none) }
        set(80, firstImage ?? none)
        let exthBytes = exthRecord()
        let nameOffset = 16 + mobiHeaderLength + exthBytes.count
        set(84, nameOffset)
        set(88, fullName.utf8.count)
        set(92, locale)
        set(104, version)
        set(108, firstImage ?? none)
        set(112, huffRecord ?? 0)
        set(116, huffRecordCount)
        set(128, exth.isEmpty ? 0 : 0x50)
        set(164, none)
        set(168, drmOffset ?? none)
        set(172, drmCount)
        if version >= 8 {
            set(192, fdstRecord ?? none)
            set(196, fdstCount)
        } else {
            mobi.setUInt16(1, at: 192 - 16)
            mobi.setUInt16(max(textRecordCount, 1), at: 194 - 16)
            set(196, 1)
        }
        set(208, none)
        set(224, none)
        set(232, none)
        set(236, none)
        set(240, extraDataFlags)
        set(244, ncxIndex ?? none)
        set(248, fragmentIndex ?? none)
        set(252, skeletonIndex ?? none)
        set(256, none)
        set(260, guideIndex ?? none)
        set(264, none)
        set(272, none)
        record += mobi
        record += exthBytes
        record += Array(fullName.utf8)
        record += [0, 0]
        record.pad(to: 4)
        return record
    }

    private func exthRecord() -> [UInt8] {
        guard !exth.isEmpty else { return [] }
        var body: [UInt8] = []
        for (type, value) in exth {
            body.appendUInt32(type)
            body.appendUInt32(8 + value.count)
            body += value
        }
        var record: [UInt8] = Array("EXTH".utf8)
        record.appendUInt32(12 + body.count)
        record.appendUInt32(exth.count)
        record += body
        record.pad(to: 4)
        return record
    }
}

/// A template of HTML where `{{name}}` marks a place (and is removed) and `[[name]]` stands
/// for a number the fixture writes later in exactly ten characters (`filepos` digits, a
/// `kindle:pos` link's offset).
struct MarkedHTML {
    var bytes: [UInt8] = []
    /// Byte offset of each place.
    var places: [String: Int] = [:]
    /// Where each reference's ten characters start.
    var references: [(name: String, offset: Int)] = []

    /// - Parameter encode: how the text between the marks is written (UTF-8, or a legacy
    ///   encoding for those tests); places are measured on what it writes.
    init(_ template: String, encode: (String) -> [UInt8] = { Array($0.utf8) }) {
        var rest = Substring(template)
        while true {
            let place = rest.range(of: "{{")
            let reference = rest.range(of: "[[")
            guard let start = [place, reference].compactMap({ $0 }).min(by: { $0.lowerBound < $1.lowerBound }) else { break }
            let isPlace = start == place
            bytes += encode(String(rest[..<start.lowerBound]))
            guard let close = rest[start.upperBound...].range(of: isPlace ? "}}" : "]]") else { break }
            let name = String(rest[start.upperBound..<close.lowerBound])
            if isPlace {
                places[name] = bytes.count
            } else {
                references.append((name, bytes.count))
                bytes += Array("0000000000".utf8)
            }
            rest = rest[close.upperBound...]
        }
        bytes += encode(String(rest))
    }

    /// Writes each reference as `value(name)`, which must be ten characters.
    mutating func fill(_ value: (String) -> String) {
        for reference in references {
            let text = Array(value(reference.name).utf8)
            precondition(text.count == 10, "a reference is ten characters")
            bytes.replaceSubrange(reference.offset..<(reference.offset + 10), with: text)
        }
    }
}

/// Small images the system can decode, made with ImageIO (no image of any book).
enum FixtureImages {
    static func png(width: Int = 4, height: Int = 6, gray: UInt8 = 0x80) -> [UInt8] {
        imageData(type: "public.png", width: width, height: height, gray: gray)
    }

    static func jpeg(width: Int = 8, height: Int = 12) -> [UInt8] {
        imageData(type: "public.jpeg", width: width, height: height, gray: 0x40)
    }

    /// Empty only if ImageIO cannot write the type, which a test then notices.
    private static func imageData(type: String, width: Int, height: Int, gray: UInt8) -> [UInt8] {
        let pixels = [UInt8](repeating: gray, count: width * height)
        let data = NSMutableData()
        guard let provider = CGDataProvider(data: Data(pixels) as CFData),
              let image = CGImage(
                  width: width, height: height, bitsPerComponent: 8, bitsPerPixel: 8, bytesPerRow: width,
                  space: CGColorSpaceCreateDeviceGray(), bitmapInfo: CGBitmapInfo(rawValue: 0), provider: provider,
                  decode: nil, shouldInterpolate: false, intent: .defaultIntent),
              let destination = CGImageDestinationCreateWithData(data as CFMutableData, type as CFString, 1, nil)
        else { return [] }
        CGImageDestinationAddImage(destination, image, nil)
        CGImageDestinationFinalize(destination)
        return [UInt8](data as Data)
    }
}
