-- spawn de 1 Dufort30 pelo spawner do jogo no ponto da concessionária (teste mínimo)
local w = UEHelpers.GetWorld(); local gs = UEHelpers.GetGameplayStatics()
if gs:IsGamePaused(w) then print('PAUSADO') return end
local cls = LoadAsset('/Game/Nero/Core/Spawners/Vehicles/BP_Spawner_Vehicle_Dufort30.BP_Spawner_Vehicle_Dufort30_C')
if not valid(cls) then print('sem classe') return end
local loc = { X = 2954, Y = -54968, Z = 15059 + 150 }
local rot = { Pitch = 0, Yaw = -75, Roll = 0 }
local sp = w:SpawnActor(cls, loc, rot)
if not valid(sp) then print('spawner nao criado') return end
sp.Tags[#sp.Tags + 1] = FName('MafiaEconomyTest')
local comp = sp.ActorSpawner
print('spawner', path(sp), 'comp', valid(comp), valid(comp) and comp.bAutoSpawn)
_G.ECO_TESTSPAWNER = sp
