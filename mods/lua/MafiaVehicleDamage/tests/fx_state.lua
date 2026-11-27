-- Teste (canal v): estado de dano e efeitos Niagara ativos do carro de teste _G.VDT.cars[1].
local v = _G.VDT and _G.VDT.cars[_G.VDT_idx or 1]
if not valid(v) or v.bActorIsBeingDestroyed then print("sem carro") return end
local h = v.H13Health
print(v:GetFName():ToString(), "ratio", v:GetHealthRatio(), "burn", v:GetVehicleBurn(),
  "hp", valid(h) and h:GetHealth(), "engine", v:IsEngineRunning())
local comps = v:K2_GetComponentsByClass(StaticFindObject("/Script/Niagara.NiagaraComponent"))
for _, c in ipairs(comps) do
  local o = c
  if type(c) == "userdata" and c.get then local ok, g = pcall(function() return c:get() end); if ok and g then o = g end end
  if valid(o) then
    local a = o:GetAsset()
    local n = valid(a) and a:GetFName():ToString() or "?"
    if not n:find("TyreMark") and not n:find("Dust_wheel") and not n:find("trail") then print("  fx", n, o:IsActive()) end
  end
end
local pc = UEHelpers.GetPlayerController()
local cm = pc.PlayerCameraManager
local r, c = cm:GetCameraRotation(), cm:GetCameraLocation()
local l = v:K2_GetActorLocation()
print(string.format("cam yaw %.0f, carro em yaw %.0f, dist %.0f m", r.Yaw, math.deg(math.atan(l.Y - c.Y, l.X - c.X)),
  math.sqrt((l.X - c.X)^2 + (l.Y - c.Y)^2) / 100))
