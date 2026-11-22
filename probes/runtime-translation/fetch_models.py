import ctypes
import ctypes.util
import hashlib
import json
from pathlib import Path
import sys
import urllib.request

base=Path(__file__).resolve().parent
out=Path(sys.argv[1]).resolve() if len(sys.argv)>1 else base/'models'
out.mkdir(parents=True,exist_ok=True)
libname=ctypes.util.find_library('zstd')
if not libname:
    raise SystemExit('libzstd is required; install zstd before fetching models')
z=ctypes.CDLL(libname)
z.ZSTD_decompress.argtypes=[ctypes.c_void_p,ctypes.c_size_t,ctypes.c_void_p,ctypes.c_size_t]
z.ZSTD_decompress.restype=ctypes.c_size_t
z.ZSTD_isError.argtypes=[ctypes.c_size_t]
z.ZSTD_isError.restype=ctypes.c_uint
for row in json.loads((base/'model-manifest.json').read_text()):
    # The manifest is an immutable, hash-bound research fixture, not a registry
    # update mechanism. Never use a server-supplied filename as a local path.
    name=row['name']
    if Path(name).name!=name or not row['url'].startswith('https://firefox-settings-attachments.cdn.mozilla.net/'):
        raise SystemExit('invalid manifest entry')
    with urllib.request.urlopen(row['url'],timeout=60) as response:
        data=response.read(row['compressed_size']+1)
    if len(data)!=row['compressed_size'] or hashlib.sha256(data).hexdigest()!=row['compressed_sha256']:
        raise SystemExit('compressed integrity mismatch')
    dest=ctypes.create_string_buffer(row['decompressed_size'])
    src=ctypes.create_string_buffer(data)
    size=z.ZSTD_decompress(dest,len(dest),src,len(data))
    if z.ZSTD_isError(size) or size!=row['decompressed_size']:
        raise SystemExit('decompression failed or size mismatch')
    result=dest.raw[:size]
    if hashlib.sha256(result).hexdigest()!=row['decompressed_sha256']:
        raise SystemExit('decompressed integrity mismatch')
    (out/name).write_bytes(result)
    print(name,size,'verified')
