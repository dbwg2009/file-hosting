import re, sys
p = sys.argv[1] if len(sys.argv) > 1 else "compose.yaml"
lines = open(p).read().split("\n")
want = ["./public/icons:/app/public/icons", "./public/fonts:/app/public/fonts", "./public/images:/app/public/images"]
txt = "\n".join(lines)
i = next((n for n, l in enumerate(lines) if ":/app/config" in l), None)
if i is None:
    sys.exit("No './config:/app/config' line found: add the three volume lines by hand.")
indent = lines[i][: len(lines[i]) - len(lines[i].lstrip())]
add = [f"{indent}- {w}" for w in want if w not in txt]
lines[i + 1:i + 1] = add
need = ["mcs.home.arpa", "10.102.10.30:3000"]
done, hosts = False, ""
for n, l in enumerate(lines):
    m = re.match(r"^(\s*-?\s*)([\"']?)HOMEPAGE_ALLOWED_HOSTS(\s*[:=]\s*)(.*?)\s*$", l)
    if m:
        q = m.group(2)
        val = m.group(4).split("#")[0].strip().strip("\"'").rstrip(q)
        have = [h.strip() for h in val.split(",") if h.strip()]
        hosts = ",".join(have + [h for h in need if h not in have])
        lines[n] = f"{m.group(1)}HOMEPAGE_ALLOWED_HOSTS{m.group(3)}{hosts}"
        done = True
open(p, "w").write("\n".join(lines))
print("added:", add or "nothing (already there)")
print("allowed hosts:", "set to " + hosts if done else "NOT FOUND - add HOMEPAGE_ALLOWED_HOSTS by hand")
