#!/usr/bin/env python3
"""Generates the synthetic corpus in this directory: small hand-written documents that use the
features real documents lean on (tables, lists, headers and footers, footnotes, images, comments
and tracked changes, right-to-left and combining text, sections, odd or missing parts).

They are our own content, not real-world files. A real-world corpus is the better test: drop such
files in a folder and run the engine tests with QUILL_CORPUS_DIR=<folder> (see tests/corpus.rs).
Run from this directory: python3 make_corpus.py
"""
import struct
import zipfile
import zlib
from xml.sax.saxutils import escape

NS = ('xmlns:w="http://schemas.openxmlformats.org/wordprocessingml/2006/main" '
      'xmlns:r="http://schemas.openxmlformats.org/officeDocument/2006/relationships" '
      'xmlns:wp="http://schemas.openxmlformats.org/drawingml/2006/wordprocessingDrawing" '
      'xmlns:a="http://schemas.openxmlformats.org/drawingml/2006/main" '
      'xmlns:pic="http://schemas.openxmlformats.org/drawingml/2006/picture"')
HDR = '<?xml version="1.0" encoding="UTF-8" standalone="yes"?>'
REL = "http://schemas.openxmlformats.org/officeDocument/2006/relationships"
CT_MAIN = "application/vnd.openxmlformats-officedocument.wordprocessingml"
SECT = ('<w:sectPr>{extra}<w:pgSz w:w="12240" w:h="15840"{orient}/><w:pgMar w:top="1440" w:right="1440" w:bottom="1440" '
        'w:left="1440" w:header="720" w:footer="720" w:gutter="0"/></w:sectPr>')


def run(text, b=False, i=False, extra=""):
    rpr = ("<w:b/>" if b else "") + ("<w:i/>" if i else "") + extra
    rpr = f"<w:rPr>{rpr}</w:rPr>" if rpr else ""
    return f'<w:r>{rpr}<w:t xml:space="preserve">{escape(text)}</w:t></w:r>'


def para(text="", style=None, ppr="", runs=None):
    st = f'<w:pStyle w:val="{style}"/>' if style else ""
    pp = f"<w:pPr>{st}{ppr}</w:pPr>" if (st or ppr) else ""
    return f"<w:p>{pp}{runs if runs is not None else (run(text) if text else '')}</w:p>"


STYLES = f'''{HDR}<w:styles {NS}><w:docDefaults><w:rPrDefault><w:rPr><w:rFonts w:ascii="Liberation Serif" w:hAnsi="Liberation Serif" w:cs="Liberation Serif"/><w:sz w:val="22"/></w:rPr></w:rPrDefault>
<w:pPrDefault><w:pPr><w:spacing w:after="120" w:line="264" w:lineRule="auto"/></w:pPr></w:pPrDefault></w:docDefaults>
<w:style w:type="paragraph" w:default="1" w:styleId="Normal"><w:name w:val="Normal"/></w:style>
<w:style w:type="paragraph" w:styleId="Heading1"><w:name w:val="heading 1"/><w:basedOn w:val="Normal"/><w:pPr><w:keepNext/><w:outlineLvl w:val="0"/></w:pPr><w:rPr><w:b/><w:sz w:val="32"/></w:rPr></w:style>
<w:style w:type="paragraph" w:styleId="ListParagraph"><w:name w:val="List Paragraph"/><w:basedOn w:val="Normal"/><w:pPr><w:ind w:left="720"/></w:pPr></w:style>
<w:style w:type="table" w:styleId="TableGrid"><w:name w:val="Table Grid"/><w:tblPr><w:tblBorders><w:top w:val="single" w:sz="4"/><w:left w:val="single" w:sz="4"/><w:bottom w:val="single" w:sz="4"/><w:right w:val="single" w:sz="4"/><w:insideH w:val="single" w:sz="4"/><w:insideV w:val="single" w:sz="4"/></w:tblBorders></w:tblPr></w:style>
</w:styles>'''

