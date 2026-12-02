import Foundation
@testable import DOCXImport

/// A document with every feature the importer reads: a title page, two chapters under
/// Heading 1, lower headings, formatting, quotes and boxes, a table, pictures, a text box,
/// lists, fields, tracked changes, hidden text, a footnote and an endnote.
enum SampleDocument {
    static let styles = """
        <w:docDefaults><w:rPrDefault><w:rPr><w:sz w:val="22"/></w:rPr></w:rPrDefault><w:pPrDefault><w:pPr/></w:pPrDefault></w:docDefaults>
        <w:style w:type="paragraph" w:default="1" w:styleId="Normal"><w:name w:val="Normal"/>
          <w:pPr><w:ind w:firstLine="420"/></w:pPr><w:rPr><w:color w:val="333333"/></w:rPr></w:style>
        <w:style w:type="paragraph" w:styleId="Heading1"><w:name w:val="heading 1"/><w:basedOn w:val="Normal"/>
          <w:pPr><w:outlineLvl w:val="0"/><w:ind w:firstLine="0"/></w:pPr><w:rPr><w:b/><w:sz w:val="32"/><w:color w:val="2F5496"/></w:rPr></w:style>
        <w:style w:type="paragraph" w:styleId="Heading2"><w:name w:val="heading 2"/><w:basedOn w:val="Heading1"/>
          <w:pPr><w:outlineLvl w:val="1"/></w:pPr><w:rPr><w:sz w:val="26"/></w:rPr></w:style>
        <w:style w:type="paragraph" w:styleId="berschrift3"><w:name w:val="heading 3"/><w:basedOn w:val="Normal"/></w:style>
        <w:style w:type="paragraph" w:styleId="Title"><w:name w:val="Title"/><w:basedOn w:val="Normal"/><w:rPr><w:sz w:val="56"/></w:rPr></w:style>
        <w:style w:type="paragraph" w:styleId="Quote"><w:name w:val="Quote"/><w:basedOn w:val="Normal"/>
          <w:pPr><w:jc w:val="center"/></w:pPr><w:rPr><w:i/></w:rPr></w:style>
        <w:style w:type="character" w:default="1" w:styleId="DefaultParagraphFont"><w:name w:val="Default Paragraph Font"/></w:style>
        <w:style w:type="character" w:styleId="Emphasis"><w:name w:val="Emphasis"/><w:rPr><w:i/></w:rPr></w:style>
        <w:style w:type="character" w:styleId="StrongRed"><w:name w:val="Strong Red"/><w:basedOn w:val="Emphasis"/>
          <w:rPr><w:b/><w:color w:val="C00000"/></w:rPr></w:style>
        """

    static let numbering = """
        <w:abstractNum w:abstractNumId="0"><w:lvl w:ilvl="0"><w:numFmt w:val="bullet"/><w:lvlText w:val="\u{F0B7}"/></w:lvl></w:abstractNum>
        <w:abstractNum w:abstractNumId="1">
          <w:lvl w:ilvl="0"><w:start w:val="1"/><w:numFmt w:val="decimal"/><w:lvlText w:val="%1."/></w:lvl>
          <w:lvl w:ilvl="1"><w:start w:val="1"/><w:numFmt w:val="lowerLetter"/><w:lvlText w:val="%2)"/></w:lvl>
        </w:abstractNum>
        <w:num w:numId="1"><w:abstractNumId w:val="0"/></w:num>
        <w:num w:numId="2"><w:abstractNumId w:val="1"/></w:num>
        """

    static let footnotes = """
        <w:footnote w:type="separator" w:id="-1"><w:p><w:r><w:separator/></w:r></w:p></w:footnote>
        <w:footnote w:type="continuationSeparator" w:id="0"><w:p><w:r><w:continuationSeparator/></w:r></w:p></w:footnote>
        <w:footnote w:id="1"><w:p><w:pPr><w:pStyle w:val="FootnoteText"/></w:pPr>
          <w:r><w:rPr><w:rStyle w:val="FootnoteReference"/></w:rPr><w:footnoteRef/></w:r>
          <w:r><w:t xml:space="preserve"> A note about the </w:t></w:r><w:r><w:rPr><w:i/></w:rPr><w:t>steps</w:t></w:r><w:r><w:t>.</w:t></w:r></w:p></w:footnote>
        """

