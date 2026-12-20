"""Compiles every Lua file of the project with LuaJIT (syntax check only).
Uses lupa when available, falling back to the system `luajit` binary."""
import os, shutil, subprocess, sys

root = os.path.dirname(os.path.dirname(os.path.abspath(__file__)))
files_to_check = []
for base in ["source", "repo"]:
    base_dir = os.path.join(root, base)
    if not os.path.isdir(base_dir):
        continue
    for dp, _, files in os.walk(base_dir):
        for f in sorted(files):
            if f.endswith(".lua"):
                files_to_check.append(os.path.join(dp, f))

try:
    from lupa import luajit21
    L = luajit21.LuaRuntime()
    check = L.eval("function(src, name) local f, err = loadstring(src, '@' .. name); return err end")
    bad = 0
    for p in files_to_check:
        err = check(open(p, "rb").read(), os.path.relpath(p, root))
        if err:
            bad += 1
            print(err)
except ImportError:
    luajit = shutil.which("luajit")
    if not luajit:
        sys.exit("Neither lupa nor luajit is installed")
    bad = 0
    for p in files_to_check:
        r = subprocess.run([luajit, "-bl", p], stdout=subprocess.DEVNULL, stderr=subprocess.PIPE, text=True)
        if r.returncode != 0:
            bad += 1
            print(r.stderr.strip() or f"syntax error in {os.path.relpath(p, root)}")

print(f"{len(files_to_check)} files, {bad} with errors")
sys.exit(1 if bad else 0)
