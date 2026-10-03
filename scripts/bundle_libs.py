#!/usr/bin/env python3
"""Bundle shared-library dependencies next to ELF files and make them
resolve through relative RUNPATHs.

  bundle_libs.py bundle  APPDIR            copy every non-glibc dependency of
                                           every ELF under APPDIR into
                                           APPDIR/usr/lib, set $ORIGIN RUNPATHs
  bundle_libs.py vendor  ROOT LIBDIR [--search DIR]...
                                           same, for a gem tree: deps go into
                                           LIBDIR (inside ROOT); libraries
                                           found in a --search dir are copied
                                           too (they will not exist on target)
  bundle_libs.py verify  ROOT [--extra-lib DIR]...
                                           every dependency of every ELF must
                                           resolve inside ROOT (or extra dirs)
                                           or be a glibc library
  bundle_libs.py glibc   ROOT              print the highest GLIBC_x.y symbol
                                           version required under ROOT

Options: --strip (strip --strip-unneeded before patching), -v.
"""
import os
import re
import shutil
import subprocess
import sys

# Libraries that are part of glibc (always taken from the host) and the
# dynamic loader. Everything else is bundled.
GLIBC = re.compile(
    r"^(ld-linux.*|ld64.*|libc|libm|libdl|libpthread|librt|libutil|libresolv|"
    r"libanl|libBrokenLocale|libmvec|libthread_db|libnsl|libnss_[a-z0-9_]+|"
    r"libcidn|libmemusage|libpcprofile|libSegFault)\.so(\.[0-9.]+)?$"
)
# Never copy these even if found (vdso etc.).
SKIP = re.compile(r"^(linux-vdso|linux-gate)\.so")

VERBOSE = False


def log(*a):
    if VERBOSE:
        print(*a, file=sys.stderr)


def is_elf(path):
    try:
        with open(path, "rb") as f:
            return f.read(4) == b"\x7fELF"
    except OSError:
        return False


def elf_files(root):
    for d, dirs, files in os.walk(root):
        for n in files:
            p = os.path.join(d, n)
            if os.path.islink(p) or not os.path.isfile(p):
                continue
            if is_elf(p):
                yield p


def readelf_dynamic(path):
    """Return (is_dynamic, needed list, runpath) using readelf."""
    try:
        out = subprocess.run(["readelf", "-d", "-W", path], capture_output=True,
                             text=True, check=False).stdout
    except FileNotFoundError:
        sys.exit("readelf not found (binutils)")
    if "There is no dynamic section" in out or "Dynamic section" not in out:
        return False, [], None
    needed = re.findall(r"\(NEEDED\)\s+Shared library: \[([^\]]+)\]", out)
    rp = re.search(r"\((?:RUNPATH|RPATH)\)\s+Library (?:runpath|rpath): \[([^\]]*)\]", out)
    return True, needed, rp.group(1) if rp else None


def ldd(path, extra_ld_path=None):
    env = {"PATH": "/usr/bin:/bin", "LC_ALL": "C"}
    if extra_ld_path:
        env["LD_LIBRARY_PATH"] = ":".join(extra_ld_path)
    r = subprocess.run(["ldd", path], capture_output=True, text=True, env=env)
    res = {}
    for line in r.stdout.splitlines():
        line = line.strip()
        m = re.match(r"^(\S+) => (not found|(\S+) \(0x[0-9a-f]+\))", line)
        if m:
            res[m.group(1)] = None if m.group(2) == "not found" else m.group(3)
            continue
        m = re.match(r"^(/\S+) \(0x", line)
        if m:
            res[os.path.basename(m.group(1))] = m.group(1)
    return res


def soname_of(path):
    out = subprocess.run(["readelf", "-d", "-W", path], capture_output=True,
                         text=True).stdout
    m = re.search(r"\(SONAME\)\s+Library soname: \[([^\]]+)\]", out)
    return m.group(1) if m else os.path.basename(path)


def patchelf(*args):
    subprocess.run(["patchelf", *args], check=True)


def set_runpath(path, libdir):
    rel = os.path.relpath(libdir, os.path.dirname(path))
    rp = "$ORIGIN" if rel == "." else "$ORIGIN/" + rel
    is_dyn, needed, cur = readelf_dynamic(path)
    if not is_dyn or not needed:
        return
    if cur == rp:
        return
    log("runpath", path, rp)
    patchelf("--set-rpath", rp, path)


def strip(path):
    subprocess.run(["strip", "--strip-unneeded", path], check=False,
                   capture_output=True)


