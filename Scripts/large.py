#!/usr/bin/env python3
"""Opt-in 5/20 GiB ZIP64 disk smoke tests. Synthetic file only. One run per size."""
import pathlib,zipfile,random,os,sys,shutil,subprocess,tempfile
binary=pathlib.Path('.build')/os.uname().machine/'LookZipBench'
for size in map(int,sys.argv[1:]):
    assert size in (5,20)
    assert shutil.disk_usage(tempfile.gettempdir()).free > (size+5)*1024**3
    block=random.Random(42).randbytes(1024)*1024
    with tempfile.TemporaryDirectory() as d:
        file=pathlib.Path(d)/f'large-{size}GiB.zip'
        with zipfile.ZipFile(file,'w',compression=zipfile.ZIP_DEFLATED,compresslevel=1) as z:
            with z.open('sample.bin','w',force_zip64=True) as dest:
                for n in range(size*1024):dest.write(block)
        subprocess.run([str(binary),'--allow-large','--roundtrip',str(file)],check=True)
