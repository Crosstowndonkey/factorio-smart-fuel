#!/bin/bash
# Runs the test harness headless in a throwaway folder (never touches ~/.factorio).
# Usage: tools/run_tests.sh [path to factorio binary]
set -e
ROOT="$(cd "$(dirname "$0")/.." && pwd)"
FACTORIO="${1:-/mnt/GamingSSD/SteamLibrary/steamapps/common/Factorio/bin/x64/factorio}"
WORK="$(mktemp -d)"
trap '[ -n "$KEEP" ] || rm -rf "$WORK"' EXIT
[ -n "$KEEP" ] && echo "WORK=$WORK"
mkdir -p "$WORK/mods" "$WORK/write"
cp -R "$ROOT/smart-fuel" "$WORK/mods/smart-fuel"
# Only a mod may change its own settings. Give the test copy (never the real mod) a way for the harness to do it.
cat >> "$WORK/mods/smart-fuel/control.lua" <<'LUA'

remote.add_interface("sf-test-settings", {set = function(name, value) settings.global[name] = {value = value} end})
LUA
ln -s "$ROOT/tests/sf-tests" "$WORK/mods/sf-tests"
cat > "$WORK/mods/mod-list.json" <<JSON
{"mods":[{"name":"base","enabled":true},{"name":"space-age","enabled":true},{"name":"quality","enabled":true},
{"name":"elevated-rails","enabled":true},{"name":"recycler","enabled":true},
{"name":"smart-fuel","enabled":true},{"name":"sf-tests","enabled":true}]}
JSON
printf '[path]\nread-data=__PATH__system-read-data__\nwrite-data=%s\n' "$WORK/write" > "$WORK/config.ini"
"$FACTORIO" -c "$WORK/config.ini" --mod-directory "$WORK/mods" --create "$WORK/test.zip" --map-gen-settings "$ROOT/tests/map-gen-settings.json" > "$WORK/create.log" 2>&1 || { cat "$WORK/create.log"; exit 1; }
grep "^STA" "$WORK/create.log" || true
"$FACTORIO" -c "$WORK/config.ini" --mod-directory "$WORK/mods" --benchmark "$WORK/test.zip" \
  --benchmark-ticks 6100 --benchmark-runs 1 > "$WORK/run.log" 2>&1 || true
grep -E "^STA" "$WORK/run.log" || true
grep -q "Error" "$WORK/run.log" && sed -n "/Error/,+12p" "$WORK/run.log" | head -30 || true
grep -q "Error" "$WORK/create.log" && grep -A5 "Error" "$WORK/create.log" || true

# A save made with 0.1.0 (from git) that holds a stuck request, then loaded with the current version.
mkdir -p "$WORK/old/mods"
git -C "$ROOT" archive 1777ba2 smart-fuel | tar -x -C "$WORK/old/mods"
ln -s "$ROOT/tests/sf-migration" "$WORK/old/mods/sf-migration"
ln -s "$ROOT/tests/sf-migration" "$WORK/mods/sf-migration"
cat > "$WORK/old/mods/mod-list.json" <<JSON
{"mods":[{"name":"base","enabled":true},{"name":"space-age","enabled":true},{"name":"quality","enabled":true},
{"name":"elevated-rails","enabled":true},{"name":"recycler","enabled":true},
{"name":"smart-fuel","enabled":true},{"name":"sf-migration","enabled":true},{"name":"sf-tests","enabled":false}]}
JSON
\cp -f "$WORK/old/mods/mod-list.json" "$WORK/mods/mod-list.json"
"$FACTORIO" -c "$WORK/config.ini" --mod-directory "$WORK/old/mods" --create "$WORK/old.zip" --map-gen-settings "$ROOT/tests/map-gen-settings.json" > "$WORK/old-create.log" 2>&1 || { cat "$WORK/old-create.log"; exit 1; }
"$FACTORIO" -c "$WORK/config.ini" --mod-directory "$WORK/mods" --benchmark "$WORK/old.zip" \
  --benchmark-ticks 1510 --benchmark-runs 1 > "$WORK/migration.log" 2>&1 || true
grep -E "^STA" "$WORK/migration.log" || true
grep -q "Error" "$WORK/migration.log" && sed -n "/Error/,+12p" "$WORK/migration.log" | head -30 || true

