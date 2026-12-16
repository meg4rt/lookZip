#!/usr/bin/env python3
"""Reproducible samples for core-only measurements. Run after Scripts/build.sh."""
from pathlib import Path
import os,sys,subprocess,statistics,re,random,zipfile,hashlib,json
root=Path(__file__).resolve().parents[1]
os.chdir(root)
binary=Path('.build')/os.uname().machine/'LookZipBench'
rows=[]
def run(flags,file):
    result=subprocess.run([str(binary),*flags,str(file)],capture_output=True,check=True,text=True).stdout
    numbers=re.search(r'first (\S+) ms total (\S+) ms RSS (\S+) MiB',result)
    vals=list(map(float,numbers.groups()))
    times=re.search(r'extract \(s\) (\S+) create\+verify \(s\) (\S+)',result)
    if times:vals+=list(map(float,times.groups()))+[float(re.search(k+r" RSS MiB (\S+)",result)[1]) for k in ("extract","roundtrip")]
    return vals

def measure(flags,file):
    run(flags,file)
    results=[run(flags,file) for _ in range(3)]
    row=dict(input=file.name,options=flags,median=[round(statistics.median(z),5) for z in zip(*results)],maximum=[round(max(z),5) for z in zip(*results)])
    rows.append(row);print(row,flush=True)
    Path('.build/metrics.json').write_text(json.dumps(rows,indent=2))
for n in (1000,10000,100000,1000000):
    file=Path(f'.build/catalog-{n}.zip')
    if not file.is_file():subprocess.run([sys.executable,'Scripts/samples.py',str(n)],check=True)
    measure([],file)
    if n>=100000:measure(['--full','--index'],file)
for size in map(int,sys.argv[1:]):
    assert 0<size<=20480
    file=Path(f'.build/log-{size}MiB.zip')
    block=random.Random(42).randbytes(2048)*512
    with zipfile.ZipFile(file,'w',compression=zipfile.ZIP_DEFLATED,compresslevel=6) as z:
        with z.open('sample.bin','w',force_zip64=True) as dest:
            for n in range(size):dest.write(block)
    measure(['--roundtrip','--allow-large'],file)
