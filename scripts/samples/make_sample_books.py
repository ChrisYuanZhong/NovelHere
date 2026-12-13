#!/usr/bin/env python3
"""Builds the books NovelHere adds at a fresh install (PLAN decisions 116 and 122): the two
public-domain sample books and the tutorial in English and in Simplified Chinese.

    python3 -I scripts/samples/make_sample_books.py          # writes NovelHere/SampleBooks/*.epub
    python3 -I scripts/samples/make_sample_books.py --check  # fails if the committed files differ

Each book is a small EPUB 3 made from a source text in scripts/samples/source/: a line that
starts with "# " begins a chapter (its title), and every other non-empty line is a paragraph.
The sample texts are public domain and are used exactly as they are; the credits, sources and
reasoning are in PLAN decision 116. The tutorials are NovelHere's own text (all rights
reserved, decision 122), and their paragraphs may also hold:

    [[Label]]   a NovelHere label, shown in bold; it must be a string the app shows in the
                book's language (NovelHere/Localizable.xcstrings or InfoPlist.xcstrings)
    {{Label}}   an Apple label (Settings, the Shortcuts app), shown in bold; not checked
    <<phrase>>  a NovelHere Siri phrase without "Hey Siri", shown as written; it must be one
                of the app's App Shortcut phrases in the book's language
                (NovelHere/Intents/NovelHereShortcuts.swift, NovelHere/AppShortcuts.xcstrings)
                with the app's name in it, as that language has it: NovelHere (书在 in Chinese,
                decision 125), or an alternative name (Audiobook in English, 听书 in Chinese);
                case and trailing punctuation don't count, and a phrase with an option (a
                move, a timer: "Audiobook go back") is not among them

A label or phrase the app doesn't have, a stray bracket, or a symbol a voice would read oddly
(an arrow, "<", ">") stops the build and --check with the book and the label named, so the
tutorials can't drift from the app unnoticed. Chapter titles and the sample texts hold none.

Python standard library only. The output is the same bytes on every run and every machine:
fixed identifiers, dates and file order, and every file stored uncompressed (the books are a
few kilobytes), so a build can be checked against the committed files.
"""

import functools
import io
import json
import plistlib
import re
import sys
import unicodedata
import zipfile
from pathlib import Path
from xml.dom import minidom
from xml.sax.saxutils import escape

