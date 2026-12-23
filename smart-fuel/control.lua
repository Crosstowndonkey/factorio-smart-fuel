-- Smart Fuel
-- Keeps everything that burns fuel (furnaces, boilers, burner drills and inserters, locomotives, cars, heating
-- towers, nuclear and fusion reactors, biochambers, captive spawners, and modded burners) fuelled.
--
-- How it works: every burner is checked in rotation. When its fuel runs low, the mod creates an "item request"
-- for it - the same thing a blueprint makes when it asks for modules - and construction robots bring the fuel
-- from the logistic network (on space platforms, the hub throws it across). Machines that inserters keep full
-- never run low, so they are left alone.
--
-- The mod keeps track of its own open requests: what they are still waiting for is "reserved", so ten furnaces
-- don't all ask for the same fifty coal. A request that stops moving while its fuel is gone is cancelled, so the
-- machine can be fuelled with whatever there is instead.
--
-- Five kinds of burner, each with its own rule for "which fuel":
--   vehicle    (locomotive, car, tank)       the best fuel: biggest speed + acceleration bonus; swaps worse fuel out
--   stationary (furnace, boiler, drill, ...) the most plentiful basic fuel; never the fuels listed in the settings
--   reactor    (burns nuclear / fusion fuel) a few fuel cells; used-up cells are taken away
--   nutrients  (biochamber)                  a small amount of nutrients, because they spoil
--   heater     (heating tower)               like stationary, but only when the setting is on (they burn ~40 MW)
--
-- Automatic choices never use fuel that spoils (fruit, mash, jelly, eggs - eggs hatch!) or seeds, unless the
-- machine can burn nothing else (biochambers, captive spawners).
--
-- The player can also pick the fuel for one machine (a panel beside its window); that fuel is then the only one used.

local VEHICLE_TYPES = {["locomotive"] = true, ["car"] = true, ["spider-vehicle"] = true}
local CHECK_INTERVAL = 60 -- each burner is checked at most once per this many ticks
local STALE_TICKS = 1200 -- an open request with no delivery for this long, and no fuel left for it, is cancelled
local FUEL = defines.inventory.fuel
local BURNT = defines.inventory.burnt_result

local cfg = {}
local function name_set(value)
  local set = {}
  for name in string.gmatch(value, "[^%s,;]+") do set[name] = true end
  return set
end
local function read_settings()
  local s = settings.global
  cfg.fill = s["sf-fill-percent"].value / 100
  cfg.refill = s["sf-refill-percent"].value / 100
  cfg.vehicle_upgrade = s["sf-vehicle-upgrade"].value
  cfg.stationary_never = name_set(s["sf-stationary-never"].value)
  cfg.never = name_set(s["sf-never"].value)
  cfg.reactors = s["sf-reactors"].value
  cfg.reactor_keep = s["sf-reactor-keep"].value
  cfg.biochambers = s["sf-biochambers"].value
  cfg.heaters = s["sf-heating-towers"].value
  cfg.nutrient_keep = s["sf-nutrient-keep"].value
  cfg.remove_burnt = s["sf-remove-burnt"].value
  cfg.use_personal = s["sf-use-personal-roboports"].value
  cfg.per_tick = s["sf-per-tick"].value
end

---------------------------------------------------------------------------------------------------------
-- Fuels
---------------------------------------------------------------------------------------------------------

-- A dictionary or a list of names -> a set of names (the API gives fuel categories either way).
local function as_set(t)
  local set = {}
  for k, v in pairs(t or {}) do
    if type(k) == "string" then set[k] = true elseif type(v) == "string" then set[v] = true end
  end
  return set
end

-- The qualities a player can have, lowest first: {name, level}. "normal" always counts: without the Quality mod
-- (no Space Age, Space Exploration, Krastorio 2...) the game marks it hidden, yet every item is normal quality.
local quality_cache
local function qualities()
  if not quality_cache then
    quality_cache = {}
    for name, q in pairs(prototypes.quality) do
      if not q.hidden or name == "normal" then table.insert(quality_cache, {name = name, level = q.level}) end
    end
    table.sort(quality_cache, function(a, b) return a.level < b.level end)
  end
  return quality_cache
end

-- Every fuel item, once: {name, categories (set), acc, top, acc_q, top_q (vehicle bonuses, and how much each
-- quality level adds - new in Factorio 2.1), bonus (speed + acceleration at normal quality), value, stack,
-- spoils (it rots: fruit, mash, nutrients, eggs), avoid (never chosen automatically: eggs hatch, seeds are
-- for planting)}
local fuel_cache
local function all_fuels()
  if not fuel_cache then
    fuel_cache = {}
    for name, item in pairs(prototypes.get_item_filtered{{filter = "fuel"}}) do
      local acc, top = item.fuel_acceleration_multiplier or 1, item.fuel_top_speed_multiplier or 1
      table.insert(fuel_cache, {
        name = name,
        categories = as_set(item.fuel_categories),
        acc = acc, top = top,
        acc_q = item.fuel_acceleration_multiplier_quality_bonus or 0,
        top_q = item.fuel_top_speed_multiplier_quality_bonus or 0,
        bonus = acc + top,
        value = item.fuel_value or 0,
        stack = item.stack_size,
        spoils = item.get_spoil_ticks() > 0,
        avoid = item.spoil_to_trigger_result ~= nil or item.plant_result ~= nil,
      })
    end
    table.sort(fuel_cache, function(a, b) return a.name < b.name end) -- a fixed order, the same everywhere
  end
  return fuel_cache
end

