"""Resolve only the public signature verifier used by existing installations."""
from hashlib import sha256
from pathlib import Path
from zipfile import ZipFile
import sys

package=Path(sys.argv[1])
assert package.is_file() and package.stat().st_size==10633451
assert sha256(package.read_bytes()).hexdigest()=='b96ace1c4448b1d6c9683d8e6af1beb48456130def6c8b58f75c318c7da60322'
with ZipFile(package) as archive:
    data=archive.read('ATTA-AI-IPTV-desktop/desktop/activation/lease.cjs').decode()
# The signature verifier is public. No JS is loaded or executed.
start=data.index('-----BEGIN PUBLIC'+' KEY-----')
end=data.index('-----END PUBLIC'+' KEY-----',start)+len('-----END PUBLIC KEY-----')
pem=data[start:end].replace('\\n','\n').replace('\r','')
assert sha256(pem.encode()).hexdigest()=='eb11c067c65dfca532b9808d7311083ee217316b29eeff838830efd1ae2a379d'
source=Path(__file__).resolve().parents[1]/'Player'/'PlayerAPI.swift'
text=source.read_text('utf-8')
marker='    ATTA_LICENSE_VERIFIER'
assert text.count(marker)==1 and __debug__
ready=text.replace(marker,'\n'.join('    '+line for line in pem.splitlines()))
assert sha256(ready.encode()).hexdigest()=='687e7420d05672ffef4ef7c42a96e0fc5a554ec0d245f033f4bf49b88f55e038'
source.write_bytes(ready.encode())