NUMBERING = f'''{HDR}<w:numbering {NS}>
<w:abstractNum w:abstractNumId="0"><w:multiLevelType w:val="hybridMultilevel"/>
<w:lvl w:ilvl="0"><w:start w:val="1"/><w:numFmt w:val="bullet"/><w:lvlText w:val="•"/><w:lvlJc w:val="left"/><w:pPr><w:ind w:left="720" w:hanging="360"/></w:pPr></w:lvl>
<w:lvl w:ilvl="1"><w:start w:val="1"/><w:numFmt w:val="bullet"/><w:lvlText w:val="o"/><w:lvlJc w:val="left"/><w:pPr><w:ind w:left="1440" w:hanging="360"/></w:pPr></w:lvl></w:abstractNum>
<w:abstractNum w:abstractNumId="1"><w:multiLevelType w:val="multilevel"/>
<w:lvl w:ilvl="0"><w:start w:val="1"/><w:numFmt w:val="decimal"/><w:lvlText w:val="%1."/><w:lvlJc w:val="left"/><w:pPr><w:ind w:left="720" w:hanging="360"/></w:pPr></w:lvl>
<w:lvl w:ilvl="1"><w:start w:val="1"/><w:numFmt w:val="lowerLetter"/><w:lvlText w:val="%2)"/><w:lvlJc w:val="left"/><w:pPr><w:ind w:left="1440" w:hanging="360"/></w:pPr></w:lvl></w:abstractNum>
<w:num w:numId="1"><w:abstractNumId w:val="0"/></w:num><w:num w:numId="2"><w:abstractNumId w:val="1"/></w:num></w:numbering>'''


def png(w=24, h=16):
    raw = b"".join(b"\x00" + b"".join(bytes(((x * 10) % 256, (y * 16) % 256, 160)) for x in range(w)) for y in range(h))
    def chunk(t, d):
        c = struct.pack(">I", len(d)) + t + d
        return c + struct.pack(">I", zlib.crc32(t + d) & 0xFFFFFFFF)
    return (b"\x89PNG\r\n\x1a\n" + chunk(b"IHDR", struct.pack(">IIBBBBB", w, h, 8, 2, 0, 0, 0))
            + chunk(b"IDAT", zlib.compress(raw)) + chunk(b"IEND", b""))


def docx(name, body, sect=None, parts=None, rels=None, overrides=None, styles=True, numbering=False):
    """Writes a .docx. parts: {path: bytes|str}; rels: extra document relationships; overrides: content types."""
    parts, rels, overrides = parts or {}, list(rels or []), dict(overrides or {})
    rel_xml = [f'<Relationship Id="rIdS" Type="{REL}/styles" Target="styles.xml"/>'] if styles else []
    ct = [f'<Override PartName="/word/document.xml" ContentType="{CT_MAIN}.document.main+xml"/>']
    if styles:
        ct.append(f'<Override PartName="/word/styles.xml" ContentType="{CT_MAIN}.styles+xml"/>')
    if numbering:
        rel_xml.append(f'<Relationship Id="rIdN" Type="{REL}/numbering" Target="numbering.xml"/>')
        ct.append(f'<Override PartName="/word/numbering.xml" ContentType="{CT_MAIN}.numbering+xml"/>')
    for rid, typ, target, mode in rels:
        rel_xml.append(f'<Relationship Id="{rid}" Type="{typ}" Target="{target}"{mode}/>')
    for part, ctype in overrides.items():
        ct.append(f'<Override PartName="/{part}" ContentType="{ctype}"/>')
    document = f'{HDR}<w:document {NS}><w:body>{body}{sect if sect is not None else SECT.format(extra="", orient="")}</w:body></w:document>'
    types = (f'{HDR}<Types xmlns="http://schemas.openxmlformats.org/package/2006/content-types">'
             '<Default Extension="rels" ContentType="application/vnd.openxmlformats-package.relationships+xml"/>'
             '<Default Extension="xml" ContentType="application/xml"/><Default Extension="png" ContentType="image/png"/>' + "".join(ct) + "</Types>")
    with zipfile.ZipFile(name, "w", zipfile.ZIP_DEFLATED) as z:
        z.writestr("[Content_Types].xml", types)
        z.writestr("_rels/.rels", f'{HDR}<Relationships xmlns="http://schemas.openxmlformats.org/package/2006/relationships"><Relationship Id="rId1" Type="{REL}/officeDocument" Target="word/document.xml"/></Relationships>')
        z.writestr("word/document.xml", document)
        z.writestr("word/_rels/document.xml.rels", f'{HDR}<Relationships xmlns="http://schemas.openxmlformats.org/package/2006/relationships">{"".join(rel_xml)}</Relationships>')
        if styles:
            z.writestr("word/styles.xml", STYLES)
        if numbering:
            z.writestr("word/numbering.xml", NUMBERING)
        for path, data in parts.items():
            z.writestr(path, data)


