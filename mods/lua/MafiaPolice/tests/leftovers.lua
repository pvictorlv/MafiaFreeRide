local e=UEHelpers.GetEngine(); local w=e.GameViewport.World; local gs=UEHelpers.GetGameplayStatics()
for _, cp in ipairs({"/Game/Nero/Characters/CharData/Carabinieri/Carabinieri/BP_Carabinieri.BP_Carabinieri_C", "/Game/Nero/Vehicles/DufortCamionette/BP_DufortCamionette_v2_police.BP_DufortCamionette_v2_police_C", "/Script/Nero.NeroActorSpawner"}) do
  local c = StaticFindObject(cp)
  if valid(c) then local out={}; gs:GetAllActorsOfClass(w, c, out); local names={}; for _,a in ipairs(out) do names[#names+1]=path(a:get()):match('[^.]+$') end; print(cp:match('[^.]+$'), #out, table.concat(names,' ')) else print(cp, 'classe não carregada') end
end
