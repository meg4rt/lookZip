"""Exercise the native LZW1 writer repeatedly without process-exit cleanup."""
import os
from pathlib import Path
import re
import struct
import subprocess
import sys
import tempfile


def field(text):
    data = text.encode()
    return struct.pack("<I", len(data)) + data


def request(source, mode):
    st = source.stat()
    encrypted = mode in ("hidden", "visible", "error")
    header = struct.pack("<IIIIBB", 0x31575a4c, 1, 1, 1, mode == "hidden", True)
    header += field("demo" if encrypted else "") + struct.pack("<I", 2)
    stamp = struct.pack("<BQQQqqqq", 0, st.st_dev, st.st_ino + (mode == "changed"),
                        st.st_size, *divmod(st.st_mtime_ns, 10**9), *divmod(st.st_ctime_ns, 10**9))
    data = header + b"".join(field(str(source)) + field(f"样本🍎-{i}.bin") + stamp for i in (1, 2))
    return data[:-8] if mode == "incomplete" else data


def repeated(bin_dir, root, mode, code):
    sample = root / "sampled"
    command = [bin_dir / "Harness", root / "out.7z", str(code), "100"]
    with tempfile.TemporaryFile(dir=root) as stream:
        stream.write(request(root / "source", mode))
        stream.seek(0)
        with subprocess.Popen(command, cwd=root, stdin=stream, stdout=subprocess.DEVNULL,
                              stderr=subprocess.PIPE, text=True) as proc:
            try:
                log = []
                for line in proc.stderr:
                    if line.strip() == "ready":
                        break
                    log.append(line)
                else:
                    raise RuntimeError(mode + " failed: " + "".join(log))
                if os.getenv("LOOKZIP_NATIVE_LEAKS") == "1":
                    result = subprocess.run(["leaks", "-quiet", "-readonlyContent", str(proc.pid)],
                                            text=True, capture_output=True, timeout=20)
                    report = result.stdout + result.stderr
                    if result.returncode or " 0 leaks for 0 total leaked bytes" not in report:
                        raise RuntimeError(report)
                    print(report.strip(), flush=True)
                    sample.touch()
                if proc.wait(timeout=10):
                    raise RuntimeError(mode + " child failed")
            finally:
                if proc.poll() is None:
                    proc.kill()
                if sample.exists():
                    sample.unlink()
    rows = [tuple(map(int, re.findall(r"\d+", line))) for line in log]
    print(mode, "round,live,rss,fd", rows, flush=True)
    if [r[0] for r in rows] != [0, 1, 10, 50, 100] or any(r[3] != rows[0][3] for r in rows):
        raise RuntimeError(mode + " missing samples or descriptor growth")
    if rows[-1][1] > rows[2][1] + 65536:
        raise RuntimeError(mode + " live heap grew by more than 64 KiB after warmup")


def main():
    bin_dir = Path(sys.argv[1]).resolve()
    with tempfile.TemporaryDirectory(dir=bin_dir) as tmp:
        root = Path(tmp).resolve()
        source = root / "source"
        source.write_bytes(os.urandom(96 << 10))
        for mode in ("create", "verify"):
            subprocess.run([bin_dir / "fdtest", mode, root / (mode + ".7z")],
                           input=request(source, "plain"), stdout=subprocess.DEVNULL,
                           check=True, timeout=20)
        for mode, code in [("plain", 0), ("hidden", 0), ("visible", 0),
                           ("changed", 11), ("error", 13), ("incomplete", 10)]:
            repeated(bin_dir, root, mode, code)


if __name__ == "__main__":
    main()
