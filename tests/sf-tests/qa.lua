-- Scenarios from the 0.1.1 QA pass (part of the test harness, not the mod). Each one gets its own little base,
-- 400 tiles from the others, so the robot networks never overlap. control.lua calls setup() once, on_tick()
-- every tick and final_checks() at tick 6000.

local qa = {}

local function stacks_text(e)
  if not (e and e.valid) then return "gone" end
  local inv = e.get_fuel_inventory()
  local parts = {}
  for i = 1, #inv do
    local s = inv[i]
    parts[i] = s.valid_for_read and (s.name .. (s.quality.name ~= "normal" and ("(" .. s.quality.name .. ")") or "") .. "x" .. s.count) or "-"
  end
  local text = "[" .. table.concat(parts, ", ") .. "]"
  local p = e.item_request_proxy
  if p then
    for _, r in pairs(p.item_requests) do text = text .. " wants " .. r.name .. "x" .. r.count end
    if p.removal_plan and #p.removal_plan > 0 then text = text .. " removing" end
  end
  return text
end

local function count(e, name, quality)
  return e.get_fuel_inventory().get_item_count({name = name, quality = quality or "normal"})
end
local function fuel_total(e)
  local inv = e.get_fuel_inventory()
  local n = 0
  for i = 1, #inv do if inv[i].valid_for_read then n = n + inv[i].count end end
  return n
end

-- A powered roboport with robots and a chest (storage by default) holding the given items.
local function base(s, f, cx, items, chest_name, robots)
  local cy = 0
  s.request_to_generate_chunks({cx, cy}, 3)
  s.force_generate_chunk_requests()
  local tiles = {}
  for x = cx - 40, cx + 40 do for y = cy - 40, cy + 40 do table.insert(tiles, {name = "concrete", position = {x, y}}) end end
  s.set_tiles(tiles)
  for _, e in pairs(s.find_entities_filtered{area = {{cx - 40, cy - 40}, {cx + 40, cy + 40}}}) do e.destroy() end
  if robots == 0 then return nil end
  local eei = s.create_entity{name = "electric-energy-interface", position = {cx - 6, cy - 6}, force = f}
  eei.power_production = 1e9 / 60
  eei.electric_buffer_size = 1e10
  s.create_entity{name = "substation", position = {cx - 3, cy - 3}, force = f}
  local rp = s.create_entity{name = "roboport", position = {cx, cy}, force = f}
  rp.insert{name = "construction-robot", count = robots or 50}
  rp.energy = 1e8
  local chest = s.create_entity{name = chest_name or "storage-chest", position = {cx + 3, cy - 3}, force = f}
  for _, it in pairs(items) do chest.insert(it) end
  return chest
end

local function place(s, f, name, x, y, load)
  local e = s.create_entity{name = name, position = {x, y}, force = f}
  if not e then error("could not place " .. name) end
  if load then e.insert(load) end
  script.raise_script_built{entity = e}
  return e
end

