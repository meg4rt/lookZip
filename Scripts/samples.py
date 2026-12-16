#!/usr/bin/env python3
import sys, os, struct, zlib, zipfile, tempfile, pathlib
# Generate stored directory-heavy ZIPs without keeping a million ZipInfo objects in memory.
for count in map(int,sys.argv[1:]):
    path=pathlib.Path('.build')/f'catalog-{count}.zip'
    with tempfile.TemporaryFile() as catalog, path.open('wb') as out:
        for i in range(count):
            name=f'folder-{i//1000}/item-{i:07}.txt'.encode()
            catalog.write(struct.pack('<4s6H3L5H2L',b'PK\1\2',20,20,0,0,0,33,0,0,0,len(name),0,0,0,0,0,out.tell())+name)
            out.write(struct.pack('<4s5H3L2H',b'PK\3\4',20,0,0,0,33,0,0,0,len(name),0)+name)
        start=out.tell();size=catalog.tell();catalog.seek(0)
        while block:=catalog.read(1024**2):out.write(block)
        if count>=65535:
            out.write(struct.pack('<4sQ2H2L4Q',b'PK\6\6',44,45,45,0,0,count,count,size,start))
            out.write(struct.pack('<4sLQL',b'PK\6\7',0,start+size,1))
        out.write(struct.pack('<4s4H2LH',b'PK\5\6',0,0,min(count,65535),min(count,65535),size,start,0))
