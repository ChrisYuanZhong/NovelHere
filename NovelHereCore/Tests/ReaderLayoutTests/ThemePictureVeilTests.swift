import CoreGraphics
import CoreModel
import Testing
@testable import ReaderLayout

/// A picture theme's text stays readable (WCAG AA) over the whole picture: the veil of the
/// theme's color is as light as that allows, and absent on an even picture.
@Suite struct ThemePictureVeilTests {
    /// Every pixel of `image`, as sRGB colors.
    static func colors(of image: CGImage) -> [ReaderColor] {
        let context = Fixture.bitmap(width: image.width, height: image.height)
        context.draw(image, in: CGRect(x: 0, y: 0, width: image.width, height: image.height))
        let bytes = context.data!.assumingMemoryBound(to: UInt8.self)
        return (0..<(image.width * image.height)).map { index in
            ReaderColor(
                red: Double(bytes[index * 4]) / 255, green: Double(bytes[index * 4 + 1]) / 255,
                blue: Double(bytes[index * 4 + 2]) / 255)
        }
    }

    @Test func aPictureOfBrightAndDarkHalvesIsVeiledUntilTheTextReadsEverywhere() throws {
        let picture = Fixture.image(width: 20, height: 20, top: (1, 1, 1), bottom: (0.05, 0.05, 0.05))
        let average = ReaderColor(red: 0.52, green: 0.52, blue: 0.52)
        let palette = UserTheme(name: nil, page: .image(ThemeImage(fileName: "p.jpg", averageColor: average))).palette
        let before = Self.colors(of: picture)
        #expect(before.contains { ReaderPalette.contrast(palette.text, $0) < 4.5 })

        let veiled = ThemePictureVeil.veiled(picture, palette: palette)
        #expect(veiled.width == 20 && veiled.height == 20)
        let after = Self.colors(of: veiled)
        // 8-bit rounding of the drawn veil costs a little contrast.
        #expect(after.allSatisfy { ReaderPalette.contrast(palette.text, $0) >= 4.4 })
        #expect(after != before)

        // The veil is the least that does it: one step lighter leaves too much unreadable.
        let samples = try #require(ThemePictureVeil.samples(of: picture, on: palette.background))
        let opacity = ThemePictureVeil.opacity(over: samples, palette: palette)
        #expect(opacity > 0 && opacity < 1)
        let lighter = samples.filter {
            let blended = ThemePictureVeil.blend(palette.background, over: $0, opacity: opacity - ThemePictureVeil.opacityStep)
            return ReaderPalette.contrast(palette.text, blended) < 4.5
        }
        #expect(lighter.count > Int(Double(samples.count) * ThemePictureVeil.exemptShare))
    }

    @Test func anEvenPictureIsLeftAsItIs() {
        let picture = Fixture.image(width: 12, height: 12, top: (0.2, 0.3, 0.6), bottom: (0.2, 0.3, 0.6))
        let palette = UserTheme(
            name: nil, page: .image(ThemeImage(fileName: "e.jpg", averageColor: ReaderColor(red: 0.2, green: 0.3, blue: 0.6))))
            .palette
        #expect(ThemePictureVeil.veiled(picture, palette: palette) === picture)
    }

    /// A small bright spot (under 2% of the picture) does not veil the whole picture.
    @Test func aSmallHighlightIsExempt() {
        let context = Fixture.bitmap(width: 100, height: 100)
        context.setFillColor(CGColor(srgbRed: 0.1, green: 0.1, blue: 0.12, alpha: 1))
        context.fill(CGRect(x: 0, y: 0, width: 100, height: 100))
        context.setFillColor(CGColor(srgbRed: 1, green: 1, blue: 1, alpha: 1))
        context.fill(CGRect(x: 0, y: 0, width: 10, height: 10))  // 1% of the picture
        let picture = context.makeImage()!
        let palette = UserTheme(
            name: nil, page: .image(ThemeImage(fileName: "s.jpg", averageColor: ReaderColor(red: 0.11, green: 0.11, blue: 0.13))))
            .palette
        #expect(ThemePictureVeil.veiled(picture, palette: palette) === picture)
    }
}