function qa.setup(f)
  local s = game.surfaces.nauvis
  f.create_ghost_on_entity_death = true
  local Q = {}
  storage.qa = Q

  -- 1. eight empty furnaces, 100 coal and 300 wood: nobody may wait forever for coal that another furnace got
  base(s, f, 400, {{name = "coal", count = 100}, {name = "wood", count = 300}})
  Q.scarce = {}
  for i = 0, 7 do table.insert(Q.scarce, place(s, f, "stone-furnace", 390 + i * 3, 15)) end

  -- 2. a request whose coal is taken away before the robots get it: cancelled, and wood goes in instead
  Q.stuck_chest = base(s, f, 800, {{name = "coal", count = 200}, {name = "wood", count = 100}})
  Q.stuck = place(s, f, "stone-furnace", 800, 15)

  -- 3. a reactor whose spent cells have nowhere to go (no storage chest): it must still get new cells
  base(s, f, 1200, {{name = "uranium-fuel-cell", count = 20}}, "passive-provider-chest")
  Q.reactor = place(s, f, "nuclear-reactor", 1200, 15)
  Q.reactor.get_burnt_result_inventory().insert{name = "depleted-uranium-fuel-cell", count = 3}

  -- 4. vehicles are never left without fuel during a swap
  base(s, f, 1600, {{name = "rocket-fuel", count = 60}, {name = "coal", count = 100}})
  for y = -24, 24, 2 do s.create_entity{name = "straight-rail", position = {1615, y}, force = f} end
  Q.loco = place(s, f, "locomotive", 1615, 0, {name = "coal", count = 5})
  Q.loco.train.manual_mode = true
  Q.driven_car = place(s, f, "car", 1590, 15, {name = "coal", count = 5})
  Q.driver = s.create_entity{name = "character", position = {1590, 18}, force = f}
  Q.driven_car.set_driver(Q.driver)
  Q.ever_empty = {}

  -- 15 / 16 (see the steps below)
  base(s, f, 6800, {}, nil, 0)
  base(s, f, 7200, {{name = "uranium-fuel-cell", count = 20}})
  for y = -38, 38, 2 do s.create_entity{name = "straight-rail", position = {7215, y}, force = f} end
  Q.nuclear_loco = place(s, f, "sf-nuclear-locomotive", 7215, 0)

  -- 5. Space Age fuels: no eggs, seeds or fruit in machines or vehicles; spoilage before solid fuel
  base(s, f, 2000, {{name = "spoilage", count = 1000}, {name = "biter-egg", count = 100}, {name = "yumako", count = 300},
    {name = "yumako-seed", count = 50}, {name = "jellynut", count = 100}, {name = "coal", count = 200}})
  Q.gleba_furnace = place(s, f, "stone-furnace", 2000, 15)
  Q.gleba_car = place(s, f, "car", 2010, 15)
  base(s, f, 2400, {{name = "spoilage", count = 500}, {name = "solid-fuel", count = 100}})
  Q.spoilage_furnace = place(s, f, "stone-furnace", 2400, 15)
  base(s, f, 2800, {{name = "biter-egg", count = 100}, {name = "yumako", count = 300}, {name = "tree-seed", count = 50}})
  Q.nothing_furnace = place(s, f, "stone-furnace", 2800, 15)
  Q.nothing_car = place(s, f, "car", 2810, 15)

  -- 6. captive spawners get bioflux; fusion reactors get a couple of cells, like nuclear reactors
  base(s, f, 3200, {{name = "bioflux", count = 200}, {name = "fusion-power-cell", count = 10}})
  Q.spawner = place(s, f, "captive-biter-spawner", 3200, 15)
  Q.fusion = place(s, f, "fusion-reactor", 3212, 15)

  -- 7. quality: a car takes legendary rocket fuel (bonus 4.4) over normal nuclear fuel (3.65)
  base(s, f, 3600, {{name = "nuclear-fuel", count = 1}, {name = "rocket-fuel", quality = "legendary", count = 20}})
  Q.quality_car = place(s, f, "car", 3600, 15)
  -- ... but legendary coal is no better than normal coal: no swap, and machines take the normal coal (even when
  -- there is more legendary)
  base(s, f, 4000, {{name = "coal", quality = "legendary", count = 300}, {name = "coal", count = 100}})
  Q.coal_car = place(s, f, "car", 4000, 15, {name = "coal", count = 30})
  Q.coal_furnace = place(s, f, "stone-furnace", 4010, 15)

  -- 8. a player's personal roboport is not a supply (the default)
  base(s, f, 4400, {}, nil, 0)
  Q.walker = s.create_entity{name = "character", position = {4400, 0}, force = f}
  local armor = Q.walker.get_inventory(defines.inventory.character_armor)
  armor.insert{name = "mech-armor"}
  local grid = armor[1].grid
  grid.put{name = "fusion-reactor-equipment"}
  grid.put{name = "personal-roboport-mk2-equipment"}
  grid.put{name = "personal-roboport-mk2-equipment"}
  Q.walker.insert{name = "construction-robot", count = 20}
  Q.walker.insert{name = "coal", count = 200}
  Q.walker_furnace = place(s, f, "stone-furnace", 4403, 3)

  -- 9. machines marked for deconstruction or upgrade aren't fuelled
  base(s, f, 4800, {{name = "coal", count = 200}})
  Q.decon = place(s, f, "stone-furnace", 4800, 15)
  Q.decon.order_deconstruction(f)
  Q.upgrade = place(s, f, "stone-furnace", 4810, 15)
  Q.upgrade.order_upgrade{force = f, target = "steel-furnace"} -- (no steel furnace in storage: stays marked)
  Q.decon_proxy = false

  -- 10. a pick survives an upgrade by robots and being destroyed and rebuilt from the ghost
  base(s, f, 5200, {{name = "coal", count = 500}, {name = "wood", count = 300}, {name = "steel-furnace", count = 1},
    {name = "stone-furnace", count = 1}})
  Q.up = place(s, f, "stone-furnace", 5200, 15)
  remote.call("smart-fuel", "set_fuel", Q.up, "wood", "normal")
  Q.up.order_upgrade{force = f, target = "steel-furnace"}
  Q.dies = place(s, f, "stone-furnace", 5210, 15)
  remote.call("smart-fuel", "set_fuel", Q.dies, "wood", "normal")

  -- 11. a locomotive locked to rocket fuel, with some in and coal beside it: coal out, no overfilled slot
  base(s, f, 5600, {{name = "rocket-fuel", count = 100}})
  for y = -24, 24, 2 do s.create_entity{name = "straight-rail", position = {5615, y}, force = f} end
  Q.locked_loco = s.create_entity{name = "locomotive", position = {5615, 0}, force = f}
  Q.locked_loco.train.manual_mode = true
  local inv = Q.locked_loco.get_fuel_inventory()
  inv[1].set_stack{name = "rocket-fuel", count = 10}
  inv[2].set_stack{name = "coal", count = 50}
  script.raise_script_built{entity = Q.locked_loco}
  remote.call("smart-fuel", "set_fuel", Q.locked_loco, "rocket-fuel", "normal")

  -- 12. a pick with a quality this game doesn't have (a blueprint from another mod set) is ignored
  Q.bogus = place(s, f, "stone-furnace", 5210, 25)
  remote.call("smart-fuel", "set_fuel", Q.bogus, "coal", "no-such-quality")

  -- 13. a space platform: the hub supplies fuel
  local platform = f.create_space_platform{name = "sf-test", planet = "nauvis", starter_pack = "space-platform-starter-pack"}
  Q.platform = platform

  -- No new cells in storage: the robots should still take away the spent ones.
  Q.spent_chest = base(s, f, 6000, {}, nil, 1)
  Q.spent_reactor = place(s, f, "nuclear-reactor", 6030, 25)
  Q.spent_reactor.get_burnt_result_inventory().insert{name = "depleted-uranium-fuel-cell", count = 3}

  -- 14. a setting changed while robots are on their way: requests it no longer allows are withdrawn at once.
  -- The machines are built late (see on_tick), when the rest of the test base has settled, and each setting is
  -- put back one tick later.
  base(s, f, 6400, {{name = "wood", count = 300}})
  Q.ban = {}