# The base game alone (no Space Age, no Quality mod: the "normal" quality is hidden there). SF_SRC=<dir> tests another
# copy of the mod (used to prove a bug on an old version).
mkdir -p "$WORK/base/mods"
cp -R "${SF_SRC:-$ROOT/smart-fuel}" "$WORK/base/mods/smart-fuel"
# Lua cannot raise on_gui_opened. Call the real handler from a test-only copy of the mod.
cat >> "$WORK/base/mods/smart-fuel/control.lua" <<'LUA'

if script.test_arg == "sf-gui" then
  remote.add_interface("sf-gui-driver", {open = function(player_index, entity)
    script.get_event_handler(defines.events.on_gui_opened){player_index = player_index, entity = entity}
  end})
end
LUA
ln -s "$ROOT/tests/sf-baseonly" "$WORK/base/mods/sf-baseonly"
cat > "$WORK/base/mods/mod-list.json" <<JSON
{"mods":[{"name":"base","enabled":true},{"name":"space-age","enabled":false},{"name":"quality","enabled":false},
{"name":"elevated-rails","enabled":false},{"name":"recycler","enabled":false},
{"name":"smart-fuel","enabled":true},{"name":"sf-baseonly","enabled":true}]}
JSON
"$FACTORIO" -c "$WORK/config.ini" --mod-directory "$WORK/base/mods" --create "$WORK/base.zip" --map-gen-settings "$ROOT/tests/map-gen-settings.json" > "$WORK/base-create.log" 2>&1 || { cat "$WORK/base-create.log"; exit 1; }
"$FACTORIO" -c "$WORK/config.ini" --mod-directory "$WORK/base/mods" --benchmark "$WORK/base.zip" \
  --benchmark-ticks 3010 --benchmark-runs 1 > "$WORK/base.log" 2>&1 || true
grep -E "^STA" "$WORK/base.log" || true
grep -q "Error" "$WORK/base.log" && sed -n "/Error/,+12p" "$WORK/base.log" | head -30 || true

# Run the fuel panel checks with a real test player and GUI elements.
"$FACTORIO" -c "$WORK/config.ini" --mod-directory "$WORK/base/mods" --test-save "$WORK/base.zip" \
  --test-ticks 70 --test-arg sf-gui > "$WORK/gui.log" 2>&1 || true
grep -E "^STA" "$WORK/gui.log" || true
grep -q "Error" "$WORK/gui.log" && sed -n "/Error/,+12p" "$WORK/gui.log" | head -30 || true

# An expansion save from 0.1.2 with saved picks and a foreign proxy, reloaded with only the base game.
mkdir -p "$WORK/release/mods"
git -C "$ROOT" archive a97c8cb smart-fuel | tar -x -C "$WORK/release/mods"
ln -s "$ROOT/tests/sf-migration" "$WORK/release/mods/sf-migration"
\cp -f "$WORK/old/mods/mod-list.json" "$WORK/release/mods/mod-list.json"
"$FACTORIO" -c "$WORK/config.ini" --mod-directory "$WORK/release/mods" --create "$WORK/expansion.zip" --map-gen-settings "$ROOT/tests/map-gen-settings.json" > "$WORK/expansion-create.log" 2>&1 || { cat "$WORK/expansion-create.log"; exit 1; }
ln -s "$ROOT/tests/sf-migration" "$WORK/base/mods/sf-migration"
cat > "$WORK/base/mods/mod-list.json" <<JSON
{"mods":[{"name":"base","enabled":true},{"name":"space-age","enabled":false},{"name":"quality","enabled":false},
{"name":"elevated-rails","enabled":false},{"name":"recycler","enabled":false},
{"name":"smart-fuel","enabled":true},{"name":"sf-baseonly","enabled":false},{"name":"sf-migration","enabled":true}]}
JSON
"$FACTORIO" -c "$WORK/config.ini" --mod-directory "$WORK/base/mods" --benchmark "$WORK/expansion.zip" \
  --benchmark-ticks 1510 --benchmark-runs 1 > "$WORK/expansion.log" 2>&1 || true
grep -E "^STA" "$WORK/expansion.log" || true
grep -q "Error" "$WORK/expansion.log" && sed -n "/Error/,+12p" "$WORK/expansion.log" | head -30 || true
