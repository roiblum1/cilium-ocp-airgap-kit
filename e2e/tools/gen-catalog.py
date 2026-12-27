#!/usr/bin/env python3
"""Generate docs/e2e-checks.md (catalog of every check ID) from the suite sources.
   python3 e2e/tools/gen-catalog.py > docs/e2e-checks.md
"""
import glob
import os
import re

HERE = os.path.dirname(os.path.abspath(__file__))
SUITES = sorted(glob.glob(os.path.join(HERE, "..", "suites", "*.sh")))
CALL = re.compile(r'\b(pass|fail|warn|skip|info|check|dist_check|load_check|load_verdict|cap_check|pod_numbers|ref_released|expect|metric)\s+([A-Z]\d\d)\s+"([^"]+)"')

print("# E2E check catalog\n")
print("Generated from `e2e/suites/*.sh` by `e2e/tools/gen-catalog.py`. Do not edit by hand. Overview: `docs/e2e-explained.md`.")
print("IDs match `results.tsv` / `report.md`. `$VAR` in a title is filled in at run time.\n")
for path in SUITES:
    name = os.path.basename(path)[:-3]
    lines = open(path).read().splitlines()
    desc = " ".join(l.lstrip("# ").strip() for l in lines[1:4] if l.startswith("#") and "shellcheck" not in l)
    seen, rows = set(), []
    for l in lines:
        for kind, cid, title in CALL.findall(l):
            if kind == "metric":
                continue
            key = (cid, title)
            if key in seen:
                continue
            seen.add(key)
            rows.append((cid, title))
    print("## %s\n\n%s\n" % (name, desc))
    print("| ID | Check |\n|---|---|")
    for cid, title in rows:
        print("| %s | %s |" % (cid, title.replace("|", "/")))
    print()
