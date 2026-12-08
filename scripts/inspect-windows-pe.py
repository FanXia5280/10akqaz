"""Inspect the built PE without running it; requires Python standard library only."""
from pathlib import Path
import hashlib
import struct
import sys

root = Path(__file__).resolve().parents[1]
path = Path(sys.argv[1]) if len(sys.argv) > 1 else root / 'dist/GlassDrop.exe'
data = path.read_bytes()
assert data[:2] == b'MZ'
pe = struct.unpack_from('<I', data, 0x3C)[0]
assert data[pe:pe+4] == b'PE\0\0'
machine, count = struct.unpack_from('<HH', data, pe+4)
assert machine == 0x8664, 'Expected Windows x64 binary'
optional = pe + 24
optional_size = struct.unpack_from('<H', data, pe+20)[0]
assert struct.unpack_from('<H', data, optional)[0] == 0x20B
assert struct.unpack_from('<H', data, optional+68)[0] == 2, 'Expected Windows GUI subsystem'
sections = optional + optional_size

def offset(rva):
    for i in range(count):
        pos = sections + i*40
        size, address, raw_size, raw_offset = struct.unpack_from('<IIII', data, pos+8)
        if address <= rva < address + max(size, raw_size):
            return raw_offset + rva - address
    raise ValueError(f'RVA outside PE sections: {rva}')

def c_string(rva):
    pos = offset(rva)
    return data[pos:data.index(b'\0', pos)].decode('ascii')

imports = []
import_rva = struct.unpack_from('<I', data, optional+120)[0]
if import_rva:
    pos = offset(import_rva)
    while any(data[pos:pos+20]):
        name_rva = struct.unpack_from('<I', data, pos+12)[0]
        imports.append(c_string(name_rva))
        pos += 20
for name in imports:
    assert not any(s in name.lower() for s in ('libstdc++', 'libgcc', 'libwinpthread', 'vcruntime', 'msvcp', 'libssl', 'libcrypto', 'qt')), name
print('PASS: Windows x64 GUI executable')
print('DLL imports:', ', '.join(sorted(imports)))
print('PASS: no external C++, Qt, OpenSSL or WinPthreads DLL dependency')
print('Size:', len(data), 'bytes')
print('SHA-256:', hashlib.sha256(data).hexdigest())
