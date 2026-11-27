-- Teste (canal v): cria 1 carro vazio com a tag MafiaVehicleDamage num ponto de rua do
-- MafiaTraffic a 25-60 m do jogador. Guarda em _G.VDT.cars. Spawner solto e destruído.
-- Uso: bridge.py -c v -f spawn_car.lua   (depois rode de novo para ver o carro pronto)
_G.VDT = _G.VDT or { cars = {}, spawners = {} }
local T = _G.VDT
local TAG = "MafiaVehicleDamage"
local SPAWNER = "/Game/Nero/Core/Spawners/Vehicles/BP_Spawner_Vehicle_Dufort30.BP_Spawner_Vehicle_Dufort30_C"
local world, pl = UEHelpers.GetWorld(), UEHelpers.GetPlayer()
if not valid(world) or not valid(pl) then print("sem mundo") return end

-- fase 2: spawner pendente -> instância
local done = {}
for i, sp in ipairs(T.spawners) do
  if valid(sp) and not sp.bActorIsBeingDestroyed then
    local comp = sp.ActorSpawner
    local inst = valid(comp) and comp:GetSpawnedActorInstance() or nil
    if valid(inst) then
      inst.Tags[#inst.Tags + 1] = FName(TAG)
      comp:RemoveSpawnedActorInstance(inst)
      sp:K2_DestroyActor()
      T.cars[#T.cars + 1] = inst
      print("carro pronto", inst:GetFName():ToString(), "tag", inst:ActorHasTag(FName(TAG)))
      done[#done + 1] = i
    else
      print("spawner pendente", sp:GetFName():ToString())
    end
  end
end
for k = #done, 1, -1 do table.remove(T.spawners, done[k]) end
if #done > 0 or #T.spawners > 0 then return end

-- fase 1: cria o spawner
local lib = rawget(_G, "MAFIAVD_PIN")
if not valid(lib) then
  local gi = world.OwningGameInstance
  local pkg = gi:GetOuter():GetOuter()
  if pkg:GetFullName() ~= "Package /Engine/Transient" then print("pacote?", pkg:GetFullName()) return end
  lib = StaticConstructObject(StaticFindObject("/Script/Engine.ObjectLibrary"), pkg, FName("MafiaVehicleDamage_Pin"), 0, 0x40000000)
  _G.MAFIAVD_PIN = lib
end
local cls = LoadAsset(SPAWNER)
if not valid(cls) then print("classe falhou") return end
local arr = lib.Objects
local found = false
for i = 1, #arr do if arr[i]:GetAddress() == cls:GetAddress() then found = true end end
if not found then arr[#arr + 1] = cls end

local tr = rawget(_G, "MafiaTraffic")
local pp = pl:K2_GetActorLocation()
local best
for _, pts in pairs(tr and tr.State and tr.State.samples or {}) do
  for _, p in ipairs(pts) do
    local d = math.sqrt((p.X - pp.X)^2 + (p.Y - pp.Y)^2) / 100
    local mn = _G.VDT_min or 25; if d > mn and d < mn + 35 and math.abs(p.Z - pp.Z) < 800 and (not best or d < best.d) then best = { X = p.X, Y = p.Y, Z = p.Z, d = d } end
  end
end
if _G.VDT_at then best = { X = _G.VDT_at.X, Y = _G.VDT_at.Y, Z = _G.VDT_at.Z, d = -1 }; _G.VDT_at = nil end
if not best then print("sem ponto de rua a 25-60 m") return end
local sp = world:SpawnActor(cls, { X = best.X, Y = best.Y, Z = best.Z + 80 }, { Pitch = 0, Yaw = 0, Roll = 0 })
if not valid(sp) then print("spawn falhou") return end
sp.Tags[#sp.Tags + 1] = FName(TAG)
T.spawners[#T.spawners + 1] = sp
print(string.format("spawner criado a %.0f m (%.0f, %.0f, %.0f)", best.d, best.X, best.Y, best.Z))