    static let endnotes = """
        <w:endnote w:id="1"><w:p><w:r><w:t>An endnote.</w:t></w:r></w:p></w:endnote>
        """

    static func run(_ text: String, style: String) -> String {
        "<w:r><w:rPr><w:rStyle w:val=\"\(style)\"/></w:rPr><w:t xml:space=\"preserve\">\(text)</w:t></w:r>"
    }

    static let drawing = """
        <w:r><w:drawing><wp:inline><wp:extent cx="1" cy="1"/><wp:docPr id="1" name="Picture 1" descr="The harbor"/>
        <a:graphic><a:graphicData><pic:pic><pic:blipFill><a:blip r:embed="rIdPicture"/></pic:blipFill></pic:pic></a:graphicData></a:graphic>
        </wp:inline></w:drawing></w:r>
        """

    static let textBox = """
        <w:r><mc:AlternateContent>
          <mc:Choice Requires="wps"><w:drawing><wp:anchor><wp:docPr id="2" name="Text Box 2"/><a:graphic><a:graphicData>
            <wps:wsp><wps:txbx><w:txbxContent><w:p><w:r><w:t>Boxed text.</w:t></w:r></w:p></w:txbxContent></wps:txbx></wps:wsp>
          </a:graphicData></a:graphic></wp:anchor></w:drawing></mc:Choice>
          <mc:Fallback><w:pict><v:shape><v:textbox><w:txbxContent><w:p><w:r><w:t>Boxed text.</w:t></w:r></w:p></w:txbxContent></v:textbox></v:shape></w:pict></mc:Fallback>
        </mc:AlternateContent></w:r>
        """

