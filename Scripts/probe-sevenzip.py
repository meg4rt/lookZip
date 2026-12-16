"""Test the two pinned macOS 7zz binaries in a disposable directory, outside LookZip."""
import argparse
import hashlib
import shutil
from pathlib import Path
import secrets
import subprocess
import tempfile

ARCHIVES = {
    "arm64": "b6f17920b4240940461dac8ef4009891881ac44d2a5ead625ede2ec8472185dd",
    "x86_64": "3af68b124052da7fc2a246c96b0bea6a68bfee389baa788f4cead1a133445586",
}


def prepare(source, arch, root):
    if hashlib.sha256(source.read_bytes()).hexdigest() != ARCHIVES[arch]:
        raise ValueError(f"Unexpected 7-Zip 26.06 archive for {arch}")
    folder = root / arch
    folder.mkdir()
    subprocess.run(["/usr/bin/tar", "-xf", source, "-C", folder], check=True)
    binary = folder / "7zz"
    if subprocess.check_output(["/usr/bin/lipo", "-archs", binary]).decode().strip() != arch:
        raise ValueError(f"Unexpected architecture for {arch}")
    if not (folder / "License.txt").is_file():
        raise ValueError("Missing license")
    return binary


def exercise(binary, root):
    data = ("中文🌏\n" * 4096).encode()
    (root / "payload.txt").write_bytes(data)
    key = secrets.token_hex(16).encode()

    def invoke(*args, stdin=b"", reject=False):
        # subprocess.run drains both pipes and kills and reaps the child on timeout.
        result = subprocess.run(
            [binary, *args], cwd=root, input=stdin, capture_output=True, timeout=12,
            env={"LANG": "en_US.UTF-8", "LC_ALL": "en_US.UTF-8", "PATH": "/usr/bin:/bin"},
        )
        if key in result.stdout or key in result.stderr:
            raise RuntimeError("Helper echoed the test password")
        if reject:
            if result.returncode != 2 or result.stdout:
                raise RuntimeError("Unexpected failure behavior for encrypted headers")
        elif result.returncode:
            raise RuntimeError(f"{args[0]} failed with status {result.returncode}")
        return result.stdout

    line = key + b"\n"
    invoke("a", "-t7z", "-mhe=on", "-mmt=1", "-p", "--", "hidden.7z", "payload.txt",
           stdin=line * 2)
    listing = invoke("l", "-slt", "-ba", "--", "hidden.7z", stdin=line)
    if b"Path = payload.txt" not in listing:
        raise RuntimeError("Missing entry in listing")
    invoke("x", "-so", "--", "hidden.7z", stdin=b"wrong\n", reject=True)
    if invoke("x", "-so", "--", "hidden.7z", stdin=line) != data:
        raise RuntimeError("Encrypted stream mismatch")
    invoke("a", "-tzip", "-mm=Deflate64", "--", "d64.zip", "payload.txt")
    if b"Deflate64" not in invoke("l", "-slt", "-ba", "--", "d64.zip"):
        raise RuntimeError("Test ZIP did not use Deflate64")
    if invoke("x", "-so", "--", "d64.zip") != data:
        raise RuntimeError("Deflate64 stream mismatch")
    print(binary.parent.name, "encrypted headers, stdin, wrong password, stdout, Deflate64 OK")


def main():
    parser = argparse.ArgumentParser(description=__doc__)
    parser.add_argument("arm64", type=Path)
    parser.add_argument("x86_64", type=Path)
    parser.add_argument("--stage", type=Path, help="Stage the verified Universal 2 helper for local testing")
    parser.add_argument("--identity", help="Signing identity supplied by the LookZip build")
    args = parser.parse_args()
    if args.stage and not args.identity:
        parser.error("--stage requires --identity")
    binaries = []
    with tempfile.TemporaryDirectory(prefix="lookzip-7zz-") as scratch:
        root = Path(scratch)
        for arch in ARCHIVES:
            binary = prepare(getattr(args, arch).resolve(), arch, root)
            work = root / (arch + "-work")
            work.mkdir()
            exercise(binary, work)
            binaries.append(binary)
        if args.stage:
            args.stage.mkdir(parents=True, exist_ok=True)
            output = args.stage / "7zz"
            subprocess.run(["/usr/bin/lipo", "-create", *binaries, "-output", output], check=True)
            output.chmod(0o755)
            subprocess.run(["/usr/bin/codesign", "--force", "--sign", args.identity, "--options", "runtime", output], check=True)
            subprocess.run(["/usr/bin/codesign", "--verify", "--strict", output], check=True)
            for binary in binaries:
                license_file = binary.parent / "License.txt"
                if license_file.read_bytes() != (binaries[0].parent / "License.txt").read_bytes():
                    raise ValueError("Helper notices differ")
            shutil.copyfile(binaries[0].parent / "License.txt", args.stage / "7-Zip.txt")
            shutil.copyfile(binaries[0].parent / "readme.txt", args.stage / "7-Zip-readme.txt")


if __name__ == "__main__":
    main()
