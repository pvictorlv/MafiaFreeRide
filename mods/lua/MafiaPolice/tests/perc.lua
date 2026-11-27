local e=UEHelpers.GetEngine(); local w=e.GameViewport.World; local gs=UEHelpers.GetGameplayStatics(); local p=gs:GetPlayerPawn(w,0)
if not valid(p) then print('sem player') return end
local out={}; gs:GetAllActorsWithTag(w, FName('MafiaPolice'), out); print('tagged', #out)
local sight = StaticFindObject("/Script/AIModule.AISense_Sight")
local chars = {}
for _,a in ipairs(out) do local x=a:get(); if valid(x) and x.Controller ~= nil then local ok,c=pcall(function() return x.Controller end); if ok and valid(c) then chars[#chars+1]=x end end end
if #chars == 0 then -- civis como cobaia
  local o2={}; gs:GetAllActorsOfClass(w, StaticFindObject('/Script/Nero.NeroCivilianCharacter'), o2)
  for i=1,math.min(3,#o2) do chars[#chars+1]=o2[i]:get() end
end
local pl=p:K2_GetActorLocation()
for _, ch in ipairs(chars) do
  if valid(ch) then
  local c=ch.Controller
  local pc = valid(c) and c:GetAIPerceptionComponent()
  local l=ch:K2_GetActorLocation()
  local s = path(ch):match('[^.]+$') .. string.format(' %dm', math.floor(math.sqrt((l.X-pl.X)^2+(l.Y-pl.Y)^2)/100))
  if valid(pc) then
    local cur={}; local ok1=pcall(function() pc:GetCurrentlyPerceivedActors(sight, cur) end)
    local seesP=false; for _,a in ipairs(cur) do local x=a:get(); if valid(x) and x:GetAddress()==p:GetAddress() then seesP=true end end
    local host={}; pcall(function() pc:GetPerceivedHostileActors(host) end)
    local ok2,lt = pcall(function() return pc:GetLineOfSightToPlayerTime() end)
    s = s .. ' perc=' .. path(pc):match('[^.]+$') .. ' cur=' .. tostring(ok1) .. '/' .. #cur .. ' seesPlayer=' .. tostring(seesP) .. ' hostiles=' .. #host .. ' losTime=' .. tostring(ok2 and lt)
    local info = {}
    local ok3 = pcall(function() pc:GetActorsPerception(p, info) end)
    if ok3 and info.Info then info = info.Info end
    s = s .. ' info=' .. tostring(ok3)
  else s = s .. ' sem percepção' end
  print(s)
  end
end
