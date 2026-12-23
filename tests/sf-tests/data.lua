-- A pretend "other mod" for the tests: a locomotive that burns nuclear fuel cells, like Krastorio 2's.
local loco = table.deepcopy(data.raw.locomotive.locomotive)
loco.name = "sf-nuclear-locomotive"
loco.energy_source.fuel_categories = {"nuclear"}
loco.energy_source.burnt_inventory_size = 1
data:extend{loco}
