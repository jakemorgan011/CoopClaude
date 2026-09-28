#!/usr/bin/env bash
set -uo pipefail

ROOT="$(cd "$(dirname "$0")/.." && pwd)"
WORK="${TMPDIR:-/tmp}/coop-smoke-$$"
SOCK="$WORK/nvim.sock"
FILE="$WORK/sample.lua"
export COOP_ROOT="$ROOT"
export COOP_NVIM="$SOCK"
COOP="$ROOT/bin/coop"

PASS=0
FAIL=0
NVIM_PID=""
EV=""

ok()  { PASS=$((PASS+1)); echo "  ok: $1"; }
bad() { FAIL=$((FAIL+1)); echo "FAIL: $1"; }

cleanup() {
  [ -n "$NVIM_PID" ] && kill "$NVIM_PID" 2>/dev/null
  rm -rf "$WORK"
}
trap cleanup EXIT

op_id() { grep -o '"op":"op[0-9]*"' | head -1 | cut -d'"' -f4; }

wait_for() { # secs pat1 [pat2: same-line refinement]
  local secs="$1" p1="$2" p2="${3:-}" chunk
  local deadline=$((SECONDS + secs))
  EV=""
  while :; do
    chunk=$("$COOP" wait -t 2)
    EV+="$chunk"$'\n'
    if [ -n "$p2" ]; then
      if echo "$EV" | grep "$p1" | grep -q "$p2"; then return 0; fi
    else
      if echo "$EV" | grep -q "$p1"; then return 0; fi
    fi
    if [ "$SECONDS" -ge "$deadline" ]; then return 1; fi
  done
}

mkdir -p "$WORK"
cat > "$FILE" <<'EOF'
local M = {}

function M.greet(name)
  print('hello ' .. name)
end

return M
EOF

nvim --headless --listen "$SOCK" -u NORC --noplugin -i NONE \
  -c "luafile $ROOT/tests/minimal_init.lua" "$FILE" &
NVIM_PID=$!

for _ in $(seq 1 50); do
  if "$COOP" ping >/dev/null 2>&1; then break; fi
  sleep 0.2
done
"$COOP" ping >/dev/null 2>&1 && ok "server up + ping" || bad "server never came up"

echo "-- status / attach"
STATUS=$("$COOP" status)
echo "$STATUS" | grep -q '"ok":true' && ok "status ok" || bad "status ok: $STATUS"
echo "$STATUS" | grep -q 'sample.lua' && ok "auto-attached sample.lua" || bad "auto-attach: $STATUS"

"$COOP" skip

echo "-- insert op"
OP=$("$COOP" insert --line 6 --note "adding farewell" <<'EOF' | op_id

function M.farewell(name)
  print('bye ' .. name)
end
EOF
)
[ -n "$OP" ] && ok "insert queued ($OP)" || bad "insert not queued"
wait_for 25 '"type":"op_done"' "\"id\":\"$OP\"" && ok "insert op_done" || bad "insert op_done: $EV"
"$COOP" buffer | grep -q 'farewell' && ok "inserted text present" || bad "inserted text missing"
LN=$("$COOP" buffer | awk '/function M.farewell/ {print $1; exit}')
[ "$LN" = "7" ] && ok "insert landed before old line 6" || bad "insert position off (line $LN)"

echo "-- autosave (no explicit coop save)"
sleep 2.5
grep -q 'farewell' "$FILE" && ok "autosave flushed claude edit to disk" || bad "autosave did not flush"

echo "-- user comment -> event -> resolve"
nvim --server "$SOCK" --remote-expr "appendbufline(bufnr('sample.lua'), 4, '  -- @claude: also print a smiley')" >/dev/null
wait_for 10 '"type":"comment_added"' && ok "comment_added event" || bad "comment_added: $EV"
CID=$(echo "$EV" | grep '"type":"comment_added"' | grep -o '"id":"c[0-9]*"' | head -1 | cut -d'"' -f4)
[ -n "$CID" ] || CID=c1
"$COOP" comments | grep -q 'smiley' && ok "comment listed" || bad "comment not listed"
"$COOP" resolve "$CID" | grep -q '"ok":true' && ok "resolve ok" || bad "resolve failed"
"$COOP" buffer | grep -q '@claude' && bad "comment still in buffer" || ok "comment removed from buffer"