def collect(root, libdir, extra_search=()):
    """Copy non-glibc deps of all ELFs under root into libdir until fixpoint."""
    os.makedirs(libdir, exist_ok=True)
    copied = {}
    changed = True
    rounds = 0
    while changed:
        changed = False
        rounds += 1
        if rounds > 20:
            sys.exit("dependency closure did not converge")
        for f in list(elf_files(root)):
            is_dyn, needed, _ = readelf_dynamic(f)
            if not is_dyn:
                continue
            resolved = ldd(f, [libdir, *extra_search])
            for name in needed:
                if GLIBC.match(name) or SKIP.match(name):
                    continue
                if os.path.exists(os.path.join(libdir, name)):
                    continue
                src = resolved.get(name)
                if src is None:
                    sys.exit(f"ERROR: {f}: dependency {name} not found on build host")
                real = os.path.realpath(src)
                if os.path.realpath(real).startswith(os.path.realpath(root) + os.sep):
                    # Already inside the tree (e.g. an extension's sibling lib)
                    continue
                dst = os.path.join(libdir, name)
                log("copy", real, "->", dst)
                shutil.copy2(real, dst)
                os.chmod(dst, 0o755)
                copied[name] = real
                changed = True
    return copied


def cmd_bundle(appdir, do_strip):
    libdir = os.path.join(appdir, "usr", "lib")
    copied = collect(appdir, libdir)
    for f in elf_files(appdir):
        if do_strip:
            strip(f)
        set_runpath(f, libdir)
    for k, v in sorted(copied.items()):
        print(f"bundled {k} <- {v}")
    return copied


def cmd_vendor(root, libdir, search, do_strip):
    copied = collect(root, libdir, search)
    for f in elf_files(root):
        if do_strip:
            strip(f)
        set_runpath(f, libdir)
    for k, v in sorted(copied.items()):
        print(f"vendored {k} <- {v}")


def cmd_verify(root, extra):
    """Resolve every NEEDED entry the way the dynamic loader would, using only
    each file's own RUNPATH (no LD_LIBRARY_PATH), and require the result to be
    inside root (or extra dirs) unless it is a glibc library."""
    root = os.path.realpath(root)
    allowed = [root] + [os.path.realpath(e) for e in extra]
    bad = 0
    n = 0
    for f in elf_files(root):
        is_dyn, needed, rp = readelf_dynamic(f)
        if not is_dyn:
            continue
        n += 1
        dirs = []
        if rp:
            for d in rp.split(":"):
                d = d.replace("$ORIGIN", os.path.dirname(f)).replace("${ORIGIN}", os.path.dirname(f))
                dirs.append(d)
        dirs += extra
        for name in needed:
            if GLIBC.match(name) or SKIP.match(name):
                continue
            hit = None
            for d in dirs:
                p = os.path.join(d, name)
                if os.path.exists(p):
                    hit = os.path.realpath(p)
                    break
            if hit is None:
                print(f"UNRESOLVED {os.path.relpath(f, root)}: {name} (runpath={rp})")
                bad += 1
            elif not any(hit.startswith(a + os.sep) for a in allowed):
                print(f"OUTSIDE {os.path.relpath(f, root)}: {name} -> {hit}")
                bad += 1
    print(f"verified {n} dynamic ELF files, {bad} problem(s)")
    return bad


def cmd_glibc(root):
    best = (0, 0)
    who = None
    for f in elf_files(root):
        out = subprocess.run(["objdump", "-T", f], capture_output=True, text=True).stdout
        for m in re.finditer(r"GLIBC_(\d+)\.(\d+)", out):
            v = (int(m.group(1)), int(m.group(2)))
            if v > best:
                best, who = v, f
    print(f"{best[0]}.{best[1]}" + (f"\t{who}" if VERBOSE else ""))


def main(argv):
    global VERBOSE
    args = [a for a in argv if a not in ("-v", "--strip")]
    VERBOSE = "-v" in argv
    do_strip = "--strip" in argv
    if not args:
        print(__doc__)
        return 2

    def opt_list(name):
        out, rest, i = [], [], 0
        while i < len(args):
            if args[i] == name and i + 1 < len(args):
                out.append(args[i + 1])
                i += 2
            else:
                rest.append(args[i])
                i += 1
        return out, rest

    cmd = args[0]
    if cmd == "bundle":
        cmd_bundle(args[1], do_strip)
        return 0
    if cmd == "vendor":
        search, rest = opt_list("--search")
        cmd_vendor(rest[1], rest[2], search, do_strip)
        return 0
    if cmd == "verify":
        extra, rest = opt_list("--extra-lib")
        return 1 if cmd_verify(rest[1], extra) else 0
    if cmd == "glibc":
        cmd_glibc(args[1])
        return 0
    print(__doc__)
    return 2


if __name__ == "__main__":
    sys.exit(main(sys.argv[1:]))
