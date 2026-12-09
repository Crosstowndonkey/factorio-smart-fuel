-- Test harness for Smart Fuel (not part of the mod): the base game alone, without Space Age or the Quality mod.
-- There the "normal" quality is hidden, and 0.1.1 found no fuel at all because of that.

local function fuel_of(e)
  local inv = e.get_fuel_inventory()
  for i = 1, #inv do
    if inv[i].valid_for_read then return inv[i].name, inv[i].quality.name, inv[i].count end
  end
  return nil, nil, 0
end

local function check(name, ok, detail)
  print(string.format("STA %s %s (%s)", ok and "PASS" or "FAIL", name, detail))
  if not ok then storage.failed = (storage.failed or 0) + 1 end
end

script.on_init(function()
  local f = game.forces.player
  f.research_all_technologies()
  local s = game.surfaces.nauvis
  s.always_day = true
  s.peaceful_mode = true
  local area = {{-40, -40}, {40, 40}}
  for _, e in pairs(s.find_entities_filtered{area = area}) do if e.type ~= "character" then e.destroy() end end
  for _, e in pairs(s.find_entities_filtered{force = "enemy"}) do e.destroy() end
  local tiles = {}
  for x = -40, 40 do for y = -40, 40 do table.insert(tiles, {name = "concrete", position = {x, y}}) end end
  s.set_tiles(tiles)

  local eei = s.create_entity{name = "electric-energy-interface", position = {-6, -6}, force = f}
  eei.power_production = 1e9 / 60
  eei.electric_buffer_size = 1e10
  s.create_entity{name = "substation", position = {-3, -3}, force = f}
  local rp = s.create_entity{name = "roboport", position = {0, 0}, force = f}
  rp.insert{name = "construction-robot", count = 50}
  rp.energy = 1e8
  local c = s.create_entity{name = "storage-chest", position = {3, -3}, force = f}
  c.insert{name = "coal", count = 400}
  c.insert{name = "solid-fuel", count = 300}
  c.insert{name = "uranium-fuel-cell", count = 10}

  local T = {}
  local function place(key, name, pos)
    T[key] = s.create_entity{name = name, position = pos, force = f}
    if not T[key] then print("STA setup: could not place " .. key) end
  end
  place("furnace", "stone-furnace", {10, 10})
  place("boiler", "boiler", {16, 10})
  place("drill", "burner-mining-drill", {22, 10})
  place("reactor", "nuclear-reactor", {-14, 14})
  place("car", "car", {-8, 22})
  for y = -24, 24, 2 do s.create_entity{name = "straight-rail", position = {30, y}, force = f} end
  place("loco", "locomotive", {30, 0})
  place("picked", "steel-furnace", {10, 20})
  storage.T = T
  for _, e in pairs(T) do script.raise_script_built{entity = e} end
  remote.call("smart-fuel", "set_fuel", T.picked, "solid-fuel", "normal")
end)

script.on_event(defines.events.on_tick, function(e)
  if script.test_arg == "sf-gui" then
    local player = assert(game.get_player(1))
    local furnace = storage.T.furnace
    if e.tick == 1 then
      player.teleport({10, 8}, furnace.surface)
      player.opened = furnace
      remote.call("sf-gui-driver", "open", player.index, furnace)
    elseif e.tick == 2 then
      local frame = player.gui.relative.sf_panel
      check("opening a furnace shows the fuel panel", frame and frame.row and frame.row.sf_pick, tostring(frame))
      remote.call("smart-fuel", "set_fuel", furnace, "wood", "normal")
    elseif e.tick == 3 then
      local frame = player.gui.relative.sf_panel
      local pick = frame and frame.row.sf_pick.elem_value
      check("an open fuel panel reflects a changed choice", pick and pick.name == "wood", serpent.line(pick))
      furnace.destroy()
    elseif e.tick == 61 then
      check("destroying the open furnace removes the fuel panel", not player.gui.relative.sf_panel, tostring(player.opened))
      script.finish_test((storage.failed or 0) == 0)
    end
    return
  end
  if e.tick ~= 3000 then return end
  local T = storage.T
  local normal = prototypes.quality.normal
  check("base only: the normal quality is hidden (the case this suite covers)", normal and normal.hidden,
    "hidden=" .. tostring(normal and normal.hidden))
  local want = {furnace = "coal", boiler = "coal", drill = "coal", reactor = "uranium-fuel-cell",
    car = "solid-fuel", loco = "solid-fuel", picked = "solid-fuel"}
  for _, key in ipairs{"furnace", "boiler", "drill", "reactor", "car", "loco", "picked"} do
    local n, q, c = fuel_of(T[key])
    check("base only: " .. key .. " gets " .. want[key], n == want[key] and q == "normal" and c > 0,
      tostring(n) .. "/" .. tostring(q) .. " x" .. c)
  end
  print("STA DONE failures=" .. (storage.failed or 0))
end)