def cell(text, w=2400, span=None, vmerge=None, shade=None):
    pr = f'<w:tcW w:w="{w}" w:type="dxa"/>' + (f'<w:gridSpan w:val="{span}"/>' if span else "") + \
         (f'<w:vMerge w:val="{vmerge}"/>' if vmerge else ("" if vmerge is None else "<w:vMerge/>")) + \
         (f'<w:shd w:val="clear" w:color="auto" w:fill="{shade}"/>' if shade else "")
    return f"<w:tc><w:tcPr>{pr}</w:tcPr>{para(text)}</w:tc>"


def table(rows, widths):
    grid = "".join(f'<w:gridCol w:w="{w}"/>' for w in widths)
    trs = "".join(f"<w:tr>{''.join(r)}</w:tr>" for r in rows)
    return f'<w:tbl><w:tblPr><w:tblStyle w:val="TableGrid"/><w:tblW w:w="0" w:type="auto"/></w:tblPr><w:tblGrid>{grid}</w:tblGrid>{trs}</w:tbl>'


LOREM = ("The quick brown fox jumps over the lazy dog while the committee reviews the quarterly figures and "
         "the printer jams for the third time this morning. ")

# --- tables ---------------------------------------------------------------------------------------
docx("tables.docx", para("Tables", "Heading1") + table([
    [cell("Region", shade="D9E2F3"), cell("Q1", shade="D9E2F3"), cell("Q2", shade="D9E2F3"), cell("Q3", shade="D9E2F3")],
    [cell("North"), cell("10"), cell("12"), cell("15")],
    [cell("South merged across", span=3, w=7200), cell("9")],
    [cell("East", vmerge="restart"), cell("1"), cell("2"), cell("3")],
    [cell("", vmerge=""), cell("4"), cell("5"), cell("6")],
], [2400] * 4) + para("After the table. " + LOREM * 3) +
    "<w:tbl><w:tblPr><w:tblStyle w:val=\"TableGrid\"/></w:tblPr><w:tblGrid><w:gridCol w:w=\"4800\"/><w:gridCol w:w=\"4800\"/></w:tblGrid><w:tr><w:tc><w:tcPr><w:tcW w:w=\"4800\" w:type=\"dxa\"/></w:tcPr>"
    + para("Outer cell") + table([[cell("nested 1", 2000), cell("nested 2", 2000)]], [2000, 2000]) + para()
    + "</w:tc><w:tc><w:tcPr><w:tcW w:w=\"4800\" w:type=\"dxa\"/></w:tcPr>" + para("Beside a nested table") + "</w:tc></w:tr></w:tbl>" + para())

# --- lists ------------------------------------------------------------------------------------------
def li(text, num, lvl=0):
    return para(text, "ListParagraph", f'<w:numPr><w:ilvl w:val="{lvl}"/><w:numId w:val="{num}"/></w:numPr>')
docx("lists.docx", para("Lists", "Heading1") + li("First bullet", 1) + li("Nested bullet", 1, 1) + li("Second bullet", 1)
     + para("Steps:") + li("Do the first thing", 2) + li("Then a sub-step", 2, 1) + li("Then the second thing", 2) + li("And a third", 2)
     + para("Back to normal text. " + LOREM), numbering=True)

