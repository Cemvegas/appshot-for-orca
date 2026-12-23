#!/bin/bash
# AppShot tanı durumu: helper, son sonuç, son hata ve plugin durumu tek çağrıda.
set -u
CACHE="$HOME/Library/Caches/local.pencere"
echo "== helper =="
if [ -f "$CACHE/session" ]; then
  PID=$(cat "$CACHE/session" 2>/dev/null)
  ps -p "$PID" -o pid,etime,command 2>/dev/null | tail -1 || echo "session pid $PID çalışmıyor"
else
  echo "session dosyası yok (helper çalışmıyor)"
fi
ps aux | grep "Pencere-" | grep -v grep | awk '{print $2, $11}'
echo "== last-result =="
cat "$CACHE/last-result" 2>/dev/null; echo
echo "== last-failure =="
cat "$CACHE/last-failure" 2>/dev/null
echo "== plugin =="
orca plugin list --json 2>/dev/null | python3 -c "
import json,sys
for p in json.load(sys.stdin)['result']['plugins']:
    if 'pencere' in p['pluginKey']:
        print(p['pluginKey'], p['version'], p['status'])
"