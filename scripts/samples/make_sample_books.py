#!/usr/bin/env python3
"""Builds the two sample books NovelHere adds at a fresh install (PLAN decision 116).

    python3 scripts/samples/make_sample_books.py          # writes NovelHere/SampleBooks/*.epub
    python3 scripts/samples/make_sample_books.py --check  # fails if the committed files differ

Each book is a small EPUB 3 made from a source text in scripts/samples/source/: a line that
starts with "# " begins a chapter (its title), and every other non-empty line is a paragraph.
The texts are public domain and are used exactly as they are; the credits, sources and
reasoning are in PLAN decision 116.

Python standard library only. The output is the same bytes on every run and every machine:
fixed identifiers, dates and file order, and every file stored uncompressed (the books are a
few kilobytes), so a build can be checked against the committed files.
"""

import io
import sys
import zipfile
from pathlib import Path
from xml.dom import minidom
from xml.sax.saxutils import escape

REPOSITORY = Path(__file__).resolve().parents[2]
SOURCES = REPOSITORY / "scripts" / "samples" / "source"
OUTPUT = REPOSITORY / "NovelHere" / "SampleBooks"

# The stamp every book and every zip entry carries, so a rebuild changes nothing.
MODIFIED = "2026-12-10T00:00:00Z"
ZIP_TIME = (2026, 12, 10, 0, 0, 0)

BOOKS = [
    {
        "file": "AesopsFables.epub",
        "source": "aesops-fables.txt",
        "identifier": "urn:uuid:3b0f6f1e-5c4a-4f43-9a52-8d3e6a0c7b11",
        "language": "en",
        "title": "Aesop's Fables",
        "author": "Aesop",
        "translator": "George Fyler Townsend",
        "contents": "Contents",
        # The title page: the book, its author and translator, and where the text is from.
        "title_page": [
            ("author", "Aesop"),
            ("translator", "Translated from the Greek by George Fyler Townsend"),
            (
                "source",
                "Three fables from Three Hundred Æsop's Fables, literally translated from the Greek by "
                "the Rev. Geo. Fyler Townsend (London: George Routledge and Sons, 1867).",
            ),
        ],
        "source_note": (
            "Three Hundred Æsop's Fables, literally translated from the Greek by the Rev. Geo. Fyler "
            "Townsend (London: George Routledge and Sons, 1867)"
        ),
        "rights": "Public domain.",
        "stylesheet": "",
    },
    {
        "file": "ZhuZiqingEssays.epub",
        "source": "zhu-ziqing-essays.txt",
        "identifier": "urn:uuid:9c1d2e74-0b6a-4e85-8f3d-51a7c2e4d690",
        "language": "zh-CN",
        "title": "朱自清散文两篇",
        "author": "朱自清",
        "translator": None,
        "contents": "目录",
        "title_page": [
            ("author", "朱自清"),
            ("source", "《匆匆》《歌声》录自《踪迹》（上海亚东图书馆，1924 年），已转为简体字，篇末日期与作者注一则从略。"),
        ],
        "source_note": "《踪迹》，上海亚东图书馆，1924 年",
        "rights": "公有领域。",
        "stylesheet": "p { text-indent: 2em; }\n.titlepage p { text-indent: 0; }\n",
    },
]

STYLESHEET = """.titlepage { text-align: center; margin-top: 20%; }
.titlepage h1 { margin-bottom: 1.5em; }
.titlepage .source { font-size: 0.85em; margin-top: 3em; }
"""


def chapters(text):
    """[(title, [paragraph])] from a source text."""
    found = []
    for line in text.splitlines():
        line = line.strip()
        if not line:
            continue
        if line.startswith("# "):
            found.append((line[2:].strip(), []))
        elif found:
            found[-1][1].append(line)
        else:
            raise SystemExit("A paragraph comes before the first chapter title")
    if not found or any(not paragraphs for _, paragraphs in found):
        raise SystemExit("Every chapter needs a title and at least one paragraph")
    return found


def xhtml(book, title, body, body_type):
    language = book["language"]
    return f"""<?xml version="1.0" encoding="UTF-8"?>
<!DOCTYPE html>
<html xmlns="http://www.w3.org/1999/xhtml" xmlns:epub="http://www.idpf.org/2007/ops" xml:lang="{language}" lang="{language}">
<head>
<meta charset="utf-8"/>
<title>{escape(title)}</title>
<link rel="stylesheet" type="text/css" href="style.css"/>
</head>
<body epub:type="{body_type}">
{body}
</body>
</html>
"""


def title_page(book):
    lines = [f'<section class="titlepage">', f"<h1>{escape(book['title'])}</h1>"]
    for kind, text in book["title_page"]:
        lines.append(f'<p class="{kind}">{escape(text)}</p>')
    lines.append("</section>")
    return xhtml(book, book["title"], "\n".join(lines), "frontmatter titlepage")