echo "-- replace op with expect guard"
"$COOP" skip
OP=$("$COOP" replace --start 4 --end 4 --note "smiley greeting" --expect "print('hello ' .. name)" <<'EOF' | op_id
  print('hello ' .. name .. ' :3')
EOF
)
wait_for 25 '"type":"op_done"' "\"id\":\"$OP\"" && ok "replace op_done" || bad "replace op_done: $EV"
"$COOP" buffer | grep -q ':3' && ok "replaced text present" || bad "replaced text missing"

echo "-- expect mismatch fails safely"
"$COOP" skip
OP=$("$COOP" replace --start 1 --end 1 --note "should fail" --expect "this line does not exist" <<'EOF' | op_id
nope
EOF
)
wait_for 15 '"type":"op_failed"' "\"id\":\"$OP\"" && ok "expect mismatch -> op_failed" || bad "expect mismatch: $EV"
"$COOP" buffer | grep -q 'nope' && bad "mismatch op still applied" || ok "mismatch op not applied"

echo "-- append + delete ops"
"$COOP" skip
OP=$("$COOP" append --note "scratch line" <<'EOF' | op_id
-- temporary scratch
EOF
)
wait_for 25 '"type":"op_done"' "\"id\":\"$OP\"" || bad "append op_done: $EV"
LINE=$("$COOP" buffer | awk '/temporary scratch/ {print $1; exit}')
if [ -n "$LINE" ]; then
  ok "append landed (line $LINE)"
  OP=$("$COOP" delete --start "$LINE" --end "$LINE" --note "cleanup" | op_id)
  wait_for 15 '"type":"op_done"' "\"id\":\"$OP\"" || bad "delete op_done: $EV"
  "$COOP" buffer | grep -q 'temporary scratch' && bad "delete op failed" || ok "delete op removed line"
else
  bad "append text missing"
fi

echo "-- user edit -> buffer_changed event"
"$COOP" skip
nvim --server "$SOCK" --remote-expr "setbufline(bufnr('sample.lua'), 1, 'local M = {} -- module table')" >/dev/null
wait_for 10 '"type":"buffer_changed"' && ok "buffer_changed event" || bad "buffer_changed: $EV"

echo "-- coalesced buffer_changed delivery"
"$COOP" skip
nvim --server "$SOCK" --remote-expr "setbufline(bufnr('sample.lua'), 2, '-- scratch a')" >/dev/null
sleep 1.2
nvim --server "$SOCK" --remote-expr "setbufline(bufnr('sample.lua'), 2, '-- scratch b')" >/dev/null
sleep 1.2
OUT=$("$COOP" wait -t 5)
N=$(echo "$OUT" | grep -c '"type":"buffer_changed"')
[ "$N" = "1" ] && ok "event run merges to one line" || bad "coalesce count $N: $OUT"
echo "$OUT" | grep -q '"coalesced":2' && ok "coalesced count present" || bad "coalesced field: $OUT"
echo "$OUT" | grep -q '"first_line":2' && ok "merged range kept" || bad "merged range: $OUT"

echo "-- wait --for filter + summon"
"$COOP" skip
nvim --server "$SOCK" --remote-expr "setbufline(bufnr('sample.lua'), 2, '-- edited while claude idles')" >/dev/null
OUT=$("$COOP" wait --for summon -t 3)
echo "$OUT" | grep -q '"type":"timeout"' && ok "--for ignores buffer_changed" || bad "--for leaked events: $OUT"
nvim --server "$SOCK" --remote-expr "execute('CoopSummon check the greet fn')" >/dev/null
OUT=$("$COOP" wait --for summon -t 10)
echo "$OUT" | grep -q '"type":"summon"' && ok "--for wakes on summon" || bad "summon not delivered: $OUT"
echo "$OUT" | grep -q '"type":"buffer_changed"' && ok "backlog delivered with summon" || bad "backlog missing: $OUT"
echo "$OUT" | grep -q 'check the greet fn' && ok "summon message present" || bad "summon message missing: $OUT"

echo "-- resume + buffer range"
OUT=$("$COOP" resume)
echo "$OUT" | grep -q 'pairing protocol' && ok "resume prints protocol" || bad "resume protocol missing"
echo "$OUT" | grep -q '"ok":true' && ok "resume prints status" || bad "resume status missing"
OUT=$("$COOP" wait -t 1)
echo "$OUT" | grep -q '"type":"timeout"' && ok "resume synced event cursor" || bad "resume left backlog: $OUT"
R=$("$COOP" buffer --range 3,4)
[ "$(echo "$R" | wc -l | tr -d ' ')" = "2" ] && ok "range returns 2 lines" || bad "range line count wrong: $R"
echo "$R" | head -1 | grep -q '^ *3' && ok "range starts at line 3" || bad "range start wrong: $R"

