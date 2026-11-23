"""Refuse a blank simulator screenshot, ignoring the system status bar.

Standard-library PNG decoder for simulator 8-bit RGB/RGBA images. This is a
capture-readiness guard, not visual approval: actual pixels still need inspection.
"""
import struct
import sys
import zlib


def nonblank(path):
    with open(path, 'rb') as stream:
        raw = stream.read()
    if not raw.startswith(b'\x89PNG\r\n\x1a\n'):
        raise ValueError('not PNG')
    offset, compressed = 8, bytearray()
    width = height = channels = None
    while offset + 12 <= len(raw):
        size = struct.unpack('>I', raw[offset:offset+4])[0]
        kind = raw[offset+4:offset+8]
        body = raw[offset+8:offset+8+size]
        if kind == b'IHDR':
            width,height,depth,color,compression,filtering,interlace = struct.unpack('>IIBBBBB',body)
            if depth != 8 or color not in (2,6) or interlace != 0 or width*height > 20_000_000:
                raise ValueError('unsupported PNG')
            channels = 3 if color == 2 else 4
        if kind == b'IDAT': compressed.extend(body)
        offset += size+12
        if kind == b'IEND': break
    if not width or not channels: raise ValueError('missing PNG header')
    pixels = zlib.decompress(compressed)
    stride = width*channels
    if len(pixels) != (stride+1)*height: raise ValueError('PNG size mismatch')
    previous = bytearray(stride)
    colored = total = 0
    for y in range(height):
        start = y*(stride+1)
        mode = pixels[start]
        row = bytearray(pixels[start+1:start+1+stride])
        for x in range(stride):
            a = row[x-channels] if x >= channels else 0
            b = previous[x]
            c = previous[x-channels] if x >= channels else 0
            if mode == 1: predictor = a
            elif mode == 2: predictor = b
            elif mode == 3: predictor = (a+b)//2
            elif mode == 4:
                p=a+b-c; pa,pb,pc=abs(p-a),abs(p-b),abs(p-c)
                predictor = a if pa<=pb and pa<=pc else b if pb<=pc else c
            elif mode == 0: predictor = 0
            else: raise ValueError('invalid PNG filter')
            row[x] = (row[x]+predictor)&255
        if height//10 <= y < height*9//10:
            for x in range(0,stride,channels):
                r,g,b = row[x:x+3]
                # Flat white/background does not count. Text, illustrations,
                # colored buttons and system navigation do.
                if min(r,g,b) < 190: colored += 1
                total += 1
        previous = row
    return colored/max(total,1) > 0.005

if __name__ == '__main__':
    if not nonblank(sys.argv[1]):
        raise SystemExit('SCREENSHOT_BLANK_WAIT_OR_FAIL')
    print('Screenshot has app-area content; visual inspection still required')
