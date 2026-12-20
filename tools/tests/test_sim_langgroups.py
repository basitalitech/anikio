"""Source language groups, end to end in the simulator: Korean, Indonesian, Vietnamese, Thai, Turkish and Polish used to
be part of "Other". A settings file saved before they became groups of their own, with "Other" ticked, keeps showing
them (the new groups are ticked once); a file saved after that is left as it is.
python tools/tests/test_sim_langgroups.py"""
import os, re, shutil, subprocess, sys, tempfile

HERE = os.path.dirname(os.path.abspath(__file__))
NEW = {"ko", "id", "vi", "th", "tr", "pl"}


def chosen(settings):
    tmp = tempfile.mkdtemp(prefix="otakio_langgroups_")
    try:
        r = subprocess.run([sys.executable, os.path.join(HERE, "sim.py"), "settings", "--tmp", tmp, "--keep", "--skip-starter",
                            "--set", settings], capture_output=True, text=True, timeout=600)
        out = r.stdout + r.stderr
        assert r.returncode == 0 and "scenario 'settings' OK" in out, out[-3000:]
        text = re.sub(r"\s", "", open(os.path.join(tmp, "ux0", "data", "otakio", "settings.ini"), encoding="utf8").read())
        block = re.search(r"ExtLanguages=\{([^}]*)\}", text).group(1)
        return {k for k, v in re.findall(r"\[?\"?(\w+)\"?\]?=(\w+)", block) if v == "true"}
    finally:
        shutil.rmtree(tmp, ignore_errors=True)


got = chosen("ExtLanguages = {en = true, other = true}")
assert got == {"en", "other"} | NEW, got
got = chosen("ExtLanguages = {en = true, other = true}, ExtLangGroups = 2")
assert got == {"en", "other"}, got
got = chosen("ExtLanguages = {pt = true}")
assert got == {"pt"}, got
print("source language groups in the simulator: OK")