REPOSITORY = Path(__file__).resolve().parents[2]
SOURCES = REPOSITORY / "scripts" / "samples" / "source"
OUTPUT = REPOSITORY / "NovelHere" / "SampleBooks"
APP = REPOSITORY / "NovelHere"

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
    # The tutorials (decision 122): NovelHere's own text, so the rights are reserved and there
    # is no printed source. "localization" is the app localization whose labels and Siri
    # phrases the text names (the markup above); only these books may hold markup. The rights
    # line is the "closing" of the last chapter, not on the title page: listening reads the
    # title page (Skip Front Matter is off by default, decision 123), and a new listener's
    # first words should be the title and then Welcome, not a copyright notice.
    {
        "file": "NovelHereTutorial.epub",
        "source": "tutorial-en.txt",
        "identifier": "urn:uuid:1795c159-2489-4343-a8ba-2fa85c63edb7",
        "language": "en",
        "localization": "en",
        "title": "Tutorial",
        "author": "NovelHere",
        "translator": None,
        "contents": "Contents",
        "title_page": [("author", "NovelHere")],
        "closing": [("rights", "© 2026 Chris Zhong. All rights reserved.")],
        "source_note": None,
        "rights": "© 2026 Chris Zhong. All rights reserved.",
        "stylesheet": ".rights { text-align: center; font-size: 0.85em; margin-top: 3em; text-indent: 0; }\n",
    },
    {
        "file": "NovelHereTutorial-zh-Hans.epub",
        "source": "tutorial-zh-hans.txt",
        "identifier": "urn:uuid:cd5b4416-7a63-449c-b3bb-33559914e570",
        "language": "zh-CN",
        "localization": "zh-Hans",
        "title": "使用指南",
        "author": "书在",
        "translator": None,
        "contents": "目录",
        "title_page": [("author", "书在")],
        "closing": [("rights", "© 2026 Chris Zhong。保留所有权利。")],
        "source_note": None,
        "rights": "© 2026 Chris Zhong。保留所有权利。",
        "stylesheet": (
            "p { text-indent: 2em; }\n.titlepage p { text-indent: 0; }\n"
            ".rights { text-align: center; font-size: 0.85em; margin-top: 3em; text-indent: 0; }\n"
        ),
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
            raise Problem("A paragraph comes before the first chapter title")
    if not found or any(not paragraphs for _, paragraphs in found):
        raise Problem("Every chapter needs a title and at least one paragraph")
    return found


class Problem(Exception):
    """What stops a book's build: its source is not what the script reads."""


# The tutorials' markup (see the docstring): [[a NovelHere label]], {{an Apple label}} and
# <<a NovelHere Siri phrase>>.
MARKUP = re.compile(r"\[\[(.*?)\]\]|\{\{(.*?)\}\}|<<(.*?)>>")
# Left outside the markup, a broken mark, or a symbol a voice reads oddly: menu paths are
# written in words.
STRAY = ("[[", "]]", "{{", "}}", "<", ">", "→", "←", "⇒", "⌘")


@functools.cache
def catalog(name):
    """An app string catalog (NovelHere/<name>), as JSON."""
    return json.loads((APP / name).read_text(encoding="utf-8"))


def unit_values(node):
    """Every string a catalog entry's localization holds: its string unit's, and its
    variations' (plural, device)."""
    if isinstance(node, dict):
        for key, value in node.items():
            if key == "stringUnit":
                yield value["value"]
            else:
                yield from unit_values(value)
    elif isinstance(node, list):
        for value in node:
            yield from unit_values(value)


@functools.cache
def app_labels(localization):
    """What the app shows in `localization`: each Localizable.xcstrings string as it reads
    there (in the catalog's source language, its key unless an English value overrides it),
    and the InfoPlist.xcstrings values (the app's name)."""
    labels = set()
    for name in ("Localizable.xcstrings", "InfoPlist.xcstrings"):
        strings = catalog(name)
        for key, entry in strings["strings"].items():
            values = set(unit_values(entry.get("localizations", {}).get(localization, {})))
            if not values and name == "Localizable.xcstrings" and (
                localization == strings["sourceLanguage"] or entry.get("shouldTranslate") is False
            ):
                values = {key}
            labels |= values
    return labels


def app_names(localization):
    """The names a Siri phrase may give the app in `localization`: its display name and the
    alternative names (Info.plist `INAlternativeAppNames`) as InfoPlist.xcstrings has them
    there (NovelHere and Audiobook in English, 书在 and 听书 in Chinese). The third name,
    NovelHere, has no catalog entry, so a Chinese tutorial quotes 书在, never NovelHere
    (decision 125)."""
    info = plistlib.loads((APP / "Info.plist").read_bytes())
    keys = ["CFBundleDisplayName"] + [name["INAlternativeAppName"] for name in info.get("INAlternativeAppNames", [])]
    strings = catalog("InfoPlist.xcstrings")["strings"]
    names = set()
    for key in keys:
        names |= set(unit_values(strings.get(key, {}).get("localizations", {}).get(localization, {})))
    return names


def comparable(phrase):
    """A phrase as Siri phrases are compared here: case, runs of spaces and trailing
    punctuation don't count."""
    phrase = " ".join(phrase.split()).casefold()
    while phrase and unicodedata.category(phrase[-1]).startswith("P"):
        phrase = phrase[:-1].rstrip()
    return phrase


def phrases_file(localization):
    """Where the app's Siri phrases in `localization` are written."""
    if localization == catalog("AppShortcuts.xcstrings")["sourceLanguage"]:
        return "NovelHere/Intents/NovelHereShortcuts.swift"
    return "NovelHere/AppShortcuts.xcstrings"


@functools.cache
def siri_phrases(localization):
    """The app's App Shortcut phrases in `localization` with each of its names filled in, as
    `comparable` makes them. A phrase with an option (a move, a timer) is left out, so the
    tutorials can't name one: the option's words are not in it."""
    shortcuts = catalog("AppShortcuts.xcstrings")
    if localization == shortcuts["sourceLanguage"]:
        source = (APP / "Intents" / "NovelHereShortcuts.swift").read_text(encoding="utf-8")
        templates = [
            literal.replace("\\(.applicationName)", "${applicationName}")
            for block in re.findall(r"phrases:\s*\[(.*?)\]", source, re.S)
            for literal in re.findall(r'"((?:[^"\\]|\\.)*)"', block)
        ]
    else:
        templates = [
            value
            for entry in shortcuts["strings"].values()
            for value in entry.get("localizations", {}).get(localization, {}).get("stringSet", {}).get("values", [])
        ]
    return {
        comparable(template.replace("${applicationName}", name))
        for template in templates
        if "${" not in template.replace("${applicationName}", "") and "\\(" not in template
        for name in app_names(localization)
    }


def render(book, paragraph, problems):
    """A paragraph's XHTML: a label in bold, a Siri phrase as written. What the source gets
    wrong goes to `problems`."""
    localization = book.get("localization")
    parts, plain, apple_labels, position = [], [], [], 0
    for match in MARKUP.finditer(paragraph):
        plain.append(paragraph[position : match.start()])
        parts.append(escape(plain[-1]))
        position = match.end()
        label, apple, phrase = match.groups()
        text = next(group for group in match.groups() if group is not None)
        if apple is not None:
            apple_labels.append(apple)
        if localization is None:
            problems.append(f"{match.group(0)}: only a tutorial may hold markup")
        elif not text or text != text.strip():
            problems.append(f"{match.group(0)}: empty, or spaces inside the brackets")
        elif label is not None and label not in app_labels(localization):
            problems.append(
                f"[[{label}]] is not a label the app shows in {localization} "
                "(NovelHere/Localizable.xcstrings, InfoPlist.xcstrings)"
            )
        elif phrase is not None and comparable(phrase) not in siri_phrases(localization):
            problems.append(f"<<{phrase}>> is not a Siri phrase of the app in {localization} ({phrases_file(localization)})")
        parts.append(escape(text) if phrase is not None else f"<b>{escape(text)}</b>")
    plain.append(paragraph[position:])
    parts.append(escape(plain[-1]))
    if localization is not None:
        for symbol in STRAY:
            if any(symbol in text for text in plain):
                problems.append(f"“{symbol}” outside the markup in: {paragraph}")
            # An Apple label is not checked against a catalog, so a symbol or a stray
            # bracket inside {{…}} is caught here ([[…]] and <<…>> must match a catalog).
            if any(symbol in text for text in apple_labels):
                problems.append(f"“{symbol}” inside an Apple label in: {paragraph}")
    return "".join(parts)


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


def chapter_page(book, title, paragraphs, closing=()):
    """A chapter's page; `paragraphs` are XHTML already (`render`), and `closing` is the
    book's closing lines, (class, text), for the last chapter."""
    lines = ['<section epub:type="chapter">', f"<h1>{escape(title)}</h1>"]
    lines += [f"<p>{paragraph}</p>" for paragraph in paragraphs]
    lines += [f'<p class="{kind}">{escape(text)}</p>' for kind, text in closing]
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
    # The printed edition the text is from; a tutorial has none.
    source = ""
    if book["source_note"]:
        source = f"""
<dc:source>{escape(book["source_note"])}</dc:source>"""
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
<dc:language>{book["language"]}</dc:language>{source}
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
    """The EPUB's bytes; `Problem` with every mistake of the source."""
    found = chapters((SOURCES / book["source"]).read_text(encoding="utf-8"))
    problems = []
    for title, _ in found:
        if MARKUP.search(title) or any(symbol in title for symbol in STRAY):
            problems.append(f"The chapter title “{title}” holds markup or a symbol")
    found = [(title, [render(book, paragraph, problems) for paragraph in paragraphs]) for title, paragraphs in found]
    if problems:
        raise Problem("\n  ".join(problems))
    files = [
        ("META-INF/container.xml", CONTAINER),
        ("OEBPS/content.opf", package(book, len(found))),
        ("OEBPS/nav.xhtml", navigation(book, [title for title, _ in found])),
        ("OEBPS/style.css", STYLESHEET + book["stylesheet"]),
        ("OEBPS/title.xhtml", title_page(book)),
    ]
    files += [
        (
            f"OEBPS/chapter-{number}.xhtml",
            chapter_page(book, title, paragraphs, book.get("closing", ()) if number == len(found) else ()),
        )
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
    # Every book is built before any is written, so a mistake in one source leaves the
    # committed books as they are, and every mistake is named at once.
    built, failures = [], []
    for book in BOOKS:
        try:
            built.append((book, build(book)))
        except Problem as problem:
            failures.append(f"{book['source']} ({book['file']}):\n  {problem}")
    if failures:
        raise SystemExit("\n".join(failures))
    differing = []
    for book, data in built:
        path = OUTPUT / book["file"]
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
