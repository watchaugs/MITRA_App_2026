"""Check an Android APK or AAB for 16 KB page-size support.

Usage:   python check_16kb.py path\\to\\app-release.apk
For each 64-bit native library (.so) it reports:
  - ELF alignment of its LOAD segments (must be at least 16 KB = 0x4000)
  - for APKs: whether the file is stored uncompressed at a 16 KB-aligned offset
Needs only Python (no pip, no Android SDK).
"""
import struct
import sys
import zipfile

PAGE = 0x4000  # 16 KB


def elf_load_alignments(data):
    """Return the p_align values of the PT_LOAD segments of a 64-bit ELF file."""
    if data[:4] != b'\x7fELF' or data[4] != 2:   # 2 = 64-bit
        return None
    end = '<' if data[5] == 1 else '>'
    e_phoff = struct.unpack_from(end + 'Q', data, 0x20)[0]
    e_phentsize, e_phnum = struct.unpack_from(end + 'HH', data, 0x36)
    aligns = []
    for i in range(e_phnum):
        off = e_phoff + i * e_phentsize
        p_type = struct.unpack_from(end + 'I', data, off)[0]
        if p_type == 1:                            # PT_LOAD
            aligns.append(struct.unpack_from(end + 'Q', data, off + 0x30)[0])
    return aligns


def zip_data_offset(zf, info):
    """Offset of the file's data inside the zip (after its local header)."""
    zf.fp.seek(info.header_offset)
    hdr = zf.fp.read(30)
    name_len, extra_len = struct.unpack_from('<HH', hdr, 26)
    return info.header_offset + 30 + name_len + extra_len


def main(path):
    is_apk = path.lower().endswith('.apk')
    bad, good = [], []
    with zipfile.ZipFile(path) as zf:
        libs = [i for i in zf.infolist() if i.filename.endswith('.so')
                and ('arm64-v8a' in i.filename or 'x86_64' in i.filename)]
        if not libs:
            print('No 64-bit native libraries found — nothing to check (the app is 16 KB ready).')
            return 0
        for info in sorted(libs, key=lambda x: x.filename):
            aligns = elf_load_alignments(zf.read(info))
            problems = []
            if aligns is None:
                problems.append('not a 64-bit ELF file')
            elif min(aligns) < PAGE:
                problems.append(f'built for {min(aligns) // 1024} KB pages (needs a 16 KB build)')
            if is_apk and info.compress_type == zipfile.ZIP_STORED and zip_data_offset(zf, info) % PAGE:
                problems.append('stored at a non-16 KB offset in the APK (packaging)')
            (bad if problems else good).append((info.filename, problems))
    for name, _ in good:
        print(f'  OK    {name}')
    for name, problems in bad:
        print(f'  FAIL  {name}: ' + '; '.join(problems))
    print()
    if bad:
        print(f'{len(bad)} of {len(bad) + len(good)} libraries are NOT 16 KB ready. '
              'The FAIL lines show which library to update.')
        return 1
    print(f'All {len(good)} libraries are 16 KB ready.')
    return 0


if __name__ == '__main__':
    if len(sys.argv) != 2:
        print(__doc__)
        sys.exit(2)
    sys.exit(main(sys.argv[1]))
