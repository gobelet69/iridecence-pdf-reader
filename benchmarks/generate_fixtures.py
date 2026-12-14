#!/usr/bin/env python3
"""
Deterministic synthetic PDF & workspace fixture generator for Iridescence Reader Extreme.
Generates isolated test fixtures in the requested output directory without touching
any user files, original repo, or ~/Documents/MASTER.
"""
from pathlib import Path
import os
import shutil
import sys
import zlib

ROOT = Path(sys.argv[1]) if len(sys.argv) > 1 else Path("/tmp/iridescence-extreme-fixtures")
if ROOT.exists():
    shutil.rmtree(ROOT)
ROOT.mkdir(parents=True, exist_ok=True)


def escape_pdf_text(s: str) -> bytes:
    # For WinAnsi/Latin1 Type1 Helvetica synthetic tests
    out = bytearray()
    for ch in s:
        if ch in ("(", ")", "\\"):
            out.extend(b"\\" + ch.encode("latin-1"))
        else:
            code = ord(ch)
            if code < 256:
                out.append(code)
            else:
                out.extend(b"?")
    return bytes(out)


def build_pdf(
    path: Path,
    pages_content: list[bytes],
    page_boxes: list[tuple[float, float, float, float]] | None = None,
    rotations: list[int] | None = None,
    xobjects: dict[str, bytes] | None = None,
    add_outline: bool = False,
    add_annotations: bool = False,
    encrypt_stub: bool = False,
) -> None:
    objects: list[bytes] = []

    def add(data: bytes) -> int:
        objects.append(data)
        return len(objects)

    def stream(data: bytes, attrs: bytes = b"") -> bytes:
        return b"<< /Length %d %s >>\nstream\n" % (len(data), attrs) + data + b"\nendstream"

    catalog_id = add(b"<< /Type /Catalog /Pages 2 0 R >>")
    assert catalog_id == 1
    pages_id = add(b"")  # placeholder 2
    assert pages_id == 2
    font_id = add(b"<< /Type /Font /Subtype /Type1 /BaseFont /Helvetica /Encoding /WinAnsiEncoding >>")

    xobj_refs: dict[str, int] = {}
    if xobjects:
        for name, data in xobjects.items():
            xobj_refs[name] = add(data)

    xobj_dict = ""
    if xobj_refs:
        entries = " ".join(f"/{k} {v} 0 R" for k, v in xobj_refs.items())
        xobj_dict = f"/XObject << {entries} >>"

    page_ids: list[int] = []
    for idx, content in enumerate(pages_content):
        c_id = add(stream(content))
        box = page_boxes[idx] if page_boxes and idx < len(page_boxes) else (0, 0, 612, 792)
        rot = rotations[idx] if rotations and idx < len(rotations) else 0
        annot_entry = ""
        if add_annotations and idx == 0:
            ann_id = add(
                b"<< /Type /Annot /Subtype /Text /Rect [60 680 84 704] /Contents (Synthetic Reviewer Note) /C [1 0.9 0.2] >>"
            )
            annot_entry = f"/Annots [{ann_id} 0 R]"
        res_str = f"/Font << /F1 {font_id} 0 R >> {xobj_dict}".strip()
        rot_str = f"/Rotate {rot}" if rot else ""
        page_dict = (
            f"<< /Type /Page /Parent 2 0 R /MediaBox [{box[0]} {box[1]} {box[2]} {box[3]}] "
            f"{rot_str} /Resources << {res_str} >> /Contents {c_id} 0 R {annot_entry} >>"
        ).encode("ascii")
        page_ids.append(add(page_dict))

    kids = " ".join(f"{pid} 0 R" for pid in page_ids)
    objects[1] = f"<< /Type /Pages /Count {len(page_ids)} /Kids [{kids}] >>".encode("ascii")

    if add_outline and page_ids:
        outline_root_id = len(objects) + 1
        item1_id = outline_root_id + 1
        item2_id = outline_root_id + 2
        last_page = page_ids[min(len(page_ids) - 1, 1)]
        objects.append(
            f"<< /Type /Outlines /First {item1_id} 0 R /Last {item2_id} 0 R /Count 2 >>".encode("ascii")
        )
        objects.append(
            f"<< /Title (Section 1 Introduction) /Parent {outline_root_id} 0 R /Next {item2_id} 0 R /Dest [{page_ids[0]} 0 R /XYZ 0 792 0] >>".encode("ascii")
        )
        objects.append(
            f"<< /Title (Section 2 Analysis) /Parent {outline_root_id} 0 R /Prev {item1_id} 0 R /Dest [{last_page} 0 R /XYZ 0 792 0] >>".encode("ascii")
        )
        objects[0] = f"<< /Type /Catalog /Pages 2 0 R /Outlines {outline_root_id} 0 R >>".encode("ascii")

    encrypt_ref = ""
    if encrypt_stub:
        # Standard Revision 2 minimal encrypted dictionary marker so PDFKit detects isEncrypted / isLocked
        enc_id = add(b"<< /Filter /Standard /V 1 /R 2 /O <00112233445566778899AABBCCDDEEFF00112233445566778899AABBCCDDEEFF> /U <FFEEDDCCBBAA99887766554433221100FFEEDDCCBBAA99887766554433221100> /P -4 >>")
        encrypt_ref = f" /Encrypt {enc_id} 0 R /ID [<0123456789ABCDEF> <0123456789ABCDEF>]"

    data = bytearray(b"%PDF-1.4\n")
    offsets: list[int] = []
    for i, obj in enumerate(objects, 1):
        offsets.append(len(data))
        data.extend(f"{i} 0 obj\n".encode("ascii") + obj + b"\nendobj\n")
    xref = len(data)
    data.extend(f"xref\n0 {len(objects)+1}\n0000000000 65535 f \n".encode("ascii"))
    for off in offsets:
        data.extend(f"{off:010d} 00000 n \n".encode("ascii"))
    data.extend(
        f"trailer << /Size {len(objects)+1} /Root 1 0 R{encrypt_ref} >>\nstartxref\n{xref}\n%%EOF\n".encode("ascii")
    )
    path.parent.mkdir(parents=True, exist_ok=True)
    path.write_bytes(data)


