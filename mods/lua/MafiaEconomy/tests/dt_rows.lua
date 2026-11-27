-- lista linhas do DT_EconomyUnlockData e custo (somente leitura)
local dt = LoadAsset('/Game/Nero/Core/Game/Economy/DT_EconomyUnlockData.DT_EconomyUnlockData')
if not valid(dt) then print('sem DT') return end
local lib = StaticFindObject('/Script/Engine.Default__DataTableFunctionLibrary')
local eco = LoadAsset('/Game/Nero/Core/Game/Economy/BPFL_Economy.BPFL_Economy_C'):GetCDO()
local pawn = UEHelpers.GetPlayer()
local out = {}
lib:GetDataTableRowNames(dt, out)
local names = {}
for i, n in ipairs(out) do names[#names+1] = (type(n)=='userdata' and n.get) and n:get():ToString() or tostring(n) end
print('linhas: ' .. #names)
local buf = {}
for _, n in ipairs(names) do
  local o = {}
  pcall(function() eco:GetCost(FName(n), pawn, o, o) end)
  buf[#buf+1] = n .. '=' .. tostring(o.Cost) .. (o.Success and '' or '?')
end
local f = io.open('E:/MafiaTOC-Modding/mods/lua/MafiaEconomy/tests/dt_rows.out.txt','w'); f:write(table.concat(buf,'\n')); f:close()
print('gravado')
