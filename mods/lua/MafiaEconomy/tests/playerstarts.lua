-- lista PlayerStarts (tag + posição) num arquivo (somente leitura)
local w = UEHelpers.GetWorld(); local gs = UEHelpers.GetGameplayStatics()
local cls = StaticFindObject('/Script/Engine.PlayerStart')
local arr = {}; gs:GetAllActorsOfClass(w, cls, arr)
local out = {}
for _, e in ipairs(arr) do local a = e:get(); if valid(a) then
  local l = a:K2_GetActorLocation(); local t = ''
  pcall(function() t = a.PlayerStartTag:ToString() end)
  out[#out+1] = string.format('%.0f\t%.0f\t%.0f\t%s', l.X, l.Y, l.Z, t)
end end
local f = io.open('E:/MafiaTOC-Modding/mods/lua/MafiaEconomy/tests/playerstarts.out.txt','w'); f:write(table.concat(out,'\n')); f:close()
print(#out)
