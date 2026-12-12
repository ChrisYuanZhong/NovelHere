import CoreModel
import Foundation

/// The book's body text: the size, color and weight most of its characters have. Formatting
/// runs mark only what differs from it (decision 70), and headings are told by being
/// markedly larger.
struct BodyProfile: Sendable, Equatable {
    /// Points; 0 when no character has a known size.
    var size: Double
    /// nil when unknown or a gray (grays are drawn in the theme's text color anyway).
    var color: ReaderColor?
    /// Most of the body is set bold (or italic): then bold (italic) marks nothing.
    var isBold: Bool
    var isItalic: Bool

    init(size: Double, color: ReaderColor? = nil, isBold: Bool = false, isItalic: Bool = false) {
        self.size = size
        self.color = color
        self.isBold = isBold
        self.isItalic = isItalic
    }

    /// Sizes are compared to the half point.
    static func sizeKey(_ size: Double) -> Double { (size * 2).rounded() / 2 }

    init(pages: [PDFPageText]) {
        var sizes: [Double: Int] = [:]
        for page in pages {
            for line in page.lines {
                for span in line.spans { sizes[Self.sizeKey(span.style.size), default: 0] += span.range.count }
            }
        }
        let size = sizes.max { $0.value != $1.value ? $0.value < $1.value : $0.key > $1.key }?.key ?? 0
        var colors: [ReaderColor: Int] = [:]
        var total = 0
        var bold = 0
        var italic = 0
        for page in pages {
            for line in page.lines {
                for span in line.spans where Self.sizeKey(span.style.size) == size {
                    let count = span.range.count
                    total += count
                    if span.style.isBold { bold += count }
                    if span.style.isItalic { italic += count }
                    if let color = span.style.color { colors[Self.quantized(color), default: 0] += count }
                }
            }
        }
        let color = colors.max { $0.value != $1.value ? $0.value < $1.value : $0.key.luminance > $1.key.luminance }?.key
        self.init(
            size: size, color: color.flatMap { Self.isChromatic($0) ? $0 : nil },
            isBold: total > 0 && bold * 2 > total, isItalic: total > 0 && italic * 2 > total)
    }

    /// To 8 bits a channel, so near-identical colors count together.
    static func quantized(_ color: ReaderColor) -> ReaderColor {
        func channel(_ value: Double) -> Double { (value * 255).rounded() / 255 }
        return ReaderColor(red: channel(color.red), green: channel(color.green), blue: channel(color.blue))
    }

    /// Not black, white or a gray: those are drawn in the theme's text color, so a run for
    /// them would change nothing.
    static func isChromatic(_ color: ReaderColor) -> Bool {
        let channels = [color.red, color.green, color.blue]
        return (channels.max() ?? 0) - (channels.min() ?? 0) > 0.08
    }

    /// The color a formatting run should keep for text in `color`, or nil when it is the
    /// body's color or a gray.
    func distinctColor(_ color: ReaderColor?) -> ReaderColor? {
        guard let color, Self.isChromatic(color) else { return nil }
        if let body = self.color,
           abs(body.red - color.red) <= 0.04, abs(body.green - color.green) <= 0.04, abs(body.blue - color.blue) <= 0.04 {
            return nil
        }
        return Self.quantized(color)
    }
}

/// Where a page's text sits: its columns' left and right edges, and how far apart its lines
/// usually are. The reflow rules measure indents, short lines and gaps against these.
struct PageLayout: Sendable, Equatable {
    struct Column: Sendable, Equatable {
        var left: Double
        var right: Double
        var width: Double { max(right - left, 1) }
    }

    /// Left to right; one for a single-column page.
    var columns: [Column]
    /// Space between the boxes of two consecutive lines of body text.
    var lineGap: Double
    /// Distance between the lower edges of two consecutive lines of body text.
    var pitch: Double

    /// The column a line belongs to: the last one it starts in, give or take an indent.
    func column(of box: PDFBox, em: Double) -> Column {
        guard columns.count > 1 else { return columns.first ?? Column(left: box.minX, right: box.maxX) }
        let slack = max(em, 4)
        return columns.last { box.minX >= $0.left - slack } ?? columns[0]
    }

    /// What a page's own lines say; nil fields are taken from the book (`BookLayout`).
    struct Measured: Sendable, Equatable {
        var columns: [Column]?
        var lineGap: Double?
        var pitch: Double?
    }

    /// Lines within this share of the body size count as body text when edges are measured.
    static let bodySizeTolerance = 0.15