# --- headers, footers, sections ----------------------------------------------------------------------
header = f'{HDR}<w:hdr {NS}>{para("Quarterly Report — Confidential", ppr="<w:jc w:val=\"right\"/>")}</w:hdr>'
footer = (f'{HDR}<w:ftr {NS}><w:p><w:pPr><w:jc w:val="center"/></w:pPr>{run("Page ")}'
          '<w:r><w:fldChar w:fldCharType="begin"/></w:r><w:r><w:instrText xml:space="preserve"> PAGE </w:instrText></w:r><w:r><w:fldChar w:fldCharType="separate"/></w:r><w:r><w:t>1</w:t></w:r><w:r><w:fldChar w:fldCharType="end"/></w:r>'
          f'{run(" of ")}<w:r><w:fldChar w:fldCharType="begin"/></w:r><w:r><w:instrText xml:space="preserve"> NUMPAGES </w:instrText></w:r><w:r><w:fldChar w:fldCharType="separate"/></w:r><w:r><w:t>1</w:t></w:r><w:r><w:fldChar w:fldCharType="end"/></w:r></w:p></w:ftr>')
refs = '<w:headerReference w:type="default" r:id="rIdH"/><w:footerReference w:type="default" r:id="rIdF"/>'
sect1 = f'<w:p><w:pPr>{SECT.format(extra=refs, orient="")}</w:pPr></w:p>'
body = para("Sections, headers and footers", "Heading1") + "".join(para(LOREM * 4) for _ in range(12)) + sect1
body += para("A landscape section", "Heading1") + "".join(para(LOREM * 5) for _ in range(8))
docx("sections.docx", body, sect=SECT.format(extra=refs, orient=' w:orient="landscape"').replace('w:w="12240" w:h="15840"', 'w:w="15840" w:h="12240"'),
     parts={"word/header1.xml": header, "word/footer1.xml": footer},
     rels=[("rIdH", f"{REL}/header", "header1.xml", ""), ("rIdF", f"{REL}/footer", "footer1.xml", "")],
     overrides={"word/header1.xml": f"{CT_MAIN}.header+xml", "word/footer1.xml": f"{CT_MAIN}.footer+xml"})

# --- footnotes and hyperlinks --------------------------------------------------------------------------
fn = (f'{HDR}<w:footnotes {NS}><w:footnote w:type="separator" w:id="-1"><w:p><w:r><w:separator/></w:r></w:p></w:footnote>'
      '<w:footnote w:type="continuationSeparator" w:id="0"><w:p><w:r><w:continuationSeparator/></w:r></w:p></w:footnote>'
      '<w:footnote w:id="1"><w:p><w:r><w:footnoteRef/></w:r><w:r><w:t xml:space="preserve"> The source is the 2024 annual survey.</w:t></w:r></w:p></w:footnote></w:footnotes>')
link = '<w:hyperlink r:id="rIdL"><w:r><w:rPr><w:color w:val="0563C1"/><w:u w:val="single"/></w:rPr><w:t>the project page</w:t></w:r></w:hyperlink>'
docx("footnotes-links.docx", para("Notes and links", "Heading1")
     + para(runs=run("A claim that needs a source.") + '<w:r><w:footnoteReference w:id="1"/></w:r>' + run(" See ") + link + run("."))
     + para(LOREM * 6), parts={"word/footnotes.xml": fn},
     rels=[("rIdFn", f"{REL}/footnotes", "footnotes.xml", ""), ("rIdL", f"{REL}/hyperlink", "https://example.org/", ' TargetMode="External"')],
     overrides={"word/footnotes.xml": f"{CT_MAIN}.footnotes+xml"})

