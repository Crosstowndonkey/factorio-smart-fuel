-- Test harness for Smart Fuel (not part of the mod): a save made with 0.1.0 that holds a stuck request, loaded
-- with the new version. tools/run_tests.sh creates the save with the 0.1.0 mod (from git), then runs it with the
-- current one, which must adopt the old request and cancel it.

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
  -- what 0.1.0 left behind when the coal it asked for was used up: a request that can never be filled
  s.create_entity{name = "item-request-proxy", position = furnace.position, force = f, target = furnace,
    modules = {{id = {name = "coal", quality = "normal"}, items = {in_inventory = {{inventory = defines.inventory.fuel, stack = 0, count = 50}}}}}}
  storage.furnace = furnace
  storage.version = script.active_mods["smart-fuel"]
end)

script.on_event(defines.events.on_tick, function(e)
  if e.tick ~= 1500 then return end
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
