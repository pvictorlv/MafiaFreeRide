-- Teste (canal v): Explode() nativo no carro de teste 1, se não houver personagem a 12 m.
local v = _G.VDT.cars[_G.VDT_idx or 1]
if not valid(v) or v.bActorIsBeingDestroyed then print("sem carro") return end
local vl = v:K2_GetActorLocation()
local out = {}
UEHelpers.GetGameplayStatics():GetAllActorsOfClass(UEHelpers.GetWorld(), StaticFindObject("/Script/Engine.Character"), out)
for _, p in ipairs(out) do local c = p:get(); if valid(c) then local l = c:K2_GetActorLocation()
  local d = math.sqrt((l.X-vl.X)^2+(l.Y-vl.Y)^2+(l.Z-vl.Z)^2)/100
  if d < 7 then print("personagem perto, abortado:", c:GetFName():ToString(), d) return end end end
v:Explode()
print("Explode chamado")
