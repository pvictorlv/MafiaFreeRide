-- Teste (canal v): destrói todos os atores com a tag MafiaVehicleDamage (carros e spawners de teste).
local out = {}
UEHelpers.GetGameplayStatics():GetAllActorsWithTag(UEHelpers.GetWorld(), FName("MafiaVehicleDamage"), out)
local n = 0
for _, p in ipairs(out) do local a = p:get(); if valid(a) and not a.bActorIsBeingDestroyed then
  local inV = false; pcall(function() inV = a:IsPlayerInVehicle() end)
  if not inV then a:K2_DestroyActor(); n = n + 1 end end end
print("destruídos", n)
if _G.VDT then _G.VDT.cars, _G.VDT.spawners = {}, {} end