end

-- 14: build at `at`; when its request appears, change `setting`; one tick later note whether the request is
-- gone and put the setting back.
local BAN_STEPS = {
  {key = "never", at = 4100, setting = "sf-never", value = "wood",
    build = function(s, f) return place(s, f, "stone-furnace", 6390, 25) end},
  {key = "stationary", at = 4400, setting = "sf-stationary-never", value = "rocket-fuel, nuclear-fuel, wood",
    build = function(s, f) return place(s, f, "stone-furnace", 6400, 25) end},
  {key = "burnt", at = 4700, setting = "sf-remove-burnt", value = false,
    build = function(s, f)
      local r = place(s, f, "nuclear-reactor", 6420, 25)
      r.get_burnt_result_inventory().insert{name = "depleted-uranium-fuel-cell", count = 3}
      return r
    end},
}
local function ban_step(Q, tick)
  for _, step in ipairs(BAN_STEPS) do
    local st = Q.ban[step.key]
    if tick == step.at then
      Q.ban[step.key] = {entity = step.build(game.surfaces.nauvis, game.forces.player)}
    elseif st and not st.changed and st.entity.item_request_proxy then
      st.old = settings.global[step.setting].value
      remote.call("sf-test-settings", "set", step.setting, step.value)
      st.changed = tick
    elseif st and st.changed and not st.restored and tick > st.changed then
      st.cancelled = st.entity.item_request_proxy == nil
      remote.call("sf-test-settings", "set", step.setting, st.old)
      st.restored = true
    end
  end
