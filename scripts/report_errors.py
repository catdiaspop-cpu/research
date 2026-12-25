#!/usr/bin/env python3
"""Parse xcodebuild log, write markdown report and emit ::error annotations."""
import re
import sys

log_path = sys.argv[1] if len(sys.argv) > 1 else "build.log"
out_path = sys.argv[2] if len(sys.argv) > 2 else "errors.md"

try:
    lines = open(log_path, errors="replace").read().splitlines()
except OSError:
    lines = []

errs = [l for l in lines if ": error:" in l or l.startswith("error:")]

md = []
md.append("## Build errors (%d lines)\n" % len(errs))
for line in errs[:60]:
    md.append("- `" + line.replace("`", "'")[:400] + "`")
    m = re.match(r"^(.*?\.swift):(\d+):(\d+): error: (.*)$", line)
    if m:
        full = m.group(1)
        idx = full.find("/Sources/")
        rel = full[idx + 1:] if idx >= 0 else full
        msg = m.group(4).replace("%", "%25").replace("\r", " ")
        print("::error file=%s,line=%s,endLine=%s,title=Swift::%s" % (rel, m.group(2), m.group(2), msg))

if not errs:
    md.append("### build.log tail\n```")
    for item in lines[-40:]:
        md.append(item[-300:])
    md.append("```")

with open(out_path, "w") as f:
    f.write("\n".join(md) + "\n")
print("WROTE", out_path, "errors:", len(errs))
