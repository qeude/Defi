#!/usr/bin/env bash
# Runs the Swift and Blood CLIs on the same words and compares stdout, stderr, status and the config file.
# Build both first, then: parity/cli.sh < parity/cli_cases.txt
A=$PWD/../.build/debug/defi; B=$PWD/build/defi; T=$(mktemp -d); n=0; bad=0
# A line starting with ~ words its error differently on purpose.
same() { n=$((n+1)); local kinds="out err st toml"; [ "$1" = "${1#\~}" ] || { set -- "${1#\~}"; kinds="out st toml"; }
  for x in A B; do cp $T/seed.toml $T/c.toml 2>/dev/null; (cd $T; eval "\"\$$x\" $1" >$T/$x.out 2>$T/$x.err </dev/null; echo $? >$T/$x.st); cp $T/c.toml $T/$x.toml 2>/dev/null; done
  for k in $kinds; do cmp -s $T/A.$k $T/B.$k || { bad=$((bad+1)); echo "== defi $1 [$k]"; diff $T/A.$k $T/B.$k | cut -c1-220 | head -6; }; done; }
cat > $T/seed.toml <<'X'
# mine
mod = "alt"
[layout]
gaps = 8 # keep
[workspaces]
names = ["dev", "web"]
[keys]
"mod-shift-y" = "workspace dev"
[[rules]]
app_id = "a.b"
workspace = "web"
X
while IFS= read -r line; do [ -n "$line" ] && same "$line"; done
echo "$n commands, $bad differences"; rm -rf $T
[ "$bad" -eq 0 ]