def chapter_page(book, title, paragraphs):
    lines = ['<section epub:type="chapter">', f"<h1>{escape(title)}</h1>"]
    lines += [f"<p>{escape(paragraph)}</p>" for paragraph in paragraphs]
    lines.append("</section>")
    return xhtml(book, title, "\n".join(lines), "bodymatter")


def navigation(book, titles):
    entries = "\n".join(
        f'<li><a href="chapter-{number}.xhtml">{escape(title)}</a></li>' for number, title in enumerate(titles, 1)
    )
    body = f"""<nav epub:type="toc" id="toc">
<h1>{escape(book["contents"])}</h1>
<ol>
{entries}
</ol>
</nav>
<nav epub:type="landmarks" hidden="hidden">
<ol>
<li><a epub:type="titlepage" href="title.xhtml">{escape(book["title"])}</a></li>
<li><a epub:type="bodymatter" href="chapter-1.xhtml">{escape(titles[0])}</a></li>
</ol>
</nav>"""
    return xhtml(book, book["contents"], body, "frontmatter")


def package(book, count):
    contributor = ""
    if book["translator"]:
        contributor = f"""
<dc:contributor id="translator">{escape(book["translator"])}</dc:contributor>
<meta refines="#translator" property="role" scheme="marc:relators">trl</meta>"""
    items = "\n".join(
        f'<item id="chapter-{number}" href="chapter-{number}.xhtml" media-type="application/xhtml+xml"/>'
        for number in range(1, count + 1)
    )
    spine = "\n".join(f'<itemref idref="chapter-{number}"/>' for number in range(1, count + 1))
    return f"""<?xml version="1.0" encoding="UTF-8"?>
<package xmlns="http://www.idpf.org/2007/opf" version="3.0" unique-identifier="book-id" xml:lang="{book["language"]}">
<metadata xmlns:dc="http://purl.org/dc/elements/1.1/">
<dc:identifier id="book-id">{book["identifier"]}</dc:identifier>
<dc:title>{escape(book["title"])}</dc:title>
<dc:creator id="author">{escape(book["author"])}</dc:creator>
<meta refines="#author" property="role" scheme="marc:relators">aut</meta>{contributor}
<dc:language>{book["language"]}</dc:language>
<dc:source>{escape(book["source_note"])}</dc:source>
<dc:rights>{escape(book["rights"])}</dc:rights>
<meta property="dcterms:modified">{MODIFIED}</meta>
</metadata>
<manifest>
<item id="nav" href="nav.xhtml" media-type="application/xhtml+xml" properties="nav"/>
<item id="style" href="style.css" media-type="text/css"/>
<item id="title" href="title.xhtml" media-type="application/xhtml+xml"/>
{items}
</manifest>
<spine>
<itemref idref="title"/>
{spine}
</spine>
</package>
"""


CONTAINER = """<?xml version="1.0" encoding="UTF-8"?>
<container version="1.0" xmlns="urn:oasis:names:tc:opendocument:xmlns:container">
<rootfiles>
<rootfile full-path="OEBPS/content.opf" media-type="application/oebps-package+xml"/>
</rootfiles>
</container>
"""


def build(book):
    """The EPUB's bytes."""
    found = chapters((SOURCES / book["source"]).read_text(encoding="utf-8"))
    files = [
        ("META-INF/container.xml", CONTAINER),
        ("OEBPS/content.opf", package(book, len(found))),
        ("OEBPS/nav.xhtml", navigation(book, [title for title, _ in found])),
        ("OEBPS/style.css", STYLESHEET + book["stylesheet"]),
        ("OEBPS/title.xhtml", title_page(book)),
    ]
    files += [
        (f"OEBPS/chapter-{number}.xhtml", chapter_page(book, title, paragraphs))
        for number, (title, paragraphs) in enumerate(found, 1)
    ]
    for name, text in files:
        if not name.endswith(".css"):
            minidom.parseString(text.encode("utf-8"))  # well-formed, or this raises
    data = io.BytesIO()
    with zipfile.ZipFile(data, "w") as archive:
        # The mimetype first and uncompressed (EPUB Open Container Format).
        for name, text in [("mimetype", "application/epub+zip")] + files:
            info = zipfile.ZipInfo(name, date_time=ZIP_TIME)
            info.compress_type = zipfile.ZIP_STORED
            info.create_system = 3
            info.external_attr = 0o100644 << 16
            archive.writestr(info, text.encode("utf-8"))
    return data.getvalue()


def main(arguments):
    checking = arguments == ["--check"]
    if arguments and not checking:
        raise SystemExit(__doc__)
    differing = []
    for book in BOOKS:
        path = OUTPUT / book["file"]
        data = build(book)
        if checking:
            if not path.exists() or path.read_bytes() != data:
                differing.append(path.name)
        else:
            OUTPUT.mkdir(parents=True, exist_ok=True)
            path.write_bytes(data)
            print(f"{path.relative_to(REPOSITORY)}: {len(data)} bytes")
    if differing:
        raise SystemExit("Not what the sources build (run the script): " + ", ".join(differing))
    if checking:
        print("The sample books match their sources.")


if __name__ == "__main__":
    main(sys.argv[1:])
