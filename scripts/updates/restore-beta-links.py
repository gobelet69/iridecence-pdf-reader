from pathlib import Path
import sys, hashlib
file=Path(sys.argv[1])
feed=file.read_bytes()
assert hashlib.sha256(feed).hexdigest()=='0595dfc2266ccee259235d2408a9f92481215d5a2620a9cb21dc82e64bf764ff'
for version in ('1','2'):
    old=f'v3.0.0-beta.3/Iridescence-PDF-Reader-v3.0.0-beta.{version}-macOS-arm64.zip'.encode()
    assert feed.count(old)==1
    feed=feed.replace(old,old.replace(b'beta.3/',f'beta.{version}/'.encode()))
    prefix=f'v3.0.0-beta.{version}/Iridecence%20PDF%20Reader300002{version}-'.encode()
    assert feed.count(prefix)==2
    feed=feed.replace(prefix,prefix.replace(b'%20',b'.'))
file.write_bytes(feed)