    static func measure(_ lines: [PDFTextLine], pageWidth: Double, bodySize: Double) -> Measured {
        let body = lines.filter { line in
            bodySize <= 0 || line.size <= 0 || abs(line.size - bodySize) <= bodySize * bodySizeTolerance
        }
        guard !body.isEmpty else { return Measured() }
        let em = bodySize > 0 ? bodySize : (body.map(\.box.height).median ?? 10)
        let starts = clusters(body.map(\.box.minX), tolerance: max(1.5, em * 0.15))

        var columns: [Column]?
        // Columns: several groups of lines that start well apart, each ending before the next starts.
        let strong = starts.filter { $0.count >= max(3, body.count / 5) }
        if strong.count >= 2, pageWidth > 0 {
            var groups: [[PDFTextLine]] = []
            var lefts: [Double] = []
            for (index, cluster) in strong.enumerated() {
                let next = index + 1 < strong.count ? strong[index + 1].value : .infinity
                let members = body.filter { $0.box.minX >= cluster.value - em && $0.box.minX < next - em }
                groups.append(members)
                lefts.append(cluster.value)
            }
            let separated = zip(lefts, lefts.dropFirst()).allSatisfy { $1 - $0 >= pageWidth * 0.25 }
            let disjoint = groups.indices.dropLast().allSatisfy { index in
                let ends = groups[index].map(\.box.maxX).sorted()
                // Nearly all lines of a column end before the next column starts.
                let inside = ends.filter { $0 < lefts[index + 1] - 1 }.count
                return !ends.isEmpty && Double(inside) >= Double(ends.count) * 0.9
            }
            if separated && disjoint && strong.count <= 4 {
                columns = zip(lefts, groups).map { left, members in
                    Column(left: left, right: percentile(members.map(\.box.maxX), 0.85) ?? left)
                }
            }
        }
        if columns == nil {
            // The text's left edge: the leftmost start shared by enough lines (paragraph
            // indents start further right; a hanging quote mark alone further left).
            let shared = starts.filter { $0.count >= max(2, body.count / 10) }
            if body.count >= 4, let left = shared.map(\.value).min(), let right = percentile(body.map(\.box.maxX), 0.85) {
                columns = [Column(left: left, right: max(right, left + 1))]
            }
        }

        var pitches: [Double] = []
        var gaps: [Double] = []
        for (previous, next) in zip(body, body.dropFirst()) {
            let height = max(previous.box.height, 1)
            guard abs(previous.box.height - next.box.height) <= height * 0.2, next.box.maxY <= previous.box.minY + height * 0.5
            else { continue }
            let pitch = previous.box.minY - next.box.minY
            guard pitch > 0, pitch < height * 3 else { continue }
            pitches.append(pitch)
            gaps.append(previous.box.minY - next.box.maxY)
        }
        return Measured(
            columns: columns, lineGap: gaps.count >= 3 ? gaps.median : nil, pitch: pitches.count >= 3 ? pitches.median : nil)
    }

    /// Values sorted and grouped where neighbors are within `tolerance`: each group's
    /// smallest value and size.
    static func clusters(_ values: [Double], tolerance: Double) -> [(value: Double, count: Int)] {
        var result: [(value: Double, count: Int)] = []
        var last = -Double.infinity
        for value in values.sorted() {
            if value - last <= tolerance, !result.isEmpty {
                result[result.count - 1].count += 1
            } else {
                result.append((value, 1))
            }
            last = value
        }
        return result
    }

    static func percentile(_ values: [Double], _ share: Double) -> Double? {
        guard !values.isEmpty else { return nil }
        let sorted = values.sorted()
        let index = min(sorted.count - 1, max(0, Int((Double(sorted.count - 1) * share).rounded())))
        return sorted[index]
    }
}

/// The book's usual layout, for pages whose own lines are too few to say (a chapter's last
/// page, a page with a short poem): column edges by page parity (books mirror their
/// margins), the line gap and pitch over all pages.
struct BookLayout: Sendable, Equatable {
    var even: PageLayout.Column?
    var odd: PageLayout.Column?
    var lineGap: Double?
    var pitch: Double?

    /// Pages with this many lines of body text speak for the book's margins.
    static let fullPageLines = 8

    init(measured: [PageLayout.Measured], lineCounts: [Int]) {
        var lefts: [[Double]] = [[], []]
        var rights: [[Double]] = [[], []]
        var gaps: [Double] = []
        var pitches: [Double] = []
        for (index, page) in measured.enumerated() {
            if let columns = page.columns, columns.count == 1, index < lineCounts.count,
               lineCounts[index] >= Self.fullPageLines {
                lefts[index % 2].append(columns[0].left)
                rights[index % 2].append(columns[0].right)
            }
            if let gap = page.lineGap { gaps.append(gap) }
            if let pitch = page.pitch { pitches.append(pitch) }
        }
        func column(_ parity: Int) -> PageLayout.Column? {
            guard let left = lefts[parity].median, let right = rights[parity].median else { return nil }
            return PageLayout.Column(left: left, right: max(right, left + 1))
        }
        even = column(0)
        odd = column(1)
        lineGap = gaps.median
        pitch = pitches.median
    }

    /// A page's layout: its own measures where it has them, the book's otherwise, and its
    /// own extremes as the last resort.
    func layout(for page: PDFPageText, measured: PageLayout.Measured, bodySize: Double) -> PageLayout {
        let parity = page.index % 2 == 0 ? even : odd
        let fallbackColumn = parity ?? (page.index % 2 == 0 ? odd : even)
        var columns = measured.columns ?? fallbackColumn.map { [$0] } ?? []
        if columns.isEmpty {
            let left = page.lines.map(\.box.minX).min() ?? 0
            let right = page.lines.map(\.box.maxX).max() ?? page.width
            columns = [PageLayout.Column(left: left, right: max(right, left + 1))]
        }
        let em = bodySize > 0 ? bodySize : 10
        let pitch = measured.pitch ?? self.pitch ?? em * 1.2
        let lineGap = measured.lineGap ?? self.lineGap ?? max(0, pitch - em)
        return PageLayout(columns: columns, lineGap: lineGap, pitch: pitch)
    }
}

extension Array where Element == Double {
    var median: Double? {
        guard !isEmpty else { return nil }
        let sorted = self.sorted()
        return sorted.count % 2 == 1 ? sorted[sorted.count / 2] : (sorted[sorted.count / 2 - 1] + sorted[sorted.count / 2]) / 2
    }
}
