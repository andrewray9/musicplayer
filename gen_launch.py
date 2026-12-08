# Writes a black launch image so the app fills the iPhone 6 Plus screen.
import zlib, struct
w, h = 1242, 2208
raw = b''.join(b'\x00' + b'\x00\x00\x00' * w for _ in range(h))
def ch(t, d):
    return struct.pack('>I', len(d)) + t + d + struct.pack('>I', zlib.crc32(t + d) & 0xffffffff)
png = (b'\x89PNG\r\n\x1a\n' + ch(b'IHDR', struct.pack('>IIBBBBB', w, h, 8, 2, 0, 0, 0))
       + ch(b'IDAT', zlib.compress(raw)) + ch(b'IEND', b''))
open('Resources/Default-736h@3x.png', 'wb').write(png)