# --- image ----------------------------------------------------------------------------------------------
img = ('<w:r><w:drawing><wp:inline distT="0" distB="0" distL="0" distR="0"><wp:extent cx="1371600" cy="914400"/><wp:docPr id="1" name="Picture 1" descr="A small test gradient"/>'
       '<a:graphic><a:graphicData uri="http://schemas.openxmlformats.org/drawingml/2006/picture"><pic:pic><pic:nvPicPr><pic:cNvPr id="0" name="g.png"/><pic:cNvPicPr/></pic:nvPicPr>'
       '<pic:blipFill><a:blip r:embed="rIdI"/><a:stretch><a:fillRect/></a:stretch></pic:blipFill><pic:spPr><a:xfrm><a:off x="0" y="0"/><a:ext cx="1371600" cy="914400"/></a:xfrm><a:prstGeom prst="rect"><a:avLst/></a:prstGeom></pic:spPr></pic:pic></a:graphicData></a:graphic></wp:inline></w:drawing></w:r>')
docx("image.docx", para("A picture", "Heading1") + para(runs=img) + para("Caption under the picture. " + LOREM), parts={"word/media/g.png": png()},
     rels=[("rIdI", f"{REL}/image", "media/g.png", "")])

# --- unicode / right-to-left ---------------------------------------------------------------------------------
texts = ["English with العربية in the middle and עברית too", "日本語のテキストと中文文本和한국어", "Emoji 😀🎉 and flags 🇳🇴 and a family 👨‍👩‍👧",
         "Combining: é ñ ä̈̈ and zero-width​joiners‍here", "Math: ∑ ∫ √ ≠ ≤ 𝔸𝔹ℂ", "Controls: tab\there, nbsp here, soft­hyphen"]
docx("unicode.docx", para("Unicode", "Heading1") + "".join(para(t) for t in texts)
     + para(ppr='<w:bidi/><w:jc w:val="left"/>', runs=run("שלום עולם — a right-to-left paragraph", extra="<w:rtl/>")))

# --- comments and tracked changes ------------------------------------------------------------------------------
comments = (f'{HDR}<w:comments {NS}><w:comment w:id="0" w:author="Reviewer" w:date="2024-01-02T10:00:00Z" w:initials="R"><w:p><w:r><w:t>Is this figure right?</w:t></w:r></w:p></w:comment></w:comments>')
tracked = ('<w:ins w:id="10" w:author="Editor" w:date="2024-01-02T10:00:00Z"><w:r><w:t xml:space="preserve">inserted words </w:t></w:r></w:ins>'
           '<w:del w:id="11" w:author="Editor" w:date="2024-01-02T10:00:00Z"><w:r><w:delText xml:space="preserve">deleted words </w:delText></w:r></w:del>')
docx("review.docx", para("Review markup", "Heading1")
     + para(runs=run("Plain, ") + tracked + '<w:commentRangeStart w:id="0"/>' + run("a commented phrase") + '<w:commentRangeEnd w:id="0"/><w:r><w:commentReference w:id="0"/></w:r>' + run(" and the rest."))
     + para(LOREM * 3), parts={"word/comments.xml": comments},
     rels=[("rIdC", f"{REL}/comments", "comments.xml", "")], overrides={"word/comments.xml": f"{CT_MAIN}.comments+xml"})

# --- size and shape extremes -----------------------------------------------------------------------------------------
docx("long.docx", para("A long document", "Heading1") + "".join(para(f"Paragraph {i}. " + LOREM * 3) for i in range(1, 421)))
docx("one-huge-paragraph.docx", para(LOREM * 3000))
docx("many-tiny-paragraphs.docx", "".join(para(f"{i}") for i in range(3000)))
docx("empty.docx", "")
docx("no-styles-part.docx", para("There is no styles part in this package.") + para("Bold part", ppr="") , styles=False)
docx("deep-lists.docx", para("Deeply nested") + "".join(li(f"level {l}", 1, min(l, 1)) for l in range(30)), numbering=True)
docx("wide-table.docx", table([[cell(f"c{c}", 900) for c in range(14)] for _ in range(6)], [900] * 14))

