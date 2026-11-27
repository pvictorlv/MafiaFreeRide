-- amostra splines do LivingWorld (carro) perto do jogador; grava pontos em arquivo (somente leitura)
local p = UEHelpers.GetPlayer(); if not valid(p) then print('sem player') return end
local w = UEHelpers.GetWorld(); local gs = UEHelpers.GetGameplayStatics()
local cls = LoadAsset('/Game/Nero/Blueprints/Developer/WorldUtilities/BP_LivingWorldSpline.BP_LivingWorldSpline_C')
if not valid(cls) then print('sem classe') return end
local splc = StaticFindObject('/Script/Engine.SplineComponent')
local arr = {}; gs:GetAllActorsOfClass(w, cls, arr)
local pl = p:K2_GetActorLocation()
local out = {}
for i, e in ipairs(arr) do local a = e:get(); if valid(a) then
  local sp = a:GetComponentByClass(splc)
  local car = 0; pcall(function() car = (a.Probabilities:Find('Car') or 0) end)
  if valid(sp) then
    local len = sp:GetSplineLength()
    local d = 0
    while d < len do
      local l = sp:GetLocationAtDistanceAlongSpline(d, 1)
      local dd = math.sqrt((l.X-pl.X)^2 + (l.Y-pl.Y)^2)
      if dd < 150000 then out[#out+1] = string.format('%d\t%.0f\t%.0f\t%.0f\t%.0f\t%.0f', i, d, l.X, l.Y, l.Z, dd) end
      d = d + 2000
    end
  end
end end
local f = io.open('E:/MafiaTOC-Modding/mods/lua/MafiaEconomy/tests/roads.out.txt','w'); f:write(table.concat(out,'\n')); f:close()
print(#arr, #out)