    static let body = [
        para("The Harbor Road", style: "Title"),
        para("A novel.", properties: "<w:jc w:val=\"center\"/>"),
        para("Chapter One", style: "Heading1"),
        para("The boat came in at dawn."),
        p(r("She carried a ") + r("heavy", "<w:b/>") + r(" case, ") + run("slowly", style: "Emphasis") + r(", ")
            + run("carefully", style: "StrongRed") + r(" up the ") + r("old", "<w:strike/>") + r(" steps")
            + "<w:r><w:rPr><w:vertAlign w:val=\"superscript\"/></w:rPr><w:footnoteReference w:id=\"1\"/></w:r>" + r(".")),
        p(r("Big ") + r("words", "<w:sz w:val=\"33\"/>") + r(" and small ") + r("print", "<w:sz w:val=\"16\"/>")
            + r(" and ") + r("same", "<w:sz w:val=\"23\"/>") + r(" H") + r("2", "<w:vertAlign w:val=\"subscript\"/>")
            + r("O, 1") + r("st", "<w:vertAlign w:val=\"superscript\"/>") + r(" ") + r("line", "<w:u w:val=\"single\"/>")
            + r(" ") + r("plain", "<w:u w:val=\"none\"/>") + r(" ") + r("red", "<w:color w:val=\"FF0000\"/>")
            + r(" ") + r("black", "<w:color w:val=\"000000\"/>") + r(" ") + r("auto", "<w:color w:val=\"auto\"/>")),
        para("Flush paragraph.", properties: "<w:ind w:firstLine=\"0\"/>"),
        p(r("Visible ") + r("secret ", "<w:vanish/>") + r("text.")),
        p(r("Kept ") + "<w:del><w:r><w:delText>gone </w:delText></w:r></w:del>" + "<w:ins><w:r><w:t>added</w:t></w:r></w:ins>"
            + "<w:moveFrom><w:r><w:t>moved away</w:t></w:r></w:moveFrom>"),
        p(r("Page ") + "<w:r><w:fldChar w:fldCharType=\"begin\"/></w:r><w:r><w:instrText>PAGE</w:instrText></w:r>"
            + "<w:r><w:fldChar w:fldCharType=\"separate\"/></w:r>" + r("7") + "<w:r><w:fldChar w:fldCharType=\"end\"/></w:r>"
            + "<w:r><w:fldChar w:fldCharType=\"begin\"/></w:r><w:r><w:instrText>DATE</w:instrText></w:r>"
            + "<w:r><w:fldChar w:fldCharType=\"end\"/></w:r>" + r(" of the log.")),
        p(r("Before") + "<w:r><w:tab/><w:t>after</w:t><w:br/><w:t>Next line</w:t><w:br w:type=\"page\"/><w:t>Next page</w:t></w:r>"),
        p("<w:hyperlink r:id=\"rIdLink\">" + r("link text") + "</w:hyperlink>" + "<w:smartTag>" + r(" tagged") + "</w:smartTag>"
            + "<w:sdt><w:sdtPr/><w:sdtContent>" + r(" controlled") + "</w:sdtContent></w:sdt>"
            + "<w:fldSimple w:instr=\"AUTHOR\">" + r(" simple") + "</w:fldSimple>"),
        para("Morning", style: "Heading2"),
        para("Gulls circled the masts."),
        para("Noon", style: "berschrift3"),
        para("The sun rose high."),
        para("A quoted line.", style: "Quote"),
        para("Bordered words.", properties: "<w:pBdr><w:left w:val=\"single\" w:sz=\"8\" w:color=\"4472C4\"/></w:pBdr><w:ind w:left=\"720\"/>"),
        para("Shaded words.", properties: "<w:shd w:val=\"clear\" w:color=\"auto\" w:fill=\"EEEEEE\"/>"),
        para("Framed words.", properties: """
            <w:pBdr><w:top w:val="single" w:color="00B050"/><w:left w:val="single" w:color="00B050"/>\
            <w:bottom w:val="single" w:color="00B050"/><w:right w:val="single" w:color="00B050"/></w:pBdr>
            """),
        "<w:tbl><w:tblPr/><w:tblGrid/><w:tr><w:tc><w:tcPr/>\(para("Name"))</w:tc><w:tc>\(para("Age"))</w:tc></w:tr></w:tbl>",
        p(r("Picture: ") + drawing + r(" and ") + "<w:r><w:pict><v:shape><v:imagedata r:id=\"rIdPicture2\" o:title=\"\"/></v:shape></w:pict></w:r>"
            + "<w:r><w:pict><v:shape><v:imagedata r:id=\"rIdMetafile\"/></v:shape></w:pict></w:r>"),
        p(r("Anchor") + textBox),
        para("Chapter Two", style: "Heading1"),
        para("Apples", properties: "<w:numPr><w:ilvl w:val=\"0\"/><w:numId w:val=\"1\"/></w:numPr>"),
        para("First", properties: "<w:numPr><w:ilvl w:val=\"0\"/><w:numId w:val=\"2\"/></w:numPr>"),
        para("Detail", properties: "<w:numPr><w:ilvl w:val=\"1\"/><w:numId w:val=\"2\"/></w:numPr>"),
        para("Second", properties: "<w:numPr><w:ilvl w:val=\"0\"/><w:numId w:val=\"2\"/></w:numPr>"),
        p(r("The end") + "<w:r><w:endnoteReference w:id=\"1\"/></w:r>" + r(".")),
    ].joined()

    static var builder: DOCXBuilder {
        var builder = DOCXBuilder(body: body)
        builder.styles = styles
        builder.numbering = numbering
        builder.footnotes = footnotes
        builder.endnotes = endnotes
        builder.core = ("The Harbor Road", "Anna Rowe", "en-US")
        builder.media = [
            ("word/media/image1.png", DOCXFixture.picturePNG), ("word/media/image2.png", DOCXFixture.picturePNG),
            ("word/media/image3.emf", Data("metafile".utf8)),
        ]
        builder.relationships = [
            ("rIdPicture", "image", "media/image1.png", false), ("rIdPicture2", "image", "media/image2.png", false),
            ("rIdMetafile", "image", "media/image3.emf", false), ("rIdLink", "hyperlink", "https://example.com/", true),
        ]
        return builder
    }
}
