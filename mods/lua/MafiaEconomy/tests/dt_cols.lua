-- exporta colunas de DataTables como texto (somente leitura) --menu-ok
local lib = StaticFindObject('/Script/Engine.Default__DataTableFunctionLibrary')
local out = {}
for _, p in ipairs(_G.ECO_DT_PATHS or {}) do
  local dt = LoadAsset(p)
  if not valid(dt) then out[#out+1] = p .. ': nao carregou' else
    local cols = {}; lib:GetDataTableColumnNames(dt, cols)
    local rows = {}; lib:GetDataTableRowNames(dt, rows)
    local rn = {}; for i, x in ipairs(rows) do rn[i] = x:get():ToString() end
    out[#out+1] = '== ' .. p .. ' (' .. #rn .. ' linhas)'
    local colData = {}
    local cn = {}
    for i, c in ipairs(cols) do
      cn[i] = c:get():ToString()
      local vals = lib:GetDataTableColumnAsString(dt, FName(cn[i]))
      local t = {}
      if vals then for j = 1, #vals do t[j] = vals[j]:get():ToString() end end
      colData[i] = t
    end
    out[#out+1] = 'ROW\t' .. table.concat(cn, '\t')
    for j, r in ipairs(rn) do
      local line = { r }
      for i = 1, #cn do line[#line+1] = colData[i][j] or '' end
      out[#out+1] = table.concat(line, '\t')
    end
  end
end
local f = io.open('E:/MafiaTOC-Modding/mods/lua/MafiaEconomy/tests/dt_cols.out.txt', 'w'); f:write(table.concat(out, '\n')); f:close()
print('ok ' .. #out)