end

-- 15 (0.1.4 pass): a blueprint pasted over a machine that is already standing
local function paste_over(Q)
  local s = game.surfaces.nauvis
  local source = place(s, "player", "stone-furnace", 6800, 15)
  local inv = game.create_inventory(1)
  local bp = inv[1]
  bp.set_stack{name = "blueprint"}
  bp.create_blueprint{surface = s, force = "player", area = source.selection_box}
  local function paste(old, tag)
    local fur = place(s, "player", "stone-furnace", 6810, 15)
    remote.call("smart-fuel", "set_fuel", fur, old)
    if tag then bp.set_blueprint_entity_tag(1, "sf_fuel", tag) else bp.set_blueprint_entity_tags(1, {}) end
    bp.build_blueprint{surface = s, force = "player", position = fur.position, raise_built = true}
    local c = remote.call("smart-fuel", "get_fuel", fur)
    fur.destroy()
    return c and c.name or "none"
  end
  Q.paste = {new = paste(nil, {name = "wood", quality = "normal"}), changed = paste("coal", {name = "wood", quality = "normal"}),
    untagged = paste("coal", nil), bad = paste("coal", {name = "no-such-fuel"}) .. " " .. paste("coal", 42) .. " " .. paste("coal", {name = "wood", quality = {}})}
  source.destroy()
  inv.destroy()
end

-- 16 (0.1.4 pass): a locomotive that burns fuel cells drives past the robots for a while, then stops
local function nuclear_loco_step(Q, tick)
  local loco = Q.nuclear_loco
  if tick < 600 then
    loco.train.speed = (tick % 200 < 100) and 0.2 or -0.2
    if tick > 1 and loco.item_request_proxy then Q.asked_while_moving = true end
  elseif tick == 600 then
    loco.train.speed = 0
  end
end

function qa.on_tick(tick)
  local Q = storage.qa
  if tick == 100 then paste_over(Q) end
  nuclear_loco_step(Q, tick)
  ban_step(Q, tick)
  -- 2: take the coal away the moment the furnace asks for it
  if not Q.stuck_done and Q.stuck.item_request_proxy then
    Q.stuck_chest.remove_item{name = "coal", count = 1000}
    Q.stuck_done = tick
  end
  -- 3: the first cells are in; now pretend they've burned, so the reactor needs more
  if tick == 3000 then
    Q.reactor_before = Q.reactor.get_fuel_inventory().get_item_count("uranium-fuel-cell")
    Q.reactor.get_fuel_inventory().clear()
  end
  -- 4: watch the vehicles every tick
  for _, key in pairs({"loco", "driven_car", "locked_loco"}) do
    if tick > 1 and fuel_total(Q[key]) == 0 then Q.ever_empty[key] = true end
  end
  -- 9
  if Q.decon.valid and Q.decon.item_request_proxy then Q.decon_proxy = true end
  -- 10: kill the second furnace once its pick is in place
  if tick == 30 then Q.dies.die() end
  -- 13: build on the platform once its hub exists
  local platform = Q.platform
  if not Q.platform_built and platform.valid and tick > 5 then
    if not platform.hub then platform.apply_starter_pack() end
    local hub = platform.hub
    if hub then
      local ps = platform.surface
      local tiles = {}
      for x = -20, 20 do for y = -20, 20 do table.insert(tiles, {name = "space-platform-foundation", position = {x, y}}) end end
      ps.set_tiles(tiles)
      hub.get_inventory(defines.inventory.hub_main).insert{name = "coal", count = 100}
      local ok, e = pcall(ps.create_entity, {name = "stone-furnace", position = {8, 8}, force = "player"})
      Q.platform_furnace = ok and e or nil
      if Q.platform_furnace then script.raise_script_built{entity = Q.platform_furnace} end
      Q.platform_built = true
    end
  end
end