echo "-- chatbox float"
nvim --server "$SOCK" --remote-expr "v:lua.require'coop.chatbox'.spawn(['sh', '-c', 'sleep 120'], {'COOP_TEST': '1'})" >/dev/null
CB=$(nvim --server "$SOCK" --remote-expr "string(v:lua.require'coop.chatbox'.is_open())")
echo "$CB" | grep -qi 'false' && ok "spawn keeps box hidden" || bad "spawn showed box: $CB"
nvim --server "$SOCK" --remote-expr "v:lua.require'coop.chatbox'.open(['sh', '-c', 'sleep 120'], {'COOP_TEST': '1'})" >/dev/null
CB=$(nvim --server "$SOCK" --remote-expr "v:lua.require'coop.chatbox'.mode()")
[ "$CB" = "dock" ] && ok "chatbox opens docked" || bad "chatbox open mode: $CB"
CFG=$(nvim --server "$SOCK" --remote-expr "string(nvim_win_get_config(v:lua.require'coop.chatbox'.win()))")
echo "$CFG" | grep -q "'anchor': 'NE'" && ok "docked top-right" || bad "dock config: $CFG"
"$COOP" skip
nvim --server "$SOCK" --remote-expr "appendbufline(bufnr('sample.lua'), 8, '-- @claude summon the box')" >/dev/null
wait_for 10 '"type":"comment_added"' || bad "chatbox comment event: $EV"
CB=""
for _ in $(seq 1 20); do
  CB=$(nvim --server "$SOCK" --remote-expr "v:lua.require'coop.chatbox'.mode()")
  [ "$CB" = "site" ] && break
  sleep 0.2
done
[ "$CB" = "site" ] && ok "chatbox pops to comment site" || bad "chatbox did not pop (mode: $CB)"
CID2=$(echo "$EV" | grep '"type":"comment_added"' | grep -o '"id":"c[0-9]*"' | head -1 | cut -d'"' -f4)
[ -n "$CID2" ] && "$COOP" resolve "$CID2" >/dev/null
nvim --server "$SOCK" --remote-expr "v:lua.require'coop.chatbox'.dock()" >/dev/null
CB=$(nvim --server "$SOCK" --remote-expr "v:lua.require'coop.chatbox'.mode()")
[ "$CB" = "dock" ] && ok "chatbox re-docks" || bad "chatbox redock mode: $CB"
nvim --server "$SOCK" --remote-expr "v:lua.require'coop.chatbox'.toggle()" >/dev/null
CB=$(nvim --server "$SOCK" --remote-expr "string(v:lua.require'coop.chatbox'.is_open())")
echo "$CB" | grep -qi 'false' && ok "chatbox toggle closes" || bad "chatbox toggle: $CB"

echo "-- entity float"
nvim --server "$SOCK" --remote-expr "v:lua.require'coop.chatbox'.toggle()" >/dev/null
nvim --server "$SOCK" --remote-expr "v:lua.require'coop.entity'.open()" >/dev/null
CB=$(nvim --server "$SOCK" --remote-expr "string(v:lua.require'coop.chatbox'.is_open())")
echo "$CB" | grep -qi 'false' && ok "entity evicts chatbox window" || bad "chatbox still up: $CB"
EN=$(nvim --server "$SOCK" --remote-expr "v:lua.require'coop.entity'.mode()")
[ "$EN" = "dock" ] && ok "entity opens docked" || bad "entity mode: $EN"
WB=$(nvim --server "$SOCK" --remote-expr "getwinvar(v:lua.require'coop.entity'.win(), '&winblend')")
[ "$WB" = "0" ] && ok "docked entity opaque" || bad "docked winblend: $WB"
sleep 1
FC=$(nvim --server "$SOCK" --remote-expr "v:lua.require'coop.entity'.frame_count()")
[ "${FC:-0}" -gt 5 ] && ok "entity animating ($FC frames)" || bad "entity frames: $FC"
BL=$(nvim --server "$SOCK" --remote-expr "getbufline(v:lua.require'coop.entity'.bufnr(), 1, 26)->join('')")
echo "$BL" | grep -q '▀' && ok "halfblock pixels rendered" || bad "no pixels rendered"
"$COOP" skip
nvim --server "$SOCK" --remote-expr "appendbufline(bufnr('sample.lua'), 8, '-- @claude entity check')" >/dev/null
wait_for 10 '"type":"comment_added"' || bad "entity comment event: $EV"
EN=""
for _ in $(seq 1 20); do
  EN=$(nvim --server "$SOCK" --remote-expr "v:lua.require'coop.entity'.mode()")
  [ "$EN" = "site" ] && break
  sleep 0.2
