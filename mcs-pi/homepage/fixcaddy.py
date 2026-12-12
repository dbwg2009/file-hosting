import re, sys
p = sys.argv[1] if len(sys.argv) > 1 else "/etc/caddy/Caddyfile"
s = open(p).read()
m = re.search(r"(?ms)^mcs\.home\.arpa\s*\{\n(.*?)^\}", s)
if not m:
    sys.exit("No 'mcs.home.arpa {' block found: remove 'import login' from the Homepage block by hand.")
block = m.group(0)
new = re.sub(r"(?m)^[ \t]*import login[ \t]*\n", "", block)
print("login removed from mcs.home.arpa" if new != block else "mcs.home.arpa had no 'import login' (nothing to do)")
s = s.replace(block, new.replace("# Dashboard (crew login)", "# Dashboard (open to everyone on the show network)"))
s = s.replace("# Dashboard (crew login)", "# Dashboard (open to everyone on the show network)")
if "docs.mcs.home.arpa" not in s:
    s = s.rstrip("\n") + """

# Docs and manuals: read-only web view of the Crew share's Docs folder
docs.mcs.home.arpa {
	tls internal
	root * /srv/samba/crew/Docs
	file_server browse
}
"""
    print("docs.mcs.home.arpa block added")
open(p, "w").write(s)
