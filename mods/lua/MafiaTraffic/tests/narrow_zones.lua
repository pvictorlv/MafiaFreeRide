-- Teste somente-leitura do MafiaTraffic (trechos estreitos e malha de ruas).
--
-- Rodar pela ponte, no estado Lua do MafiaFreeRide, com o módulo carregado
-- (dofile do main.lua novo antes):
--   python E:\MafiaTOC-Modding\scripts\bridge.py -c x -f E:\MafiaTOC-Modding\mods\lua\MafiaTraffic\tests\narrow_zones.lua -t 60
--
-- Não cria, move nem destrói nada. A lista de posições é a do engarrafamento medido ao vivo
-- em 26/11 22:49 na rua da praça de San Celeste (notas/traffic.md, seção 11).

local mt = rawget(_G, "MafiaTraffic")
if type(mt) ~= "table" or type(mt.NarrowAt) ~= "function" then
    print("FALHOU: MafiaTraffic novo não está carregado (dofile do main.lua primeiro)")
    return
end

local pass, fail = 0, 0
local function check(name, ok, detail)
    if ok then pass = pass + 1; print(string.format("PASS %s%s", name, detail and (" (" .. detail .. ")") or ""))
    else fail = fail + 1; print(string.format("FAIL %s%s", name, detail and (" (" .. detail .. ")") or "")) end
end

-- Posições reais dos carros parados no engarrafamento (X, Y, Z aproximado da rua), lidas ao
-- vivo em 26/11 22:49.
local jam = {
    { -902, -47904, 15549 }, { -1756, -49435, 15531 }, { -1474, -48973, 15528 },
    { -895, -48538, 15492 }, { -337, -47136, 15524 }, { -1170, -48815, 15514 },
    { -1319, -49287, 15512 }, { -257, -47624, 15528 }, { -2231, -50708, 15497 },
    { -3464, -51607, 15567 },
}
-- Pontos que NÃO podem ser classificados como trecho estreito.
local outside = {
    { -664, -43929, 15862, "PlayerStart da praça" },
    { -3989, -55530, 15500, "início do Free Ride" },
    { 383, -37239, 14629, "norte, fora do corredor" },
    { -4908, -53423, 15459, "sul, fora do corredor" },
}

for i, p in ipairs(jam) do
    local z = mt.NarrowAt({ X = p[1], Y = p[2], Z = p[3] })
    check("engarrafamento " .. i .. " no trecho", z == "SanCeleste_praca", tostring(z))
end
for _, p in ipairs(outside) do
    local z = mt.NarrowAt({ X = p[1], Y = p[2], Z = p[3] })
    check(p[4] .. " fora do trecho", z == nil, tostring(z))
end

local zones = mt.NarrowZones()
check("zona compilada", type(zones) == "table" and #zones >= 1, "n=" .. tostring(zones and #zones))
if type(zones) == "table" and zones[1] then
    check("comprimento do corredor > 100 m", (zones[1].length or 0) > 10000,
        string.format("%.0f cm", zones[1].length or 0))
end

-- Malha de ruas atual (informativo; em San Celeste o medido foi 9 LivingWorld + 0 cena/carroça).
local roads = mt.RoadsInfo()
local byKind = {}
for _, e in ipairs(roads) do byKind[e.kind] = (byKind[e.kind] or 0) + 1 end
local info = {}
for k, v in pairs(byKind) do info[#info + 1] = k .. "=" .. v end
print("INFO ruas=" .. #roads .. " " .. table.concat(info, " "))
check("malha de ruas não vazia", #roads > 0, "n=" .. #roads)

print(string.format("RESULTADO %d PASS, %d FAIL", pass, fail))
