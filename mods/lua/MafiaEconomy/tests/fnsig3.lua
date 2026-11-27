-- assinaturas do BPFL_FreerideJob (somente leitura)
local c = LoadAsset('/Game/Nero/Plotline/FreeRide/fr_010/BPFL_FreerideChallengeUtility.BPFL_FreerideChallengeUtility_C')
if not valid(c) then print('sem classe') return end
local names = {}
pcall(function() c:ForEachFunction(function(fn) names[#names+1] = fn end) end)
for _, fn in ipairs(names) do
  if valid(fn) then
    local parts = {}
    fn:ForEachProperty(function(p)
      local n = p:GetFName():ToString()
      if not n:match('^CallFunc_') and not n:match('^Temp_') and not n:match('^K2Node') then parts[#parts+1] = p:GetClass():GetFName():ToString():gsub('Property','') .. ' ' .. n end
    end)
    print(fn:GetFName():ToString() .. '(' .. table.concat(parts, ', ') .. ')')
  end
end
