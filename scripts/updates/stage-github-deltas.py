"""Use the names GitHub serves before signing the final Sparkle feed."""
from pathlib import Path
import re
import shutil
import sys
from urllib.parse import quote
import xml.etree.ElementTree as ET


def stage(work, dist, prefix):
    feed = work / 'appcast.xml'
    xml = feed.read_text()
    for delta in work.glob('*.delta'):
        name = delta.name.replace(' ', '.')
        target = dist / name
        if not re.fullmatch(r'[A-Za-z0-9_-][A-Za-z0-9_.-]*\.delta', name) or target.exists():
            raise ValueError('Unsafe or duplicate delta name')
        xml = xml.replace(f'url="{prefix}{quote(delta.name)}"', f'url="{prefix}{name}"')
        shutil.copyfile(delta, target)
    for enclosure in ET.fromstring(xml).findall('.//{*}deltas/enclosure'):
        url = enclosure.attrib['url']
        if url.startswith(prefix):
            name = url[len(prefix):]
            if Path(name).name != name or not name.endswith('.delta') or (dist / name).stat().st_size != int(enclosure.attrib['length']):
                raise ValueError('Mismatched delta in appcast')
    feed.write_text(xml)


if __name__ == '__main__':
    stage(Path(sys.argv[1]), Path(sys.argv[2]), sys.argv[3])
