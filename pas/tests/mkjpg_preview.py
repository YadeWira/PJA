#!/usr/bin/env python3
# JPEGs with a camera's previews in them, as cameras write them, for
# pja preview (tests/cli.sh, tests/test_preview.pas): an EXIF thumbnail
# (IFD1's JPEGInterchangeFormat) and an MPF large thumbnail after the
# image's EOI, made of tests/jpg's files. Beside each, NAME.want: the
# preview pja preview has to give (absent: none).
# usage: mkjpg_preview.py <tests/jpg> <out dir>
import os, struct, sys

src, out = sys.argv[1], sys.argv[2]
os.makedirs(out, exist_ok=True)
rd = lambda n: open(os.path.join(src, n), 'rb').read()
main, thumb, prev = rd('baseline_color.jpg'), rd('grayscale.jpg'), rd('baseline_444.jpg')

def exif(thumb, le=True, pad=0):
    """APP1: Exif, IFD0 without entries, IFD1 with the thumbnail's offset and
    length (pad: a length that counts bytes past its EOI, as some cameras do)"""
    e = '<' if le else '>'
    tiff = (b'II' if le else b'MM') + struct.pack(e + 'HI', 42, 8)
    ifd0 = struct.pack(e + 'H', 0) + struct.pack(e + 'I', 8 + 6)       # no entries, next: IFD1
    at = 8 + 6 + 2 + 2 * 12 + 4                                         # the thumbnail, after IFD1
    ifd1 = struct.pack(e + 'H', 2)
    ifd1 += struct.pack(e + 'HHII', 0x0201, 4, 1, at)
    ifd1 += struct.pack(e + 'HHII', 0x0202, 4, 1, len(thumb) + pad)
    ifd1 += struct.pack(e + 'I', 0)
    body = b'Exif\0\0' + tiff + ifd0 + ifd1 + thumb + b'\0' * pad
    return b'\xff\xe1' + struct.pack('>H', len(body) + 2) + body

def mpf(entries, le=True):
    """APP2: MPF with its MP entries (type, size, offset from the TIFF header)"""
    e = '<' if le else '>'
    n = len(entries)
    tiff = (b'II' if le else b'MM') + struct.pack(e + 'HI', 42, 8)
    at = 8 + 2 + 3 * 12 + 4
    ifd = struct.pack(e + 'H', 3)
    ifd += struct.pack(e + 'HHI', 0xB000, 7, 4) + b'0100'
    ifd += struct.pack(e + 'HHII', 0xB001, 4, 1, n)
    ifd += struct.pack(e + 'HHII', 0xB002, 7, 16 * n, at)
    ifd += struct.pack(e + 'I', 0)
    ent = b''.join(struct.pack(e + 'IIIHH', t, s, o, 0, 0) for t, s, o in entries)
    body = b'MPF\0' + tiff + ifd + ent
    return b'\xff\xe2' + struct.pack('>H', len(body) + 2) + body

def with_mpf(head, after, kind, le=True):
    """main's SOI, head's segments, an MPF segment, the rest of main, then
    after; the MPF entries point at main and at after"""
    for _ in range(2):   # the second time with the real sizes
        seg = mpf([(0x030000, 0, 0), (kind, len(after), 0)], le)
        at = 2 + len(head) + 4 + 4          # the MPF's TIFF header in the file
        total = 2 + len(head) + len(seg) + len(main) - 2
        seg = mpf([(0x030000, total, 0), (kind, len(after), total - at)], le)
    return main[:2] + head + seg + main[2:] + after

def put(name, data, want=None):
    open(os.path.join(out, name), 'wb').write(data)
    w = os.path.join(out, name + '.want')
    if want is not None: open(w, 'wb').write(want)
    elif os.path.exists(w): os.remove(w)

# both: the MPF preview is the larger
put('preview_both.jpg', with_mpf(exif(thumb), prev, 0x010001), prev)
# the EXIF thumbnail only, little- and big-endian, its length padded
put('preview_exif.jpg', main[:2] + exif(thumb, True, 5) + main[2:], thumb)
put('preview_exif_mm.jpg', main[:2] + exif(thumb, False) + main[2:], thumb)
# a full-HD MPF thumbnail, big-endian MPF, no EXIF
put('preview_mpf_hd.jpg', with_mpf(b'', prev, 0x010002, False), prev)
# a gain map (type 0) and a stereo view: not previews
put('preview_gainmap.jpg', with_mpf(b'', thumb, 0x000000))
put('preview_stereo.jpg', with_mpf(b'', prev, 0x020002))
