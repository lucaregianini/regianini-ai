"""Turns a file someone attached into text or pictures the model can use. Nothing is kept. Standard library only."""

import base64
import os
import re
import shutil
import subprocess
import tempfile
import xml.etree.ElementTree as ET
import zipfile
from io import BytesIO
from pathlib import Path

MAX_TEXT = 900_000
MAX_PAGES = 8  # of a scanned PDF, which has to be read as pictures
NO_WINDOW = getattr(subprocess, "CREATE_NO_WINDOW", 0)


class CantRead(Exception):
    pass


def read(name, data):
    """{"text": …} or {"images": [base64, …], "note": …}"""
    if data.startswith(b"%PDF-") or data[:1024].find(b"%PDF-") >= 0:
        return pdf(data)
    if data.startswith((b"\xff\xd8\xff", b"\x89PNG\r\n\x1a\n")):
        return {"images": [base64.b64encode(data).decode()]}
    if data.startswith(b"PK\x03\x04"):
        return {"text": office(data)}
    return {"text": plain(data)}


def plain(data):
    if data.startswith((b"\xff\xfe", b"\xfe\xff")):
        text = data.decode("utf-16", "replace")
    else:
        if b"\0" in data[:8000]:
            raise CantRead("This kind of file can’t be read. Try a PDF, a picture, a Word or Excel file, or plain text.")
        try:
            text = data.decode("utf-8-sig")
        except UnicodeDecodeError:
            text = data.decode("cp1252", "replace")
    return fits(text)


def fits(text):
    text = re.sub(r"[ \t]+\n", "\n", text.replace("\r\n", "\n").replace("\f", "\n\n")).strip()
    if not text:
        raise CantRead("There is no text in this file.")
    if len(text) > MAX_TEXT:
        raise CantRead("This file is too long, even for the biggest model. Send a smaller part.")
    return text


def pdftotext():
    """Comes with Git for Windows, so nothing extra is installed."""
    found = shutil.which("pdftotext")
    if found:
        return found
    git = Path(os.environ.get("ProgramFiles", r"C:\Program Files")) / "Git"
    return next((str(p) for p in (git / "ucrt64/bin/pdftotext.exe", git / "mingw64/bin/pdftotext.exe") if p.is_file()), None)


def pdf(data):
    program = pdftotext()
    if not program:
        raise CantRead("Your PC needs Git for Windows to read PDFs.")
    with tempfile.TemporaryDirectory(prefix="regianini-") as folder:
        source, target = Path(folder) / "in.pdf", Path(folder) / "out.txt"
        source.write_bytes(data)
        try:
            done = subprocess.run([program, "-enc", "UTF-8", "-layout", str(source), str(target)], capture_output=True, timeout=90,
                                  stdin=subprocess.DEVNULL, creationflags=NO_WINDOW)
        except subprocess.TimeoutExpired:
            raise CantRead("This PDF took too long to read. Try a smaller one.") from None
        text = target.read_text("utf-8", "replace") if target.is_file() else ""
        if done.returncode and b"assword" in done.stderr:
            raise CantRead("This PDF has a password. Remove it, then try again.")
        pages = max(1, text.count("\f"))
        if len(re.sub(r"\s", "", text)) >= 25 * pages:
            return {"text": fits(text)}
        return scanned(source, Path(folder))


def scanned(source, folder):
    """A PDF without text is a stack of photos. Windows itself can draw the pages."""
    script = Path(__file__).resolve().parent / "windows" / "pdf-pages.ps1"
    if os.name != "nt" or not script.is_file():
        raise CantRead("This PDF is a scan without text. Send its pages as pictures instead.")
    try:
        done = subprocess.run(["powershell", "-NoProfile", "-NonInteractive", "-ExecutionPolicy", "Bypass", "-File", str(script), str(source), str(folder), str(MAX_PAGES)],
                              capture_output=True, timeout=90, stdin=subprocess.DEVNULL, creationflags=NO_WINDOW)
    except subprocess.TimeoutExpired:
        raise CantRead("This PDF took too long to read. Try a smaller one.") from None
    pictures = sorted(folder.glob("page-*.png"))
    if not pictures:
        raise CantRead("This PDF can’t be opened. It may be damaged or have a password.")
    total = int(re.sub(rb"\D", b"", done.stdout) or 0)
    note = f"Only the first {len(pictures)} of {total} pages were read, because it is a scan." if total > len(pictures) else ""
    return {"images": [base64.b64encode(p.read_bytes()).decode() for p in pictures], "note": note}


def office(data):
    """The text of a Word, Excel or PowerPoint file. They are zip files with XML inside."""
    try:
        with zipfile.ZipFile(BytesIO(data)) as z:
            names = z.namelist()

            def xml(name):
                if z.getinfo(name).file_size > 60_000_000:
                    raise CantRead("This file is too big to read.")
                raw = z.read(name)
                if b"<!DOCTYPE" in raw or b"<!ENTITY" in raw:  # real Office files never have these; bombs do
                    raise CantRead("This file can’t be read.")
                return ET.fromstring(raw)

            def tag(e):
                return e.tag.rpartition("}")[2]

            def number(name):
                return int(re.search(r"(\d+)\.xml$", name)[1])

            def paragraphs(root):
                for p in root.iter():
                    if tag(p) == "p":
                        yield "".join((e.text or "") if tag(e) == "t" else "\t" if tag(e) == "tab" else "" for e in p.iter())

            if "word/document.xml" in names:
                return fits("\n".join(paragraphs(xml("word/document.xml"))))
            slides = sorted((n for n in names if re.fullmatch(r"ppt/slides/slide\d+\.xml", n)), key=number)
            if slides:
                return fits("\n\n".join(f"Slide {i}\n" + "\n".join(paragraphs(xml(n))) for i, n in enumerate(slides, 1)))
            sheets = sorted((n for n in names if re.fullmatch(r"xl/worksheets/sheet\d+\.xml", n)), key=number)
            if sheets:
                shared = []
                if "xl/sharedStrings.xml" in names:
                    shared = ["".join(t.text or "" for t in s.iter() if tag(t) == "t") for s in xml("xl/sharedStrings.xml") if tag(s) == "si"]
                titles = [s.get("name") for s in xml("xl/workbook.xml").iter() if tag(s) == "sheet"]
                out = []
                for i, n in enumerate(sheets):
                    out.append(f"Sheet: {titles[i] if i < len(titles) else i + 1}")
                    for row in (r for r in xml(n).iter() if tag(r) == "row"):
                        out.append("\t".join(cell(c, shared, tag) for c in row))
                return fits("\n".join(out))
    except (zipfile.BadZipFile, ET.ParseError, KeyError, RuntimeError, NotImplementedError, ValueError):
        pass
    raise CantRead("This kind of file can’t be read. Try a PDF, a picture, a Word or Excel file, or plain text.")


def cell(c, shared, tag):
    value = next((e.text or "" for e in c if tag(e) == "v"), None)
    if value is None:
        return "".join(t.text or "" for t in c.iter() if tag(t) == "t")
    return shared[int(value)] if c.get("t") == "s" and int(value) < len(shared) else value
