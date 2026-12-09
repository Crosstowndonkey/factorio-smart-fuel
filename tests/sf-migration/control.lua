-- Save checks for a stuck 0.1.0 request and for removing Space Age and Quality from a 0.1.2 save.

script.on_init(function()
  local s = game.surfaces.nauvis
  local f = game.forces.player
  f.research_all_technologies()
  s.request_to_generate_chunks({0, 0}, 2)
  s.force_generate_chunk_requests()
  local tiles = {}
  for x = -30, 30 do for y = -30, 30 do table.insert(tiles, {name = "concrete", position = {x, y}}) end end
  s.set_tiles(tiles)
  for _, e in pairs(s.find_entities_filtered{area = {{-30, -30}, {30, 30}}}) do if e.type ~= "character" then e.destroy() end end
  local eei = s.create_entity{name = "electric-energy-interface", position = {-6, -6}, force = f}
  eei.power_production = 1e9 / 60
  eei.electric_buffer_size = 1e10
  s.create_entity{name = "substation", position = {-3, -3}, force = f}
  local rp = s.create_entity{name = "roboport", position = {0, 0}, force = f}
  rp.insert{name = "construction-robot", count = 20}
  rp.energy = 1e8
  local chest = s.create_entity{name = "storage-chest", position = {3, -3}, force = f}
  chest.insert{name = "wood", count = 100}
  local furnace = s.create_entity{name = "stone-furnace", position = {10, 10}, force = f}
  script.raise_script_built{entity = furnace}
  storage.furnace = furnace
  storage.version = script.active_mods["smart-fuel"]
  -- Keep this foreign proxy out of robot reach so it remains open across the configuration change.
  for y = -24, 24, 2 do s.create_entity{name = "straight-rail", position = {30, y}, force = f} end
  local loco = assert(s.create_entity{name = "locomotive", position = {30, 0}, force = f})
  script.raise_script_built{entity = loco}
  storage.foreign = assert(s.create_entity{name = "item-request-proxy", position = loco.position, force = f, target = loco,
    modules = {
      {id = {name = "coal", quality = "normal"}, items = {in_inventory = {{inventory = defines.inventory.fuel, stack = 0, count = 10}}}},
      {id = {name = "solid-fuel", quality = "normal"}, items = {in_inventory = {{inventory = defines.inventory.fuel, stack = 1, count = 10}}}},
    }})
  assert(#storage.foreign.item_requests == 2)
  if storage.version == "0.1.2" then
    -- This save will be loaded with Space Age and Quality disabled.
    storage.chest = chest
    remote.call("smart-fuel", "set_fuel", furnace, "carbon", "normal")
    assert(remote.call("smart-fuel", "get_fuel", furnace).name == "carbon")
    storage.quality_furnace = assert(s.create_entity{name = "stone-furnace", position = {14, 10}, force = f})
    script.raise_script_built{entity = storage.quality_furnace}
    remote.call("smart-fuel", "set_fuel", storage.quality_furnace, "wood", "legendary")
    assert(remote.call("smart-fuel", "get_fuel", storage.quality_furnace).quality == "legendary")

    -- Prevent serving the stale picks before the test can report them.
    storage.chest.get_inventory(defines.inventory.chest).clear()
    storage.port = rp
    rp.get_inventory(defines.inventory.roboport_robot).clear()
    return
  end
  -- what 0.1.0 left behind when the coal it asked for was used up: a request that can never be filled
  s.create_entity{name = "item-request-proxy", position = furnace.position, force = f, target = furnace,
    modules = {{id = {name = "coal", quality = "normal"}, items = {in_inventory = {{inventory = defines.inventory.fuel, stack = 0, count = 50}}}}}}
end)

script.on_event(defines.events.on_tick, function(e)
  if storage.version == "0.1.2" then
    if e.tick == 120 then
      local function check(label, ok)
        print("STA " .. (ok and "PASS " or "FAIL ") .. label)
      end
      assert(not prototypes.item.carbon and not prototypes.quality.legendary)
      check("configuration change keeps a foreign two-item fuel proxy",
        storage.foreign.valid and #storage.foreign.item_requests == 2)
      local fuel_pick = remote.call("smart-fuel", "get_fuel", storage.furnace)
      local quality_pick = remote.call("smart-fuel", "get_fuel", storage.quality_furnace)
      check("configuration change clears a pick for a removed fuel", not fuel_pick)
      check("configuration change clears a pick for a removed quality", not quality_pick)
      storage.can_refuel = not fuel_pick and not quality_pick
      if storage.can_refuel then
        storage.port.insert{name = "construction-robot", count = 20}
        storage.chest.insert{name = "wood", count = 200}
      end
    elseif e.tick == 1500 then
      local a = storage.furnace.get_fuel_inventory().get_item_count("wood")
      local b = storage.quality_furnace.get_fuel_inventory().get_item_count("wood")
      print(string.format("STA %s both furnaces return to automatic after their picks are removed (wood %d, %d)",
        storage.can_refuel and a > 0 and b > 0 and "PASS" or "FAIL", a, b))
    end
    return
  end
  if e.tick ~= 1500 then return end
  local foreign_ok = storage.foreign.valid and #storage.foreign.item_requests == 2
  print("STA " .. (foreign_ok and "PASS" or "FAIL") .. " legacy migration keeps a foreign two-item fuel proxy")
  local furnace = storage.furnace
  if not furnace.valid then
    print("STA FAIL the furnace in the migration save is gone")
    return
  end
  local wood = furnace.get_fuel_inventory().get_item_count("wood")
  local ok = wood > 0 and not furnace.item_request_proxy
  print(string.format("STA %s a stuck request in a %s save is cleared after the update, and wood goes in (wood %d, now on %s)",
    ok and "PASS" or "FAIL", storage.version, wood, script.active_mods["smart-fuel"]))
end)
