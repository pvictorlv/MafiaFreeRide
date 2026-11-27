-- 1 carro do tráfego (tag MafiaTraffic) mais perto: cor, combustível, dano leve (0.4) e Repair. Lê antes e depois.
local p = UEHelpers.GetPlayer(); if not valid(p) then print('sem player') return end
local w = UEHelpers.GetWorld(); local gs = UEHelpers.GetGameplayStatics()
if gs:IsGamePaused(w) then print('PAUSADO') return end
local cls = StaticFindObject('/Script/H13Vehicles.H13Vehicle')
local arr = {}; gs:GetAllActorsOfClass(w, cls, arr)
local pl = p:K2_GetActorLocation(); local best, bd
for _, e in ipairs(arr) do local a = e:get(); if valid(a) and a:ActorHasTag(FName(_G.ECO_TAG or 'MafiaTraffic')) then local l = a:K2_GetActorLocation(); local d = (l.X-pl.X)^2+(l.Y-pl.Y)^2; if not bd or d < bd then best, bd = a, d end end end
local v = best; if not valid(v) then print('sem carro do tráfego') return end
_G.ECO_TESTCAR = v
print(path(v), math.floor(math.sqrt(bd)/100) .. ' m')
local hc = nil; pcall(function() hc = v.H13Health end)
local function st(tag)
  local h = valid(hc) and (function() local ok, r = pcall(function() return hc:GetHealth() end); return ok and r or '?' end)() or 'nohc'
  print(tag, 'ratio', v:GetHealthRatio(), 'H13Health', tostring(h), 'fuel', v:GetFuelLevel(), 'color', v:GetExteriorColorName():ToString(), 'livery', v:GetLiveryName():ToString(), 'dirt', v:GetVehicleDirt())
end
st('antes')
v:SetVehicleExteriorColorByName(FName('DarkRed'))
v:SetFuelLevel(0.25)
v:SetHealthRatio(0.4, true)
st('depois de escrever')