done
[ "$EN" = "site" ] && ok "entity pops to comment site" || bad "entity did not pop: $EN"
WB=$(nvim --server "$SOCK" --remote-expr "getwinvar(v:lua.require'coop.entity'.win(), '&winblend')")
[ "$WB" = "99" ] && ok "entity ghosts over the work site" || bad "site winblend: $WB"
SL=$(nvim --server "$SOCK" --remote-expr "string(v:lua.require'coop.entity'.sliding())")
echo "$SL" | grep -qi 'true' && ok "entity slides to the site" || bad "no slide in flight: $SL"
sleep 2
REL=$(nvim --server "$SOCK" --remote-expr "nvim_win_get_config(v:lua.require'coop.entity'.win()).relative")
[ "$REL" = "win" ] && ok "entity lands win-anchored" || bad "landed relative: $REL"
CID3=$(echo "$EV" | grep '"type":"comment_added"' | grep -o '"id":"c[0-9]*"' | head -1 | cut -d'"' -f4)
[ -n "$CID3" ] && "$COOP" resolve "$CID3" >/dev/null

echo "-- entity mirrors the typewriter"
"$COOP" skip
OP=$("$COOP" insert --line 1 --note "entity typing check" <<'EOF' | op_id
-- entity sees this being typed out character by character
-- and the buffer receives it at human speed like always
EOF
)
AN=""
for _ in $(seq 1 40); do
  AN=$(nvim --server "$SOCK" --remote-expr "v:lua.require'coop.entity'.anim()")
  [ "$AN" = "typing" ] && break
  sleep 0.05
done
[ "$AN" = "typing" ] && ok "entity spins while op types" || bad "entity anim during op: $AN"
wait_for 20 '"type":"op_done"' "\"id\":\"$OP\"" && ok "op typed out with entity up" || bad "op_done with entity: $EV"
"$COOP" buffer | grep -q 'character by character' && ok "typed text landed" || bad "typed text missing"
AN=$(nvim --server "$SOCK" --remote-expr "v:lua.require'coop.entity'.anim()")
[ "$AN" = "idle" ] && ok "entity back to idle after op" || bad "anim after op: $AN"
L=$("$COOP" buffer | awk '/entity sees this/ {print $1; exit}')
if [ -n "$L" ]; then
  "$COOP" delete --start "$L" --end "$((L+1))" --note "cleanup" >/dev/null
  wait_for 15 '"type":"op_done"' >/dev/null
fi

nvim --server "$SOCK" --remote-expr "v:lua.require'coop.entity'.toggle()" >/dev/null
EN=$(nvim --server "$SOCK" --remote-expr "string(v:lua.require'coop.entity'.is_open())")
echo "$EN" | grep -qi 'false' && ok "entity toggle closes" || bad "entity toggle: $EN"

echo "-- CoopKill"
nvim --server "$SOCK" --remote-expr "execute('CoopKill')" >/dev/null
sleep 0.5
KT=$(nvim --server "$SOCK" --remote-expr "string(v:lua.require'coop.chatbox'.has_terminal())")
echo "$KT" | grep -qi 'false' && ok "CoopKill stops the claude terminal" || bad "terminal survives: $KT"
KE=$(nvim --server "$SOCK" --remote-expr "string(v:lua.require'coop.entity'.is_open())")
echo "$KE" | grep -qi 'false' && ok "CoopKill leaves no entity" || bad "entity survives: $KE"

echo "-- save"
"$COOP" save | grep -q '"ok":true' && ok "save ok" || bad "save failed"
grep -q 'farewell' "$FILE" && ok "saved to disk" || bad "disk file stale"

echo
echo "-- final buffer:"
"$COOP" buffer

echo
echo "passed $PASS, failed $FAIL"
[ "$FAIL" -eq 0 ]
