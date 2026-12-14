from pathlib import Path
import shutil
import sys
import zlib

root = Path(sys.argv[1])
root.mkdir(parents=True, exist_ok=True)

def pdf(path, count, scanned=False, word="ReaderFixture"):
    objects = []
    def add(data):
        objects.append(data)
        return len(objects)
    def stream(data, attributes=b""):
        return b"<< /Length %d " % len(data) + attributes + b" >>\nstream\n" + data + b"\nendstream"
    add(b"<< /Type /Catalog /Pages 2 0 R >>")
    add(b"")
    add(b"<< /Type /Font /Subtype /Type1 /BaseFont /Helvetica >>")
    if scanned:
        # A raster-only page with an embedded monochrome pattern.
        pixels = bytes(45 if y % 42 < 3 and 90 < x < 820 else 250
                       for y in range(1200) for x in range(900))
        add(stream(zlib.compress(pixels), b"/Type /XObject /Subtype /Image /Width 900 /Height 1200 /BitsPerComponent 8 /ColorSpace /DeviceGray /Filter /FlateDecode"))
    pages = []
    for i in range(count):
        content = (b"q 540 0 0 720 36 36 cm /Im0 Do Q" if scanned else
                   f"BT /F1 18 Tf 40 720 Td ({word} page {i+1}) Tj ET".encode())
        ref = add(stream(content))
        resources = "/XObject << /Im0 4 0 R >>" if scanned else "/Font << /F1 3 0 R >>"
        pages.append(add(f"<< /Type /Page /Parent 2 0 R /MediaBox [0 0 612 792] /Resources << {resources} >> /Contents {ref} 0 R >>".encode()))
    kids = " ".join(f"{page} 0 R" for page in pages)
    objects[1] = f"<< /Type /Pages /Count {count} /Kids [{kids}] >>".encode()
    data = bytearray(b"%PDF-1.4\n")
    offsets = []
    for i, obj in enumerate(objects, 1):
        offsets.append(len(data))
        data.extend(f"{i} 0 obj\n".encode() + obj + b"\nendobj\n")
    xref = len(data)
    data.extend(f"xref\n0 {len(objects)+1}\n0000000000 65535 f \n".encode())
    for offset in offsets:
        data.extend(f"{offset:010d} 00000 n \n".encode())
    data.extend(f"trailer << /Size {len(objects)+1} /Root 1 0 R >>\nstartxref\n{xref}\n%%EOF\n".encode())
    path.write_bytes(data)

pdf(root / "one.pdf", 1)
for count in (100, 500, 1000):
    pdf(root / f"text-{count}.pdf", count)
    pdf(root / f"scan-{count}.pdf", count, scanned=True)
workspace = root / "index-a"
workspace.mkdir(exist_ok=True)
for i in range(2900):
    shutil.copyfile(root / "one.pdf", workspace / f"doc-{i:04d}.pdf")
shutil.copyfile(root / "text-1000.pdf", workspace / "large-text.pdf")
shutil.copyfile(root / "scan-1000.pdf", workspace / "large-scan.pdf")
(workspace / "corrupt.pdf").write_bytes(b"not a PDF")
other = root / "index-b"
other.mkdir(exist_ok=True)
pdf(other / "only.pdf", 1, word="OtherWorkspace")

for name in ("cycles-a", "cycles-b"):
    folder = root / name
    folder.mkdir(exist_ok=True)
    shutil.copyfile(root / "scan-100.pdf", folder / "scan-100.pdf")
tabs = root / "tabs"
tabs.mkdir(exist_ok=True)
for i in range(7):
    shutil.copyfile(root / "one.pdf", tabs / f"{i + 1} - Reader benchmark long synthetic title.pdf")
