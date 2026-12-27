import struct
import tempfile
from pathlib import Path
import unittest
import zlib
from check_screenshot_content import nonblank


def png(width, height, ink):
    def chunk(kind, body):
        return struct.pack('>I',len(body))+kind+body+struct.pack('>I',zlib.crc32(kind+body)&0xffffffff)
    rows = bytearray()
    for y in range(height):
        rows.append(0)
        for x in range(width):
            value = 40 if ink(x,y) else 255
            rows.extend((value,value,value,255))
    return b'\x89PNG\r\n\x1a\n'+chunk(b'IHDR',struct.pack('>IIBBBBB',width,height,8,6,0,0,0))+chunk(b'IDAT',zlib.compress(rows))+chunk(b'IEND',b'')

class ScreenshotTests(unittest.TestCase):
    def testWhiteLaunchSurfaceAndStatusBarOnlyRefuse(self):
        with tempfile.TemporaryDirectory() as d:
            p=Path(d)/'screen.png'
            for ink in [lambda x,y:False, lambda x,y:y<8]:
                p.write_bytes(png(100,200,ink)); self.assertFalse(nonblank(p))
    def testRealAppAreaContentPasses(self):
        with tempfile.TemporaryDirectory() as d:
            p=Path(d)/'screen.png';p.write_bytes(png(100,200,lambda x,y:20<x<80 and 80<y<120))
            self.assertTrue(nonblank(p))

if __name__ == '__main__':unittest.main()