# --- other formats -------------------------------------------------------------------------------------------------------
ODT_CONTENT = f'''{HDR}<office:document-content xmlns:office="urn:oasis:names:tc:opendocument:xmlns:office:1.0" xmlns:text="urn:oasis:names:tc:opendocument:xmlns:text:1.0"
xmlns:table="urn:oasis:names:tc:opendocument:xmlns:table:1.0" xmlns:style="urn:oasis:names:tc:opendocument:xmlns:style:1.0" xmlns:fo="urn:oasis:names:tc:opendocument:xmlns:xsl-fo-compatible:1.0" office:version="1.3">
<office:automatic-styles><style:style style:name="B" style:family="text"><style:text-properties fo:font-weight="bold"/></style:style></office:automatic-styles>
<office:body><office:text><text:h text:outline-level="1">An ODT document</text:h><text:p>Plain text with <text:span text:style-name="B">bold words</text:span> inside. {escape(LOREM)}</text:p>
<text:list><text:list-item><text:p>one</text:p></text:list-item><text:list-item><text:p>two</text:p><text:list><text:list-item><text:p>two-a</text:p></text:list-item></text:list></text:list-item></text:list>
<table:table table:name="T"><table:table-column table:number-columns-repeated="2"/><table:table-row><table:table-cell><text:p>a</text:p></table:table-cell><table:table-cell><text:p>b</text:p></table:table-cell></table:table-row></table:table>
<text:p>{escape(LOREM * 20)}</text:p></office:text></office:body></office:document-content>'''
with zipfile.ZipFile("basic.odt", "w") as z:
    z.writestr(zipfile.ZipInfo("mimetype"), "application/vnd.oasis.opendocument.text")
    z.writestr("META-INF/manifest.xml", f'{HDR}<manifest:manifest xmlns:manifest="urn:oasis:names:tc:opendocument:xmlns:manifest:1.0" manifest:version="1.3"><manifest:file-entry manifest:full-path="/" manifest:media-type="application/vnd.oasis.opendocument.text"/><manifest:file-entry manifest:full-path="content.xml" manifest:media-type="text/xml"/></manifest:manifest>', zipfile.ZIP_DEFLATED)
    z.writestr("content.xml", ODT_CONTENT, zipfile.ZIP_DEFLATED)

open("basic.rtf", "w").write(r"""{\rtf1\ansi\ansicpg1252\deff0{\fonttbl{\f0\froman Liberation Serif;}{\f1\fswiss Liberation Sans;}}{\colortbl;\red43\green87\blue154;}
\paperw12240\paperh15840\margl1440\margr1440\margt1440\margb1440
{\pard\f1\fs36\b A RTF document\b0\par}
{\pard Plain text with {\b bold}, {\i italic}, {\ul underline} and {\cf1 colour}. Caf\'e9 and 舒? a dash and ☈5?♁2? kanji.\par}
{\pard\li720 An indented paragraph. """ + LOREM + r"""\par}
\trowd\cellx3000\cellx6000\intbl A1\cell B1\cell\row
\trowd\cellx3000\cellx6000\intbl A2\cell B2\cell\row
\pard After the table. """ + LOREM * 20 + r"""\par}""")

open("basic.md", "w").write("# Markdown\n\nSome *emphasis*, **strong**, `code` and a [link](https://example.org).\n\n- one\n- two\n  - nested\n\n1. first\n2. second\n\n> A quote.\n\n| a | b |\n|---|---|\n| 1 | 2 |\n\n```\ncode block\n```\n\n" + (LOREM * 30 + "\n\n") * 3)
open("basic.html", "w").write("<!DOCTYPE html><html><head><title>t</title><style>p{color:#333}</style></head><body><h1>HTML</h1><p>Text with <b>bold</b>, <i>italic</i> and <a href='https://example.org'>a link</a>.</p><ul><li>one</li><li>two</li></ul><table border=1><tr><th>a</th><th>b</th></tr><tr><td>1</td><td>2</td></tr></table><p>" + LOREM * 20 + "</p></body></html>")
open("basic.txt", "w").write("Plain text\n\n" + (LOREM * 12 + "\n\n") * 4)
open("empty.txt", "w").write("")
open("only-newlines.txt", "w").write("\n" * 500)
print("corpus written")
