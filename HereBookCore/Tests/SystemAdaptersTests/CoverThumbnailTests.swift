import CoreGraphics
import Foundation
import ImageIO
import Testing
@testable import SystemAdapters

/// Now Playing's cover is decoded small (`CoverThumbnail`), not at the size the book has it.
struct CoverThumbnailTests {
    static func png(width: Int, height: Int) throws -> Data {
        let context = try #require(
            CGContext(
                data: nil, width: width, height: height, bitsPerComponent: 8, bytesPerRow: width * 4,
                space: CGColorSpace(name: CGColorSpace.sRGB)!, bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue))
        context.setFillColor(CGColor(srgbRed: 0.2, green: 0.4, blue: 0.6, alpha: 1))
        context.fill(CGRect(x: 0, y: 0, width: width, height: height))
        let image = try #require(context.makeImage())
        let data = NSMutableData()
        let destination = try #require(CGImageDestinationCreateWithData(data, "public.png" as CFString, 1, nil))
        CGImageDestinationAddImage(destination, image, nil)
        #expect(CGImageDestinationFinalize(destination))
        return data as Data
    }

    @Test func aLargeCoverIsKeptAtTheLockScreensSize() throws {
        let image = try #require(CoverThumbnail.image(from: try Self.png(width: 3000, height: 4500)))
        #expect(image.height == Int(CoverThumbnail.maximumPixelSize))
        #expect(image.width == 600)
        // 54 MB decoded at full size; this is about 2 MB.
        #expect(image.bytesPerRow * image.height < 3_000_000)
    }

    @Test func aSmallCoverKeepsItsSize() throws {
        let image = try #require(CoverThumbnail.image(from: try Self.png(width: 300, height: 450)))
        #expect(image.width == 300 && image.height == 450)
        #expect(CoverThumbnail.image(from: Data("not an image".utf8)) == nil)
    }
}
