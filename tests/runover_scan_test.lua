-- Teste da varredura de atropelamento do MafiaCivilianCombat (rodar pela ponte, canal do bundle):
--   python scripts/bridge.py -c u -f tests/runover_scan_test.lua
-- Não toca em ator nenhum: só compila o mod e testa as funções puras expostas em MCC_API
-- (_runoverBox, _inBox, _segDist2). A caixa é o pré-filtro que evita ler estado de todo civil
-- (crash 2026-11-28 12:24); o teste prova que ela nunca descarta um civil que o teste de
-- segmento mataria, numa grade fixa de pontos (determinístico, sem sorteio).  --menu-ok
local ROOT = ((os.getenv("MAFIA_MODDING_ROOT") or "E:/MafiaTOC-Modding"):gsub("\\", "/"))
local RADIUS, DZ = 220.0, 250   -- CONFIG.RUNOVER_RADIUS e RUNOVER_DZ do mod

local failures = 0
local function check(name, ok, detail)
    if not ok then failures = failures + 1 end
    print(string.format("%s %s%s", ok and "PASS" or "FAIL", name, detail and (" — " .. detail) or ""))
end

for _, path in ipairs({ ROOT .. "/mods/lua/MafiaCivilianCombat/Scripts/main.lua",
                        ROOT .. "/mods/lua/MafiaFreeRide/Scripts/civilian_combat.lua" }) do
    local f = io.open(path, "rb")
    if not f then
        check("compila " .. path, false, "arquivo não encontrado")
    else
        local src = f:read("a")
        f:close()
        local fn, err = load(src, "@" .. path)
        check("compila " .. path, fn ~= nil, err)
    end
end

local M = rawget(_G, "MCC_API")
if type(M) ~= "table" or type(M._runoverBox) ~= "function" then
    check("MCC_API._runoverBox existe", false, "recarregue o bundle (Ctrl+R) com o build novo")
    print(failures == 0 and "RESULT PASS" or ("RESULT FAIL " .. failures))
    return
end

local function v(x, y, z) return { X = x, Y = y, Z = z } end

-- Fixtures: um carro em linha reta, um em diagonal e um parado no mesmo lugar (prev == loc).
local MOVING = {
    { prev = v(0, 0, 0), loc = v(1000, 0, 0) },
    { prev = v(3000, 3000, 120), loc = v(2400, 3600, 80) },
    { prev = v(-1500, 800, 0), loc = v(-1500, 800, 0) },
}

local box = M._runoverBox(MOVING, RADIUS, DZ)
check("caixa contém o trecho do carro reto", M._inBox(box, v(500, 0, 0)))
check("caixa contém a folga do raio antes do início", M._inBox(box, v(-200, 0, 0)))
check("caixa recusa ponto longe em Y", not M._inBox(box, v(500, 9000, 0)))
check("caixa recusa ponto acima da folga de Z", not M._inBox(box, v(500, 0, 120 + DZ + 1)))

-- Mesma condição de morte do checkRunover, sem a caixa.
local function wouldHit(p)
    for _, m in ipairs(MOVING) do
        if math.abs(p.Z - m.loc.Z) < DZ
            and M._segDist2(p.X, p.Y, m.prev.X, m.prev.Y, m.loc.X, m.loc.Y) <= RADIUS * RADIUS then
            return true
        end
    end
    return false
end

local hits, dropped, outside = 0, 0, 0
for x = -2000, 4000, 50 do
    for y = -600, 4200, 50 do
        for _, z in ipairs({ -300, -249, 0, 100, 200, 329, 400 }) do
            local p = v(x, y, z)
            local inside = M._inBox(box, p)
            if wouldHit(p) then
                hits = hits + 1
                if not inside then dropped = dropped + 1 end
            elseif not inside then
                outside = outside + 1
            end
        end
    end
end
check("grade tem pontos atingíveis", hits > 0, hits .. " pontos")
check("caixa nunca descarta civil atingível", dropped == 0, dropped .. " descartados de " .. hits)
check("caixa descarta a maioria dos que não seriam atingidos", outside > hits, outside .. " fora da caixa")

print(failures == 0 and "RESULT PASS" or ("RESULT FAIL " .. failures))
