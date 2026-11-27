-- lê aparência/estado do carro mais perto do jogador (somente leitura)
local p = UEHelpers.GetPlayer(); if not valid(p) then print('sem player') return end
local w = UEHelpers.GetWorld(); local gs = UEHelpers.GetGameplayStatics()
local cls = StaticFindObject('/Script/H13Vehicles.H13Vehicle')
local arr = {}; gs:GetAllActorsOfClass(w, cls, arr)
local pl = p:K2_GetActorLocation(); local best, bd
for _, e in ipairs(arr) do local a = e:get(); if valid(a) then local l = a:K2_GetActorLocation(); local d = (l.X-pl.X)^2+(l.Y-pl.Y)^2; if not bd or d < bd then best, bd = a, d end end end
print('carros: ' .. #arr .. ' mais perto a ' .. math.floor(math.sqrt(bd or 0)/100) .. ' m')
local v = best; if not valid(v) then return end
print(path(v)); print('class', v:GetClass():GetFullName())
local function s(f) local ok, r = pcall(f); return ok and tostring(r) or ('ERR ' .. tostring(r)) end
print('id', s(function() return v:GetVehicleId():ToString() end))
print('color', s(function() return v:GetExteriorColorName():ToString() end), 'int', s(function() return v:GetInteriorColorName():ToString() end), 'livery', s(function() return v:GetLiveryName():ToString() end))
print('health', s(function() return v:GetHealthRatio() end), 'fuel', s(function() return v:GetFuelLevel() end), 'dirt', s(function() return v:GetVehicleDirt() end), 'burn', s(function() return v:GetVehicleBurn() end))
print('nvariants', s(function() return #v.Variants end))
pcall(function() for i = 1, #v.Variants do print('  var', i-1, v.Variants[i].VariantName:ToString()) end end)
local lib = StaticFindObject('/Script/Engine.Default__DataTableFunctionLibrary')
for _, k in ipairs({'VehicleExteriorColorsTable','VehicleInteriorColorsTable','VehicleLiveryTable'}) do
  local t = v[k]
  if valid(t) then local o = {}; lib:GetDataTableRowNames(t, o); local n = {}; for _, x in ipairs(o) do n[#n+1] = x:get():ToString() end; print(k, path(t), #n, table.concat(n, ',')) else print(k, 'nil') end
end
local tags = {}; pcall(function() for i = 1, #v.Tags do tags[#tags+1] = v.Tags[i]:ToString() end end); print('tags', table.concat(tags, ','))
local fc = v:GetFuelComponent(); print('fuelcomp', valid(fc) and path(fc) or 'nil'); if valid(fc) then print('cap', fc.FuelCapacity) end