def text_page(lines: list[str]) -> bytes:
    cmds = ["BT /F1 12 Tf 48 740 Td 16 TL"]
    for line in lines:
        cmds.append(b"(" + escape_pdf_text(line) + b") Tj T*")
    cmds.append("ET")
    out = []
    for c in cmds:
        out.append(c.encode("ascii") if isinstance(c, str) else c)
    return b"\n".join(out)


def main() -> None:
    pdfs_dir = ROOT / "pdfs"
    pdfs_dir.mkdir(parents=True, exist_ok=True)

    # 1. Small (5p), 100p, 500p, 1000p, 2500p
    for count in (5, 100, 500, 1000, 2500):
        pages = [
            text_page([
                f"Iridescence Extreme Benchmark Page {i+1} of {count}",
                "Cryptanalysis differential protocol verification latency throughput",
                f"Section token_{i % 37} document_page_{i+1}",
            ])
            for i in range(count)
        ]
        build_pdf(pdfs_dir / f"text_{count}p.pdf", pages, add_outline=(count <= 500), add_annotations=(count == 5))

    # 2. Vector-heavy PDF (50 pages with dense geometric grid & Bezier curves)
    vec_lines = [b"0.4 w 0.2 0.3 0.7 RG"]
    for x in range(40, 560, 14):
        vec_lines.append(f"{x} 40 m {x} 740 l S".encode("ascii"))
    for y in range(40, 740, 14):
        vec_lines.append(f"40 {y} m 560 {y} l S".encode("ascii"))
    for k in range(20):
        vec_lines.append(f"50 {60+k*25} m 200 {180+k*15} 400 {80+k*20} 550 {120+k*22} c S".encode("ascii"))
    vec_stream = b"\n".join(vec_lines)
    build_pdf(pdfs_dir / "vector_50p.pdf", [vec_stream] * 50)

    # 3. Image-heavy PDF (20 pages with embedded compressed RGB image XObject)
    w, h = 640, 480
    img_raw = bytearray()
    for y in range(h):
        for x in range(w):
            img_raw.extend(((x ^ y) & 0xFF, (x * 2) & 0xFF, (y * 3) & 0xFF))
    comp_img = zlib.compress(bytes(img_raw))
    img_xobj = (
        b"<< /Length %d /Type /XObject /Subtype /Image /Width %d /Height %d /BitsPerComponent 8 /ColorSpace /DeviceRGB /Filter /FlateDecode >>\nstream\n"
        % (len(comp_img), w, h)
        + comp_img
        + b"\nendstream"
    )
    build_pdf(pdfs_dir / "images_20p.pdf", [b"q 500 0 0 375 56 200 cm /Im0 Do Q"] * 20, xobjects={"Im0": img_xobj})

    # 4. Scanned monochrome PDF (50 pages)
    sw, sh = 900, 1200
    scan_px = bytes(40 if y % 42 < 3 and 80 < x < 820 else 250 for y in range(sh) for x in range(sw))
    comp_scan = zlib.compress(scan_px)
    scan_xobj = (
        b"<< /Length %d /Type /XObject /Subtype /Image /Width %d /Height %d /BitsPerComponent 8 /ColorSpace /DeviceGray /Filter /FlateDecode >>\nstream\n"
        % (len(comp_scan), sw, sh)
        + comp_scan
        + b"\nendstream"
    )
    build_pdf(pdfs_dir / "scanned_50p.pdf", [b"q 540 0 0 720 36 36 cm /Im0 Do Q"] * 50, xobjects={"Im0": scan_xobj})

    # 5. Protected / Corrupted / Truncated PDFs
    build_pdf(pdfs_dir / "protected_stub.pdf", [text_page(["Protected Content"])], encrypt_stub=True)
    (pdfs_dir / "corrupt_header.pdf").write_bytes(b"NOT_A_PDF_HEADER_12345")
    full_bytes = (pdfs_dir / "text_5p.pdf").read_bytes()
    (pdfs_dir / "corrupt_truncated.pdf").write_bytes(full_bytes[: len(full_bytes) // 2])

    # 6. Mixed orientations & dimensions
    boxes = [(0, 0, 612, 792), (0, 0, 792, 612), (0, 0, 595, 842), (0, 0, 1224, 1584)]
    rots = [0, 90, 180, 270]
    build_pdf(
        pdfs_dir / "mixed_geometry_4p.pdf",
        [text_page([f"Orientation page {i+1}"]) for i in range(4)],
        page_boxes=boxes,
        rotations=rots,
    )

    # 7. Unicode Latin-1 accented PDF (UTF-8 full Unicode is also tested directly via Swift/CoreGraphics)
    uni_pages = [
        text_page([
            "Café résumé naïve façade œuvre château élève",
            "Übergröße Straße München Zürich Genève",
            "Évaluation différentielle des algorithmes rapides",
        ])
    ]
    build_pdf(pdfs_dir / "unicode_latin.pdf", uni_pages)

    # 8. Workspaces of 10, 100, 1000, 5000, 10000 PDFs using hardlinks to keep disk/RAM fast and realistic
    # Distribute across nested folders so filesystem scanner & Command Palette handle real directory trees
    base_docs = []
    for k in range(10):
        p = ROOT / "_pool" / f"pool_{k}.pdf"
        build_pdf(
            p,
            [
                text_page([
                    f"Pool Document {k} - Iridescence Extreme Corpus",
                    f"Topic keyword_{k} café protocole cryptanalyse système",
                    "Performance evaluation memory footprint Apple Silicon M2",
                ])
            ],
        )
        base_docs.append(p)

    for size in (10, 100, 1000, 5000, 10000):
        ws = ROOT / f"workspace_{size}"
        ws.mkdir(parents=True, exist_ok=True)
        subdirs = 1 if size <= 10 else (5 if size <= 100 else (20 if size <= 1000 else 50))
        for d in range(subdirs):
            (ws / f"folder_{d:02d}").mkdir(exist_ok=True)
        for i in range(size):
            sub = ws / f"folder_{i % subdirs:02d}"
            target = sub / f"paper_{i:05d}_protocol.pdf"
            os.link(base_docs[i % len(base_docs)], target)

    # 9. Edge-case workspaces: deep tree (>25 levels), symlink cycles, iCloud placeholders
    deep = ROOT / "workspace_edge"
    cur = deep
    for lvl in range(30):
        cur = cur / f"lvl_{lvl:02d}"
        cur.mkdir(parents=True, exist_ok=True)
        if lvl in (0, 5, 24, 26, 29):
            shutil.copyfile(base_docs[0], cur / f"depth_{lvl}.pdf")

    # Symlink cycle + valid linked folder
    cyc_a = ROOT / "workspace_cycles" / "a"
    cyc_b = ROOT / "workspace_cycles" / "b"
    cyc_a.mkdir(parents=True, exist_ok=True)
    cyc_b.mkdir(parents=True, exist_ok=True)
    shutil.copyfile(base_docs[1], cyc_a / "alpha.pdf")
    shutil.copyfile(base_docs[2], cyc_b / "beta.pdf")
    os.symlink(cyc_b, cyc_a / "link_to_b")
    os.symlink(cyc_a, cyc_b / "link_to_a")

    # Simulated iCloud placeholders
    ic_ws = ROOT / "workspace_icloud"
    ic_ws.mkdir(parents=True, exist_ok=True)
    shutil.copyfile(base_docs[0], ic_ws / "local_paper.pdf")
    (ic_ws / ".cloud_only_paper.pdf.icloud").write_bytes(b"bplist00placeholder")
    # Coexisting placeholder + materialized file
    shutil.copyfile(base_docs[1], ic_ws / "synced_paper.pdf")
    (ic_ws / ".synced_paper.pdf.icloud").write_bytes(b"bplist00placeholder")

    print(f"Generated Extreme synthetic fixture suite in {ROOT}")


if __name__ == "__main__":
    main()