-- What kind of burner is this prototype? nil = one the mod leaves alone.
local kind_cache = {}
local function kind_of(proto)
  local k = kind_cache[proto.name]
  if k ~= nil then return k or nil end
  local burner = proto.burner_prototype
  if not burner then kind_cache[proto.name] = false return nil end
  local cats = as_set(burner.fuel_categories)
  if cats["nuclear"] or cats["fusion"] then k = "reactor"
  elseif cats["nutrients"] then k = "nutrients"
  elseif proto.type == "reactor" then k = "heater" -- a heating tower (a "reactor" that burns ordinary fuel)
  elseif VEHICLE_TYPES[proto.type] then k = "vehicle"
  else k = "stationary" end
  kind_cache[proto.name] = k
  return k
end

local function burns(cats, f)
  for c in pairs(f.categories) do if cats[c] then return true end end
  return false
end

-- Machines rank fuels in groups: basic fuel (no vehicle bonus: coal, wood, carbon) first, then fuel worse than
-- basic (spoilage: burn the junk before anything good), then fuel with a bonus, smallest bonus first.
local function machine_group(f)
  if f.bonus == 2 then return 0 end
  if f.bonus < 2 then return 1 end
  return 1 + f.bonus
end

-- The fuels this burner may use automatically, already filtered by the settings, in the order to try them.
-- Machines: a list of fuels {name, bonus, ...}, best group first.
-- Vehicles: a list of options {name, quality, level, bonus, value}, one per fuel and quality, best first
-- (quality raises a fuel's vehicle bonus; on a tie the lower quality is used first, even if it holds less energy,
-- so quality fuel is only burned when it is better).
local candidate_cache = {}
local function candidates_for(entity)
  local proto = entity.prototype
  local list = candidate_cache[proto.name]
  if list then return list end
  local kind = kind_of(proto)
  local cats = as_set(proto.burner_prototype.fuel_categories)
  local machine = kind == "stationary" or kind == "heater"
  local fuels, any_fresh = {}, false
  for _, f in ipairs(all_fuels()) do
    if burns(cats, f) and not f.avoid and not cfg.never[f.name] and not (machine and cfg.stationary_never[f.name]) then
      table.insert(fuels, f)
      if not f.spoils then any_fresh = true end
    end
  end
  -- fuel that spoils only for a burner that has nothing else (biochambers, captive spawners)
  if any_fresh then
    local fresh = {}
    for _, f in ipairs(fuels) do if not f.spoils then table.insert(fresh, f) end end
    fuels = fresh
  end
  list = {}
  if kind == "vehicle" then
    for _, f in ipairs(fuels) do
      for _, q in ipairs(qualities()) do
        table.insert(list, {name = f.name, quality = q.name, level = q.level, value = f.value,
          bonus = (f.acc + f.acc_q * q.level) + (f.top + f.top_q * q.level)})
      end
    end
    table.sort(list, function(a, b)
      if math.abs(a.bonus - b.bonus) > 1e-9 then return a.bonus > b.bonus end
      if a.level ~= b.level then return a.level < b.level end -- (quality fuel only when it's better)
      if a.value ~= b.value then return a.value > b.value end
      return a.name < b.name
    end)
  else
    for _, f in ipairs(fuels) do table.insert(list, f) end
    table.sort(list, function(a, b)
      local ga, gb = machine_group(a), machine_group(b)
      if ga ~= gb then return ga < gb end
      return a.name < b.name
    end)
  end
  candidate_cache[proto.name] = list
  return list
end

-- The vehicle option for this fuel + quality, or nil if the automatic rules don't use it.
local function vehicle_option(candidates, name, quality)
  for _, o in ipairs(candidates) do if o.name == name and o.quality == quality then return o end end
end
-- Is this fuel one this machine may use automatically?
local function machine_allows(candidates, name)
  for _, f in ipairs(candidates) do if f.name == name then return true end end
  return false
end

local function reset_caches()
  candidate_cache = {}
  fuel_cache = nil
  quality_cache = nil
end

---------------------------------------------------------------------------------------------------------
-- Where the fuel comes from
---------------------------------------------------------------------------------------------------------

-- Is this a personal roboport's network (a player's armour, a spidertron, a tank)? Remembered per network,
-- since a network never changes between fixed and mobile. (Only a speed-up: every machine in a multiplayer
-- game works out the same answer, so it doesn't need to be saved.)
local mobile_cache = {}
local function is_mobile(net)
  local id = net.network_id
  local mobile = mobile_cache[id]
  if mobile == nil then
    local cell = net.cells[1]
    mobile = cell ~= nil and cell.mobile or false
    mobile_cache[id] = mobile
  end
  return mobile
end

-- Where this burner's fuel can come from: a list of {id, net} (logistic networks with construction robots that
-- reach it) or {id, inv} (a space platform's hub), or nil when nothing can deliver to it. Personal roboports
-- only count when the setting allows it, so the mod never hands out the fuel a player or spidertron carries.
local function supply_sources(entity)
  local platform = entity.surface.platform
  if platform then
    local hub = platform.hub
    if not (hub and hub.valid) then return nil end
    local inv = hub.get_inventory(defines.inventory.hub_main)
    if not inv then return nil end
    return {{id = "hub:" .. platform.index, inv = inv}}
  end
  local sources = {}
  for _, net in pairs(entity.surface.find_logistic_networks_by_construction_area(entity.position, entity.force)) do
    if net.valid and net.all_construction_robots > 0 and (cfg.use_personal or not is_mobile(net)) then
      table.insert(sources, {id = net.network_id, net = net})
    end
  end
  if #sources == 0 then return nil end
  return sources
end

local function item_key(name, quality) return name .. "/" .. quality end

-- How many of this fuel a burner may still ask for: what the best source holds, minus what this mod's other
-- open requests from that source are still waiting for. Returns the count and the id of that source.
-- (The game's own count already leaves out items robots are on their way to fetch; it doesn't know about
-- requests no robot has picked up yet - that is what the reservations are for.)
-- own: the burner's own open request, which doesn't count against itself.
local function free_count(sources, name, quality, own)
  local id_q = {name = name, quality = quality}
  local key = item_key(name, quality)
  local best, best_id = 0, nil
  for _, src in pairs(sources) do
    local n = src.inv and src.inv.get_item_count(id_q) or src.net.get_item_count(id_q)
    local by_source = storage.reserved[src.id]
    local r = by_source and by_source[key] or 0
    if own and own.supply == src.id and own.key == key then r = r - own.remaining end
    n = n - r
    if n > best then best, best_id = n, src.id end
  end
  return best, best_id
end

---------------------------------------------------------------------------------------------------------
-- The mod's open requests
--   storage.pending[unit_number] = {proxy, name, quality, key, supply, remaining, removing, progress_tick}
--     (name is nil for a request that only takes fuel away)
--   storage.reserved[source id][item key] = how many items open requests from that source still need
---------------------------------------------------------------------------------------------------------

local function reserve(supply, key, count)
  local by_source = storage.reserved[supply]
  if not by_source then
    by_source = {}
    storage.reserved[supply] = by_source
  end
  by_source[key] = (by_source[key] or 0) + count
end

-- How many items a request still has to take away.
local function removal_left(proxy)
  local n = 0
  for _, plan in pairs(proxy.removal_plan or {}) do
    for _, pos in pairs(plan.items.in_inventory or {}) do n = n + (pos.count or 1) end
  end
  return n
end

-- Once a second: re-count what every open request still needs (it shrinks as robots deliver), note which
-- ones made progress, and forget the finished ones. Rebuilding the totals from scratch keeps them exact.
local function refresh_pending()
  storage.reserved = {}
  for unit, p in pairs(storage.pending) do
    if p.proxy.valid then
      local left = 0
      if p.name then
        for _, r in pairs(p.proxy.item_requests) do
          if r.name == p.name and (r.quality or "normal") == p.quality then left = left + r.count end
        end
      end
      local removing = removal_left(p.proxy)
      if left < p.remaining or removing < p.removing then p.progress_tick = game.tick end
      p.remaining = left
      p.removing = removing
      if left > 0 then reserve(p.supply, p.key, left) end
    else
      storage.pending[unit] = nil
    end
  end
end

-- Withdraw this burner's open request (robots already carrying items take them back to storage).
local function cancel_request(unit)
  local p = storage.pending[unit]
  if not p then return end
  storage.pending[unit] = nil
  if p.proxy.valid then p.proxy.destroy() end
  if p.name then
    local by_source = storage.reserved[p.supply]
    if by_source and by_source[p.key] then by_source[p.key] = math.max(0, by_source[p.key] - p.remaining) end
  end
end

---------------------------------------------------------------------------------------------------------
-- Deciding what a burner should ask for
---------------------------------------------------------------------------------------------------------

-- Every fuel stack: {name, quality, level, count, index (0-based)}.
local function stacks_of(inv)
  local list = {}
  for i = 1, #inv do
    local s = inv[i]
    if s.valid_for_read then
      table.insert(list, {name = s.name, quality = s.quality.name, level = s.quality.level, count = s.count, index = i - 1})
    end
  end
  return list
end

local function first_empty_slot(inv)
  for i = 1, #inv do
    if not inv[i].valid_for_read then return i - 1 end
  end
end

local function total_of(stacks, name, quality)
  local n = 0
  for _, s in ipairs(stacks) do if s.name == name and s.quality == quality then n = n + s.count end end
  return n
end

-- How much of this fuel to put in.
local function amount_for(kind, fuel_name)
  local stack = prototypes.item[fuel_name].stack_size
  if kind == "reactor" then return math.min(cfg.reactor_keep, stack) end
  if kind == "nutrients" then return math.min(cfg.nutrient_keep, stack) end
  return math.max(1, math.floor(stack * cfg.fill))
end
local function refill_below(keep) return math.max(1, math.floor(keep * cfg.refill)) end

local function removal_of(stack, inventory_id)
  return {id = {name = stack.name, quality = stack.quality}, items = {in_inventory = {{inventory = inventory_id, stack = stack.index, count = stack.count}}}}
end

-- Send a request: insert (nil, or {name, quality, count, slot, supply}) and a list of removals. Remembers it and
-- reserves its items.
local function request(entity, insert, removal)
  if not insert and #removal == 0 then return end
  local proxy = entity.surface.create_entity{
    name = "item-request-proxy", position = entity.position, force = entity.force, target = entity,
    modules = insert and {{id = {name = insert.name, quality = insert.quality},
      items = {in_inventory = {{inventory = FUEL, stack = insert.slot, count = insert.count}}}}} or {},
    removal_plan = (#removal > 0) and removal or nil,
  }
  if not proxy then return end
  local p = {proxy = proxy, remaining = 0, removing = removal_left(proxy), progress_tick = game.tick}
  if insert then
    p.name, p.quality, p.key, p.supply = insert.name, insert.quality, item_key(insert.name, insert.quality), insert.supply
    p.remaining = insert.count
    reserve(p.supply, p.key, insert.count)
  end
  storage.pending[entity.unit_number] = p
end

-- An insert of up to `count` of this fuel, if the supply has any spare (all of it, with need_all):
-- {name, quality, count, slot, supply} or nil.
local function insert_of(sources, name, quality, count, slot, need_all)
  local have, supply = free_count(sources, name, quality)
  if have <= 0 or (need_all and have < count) then return nil end
  return {name = name, quality = quality, count = math.min(count, have), slot = slot, supply = supply}
end

-- The fuel to put in an empty slot of a machine (not a vehicle): the best group the supply has any of; in it,
-- normal fuel before quality fuel (quality makes no difference to a machine, so it isn't burned while there is
-- normal fuel); then the fuel the supply has the most of.
local function choose_for_machine(kind, candidates, sources, slot)
  local i = 1
  while candidates[i] do
    local group = machine_group(candidates[i])
    local first, last = i, i
    while candidates[last + 1] and machine_group(candidates[last + 1]) == group do last = last + 1 end
    for _, q in ipairs(qualities()) do
      local best
      for j = first, last do
        local f = candidates[j]
        local have, supply = free_count(sources, f.name, q.name)
        if have > 0 and (not best or have > best.have) then best = {name = f.name, have = have, supply = supply} end
      end
      if best then
        return {name = best.name, quality = q.name, count = math.min(amount_for(kind, best.name), best.have),
                slot = slot, supply = best.supply}
      end
    end
    i = last + 1
  end
  return nil
end

-- The best fuel there is for an empty slot of a vehicle.
local function choose_for_vehicle(candidates, sources, slot)
  for _, o in ipairs(candidates) do
    local ins = insert_of(sources, o.name, o.quality, amount_for("vehicle", o.name), slot)
    if ins then return ins end
  end
end

-- Is someone in this vehicle, or is it part of a train running on its schedule? Then it may drive off at any
-- moment, and taking its only fuel out (before the new fuel arrives) could strand it.
local function may_leave(entity)
  if entity.train then return not entity.train.manual_mode or entity.get_driver() ~= nil end
  if entity.get_driver() then return true end
  if entity.type == "car" and entity.get_passenger() then return true end
  return false
end

-- Put `insert` into a vehicle without ever leaving it with no fuel: into an empty slot if there is one; else in
-- place of the worst stack while other fuel stays in; a one-slot vehicle only when nobody can drive it off.
-- (Robots take fuel out before they bring the new fuel, a few seconds apart.)
-- out: the stacks that may be taken out, worst last.
local function safe_swap(entity, inv, stacks, insert, out, removal)
  local slot = first_empty_slot(inv)
  if slot then
    insert.slot = slot
    return request(entity, insert, removal)
  end
  if #out > 0 and (#stacks > 1 or not may_leave(entity)) then
    local worst = out[#out]
    insert.slot = worst.index
    table.insert(removal, removal_of(worst, FUEL))
    return request(entity, insert, removal)
  end
  request(entity, nil, removal)
end

-- The player picked a fuel for this burner: use only that one.
local function service_choice(entity, kind, inv, stacks, sources, choice, removal)
  local keep = amount_for(kind, choice.name)
  local mine, others = {}, {}
  for _, s in ipairs(stacks) do
    if s.name == choice.name and s.quality == choice.quality then table.insert(mine, s) else table.insert(others, s) end
  end
  local total = total_of(stacks, choice.name, choice.quality)
  if #others > 0 and #mine > 0 then
    -- the picked fuel is in: the rest goes back to storage
    for _, o in ipairs(others) do table.insert(removal, removal_of(o, FUEL)) end
    local ins = total < refill_below(keep) and insert_of(sources, choice.name, choice.quality, keep - total, mine[1].index)
    return request(entity, ins or nil, removal)
  end
  if #others > 0 then
    local ins = insert_of(sources, choice.name, choice.quality, keep, 0)
    if not ins then return request(entity, nil, removal) end
    if kind == "vehicle" then return safe_swap(entity, inv, stacks, ins, others, removal) end
    -- machines don't drive off: swap straight away
    for _, o in ipairs(others) do table.insert(removal, removal_of(o, FUEL)) end
    ins.slot = others[1].index
    return request(entity, ins, removal)
  end
  if total < refill_below(keep) then
    local ins = insert_of(sources, choice.name, choice.quality, keep - total, mine[1] and mine[1].index or 0)
    return request(entity, ins, removal)
  end
  request(entity, nil, removal)
end

local function service_vehicle(entity, inv, stacks, sources, removal)
  local candidates = candidates_for(entity)
  if #stacks == 0 then return request(entity, choose_for_vehicle(candidates, sources, 0), removal) end
  -- the best stack in the vehicle; fuel the automatic rules don't use (the player put it in): leave it all alone
  local best, best_opt
  for _, s in ipairs(stacks) do
    local o = vehicle_option(candidates, s.name, s.quality)
    if not o then return request(entity, nil, removal) end
    s.bonus = o.bonus
    if not best or o.bonus > best_opt.bonus + 1e-9 then best, best_opt = s, o end
  end
  local keep = amount_for("vehicle", best.name)
  local total = total_of(stacks, best.name, best.quality)
  local by_bonus = {} -- every stack, worst last
  for _, s in ipairs(stacks) do table.insert(by_bonus, s) end
  table.sort(by_bonus, function(a, b) return a.bonus > b.bonus end)

  if cfg.vehicle_upgrade then
    -- the second half of a swap: better fuel is in, so the worse fuel goes back to storage
    local worse = {}
    for _, s in ipairs(stacks) do if s.bonus < best_opt.bonus - 1e-9 then table.insert(worse, s) end end
    if #worse > 0 and total >= refill_below(keep) then
      for _, s in ipairs(worse) do table.insert(removal, removal_of(s, FUEL)) end
      return request(entity, nil, removal)
    end
    -- a full load of better fuel is spare: put it in (when that can be done without leaving the vehicle empty;
    -- otherwise it is just topped up, below)
    if first_empty_slot(inv) or #stacks > 1 or not may_leave(entity) then
      for _, o in ipairs(candidates) do
        if o.bonus <= best_opt.bonus + 1e-9 then break end
        local ins = insert_of(sources, o.name, o.quality, amount_for("vehicle", o.name), 0, true)
        if ins then return safe_swap(entity, inv, stacks, ins, by_bonus, removal) end
      end
    end
  end

  -- running low: top up with the same fuel, or put the best fuel there is in a free slot
  if total < refill_below(keep) then
    local ins = insert_of(sources, best.name, best.quality, keep - total, best.index)
    if not ins then
      local slot = first_empty_slot(inv)
      ins = slot and choose_for_vehicle(candidates, sources, slot)
    end
    return request(entity, ins or nil, removal)
  end
  request(entity, nil, removal)
end

local function service_machine(entity, kind, inv, stacks, sources, removal)
  local candidates = candidates_for(entity)
  local loaded = stacks[1]
  if not loaded then return request(entity, choose_for_machine(kind, candidates, sources, 0), removal) end
  if not machine_allows(candidates, loaded.name) then return request(entity, nil, removal) end -- the player's fuel: leave it
  local keep = amount_for(kind, loaded.name)
  local total = total_of(stacks, loaded.name, loaded.quality)
  if total < refill_below(keep) then
    -- running low: top up with the same fuel, or put another fuel in a free slot
    local ins = insert_of(sources, loaded.name, loaded.quality, keep - total, loaded.index)
    if not ins then
      local slot = first_empty_slot(inv)
      ins = slot and choose_for_machine(kind, candidates, sources, slot)
    end
    return request(entity, ins or nil, removal)
  end
  request(entity, nil, removal)
end

-- Does this burner need fuel now? (Empty, or below the refill mark.)
local function needs_fuel(entity, kind)
  local inv = entity.get_fuel_inventory()
  if not inv then return false end
  local stacks = stacks_of(inv)
  if #stacks == 0 then return true end
  local s = stacks[1]
  return total_of(stacks, s.name, s.quality) < refill_below(amount_for(kind, s.name))
end

local function enabled(kind)
  if kind == "reactor" then return cfg.reactors end
  if kind == "nutrients" then return cfg.biochambers end
  if kind == "heater" then return cfg.heaters end
  return true
end

-- A setting changed after this request was made: its fuel is now banned for this burner, or it only takes
-- used-up fuel away and that is switched off. (Robots carrying the fuel take it back to storage. A vehicle swap
-- puts the new fuel in before the old comes out, so cancelling it never leaves the vehicle empty.)
local function no_longer_allowed(entity, kind, p)
  if p.name then
    if cfg.never[p.name] then return true end
    local machine = kind == "stationary" or kind == "heater"
    if machine and cfg.stationary_never[p.name] and not storage.choices[entity.unit_number] then return true end
  end
  if p.remaining == 0 and p.removing > 0 and not cfg.remove_burnt then
    for _, plan in pairs(p.proxy.removal_plan or {}) do
      for _, pos in pairs(plan.items.in_inventory or {}) do
        if pos.inventory ~= BURNT then return false end
      end
    end
    return true
  end
  return false
end

-- A request is already open for this burner. Other people's requests (from a blueprint) are left alone.
-- One of ours is cancelled if the burner is about to be removed; if nothing has been delivered for a while and
-- there is no fuel left for it (the next check fuels the burner with what there is); or if all it still waits
-- for is taking fuel away (say storage is full) while the burner needs fuel.
local function check_open_request(entity, kind, proxy)
  local unit = entity.unit_number
  local p = storage.pending[unit]
  if not (p and p.proxy.valid and p.proxy == proxy) then return end
  if entity.to_be_deconstructed() or entity.to_be_upgraded() or not enabled(kind) or no_longer_allowed(entity, kind, p) then
    cancel_request(unit)
  elseif p.remaining == 0 then
    if p.removing > 0 and needs_fuel(entity, kind) then cancel_request(unit) end
  elseif game.tick - p.progress_tick >= STALE_TICKS then
    local sources = supply_sources(entity)
    if not sources or free_count(sources, p.name, p.quality, p) <= 0 then cancel_request(unit) end
  end
end

local function service(entity)
  local kind = kind_of(entity.prototype)
  if not kind then return end
  local proxy = entity.item_request_proxy
  if proxy then return check_open_request(entity, kind, proxy) end -- a delivery is already on its way
  storage.pending[entity.unit_number] = nil -- (a finished request; refresh_pending would forget it too)
  if not enabled(kind) then return end
  if entity.to_be_deconstructed() or entity.to_be_upgraded() then return end -- don't fuel what's being removed
  if VEHICLE_TYPES[entity.type] then -- (not `kind`: a modded locomotive can burn fuel cells, like a reactor)
    local moving = entity.train and entity.train.speed ~= 0 or (not entity.train and entity.speed ~= 0)
    if moving then return end -- robots can't fuel a moving vehicle
  end
  local inv = entity.get_fuel_inventory()
  if not inv or #inv == 0 then return end

  -- used-up fuel (spent fuel cells): carry it away
  local removal = {}
  if cfg.remove_burnt then
    local burnt = entity.get_burnt_result_inventory()
    if burnt then
      for i = 1, #burnt do
        local s = burnt[i]
        if s.valid_for_read then
          table.insert(removal, removal_of({name = s.name, quality = s.quality.name, count = s.count, index = i - 1}, BURNT))
        end
      end
    end
  end

  -- cheap checks first: most burners are full, and finding the networks costs more
  local stacks = stacks_of(inv)
  local choice = storage.choices[entity.unit_number]
  if choice and cfg.never[choice.name] then choice = nil end
  if #removal == 0 and #stacks > 0 and not choice and not (kind == "vehicle" and cfg.vehicle_upgrade) then
    local s = stacks[1]
    if total_of(stacks, s.name, s.quality) >= refill_below(amount_for(kind, s.name)) then return end
  end
  local sources = supply_sources(entity)
  if not sources then return end

  if choice then return service_choice(entity, kind, inv, stacks, sources, choice, removal) end
  if kind == "vehicle" then return service_vehicle(entity, inv, stacks, sources, removal) end
  service_machine(entity, kind, inv, stacks, sources, removal)
end

---------------------------------------------------------------------------------------------------------
-- Keeping the list of burners
---------------------------------------------------------------------------------------------------------

-- Entity types that have at least one burner prototype (for searches and event filters).
local burner_types
local function get_burner_types()
  if not burner_types then
    local set = {}
    for _, proto in pairs(prototypes.entity) do
      if proto.burner_prototype then set[proto.type] = true end
    end
    burner_types = {}
    for t in pairs(set) do table.insert(burner_types, t) end
    table.sort(burner_types)
  end
  return burner_types
end

local function add_burner(entity)
  if not (entity and entity.valid and entity.unit_number) then return end
  if not kind_of(entity.prototype) then return end
  if storage.burners[entity.unit_number] then return end
  storage.burners[entity.unit_number] = entity
  table.insert(storage.queue, entity.unit_number)
end

local function scan_all()
  local types = get_burner_types()
  if #types == 0 then return end
  for _, surface in pairs(game.surfaces) do
    for _, e in pairs(surface.find_entities_filtered{type = types}) do add_burner(e) end
  end
end

local function init_storage()
  storage.burners = storage.burners or {}
  storage.queue = storage.queue or {}
  storage.cursor = storage.cursor or 1
  storage.choices = storage.choices or {} -- unit_number -> {name, quality}: fuel the player picked
  storage.open_entity = storage.open_entity or {} -- player index -> the machine whose window is open
  storage.pending = storage.pending or {} -- the mod's open requests (see "The mod's open requests")
  storage.reserved = storage.reserved or {}
  storage.mined = storage.mined or {} -- picks of burners mined this tick, by spot (see on_mined)
  storage.mined_tick = storage.mined_tick or -1
end

-- 0.1.0 did not record its proxies and only ever requested one kind of fuel at a time.
-- Leave multi-item proxies alone: they came from somewhere else.
local function adopt_open_requests()
  for unit, entity in pairs(storage.burners) do
    local proxy = entity.valid and not storage.pending[unit] and entity.item_request_proxy
    if proxy then
      local reqs = proxy.item_requests
      local only_fuel = #reqs <= 1
      for _, r in pairs(reqs) do
        local item = prototypes.item[r.name]
        if not (item and item.fuel_value and item.fuel_value > 0) then only_fuel = false end
      end
      if only_fuel then
        -- Checked straight away: a hopeless one (none of its fuel left, or no supply in reach - say it was a
        -- personal roboport's) is cancelled at the burner's next check.
        local first = reqs[1]
        local p = {proxy = proxy, remaining = 0, removing = removal_left(proxy), progress_tick = game.tick - STALE_TICKS}
        if first then
          local sources = supply_sources(entity)
          p.name, p.quality = first.name, first.quality or "normal"
          p.key = item_key(p.name, p.quality)
          p.supply = sources and sources[1].id or "none"
          for _, r in pairs(reqs) do
            if r.name == p.name and (r.quality or "normal") == p.quality then p.remaining = p.remaining + r.count end
          end
        end
        storage.pending[unit] = p
      end
    end
  end
  refresh_pending()
end

script.on_init(function()
  init_storage()
  read_settings()
  scan_all()
end)

script.on_load(function() read_settings() end)

script.on_configuration_changed(function(e)
  init_storage()
  read_settings()
  reset_caches()
  kind_cache = {}
  burner_types = nil
  mobile_cache = {}
  scan_all()
  for unit, choice in pairs(storage.choices) do
    if not (prototypes.item[choice.name] and prototypes.quality[choice.quality]) then
      storage.choices[unit] = nil
      cancel_request(unit)
    end
  end
  local change = e.mod_changes and e.mod_changes[script.mod_name]
  if change and change.old_version == "0.1.0" then adopt_open_requests() else refresh_pending() end
end)

script.on_event(defines.events.on_runtime_mod_setting_changed, function(e)
  if e.setting:sub(1, 3) == "sf-" then
    read_settings()
    reset_caches()
    -- a fuel just banned or a feature just switched off: withdraw the requests it affects at once
    for unit, p in pairs(storage.pending) do
      local entity = storage.burners[unit]
      if p.proxy.valid and entity and entity.valid then
        local kind = kind_of(entity.prototype)
        if kind and (not enabled(kind) or no_longer_allowed(entity, kind, p)) then cancel_request(unit) end
      end
    end
  end
end)

local built_filter = {}
for _, t in pairs(get_burner_types()) do table.insert(built_filter, {filter = "type", type = t}) end
local function on_event_filtered(ev, handler)
  if #built_filter > 0 then script.on_event(ev, handler, built_filter) else script.on_event(ev, handler) end
end

local set_choice -- defined below

local function spot_key(entity)
  local pos = entity.position
  return entity.surface.index .. ":" .. pos.x .. ":" .. pos.y
end

-- A burner with a picked fuel was mined. If a new one is built on the same spot in the same tick, that was an
-- upgrade (quality, or stone -> steel furnace) or a fast-replace, and the new one keeps the pick (see on_built).
local function on_mined(e)
  local entity = e.entity
  local choice = entity and entity.valid and entity.unit_number and storage.choices[entity.unit_number]
  if not choice then return end
  if storage.mined_tick ~= game.tick then
    storage.mined = {}
    storage.mined_tick = game.tick
  end
  storage.mined[spot_key(entity)] = choice
end
for _, ev in pairs({defines.events.on_player_mined_entity, defines.events.on_robot_mined_entity,
                    defines.events.on_space_platform_mined_entity}) do
  on_event_filtered(ev, on_mined)
end

local function on_built(e)
  local entity = e.entity
  add_burner(entity)
  if not (entity and entity.valid) then return end
  local tag = e.tags and e.tags.sf_fuel
  if not tag and storage.mined_tick == game.tick then tag = storage.mined[spot_key(entity)] end
  if type(tag) == "table" then set_choice(entity, tag.name, tag.quality) end
end
for _, ev in pairs({defines.events.on_built_entity, defines.events.on_robot_built_entity,
                    defines.events.on_space_platform_built_entity, defines.events.script_raised_built,
                    defines.events.script_raised_revive}) do
  on_event_filtered(ev, on_built)
end

-- A blueprint was pasted over a burner that is already standing: it takes the blueprint's pick, as it takes the rest
-- of the blueprint's settings. (No pick in the blueprint: the burner keeps its own. On a ghost the game itself
-- replaces the tags.)
script.on_event(defines.events.on_blueprint_settings_pasted, function(e)
  local tag = e.tags and e.tags.sf_fuel
  if type(tag) == "table" and tag.name then set_choice(e.entity, tag.name, tag.quality, true) end
end)

-- A burner with a picked fuel was destroyed: its ghost remembers the pick, so the rebuilt one gets it back.
on_event_filtered(defines.events.on_post_entity_died, function(e)
  local choice = e.unit_number and storage.choices[e.unit_number]
  local ghost = e.ghost
  if not (choice and ghost and ghost.valid) then return end
  local tags = ghost.tags or {}
  tags.sf_fuel = {name = choice.name, quality = choice.quality}
  ghost.tags = tags
end)

-- Another mod copied a burner (e.g. a spaceship mod moving a ship): the copy is looked after too, with its pick.
on_event_filtered(defines.events.on_entity_cloned, function(e)
  add_burner(e.destination)
  local choice = e.source.valid and e.source.unit_number and storage.choices[e.source.unit_number]
  if choice and e.destination.valid then set_choice(e.destination, choice.name, choice.quality) end
end)

local close_stale_panels -- defined with the GUI handlers below

-- Check a few burners each tick, in rotation. Never more than the whole list once per CHECK_INTERVAL.
script.on_event(defines.events.on_tick, function(e)
  if e.tick % CHECK_INTERVAL == 0 then
    refresh_pending()
    close_stale_panels()
  end
  local queue = storage.queue
  local n = #queue
  if n == 0 then return end
  local count = math.min(cfg.per_tick, math.ceil(n / CHECK_INTERVAL))
  local i = storage.cursor
  while count > 0 and #queue > 0 do
    if i > #queue then i = 1 end
    local id = queue[i]
    local entity = storage.burners[id]
    if entity and entity.valid then
      service(entity)
      i = i + 1
    else
      -- the burner is gone: drop it (swap the last entry into its place)
      storage.burners[id] = nil
      storage.choices[id] = nil
      cancel_request(id)
      queue[i] = queue[#queue]
      queue[#queue] = nil
    end
    count = count - 1
  end
  storage.cursor = i
end)

---------------------------------------------------------------------------------------------------------
-- Picking the fuel for one machine: a panel beside its window, copy / paste, and blueprints
---------------------------------------------------------------------------------------------------------

-- Fuels the player may pick for this machine: anything it can burn, except the "never use at all" list.
-- (A deliberate pick may use fuel the automatic rules avoid, like rocket fuel in a furnace.)
local function pickable_names(entity)
  local cats = as_set(entity.prototype.burner_prototype.fuel_categories)
  local names = {}
  for _, f in ipairs(all_fuels()) do
    if burns(cats, f) and not cfg.never[f.name] then table.insert(names, f.name) end
  end
  return names
end

local refresh_panel -- a pick can change from another player's panel, a paste or a remote call

set_choice = function(entity, name, quality, keep_if_rejected)
  if not (entity and entity.valid and entity.unit_number and kind_of(entity.prototype)) then return end
  quality = quality or "normal"
  local ok = false
  if type(name) == "string" and type(quality) == "string" and prototypes.quality[quality] then -- (a blueprint from a game with other mods may name anything)
    for _, n in pairs(pickable_names(entity)) do if n == name then ok = true break end end
  end
  if keep_if_rejected and not ok then return end
  local old = storage.choices[entity.unit_number]
  local new = ok and {name = name, quality = quality} or nil
  storage.choices[entity.unit_number] = new
  -- a different pick takes effect at once: withdraw the request made for the old one
  local same = (old == nil and new == nil) or (old and new and old.name == new.name and old.quality == new.quality)
  if not same then cancel_request(entity.unit_number) end
  for player_index, opened in pairs(storage.open_entity) do
    if opened == entity then
      local player = game.get_player(player_index)
      if player then refresh_panel(player) end
    end
  end
end

local PANEL = "sf_panel"
local R = defines.relative_gui_type
local ANCHOR = {
  ["furnace"] = R.furnace_gui, ["boiler"] = R.boiler_gui, ["mining-drill"] = R.mining_drill_gui,
  ["inserter"] = R.inserter_gui, ["locomotive"] = R.train_gui, ["car"] = R.car_gui,
  ["reactor"] = R.reactor_gui, ["assembling-machine"] = R.assembling_machine_gui,
  ["spider-vehicle"] = R.spider_vehicle_gui, ["lab"] = R.lab_gui,
}

local function close_panel(player)
  local old = player.gui.relative[PANEL]
  if old then old.destroy() end
  storage.open_entity[player.index] = nil
end

-- Destroying the entity or losing the player can close the game window without a GUI event.
close_stale_panels = function()
  for player_index, entity in pairs(storage.open_entity) do
    local player = game.get_player(player_index)
    if not player then
      storage.open_entity[player_index] = nil
    elseif not entity.valid or player.opened ~= entity then
      close_panel(player)
    end
  end
end

local function status_caption(choice) return choice and {"sf-gui.locked"} or {"sf-gui.auto"} end

local function open_panel(player, entity)
  close_panel(player)
  local anchor = ANCHOR[entity.type] or R.entity_with_energy_source_gui
  local frame = player.gui.relative.add{type = "frame", name = PANEL, direction = "vertical", caption = {"sf-gui.title"},
    anchor = {gui = anchor, position = defines.relative_gui_position.right}}
  storage.open_entity[player.index] = entity
  local names = pickable_names(entity)
  if #names == 0 then
    frame.add{type = "label", caption = {"sf-gui.nothing"}}
    return
  end
  local row = frame.add{type = "flow", name = "row", direction = "horizontal"}
  row.style.vertical_align = "center"
  local choice = storage.choices[entity.unit_number]
  local picker = row.add{type = "choose-elem-button", name = "sf_pick", elem_type = "item-with-quality",
    elem_filters = {{filter = "name", name = names}}, tooltip = {"sf-gui.pick-tooltip"}}
  if choice then picker.elem_value = {name = choice.name, quality = choice.quality} end
  row.add{type = "button", name = "sf_auto", caption = {"sf-gui.auto-button"}, tooltip = {"sf-gui.auto-tooltip"}}
  local status = frame.add{type = "label", name = "sf_status", caption = status_caption(choice)}
  status.style.single_line = false
  status.style.maximal_width = 220
end

refresh_panel = function(player)
  local frame = player.gui.relative[PANEL]
  local entity = storage.open_entity[player.index]
  if not (frame and entity and entity.valid and frame.sf_status) then return end
  local choice = storage.choices[entity.unit_number]
  frame.row.sf_pick.elem_value = choice and {name = choice.name, quality = choice.quality} or nil
  frame.sf_status.caption = status_caption(choice)
end

script.on_event(defines.events.on_gui_opened, function(e)
  local player = game.get_player(e.player_index)
  local ent = e.entity
  if ent and ent.valid and ent.unit_number and kind_of(ent.prototype) then open_panel(player, ent) else close_panel(player) end
end)

script.on_event(defines.events.on_gui_closed, function(e)
  if e.entity then close_panel(game.get_player(e.player_index)) end
end)

-- Only react to this mod's own buttons (another mod could use the same element names).
local function ours(element) return element and element.valid and element.get_mod() == script.mod_name end

script.on_event(defines.events.on_gui_elem_changed, function(e)
  if not (ours(e.element) and e.element.name == "sf_pick") then return end
  local player = game.get_player(e.player_index)
  local entity = storage.open_entity[player.index]
  if not (entity and entity.valid) then return end
  local v = e.element.elem_value
  if v then set_choice(entity, v.name, v.quality) else set_choice(entity, nil) end
end)

script.on_event(defines.events.on_gui_click, function(e)
  if not (ours(e.element) and e.element.name == "sf_auto") then return end
  local player = game.get_player(e.player_index)
  local entity = storage.open_entity[player.index]
  if entity and entity.valid then set_choice(entity, nil) end
end)

-- Shift + right-click, Shift + left-click: the fuel choice is copied too.
script.on_event(defines.events.on_entity_settings_pasted, function(e)
  local src, dst = e.source, e.destination
  if not (src.valid and dst.valid and src.unit_number and dst.unit_number) then return end
  if not (kind_of(src.prototype) and kind_of(dst.prototype)) then return end
  local c = storage.choices[src.unit_number]
  if c then set_choice(dst, c.name, c.quality) else set_choice(dst, nil) end
end)

-- Blueprints remember each machine's choice (as a tag); placing the blueprint brings it back (on_built).
script.on_event(defines.events.on_player_setup_blueprint, function(e)
  local player = game.get_player(e.player_index)
  local function usable(x)
    if not x then return false end
    local ok, result = pcall(function()
      if x.object_name == "LuaRecord" then return x.valid and x.type == "blueprint" and x.is_blueprint_setup() end
      return x.valid_for_read and x.is_blueprint and x.is_blueprint_setup()
    end)
    return ok and result
  end
  local bp
  for _, candidate in pairs({e.stack, e.record, player.blueprint_to_setup, player.cursor_stack}) do
    if usable(candidate) then bp = candidate break end
  end
  if not bp then return end
  for index, entity in pairs(e.mapping.get()) do
    local c = entity.valid and entity.unit_number and storage.choices[entity.unit_number]
    if c then bp.set_blueprint_entity_tag(index, "sf_fuel", {name = c.name, quality = c.quality}) end
  end
end)

remote.add_interface("smart-fuel", {
  -- what kind of burner the mod thinks this is: "vehicle", "stationary", "reactor", "nutrients", "heater" or nil
  kind = function(entity) return entity and entity.valid and kind_of(entity.prototype) or nil end,
  -- pick the fuel for one machine (nil name = back to automatic), or read the pick
  set_fuel = function(entity, name, quality)
    -- (another mod may call this from its own on_init while a game loads, before this mod has read its settings)
    if not cfg.never then read_settings() end
    if not storage.pending then init_storage() end
    set_choice(entity, name, quality)
  end,
  get_fuel = function(entity) return entity and entity.valid and entity.unit_number and storage.choices[entity.unit_number] or nil end,
})
