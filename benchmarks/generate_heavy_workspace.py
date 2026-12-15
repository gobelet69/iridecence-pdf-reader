#!/usr/bin/env python3
"""
Deterministic heavy workspace generator (~8,500+ pages across 300 realistic multi-page PDFs)
to reproduce cold-indexing heap fragmentation & memory peak cleanly without touching ~/Documents/MASTER.
"""
from pathlib import Path
import shutil
import sys
import zlib

ROOT = Path(sys.argv[1]) if len(sys.argv) > 1 else Path("/tmp/iridescence-phase2-heavy-ws")
if ROOT.exists():
    shutil.rmtree(ROOT)
ROOT.mkdir(parents=True, exist_ok=True)


def escape_pdf_text(s: str) -> bytes:
    out = bytearray()
    for ch in s:
        if ch in ("(", ")", "\\"):
            out.extend(b"\\" + ch.encode("latin-1"))
        else:
            code = ord(ch)
            out.append(code if code < 256 else ord("?"))
    return bytes(out)


def build_pdf(path: Path, pages_content: list[bytes], with_image: bool = False) -> None:
    objects: list[bytes] = []

    def add(data: bytes) -> int:
        objects.append(data)
        return len(objects)

    def stream(data: bytes, attrs: bytes = b"") -> bytes:
        return b"<< /Length %d %s >>\nstream\n" % (len(data), attrs) + data + b"\nendstream"

    _ = add(b"<< /Type /Catalog /Pages 2 0 R >>")
    _ = add(b"")  # placeholder for /Pages (id 2)
    font_id = add(b"<< /Type /Font /Subtype /Type1 /BaseFont /Helvetica /Encoding /WinAnsiEncoding >>")

    xobj_dict = b""
    if with_image:
        # 64x64 RGB test image compressed
        raw_img = bytes([(x * 3 + y * 5) % 256 for y in range(64) for x in range(64) for _ in range(3)])
        comp_img = zlib.compress(raw_img)
        img_id = add(stream(comp_img, b"/Type /XObject /Subtype /Image /Width 64 /Height 64 /ColorSpace /DeviceRGB /BitsPerComponent 8 /Filter /FlateDecode"))
        xobj_dict = b"/XObject << /Im0 %d 0 R >> " % img_id

    page_ids: list[int] = []
    for raw in pages_content:
        comp = zlib.compress(raw, level=1)
        cid = add(stream(comp, b"/Filter /FlateDecode"))
        res = b"<< /Font << /F1 %d 0 R >> %s>>" % (font_id, xobj_dict)
        pid = add(
            b"<< /Type /Page /Parent 2 0 R /MediaBox [0 0 612 792] /Resources %s /Contents %d 0 R >>"
            % (res, cid)
        )
        page_ids.append(pid)

    kids = b" ".join(b"%d 0 R" % pid for pid in page_ids)
    objects[1] = b"<< /Type /Pages /Kids [ %s ] /Count %d >>" % (kids, len(page_ids))

    buf = bytearray(b"%PDF-1.4\n%\xe2\xe3\xcf\xd3\n")
    offsets = [0]
    for idx, obj in enumerate(objects, start=1):
        offsets.append(len(buf))
        buf.extend(b"%d 0 obj\n" % idx)
        buf.extend(obj)
        buf.extend(b"\nendobj\n")

    xref_pos = len(buf)
    buf.extend(b"xref\n0 %d\n0000000000 65535 f \n" % (len(objects) + 1))
    for off in offsets[1:]:
        buf.extend(b"%010d 00000 n \n" % off)
    buf.extend(b"trailer\n<< /Size %d /Root 1 0 R >>\nstartxref\n%d\n%%%%EOF\n" % (len(objects) + 1, xref_pos))
    path.parent.mkdir(parents=True, exist_ok=True)
    path.write_bytes(buf)


PARAGRAPHS = [
    "Apple Silicon M2 unified memory bandwidth, cache line alignment, and Mach VM page pressure analysis.",
    "Evaluation des systemes distribues, resume technique, architecture reseau, et cryptanalyse differentielle.",
    "Algorithmic complexity of B-tree indexing, Bloom bitsets, virtual memory fragmentation, and malloc magazines.",
    "Ecole Polytechnique notes on linear algebra, Fourier transforms, eigenvalues, and numerical stability.",
    "Embedded ARM64 NEON SIMD vector loops with branchless UTF-8 case folding and contiguous arena buffers.",
]


def make_page_stream(doc_idx: int, page_idx: int, density_lines: int = 24, with_image: bool = False) -> bytes:
    lines = [b"BT /F1 10 Tf 40 750 Td 14 TL"]
    for li in range(density_lines):
        txt = f"Doc {doc_idx:04d} Page {page_idx:03d} Line {li:02d}: " + PARAGRAPHS[(doc_idx + page_idx + li) % len(PARAGRAPHS)]
        if doc_idx == 299 and page_idx == 0 and li == 0:
            txt += " SENTINEL_HEAVY_TAIL"
        lines.append(b"(" + escape_pdf_text(txt) + b") Tj T*")
    lines.append(b"ET")
    if with_image:
        lines.append(b"q 128 0 0 128 420 50 cm /Im0 Do Q")
    # Vector rule lines so CoreGraphics builds realistic display lists
    lines.append(b"0.7 0.7 0.7 RG 0.5 w 40 735 m 570 735 l S 40 60 m 570 60 l S")
    return b"\n".join(lines)


# Generate 300 PDFs totaling 8,300 dense pages across nested course/project folders:
# - 200 lecture PDFs x 24p = 4,800p
# - 80 textbook PDFs x 40p = 3,200p
# - 20 figure-heavy PDFs x 15p = 300p (with embedded XObject image)
total_pages = 0
for d in range(300):
    folder = ROOT / f"Module_{d % 12:02d}" / f"Topic_{(d // 12) % 5:02d}"
    if d < 200:
        pcount, lines_per_page, has_img = 24, 22, False
        fname = f"Lecture_{d:04d}.pdf"
    elif d < 280:
        pcount, lines_per_page, has_img = 40, 28, False
        fname = f"Textbook_{d:04d}.pdf"
    else:
        pcount, lines_per_page, has_img = 15, 18, True
        fname = f"Diagrams_{d:04d}.pdf"
    pages = [make_page_stream(d, p, lines_per_page, with_image=has_img) for p in range(pcount)]
    build_pdf(folder / fname, pages, with_image=has_img)
    total_pages += pcount

print(f"Generated heavy synthetic workspace in {ROOT}: 300 PDFs, {total_pages} pages")