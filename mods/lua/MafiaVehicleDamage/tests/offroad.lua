-- Teste (canal v): tira os carros de teste da rua (13 m para o lado, direção _G.VDT_side = 1 ou -1).
local a = _G.VDT.cars[1]
if not valid(a) then print("sem carro") return end
local f = a:GetActorForwardVector()
local s = _G.VDT_side or -1
for i, v in ipairs(_G.VDT.cars) do
  if valid(v) then
    local l = v:K2_GetActorLocation()
    print(i, v:K2_TeleportTo({ X = l.X + s * f.Y * 1300, Y = l.Y - s * f.X * 1300, Z = l.Z + 300 }, v:K2_GetActorRotation()))
  end
end
