-- Teste (canal v): estágio, saúde e queima dos carros de teste + log do mod em modo de teste.
local M = rawget(_G, "MafiaVehicleDamage")
if _G.VDT_tick and M then M.Tick() end
for i, v in ipairs(_G.VDT and _G.VDT.cars or {}) do
  if valid(v) and not v.bActorIsBeingDestroyed then
    print(i, v:GetFName():ToString(), "stage", M and M.StageOf(v), "ratio", string.format("%.2f", v:GetHealthRatio()),
      "hp", v.H13Health:GetHealth(), "burn", string.format("%.2f", v:GetVehicleBurn()))
  else print(i, "inválido") end
end
for _, l in ipairs(_G.MVD_logbuf or {}) do print("log:", l) end
_G.MVD_logbuf = {}