function qa.final_checks(check)
  local Q = storage.qa
  local s = game.surfaces.nauvis

  local ok, err = pcall(script.raise_script_built, {entity = Q.bogus, tags = {sf_fuel = 42}})
  check("a malformed fuel tag is ignored", ok and not remote.call("smart-fuel", "get_fuel", Q.bogus), tostring(err))

  for _, key in ipairs({"never", "stationary", "burnt"}) do
    local st = Q.ban[key] or {}
    check("a request the settings no longer allow is withdrawn at once (" .. key .. ")",
      st.restored and st.cancelled, serpent.line({changed = st.changed, cancelled = st.cancelled}))
  end

  -- 15
  check("a blueprint pasted over a standing furnace sets its pick", Q.paste.new == "wood" and Q.paste.changed == "wood",
    Q.paste.new .. ", " .. Q.paste.changed)
  check("a pasted blueprint without a pick, or with a broken one, leaves the furnace's own",
    Q.paste.untagged == "coal" and Q.paste.bad == "coal coal coal", Q.paste.untagged .. ", " .. Q.paste.bad)
  -- 16
  check("a moving locomotive that burns fuel cells asks for nothing", not Q.asked_while_moving, tostring(Q.asked_while_moving))
  check("... and gets its two cells once it has stopped", count(Q.nuclear_loco, "uranium-fuel-cell") == 2, stacks_text(Q.nuclear_loco))

  local spent = Q.spent_chest.get_inventory(defines.inventory.chest).get_item_count("depleted-uranium-fuel-cell")
  check("an empty reactor can send its spent cells to storage without fresh fuel",
    spent == 3, spent .. " spent cells reached storage")

  -- 1
  local fuelled, waiting, texts = 0, 0, {}
  for _, fur in ipairs(Q.scarce) do
    if fuel_total(fur) > 0 then fuelled = fuelled + 1 end
    if fur.item_request_proxy then waiting = waiting + 1 end
    table.insert(texts, stacks_text(fur))
  end
  check("scarce coal: furnaces share it and take the wood too (5 fuelled, nobody left waiting)",
    fuelled == 5 and waiting == 0, table.concat(texts, " "))

  -- 2
  check("a request whose coal vanished is cancelled and wood goes in instead",
    count(Q.stuck, "wood") > 0 and not Q.stuck.item_request_proxy, stacks_text(Q.stuck) .. " (coal taken at tick " .. tostring(Q.stuck_done) .. ")")

  -- 3
  local cells = Q.reactor.get_fuel_inventory().get_item_count("uranium-fuel-cell")
  check("a reactor whose spent cells can't be stored still gets new cells",
    (Q.reactor_before or 0) > 0 and cells > 0, "before " .. tostring(Q.reactor_before) .. ", now " .. stacks_text(Q.reactor))

  -- 4
  check("a locomotive swapping coal for rocket fuel is never left without fuel",
    not Q.ever_empty.loco and count(Q.loco, "rocket-fuel") > 0 and count(Q.loco, "coal") == 0, stacks_text(Q.loco) .. (Q.ever_empty.loco and " (was empty)" or ""))
  check("a car with a driver keeps its coal (topped up) instead of a swap that could strand it",
    not Q.ever_empty.driven_car and count(Q.driven_car, "coal") >= 30, stacks_text(Q.driven_car) .. (Q.ever_empty.driven_car and " (was empty)" or ""))

  -- 5
  check("furnace next to spoilage, eggs, fruit and seeds gets coal", count(Q.gleba_furnace, "coal") > 0, stacks_text(Q.gleba_furnace))
  check("car next to eggs, fruit and seeds gets coal", count(Q.gleba_car, "coal") > 0, stacks_text(Q.gleba_car))
  check("with no basic fuel, a furnace burns spoilage before solid fuel", count(Q.spoilage_furnace, "spoilage") > 0, stacks_text(Q.spoilage_furnace))
  check("eggs, fruit and seeds are never chosen automatically",
    fuel_total(Q.nothing_furnace) == 0 and fuel_total(Q.nothing_car) == 0 and not Q.nothing_furnace.item_request_proxy and not Q.nothing_car.item_request_proxy,
    stacks_text(Q.nothing_furnace) .. " " .. stacks_text(Q.nothing_car))

  -- 6
  check("a captive spawner is fed bioflux", count(Q.spawner, "bioflux") > 0, stacks_text(Q.spawner))
  local fusion_kind = remote.call("smart-fuel", "kind", Q.fusion)
  check("a fusion reactor is a reactor and keeps 2 cells", fusion_kind == "reactor" and count(Q.fusion, "fusion-power-cell") == 2,
    tostring(fusion_kind) .. " " .. stacks_text(Q.fusion))

  -- 7
  check("a car takes legendary rocket fuel over normal nuclear fuel (quality bonus)",
    count(Q.quality_car, "rocket-fuel", "legendary") > 0, stacks_text(Q.quality_car))
  check("normal coal is not swapped for legendary coal", count(Q.coal_car, "coal") == 30 and count(Q.coal_car, "coal", "legendary") == 0,
    stacks_text(Q.coal_car))
  check("a furnace takes normal coal, not the legendary", count(Q.coal_furnace, "coal") > 0 and count(Q.coal_furnace, "coal", "legendary") == 0,
    stacks_text(Q.coal_furnace))

  -- 8
  local nets = s.find_logistic_networks_by_construction_area(Q.walker_furnace.position, "player")
  local mobile = nets[1] and nets[1].cells[1] and nets[1].cells[1].mobile
  check("the coal a player carries is not handed out (personal roboport)",
    mobile and fuel_total(Q.walker_furnace) == 0 and not Q.walker_furnace.item_request_proxy and Q.walker.get_item_count("coal") == 200,
    #nets .. " network(s), mobile " .. tostring(mobile) .. ", " .. stacks_text(Q.walker_furnace) .. ", player coal " .. Q.walker.get_item_count("coal"))

  -- 9
  check("a furnace marked for deconstruction never asked for fuel", not Q.decon_proxy, Q.decon.valid and stacks_text(Q.decon) or "deconstructed")
  check("a furnace marked for upgrade is not fuelled", Q.upgrade.valid and fuel_total(Q.upgrade) == 0 and not Q.upgrade.item_request_proxy,
    stacks_text(Q.upgrade))

  -- 10
  local up = s.find_entities_filtered{name = "steel-furnace", position = {5200, 15}, radius = 1}[1]
  local up_pick = up and remote.call("smart-fuel", "get_fuel", up)
  check("a picked fuel survives a robot upgrade (stone -> steel furnace)", up_pick and up_pick.name == "wood" and count(up, "wood") > 0,
    up and (serpent.line(up_pick) .. " " .. stacks_text(up)) or "no steel furnace")
  local reb = s.find_entities_filtered{name = "stone-furnace", position = {5210, 15}, radius = 1}[1]
  local reb_pick = reb and remote.call("smart-fuel", "get_fuel", reb)
  check("a picked fuel survives being destroyed and rebuilt from the ghost", reb_pick and reb_pick.name == "wood" and count(reb, "wood") > 0,
    reb and (serpent.line(reb_pick) .. " " .. stacks_text(reb)) or "not rebuilt")

  -- 11
  local rf = count(Q.locked_loco, "rocket-fuel")
  local slot_ok = true
  local inv = Q.locked_loco.get_fuel_inventory()
  for i = 1, #inv do if inv[i].valid_for_read and inv[i].count > inv[i].prototype.stack_size then slot_ok = false end end
  check("a locomotive locked to rocket fuel loses its coal and is never empty", count(Q.locked_loco, "coal") == 0 and rf >= 10 and slot_ok
    and not Q.ever_empty.locked_loco, stacks_text(Q.locked_loco))

  -- 12
  check("a pick with an unknown quality is ignored", remote.call("smart-fuel", "get_fuel", Q.bogus) == nil, stacks_text(Q.bogus))

  -- 13
  if Q.platform_furnace and Q.platform_furnace.valid then
    check("a furnace on a space platform is fuelled from the hub", count(Q.platform_furnace, "coal") > 0, stacks_text(Q.platform_furnace))
  else
    check("a furnace could be placed on the space platform", false, "built " .. tostring(Q.platform_built))
  end
end

return qa
