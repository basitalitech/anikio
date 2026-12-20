"""Runs Lua test files under LuaJIT (via lupa or system `luajit`) with project root as arg[1]."""
import os, shutil, subprocess, sys

root = os.path.dirname(os.path.dirname(os.path.abspath(__file__))).replace("\\", "/")
try:
    from lupa import luajit21
    L = luajit21.LuaRuntime(unpack_returned_tuples=True)
    fn = L.eval("function(path, root) local f, err = loadfile(path); if not f then error(err) end; return f(root) end")
    for p in sys.argv[1:]:
        fn(p.replace("\\", "/"), root)
except ImportError:
    luajit = shutil.which("luajit")
    if not luajit:
        sys.exit("Neither lupa nor luajit is installed")
    for p in sys.argv[1:]:
        r = subprocess.run([luajit, p, root])
        if r.returncode != 0:
            sys.exit(r.returncode)
