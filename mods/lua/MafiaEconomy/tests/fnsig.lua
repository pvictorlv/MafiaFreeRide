-- assinatura de UFunctions de uma classe (somente leitura)
local c = LoadAsset('/Game/Nero/Core/Game/Economy/BPFL_Economy.BPFL_Economy_C')
if not valid(c) then print('sem classe') return end
for _, n in ipairs({'GetDinari','RemoveDinari','AddDinari','SetDinari','GetCost','IsEconomyItemAvailableGarage','PurchaseEconomyItem','IsEconomyItemPurchased','GetUnlockedEconomyItems'}) do
  local fn = nil
  pcall(function() fn = StaticFindObject(c:GetFullName():match('^%S+%s+(.*)$') .. ':' .. n) end)
  if valid(fn) then
    local parts = {}
    fn:ForEachProperty(function(p)
      parts[#parts+1] = p:GetClass():GetFName():ToString() .. ' ' .. p:GetFName():ToString()
    end)
    print(n .. '(' .. table.concat(parts, ', ') .. ')')
  else print(n .. ': sem fn') end
end
