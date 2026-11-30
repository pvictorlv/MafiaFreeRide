-- GERADO por scripts/build-freeride.ps1 a partir de mods/lua/MafiaMapMarkers/Scripts/main.lua. Não editar.
-- MafiaMapMarkers: marcadores das lojas do MafiaEconomy no mapa NATIVO do jogo.
--
-- O MafiaEconomy desenha os marcadores só no HUD (screen space). Este módulo injeta
-- UMapIconData no cache do mapa de pausa (UPauseMenuMapTabController.MapIconsCache),
-- que é o array que o mapa nativo usa ao abrir. Não passa por missão, save, fast travel
-- nem progressão: só dados de UI.
--
-- Coordenadas: o cache guarda XPosition/YPosition no espaço do mapa (não é o mundo).
-- O módulo calibra uma transformação afim mundo->mapa com pares (posição do ícone do
-- jogo já calculada no mapa, posição de mundo do ator de fast travel correspondente),
-- lidos por UWorldPartitionBlueprintLibrary:GetActorDescs (rótulo + bounds) e pelos
-- próprios ícones do cache (GetIconIDStr). Enquanto não há calibração (o mapa ainda não
-- foi aberto nesta sessão), usa CONFIG.FALLBACK_AFFINE, uma aproximação documentada.
--
-- O mapa só calcula X/Y dos ícones quando é aberto. Por isso:
--   * no carregamento do mundo, injeta com a transformação de fallback (aproximada);
--   * no OnMapInitialized (hook nativo pós), pede calibração e reinjeta no data model;
--   * a partir daí os ícones ficam exatos nas próximas aberturas do mapa.
--
-- API _G.MafiaMapMarkers: State, Config, Status(), Refresh(), Calibrate(), Test(), Dump().
-- Menu F12 (seção [map_markers]): enabled, markers (mostrar no mapa).
-- Log: [MafiaMapMarkers]. Seguro para recarga por dofile (adota ícones já injetados).

local UEHelpers = require("UEHelpers")

-- Idioma dos textos para o jogador: segue o idioma do jogo (pt* = português, outro = inglês).
-- No bundle usa _G.MFR.text, que grava o par para trocar os textos já montados quando o jogo
-- aplica o idioma dele (isso acontece depois do carregamento dos mods). Sozinho, relê o idioma
-- do motor a cada 10 s. Logs ficam em português.
local T
do
    local cached, checkedAt = nil, -math.huge
    local function engineLang()
        local lib = StaticFindObject("/Script/Engine.Default__KismetInternationalizationLibrary")
        if not lib or not lib:IsValid() then return nil end
        local ok, v = pcall(function() return lib:GetCurrentLanguage():ToString() end)
        if not ok or type(v) ~= "string" or v == "" then return nil end
        return v:lower():match("^pt") and "pt" or "en"
    end
    --- Escolhe o texto do idioma atual do jogo.
    ---@param pt string texto em português
    ---@param en string texto em inglês
    ---@return string
    T = function(pt, en)
        local mfr = rawget(_G, "MFR")
        if type(mfr) == "table" and type(mfr.text) == "function" then return mfr.text(pt, en) end
        local now = os.clock()
        if cached == nil or now - checkedAt >= 10 then
            checkedAt = now
            cached = engineLang() or cached
        end
        return cached == "pt" and pt or en
    end
end

local CONFIG = {
    MODULE_ID = "map_markers",
    ENABLED = true,
    MARKERS = true,                 -- opção do menu: desenhar (ou esconder) os ícones

    TICK_MS = 2000,                 -- tick leve; não faz varredura por frame
    MAP_GUARD_MS = 250,             -- mapa aberto (pausado): repõe X/Y que o jogo zerou
    -- Busca do controller: UMA no load e, se falhar, UMA tentativa atrasada única (abaixo).
    -- O caminho normal é o NotifyOnNewObject; nada de FindAllOf no tick.
    FIND_RETRY_MS = 10000,

    MARKER_KEY = "MafiaMapMarkers", -- gravado em AdditionalInfo para achar os nossos
    MARKER_PREFIX = "MaMa_",        -- prefixo do ID
    ICON_CATEGORY = 4,              -- EMapIconCategory.Location (ícones de serviço/local)
    ICON_ZINDEX = 20,

    -- Calibração: casa os ícones de local do mapa (X/Y que o jogo calculou) com os
    -- atores de fast travel do mundo (3 variantes por local: char/horse/vehicle).
    -- Não usa nomes nem TMap: agrupa os atores por proximidade e alinha por ICP.
    DUMMY_CLASS_PATH = "/Game/Nero/Plotline/FreeRide/fr_010/BP_FastTravelDummy.BP_FastTravelDummy_C",
    CLUSTER_RADIUS = 3000,          -- cm; variantes do mesmo local ficam a poucos metros
    CALIB_MIN_PAIRS = 5,
    CALIB_MIN_INLIERS = 6,          -- pares com erro individual <= CALIB_INLIER_ERR
    CALIB_INLIER_ERR = 80,
    CALIB_MAX_RESIDUAL = 50,        -- unidades do mapa (~40 m com 0,85 m/unidade)
    MATCH_RADIUS_START = 500,       -- raio inicial de casamento (unidades do mapa)
    MATCH_RADIUS_MIN = 120,
    -- Âncoras conhecidas (praça de San Celeste e porto), só para validar o resultado.
    CHECK_ANCHORS = true,
    ANCHOR_TOLERANCE = 300,
    ANCHORS = {
        { world = { X = -3989, Y = -55530, Z = 15910 }, map = { X = 3972.7, Y = 4872.7 } },
        { world = { X = -52449, Y = 150608, Z = 179 }, map = { X = 3541.9, Y = 7317.7 } },
    },

    -- mapa: mapX = A*worldX + B*worldY + C ; mapY = D*worldX + E*worldY + F
    -- Derivada de dois pontos aproximados (praça de San Celeste e porto), só até a
    -- primeira calibração automática. Ver notes/map-markers.md.
    FALLBACK_AFFINE = { A = 0.011706, B = 0.000654, C = 4055.72,
                        D = -0.000654, E = 0.011706, F = 5520.14 },
    USE_FALLBACK = true,

    -- Aparência
    SHOP_TITLES = {
        dealer = T("Concessionária Celeste", "Celeste Dealership"),
        workshop = T("Oficina e posto", "Garage and fuel station"),
        fence_pasquali = T("Desmanche do Pasquali", "Pasquali's Chop Shop"),   -- id real do MafiaEconomy
        fence_valley = T("Desmanche do vale", "Valley Chop Shop"),
        fence_port = T("Receptador do porto", "Harbour Fence"),
    },
    SHOP_DESCRIPTIONS = {
        dealer = T("Compre carros", "Buy cars"),
        workshop = T("Reparo, combustível e pintura", "Repairs, fuel and paint"),
        fence_pasquali = T("Venda carros roubados; o Fence inspeciona e paga. Pasquale também oferece entregas.", "Sell stolen cars; the Fence inspects and pays. Pasquale also offers delivery jobs."),
        fence_valley = T("Venda carros roubados", "Sell stolen cars"),
        fence_port = T("Venda carros roubados", "Sell stolen cars"),
        -- Marcadores fixos de trabalho (MafiaJobs, contrato Fatia A): ids job_<chave>.
        job_taxi_stand = T("Ponto de táxi", "Taxi stand"),
        job_contact_deliveries = T("Contato: entregas", "Contact: deliveries"),
        job_contact_collections = T("Contato: cobranças", "Contact: collections"),
        job_contact_contracts = T("Contato: contratos", "Contact: contracts"),
    },
    -- Seção [jobs_markers] do config.ini: chave = "X,Y,Z" em cm; vazio/ausente = sem marcador.
    JOB_MARKER_SECTION = "jobs_markers",
    JOB_MARKER_KEYS = { "taxi_stand", "contact_deliveries", "contact_collections", "contact_contracts" },
    -- Padrões quando o config.ini não define a chave. taxi_stand: rua da garagem de San Celeste,
    -- onde a sonda de 2026-11-28 assentou um táxi nivelado (notes/jobs-probes.md, build 24975580).
    -- Contatos de cobrança/contratos ficam sem padrão até as Fatias B/C existirem.
    JOB_MARKER_DEFAULTS = { taxi_stand = "-7843,-57825,15567" },
    JOB_DESCRIPTIONS = {
        job_taxi_stand = T("Pegue um táxi aqui e faça corridas", "Take a taxi here and drive fares"),
        job_contact_deliveries = T("Trabalhos de entrega de carga", "Cargo delivery jobs"),
        job_contact_collections = T("Trabalhos de cobrança", "Debt collection jobs"),
        job_contact_contracts = T("Trabalhos por contrato", "Contract jobs"),
    },
    -- MafiaFood (ids food_<ponto>): título vem do módulo (nome do ponto, já no idioma do jogo);
    -- descrição por tipo de ponto. Pontos padrão com título fixo aqui.
    FOOD_KIND_DESCRIPTIONS = {
        grocery = T("Compre comida para recuperar a vida", "Buy food to restore health"),
        stall = T("Lanches e café para viagem", "Snacks and coffee to go"),
        bar = T("Cerveja, vinho, grappa e café", "Beer, wine, grappa and coffee"),
    },

    -- Viagem rápida até ícones nossos (provedor com fastTravel = true; ver notes/map-markers.md).
    -- Confirmação: o botão de ação do banner de descrição do mapa (UNeroUIButtonModel nativo,
    -- hook /Script em OnButtonAction). O botão é mostrado pelo hook pós de FocusIcon.
    -- O botão do banner não aparece (o Noesis redesenha; teste do usuário em 2026-11-29). O
    -- gatilho é a tecla do teclado da ação nativa IA_UIMapIconHoldAction, lida do
    -- IMC_Default_UI na carga (F neste build), com o mapa aberto e um ícone nosso focado.
    FT_IMC = "/Game/Nero/Input/MappingContexts/IMC_Default_UI.IMC_Default_UI",
    FT_KEY_ACTION = "IA_UIMapIconHoldAction",
    FT_KEY_FALLBACK = "F",          -- se o IMC não for legível ou a tecla não tiver Key.<nome>
    FT_HOLD_S = 1.0,                -- segurar (se o botão nativo reportar a tecla presa)
    FT_HOLD_POLL_MS = 100,
    FT_DESC_SUFFIX = T("  ·  %s: viagem rápida", "  ·  %s: fast travel"),
    FT_CLOSE_TRIES = 6,             -- GoBack do menu de pausa até despausar (aba -> painel -> jogo)
    FT_CLOSE_STEP_MS = 250,
}
CONFIG.SHOP_TITLES.food_market_sanceleste = T("Mercado de San Celeste", "San Celeste Market")
CONFIG.SHOP_TITLES.food_market_table = T("Banca da feira", "Market stall")
CONFIG.SHOP_TITLES.food_bar_galante = T("Bar do Galante", "Galante Bar")
-- Campos traduzidos de CONFIG trocam de idioma junto com o jogo (MFR.relocalize).
do
    local mfr = rawget(_G, "MFR")
    if type(mfr) == "table" and type(mfr.trackLocalized) == "function" then
        mfr.trackLocalized(CONFIG, nil)
    end
end

local TAG = "[MafiaMapMarkers] "
local function log(msg) print(TAG .. tostring(msg) .. "\n") end

local function valid(o)
    if o == nil or type(o) ~= "userdata" then return false end
    local ok, r = pcall(function() return o:IsValid() end)
    return ok and r == true
end

local function try(label, fn, ...)
    local ok, a, b = pcall(fn, ...)
    if not ok then log("ERRO em " .. label .. ": " .. tostring(a)); return nil end
    return a, b
end

local function addrOf(o)
    if not valid(o) then return nil end
    local ok, a = pcall(function() return o:GetAddress() end)
    if ok and a and a ~= 0 then return a end
    return nil
end

local function nameOf(o)
    if not valid(o) then return nil end
    local ok, n = pcall(function() return o:GetFName():ToString() end)
    return ok and n or nil
end

local function getWorld()
    local w = UEHelpers.GetWorld()
    if valid(w) then return w end
    return nil
end
local function getPC()
    local pc = UEHelpers.GetPlayerController()
    if valid(pc) then return pc end
    return nil
end
local function getPlayer()
    local p = UEHelpers.GetPlayer()
    if valid(p) then return p end
    return nil
end
local function gamePaused()
    local gs, w = UEHelpers.GetGameplayStatics(), getWorld()
    if not (valid(gs) and w) then return false end
    local ok, paused = pcall(function() return gs:IsGamePaused(w) end)
    return ok and paused == true
end

-- Classes /Script: vivem o processo inteiro, cache permanente.
_G.MAFIAMAP_CLASSES = rawget(_G, "MAFIAMAP_CLASSES") or {}
local CLASSES = _G.MAFIAMAP_CLASSES
local function nativeClass(path)
    local c = CLASSES[path]
    if valid(c) then return c end
    if c == false then return nil end
    local ok, found = pcall(StaticFindObject, path)
    if ok and valid(found) then CLASSES[path] = found; return found end
    CLASSES[path] = false
    log("classe não encontrada: " .. path)
    return nil
end

---------------------------------------------------------------------------
-- Estado preservado na recarga por dofile
---------------------------------------------------------------------------
local S = rawget(_G, "MAFIAMAP_S")
if type(S) ~= "table" then
    S = {
        enabled = CONFIG.ENABLED,
        markers = CONFIG.MARKERS,
        ctrl = nil, ctrlAddr = nil, ctrlWorld = nil,
        dataModel = nil, dmAddr = nil,
        affine = nil, pairs = {}, calibTried = false, calibResidual = nil,
        nextCalibAt = nil, nextHookAt = nil, iconSig = {},
        lastWorld = nil,
        status = "iniciando",
    }
    _G.MAFIAMAP_S = S
end
S.enabled = (S.enabled ~= false)
S.markers = (S.markers ~= false)
if type(S.iconSig) ~= "table" then S.iconSig = {} end
if type(S.eventIds) ~= "table" then S.eventIds = {} end   -- ids de ícone vindos do MafiaEvents
if type(S.pairs) ~= "table" then S.pairs = {} end

-- config.ini é a fonte da verdade: o F12 grava [map_markers] e o reinício do jogo precisa
-- reler. O MFR é criado pelo MafiaFreeRide ANTES dos módulos (ordem de carga).
do
    local bus = rawget(_G, "MFR")
    if type(bus) == "table" and type(bus.getSetting) == "function" then
        local okE, vE = pcall(bus.getSetting, CONFIG.MODULE_ID, "enabled", true)
        if okE and type(vE) == "boolean" then S.enabled = vE end
        local okM, vM = pcall(bus.getSetting, CONFIG.MODULE_ID, "markers", true)
        if okM and type(vM) == "boolean" then S.markers = vM end
    end
end
CONFIG.MARKERS = S.markers

-- Recarga por dofile: os ícones já injetados são adotados por AdditionalInfo, mas a
-- assinatura pode ser de um código anterior; zerar força reaplicar TODOS no próximo tick.
S.iconSig = {}
-- Viagem rápida: nada pendente atravessa uma recarga.
S.ftPending, S.ftFocus, S.ftHolding, S.ftBannerLogged = nil, nil, nil, false
if type(S.ftIds) ~= "table" then S.ftIds = {} end
if type(S.iconPos) ~= "table" then S.iconPos = {} end   -- id -> {X,Y} escrito por último
S.driftFixes = 0

---------------------------------------------------------------------------
-- TArray: Append/Remove. UE4SS expõe índice, # e Empty; Add não é documentado,
-- então tentamos Add e, se não existir, atribuição no índice seguinte.
---------------------------------------------------------------------------
local function arrayAppend(arr, value)
    if arr == nil then return false end
    local okAdd, hasAdd = pcall(function() return arr.Add end)
    if okAdd and type(hasAdd) == "function" then
        local ok = pcall(function() arr:Add(value) end)
        if ok then return true end
    end
    local n = 0
    pcall(function() n = #arr end)
    local ok = pcall(function() arr[n + 1] = value end)
    if not ok then return false end
    local n2 = 0
    pcall(function() n2 = #arr end)
    return n2 == n + 1
end

local function arrayLen(arr)
    if arr == nil then return 0 end
    local n = 0
    pcall(function() n = #arr end)
    return n
end

local function isOurIcon(icon)
    if not valid(icon) then return false end
    local ok, a = pcall(function() return icon.AdditionalInfo end)
    if not ok or a == nil then return false end
    local ok2, s = pcall(function() return a:ToString() end)
    return ok2 and type(s) == "string" and s:sub(1, #CONFIG.MARKER_KEY) == CONFIG.MARKER_KEY
end

local function markerFor(shopId)
    return CONFIG.MARKER_KEY .. ":" .. tostring(shopId)
end

local function findOurIcon(arr, shopId)
    local want = markerFor(shopId)
    local n = arrayLen(arr)
    for i = 1, n do
        local e = arr[i]
        if isOurIcon(e) then
            local ok, a = pcall(function() return e.AdditionalInfo end)
            local ok2, s = pcall(function() return a:ToString() end)
            if ok2 and s == want then return e, i end
        end
    end
end

local function findIconById(arr, id)
    local n = arrayLen(arr)
    for i = 1, n do
        local e = arr[i]
        if valid(e) then
            local ok, s = pcall(function() return e:GetIconIDStr() end)
            if ok and s and s:ToString() == id then return e, i end
        end
    end
end

---------------------------------------------------------------------------
-- Calibração mundo -> mapa
---------------------------------------------------------------------------
-- Agrupa pontos de mundo próximos (variantes char/horse/vehicle de cada local).
local function clusterPositions(points, radius)
    local clusters = {}
    for _, p in ipairs(points) do
        local best, bestD = nil, radius
        for _, c in ipairs(clusters) do
            local dx, dy = p.X - c.X, p.Y - c.Y
            local d = math.sqrt(dx * dx + dy * dy)
            if d <= bestD then best, bestD = c, d end
        end
        if best then
            best.n = best.n + 1
            best.X = best.X + (p.X - best.X) / best.n
            best.Y = best.Y + (p.Y - best.Y) / best.n
            best.Z = best.Z + (p.Z - best.Z) / best.n
        else
            clusters[#clusters + 1] = { X = p.X, Y = p.Y, Z = p.Z, n = 1 }
        end
    end
    return clusters
end

-- Posições dos atores de fast travel, por GetAllActorsOfClass (iteração segura da
-- engine). A classe /Game é carregada na hora e NÃO é guardada (regra do GC).
local function readDummyClusters()
    local okL, cls = pcall(LoadAsset, CONFIG.DUMMY_CLASS_PATH)
    if not okL or not valid(cls) then return nil, "classe do dummy não carregou" end
    local gs, w = UEHelpers.GetGameplayStatics(), getWorld()
    if not (valid(gs) and w) then return nil, "sem mundo" end
    local arr = {}
    local okG, err = pcall(function() gs:GetAllActorsOfClass(w, cls, arr) end)
    if not okG then return nil, "GetAllActorsOfClass: " .. tostring(err) end
    local pts = {}
    for i = 1, arrayLen(arr) do
        local a = arr[i]
        -- Get*Of/out params devolvem RemoteUnrealParam; desembrulha antes de valid().
        if type(a) == "userdata" and a.get then pcall(function() a = a:get() end) end
        if valid(a) then
            local ok, loc = pcall(function() return a:K2_GetActorLocation() end)
            if ok and loc and type(loc.X) == "number" then
                pts[#pts + 1] = { X = loc.X, Y = loc.Y, Z = loc.Z }
            end
        end
    end
    return clusterPositions(pts, CONFIG.CLUSTER_RADIUS)
end

-- Ícones de local do próprio jogo já posicionados no mapa. Prefere categoria 4
-- (marcador do ponto de fast travel); os de nome (6/7/8) podem estar deslocados do
-- ponto real e só entram se não houver categoria 4 suficiente.
local function gatherIconMapPoints(cache)
    local c4, named = {}, {}
    for i = 1, arrayLen(cache) do
        local e = cache[i]
        if valid(e) and not isOurIcon(e) then
            local cat, mx, my = nil, 0, 0
            pcall(function() cat = e.IconCategory end)
            pcall(function() mx, my = e.XPosition, e.YPosition end)
            if (cat == 4 or cat == 6 or cat == 7 or cat == 8)
                and type(mx) == "number" and type(my) == "number" and (mx ~= 0 or my ~= 0) then
                local id = nil
                pcall(function()
                    local s = e:GetIconIDStr()
                    if s then id = s:ToString() end
                end)
                if id and id ~= "" then
                    local p = { id = id, X = mx, Y = my }
                    if cat == 4 then c4[#c4 + 1] = p else named[#named + 1] = p end
                end
            end
        end
    end
    if #c4 >= CONFIG.CALIB_MIN_PAIRS then return c4 end
    for _, p in ipairs(named) do c4[#c4 + 1] = p end
    return c4
end

-- Mínimos quadrados para mapX = A*x + B*y + C (idem para Y).
local function solve3(m, v)
    local a = {}
    for i = 1, 3 do a[i] = { m[i][1], m[i][2], m[i][3], v[i] } end
    for col = 1, 3 do
        local piv = col
        for r = col + 1, 3 do
            if math.abs(a[r][col]) > math.abs(a[piv][col]) then piv = r end
        end
        if math.abs(a[piv][col]) < 1e-12 then return nil end
        if piv ~= col then a[col], a[piv] = a[piv], a[col] end
        local d = a[col][col]
        for c = col, 4 do a[col][c] = a[col][c] / d end
        for r = 1, 3 do
            if r ~= col then
                local f = a[r][col]
                if f ~= 0 then
                    for c = col, 4 do a[r][c] = a[r][c] - f * a[col][c] end
                end
            end
        end
    end
    return { a[1][4], a[2][4], a[3][4] }
end

local function fitAffine(pairs)
    if #pairs < 3 then return nil, "pares insuficientes" end
    local m = { { 0, 0, 0 }, { 0, 0, 0 }, { 0, 0, 0 } }
    local vx, vy = { 0, 0, 0 }, { 0, 0, 0 }
    for _, p in ipairs(pairs) do
        local x, y, mx, my = p.world.X, p.world.Y, p.map.X, p.map.Y
        local basis = { x, y, 1 }
        for i = 1, 3 do
            for j = 1, 3 do m[i][j] = m[i][j] + basis[i] * basis[j] end
            vx[i] = vx[i] + basis[i] * mx
            vy[i] = vy[i] + basis[i] * my
        end
    end
    local cx = solve3(m, vx)
    local cy = solve3(m, vy)
    if not cx or not cy then return nil, "sistema singular" end
    local function predict(loc)
        return {
            X = cx[1] * loc.X + cx[2] * loc.Y + cx[3],
            Y = cy[1] * loc.X + cy[2] * loc.Y + cy[3],
        }
    end
    local function residual(ps)
        local sum, n = 0, 0
        for _, p in ipairs(ps) do
            local q = predict(p.world)
            local dx, dy = q.X - p.map.X, q.Y - p.map.Y
            sum = sum + dx * dx + dy * dy
            n = n + 1
        end
        return n > 0 and math.sqrt(sum / n) or 1e9
    end
    local res = residual(pairs)
    -- remove o pior par e refaz, se ainda sobrarem >= 3
    if res > CONFIG.CALIB_MAX_RESIDUAL and #pairs > 3 then
        local worst, wi = -1, nil
        for i, p in ipairs(pairs) do
            local q = predict(p.world)
            local d = (q.X - p.map.X) ^ 2 + (q.Y - p.map.Y) ^ 2
            if d > worst then worst, wi = d, i end
        end
        if wi then
            local ps = {}
            for i, p in ipairs(pairs) do if i ~= wi then ps[#ps + 1] = p end end
            return fitAffine(ps)
        end
    end
    return { A = cx[1], B = cx[2], C = cx[3], D = cy[1], E = cy[2], F = cy[3] }, nil, res, #pairs
end

local function project(loc, aff)
    aff = aff or S.affine or CONFIG.FALLBACK_AFFINE
    if not aff then return nil end
    return {
        X = aff.A * loc.X + aff.B * loc.Y + aff.C,
        Y = aff.D * loc.X + aff.E * loc.Y + aff.F,
    }
end

-- Alinha os clusters de mundo com os ícones de local do mapa por ICP (sem nomes):
-- começa no fallback, casa cada ícone com o cluster mais próximo na projeção atual,
-- refaz os mínimos quadrados e repete, reduzindo o raio de casamento.
local function icpCalibrate(clusters, icons)
    if #clusters < CONFIG.CALIB_MIN_PAIRS or #icons < CONFIG.CALIB_MIN_PAIRS then
        return nil, "poucos pontos"
    end
    local aff = S.affine or CONFIG.FALLBACK_AFFINE
    local radius = CONFIG.MATCH_RADIUS_START
    local bestAff, bestRes, bestPairs = nil, nil, nil
    for _ = 1, 8 do
        local pairs = {}
        for _, icon in ipairs(icons) do
            local bestC, bestD = nil, radius
            for _, c in ipairs(clusters) do
                local q = project(c, aff)
                local dx, dy = q.X - icon.X, q.Y - icon.Y
                local d = math.sqrt(dx * dx + dy * dy)
                if d < bestD then bestC, bestD = c, d end
            end
            if bestC then
                pairs[#pairs + 1] = { world = bestC, map = { X = icon.X, Y = icon.Y },
                                      dist = bestD, id = icon.id }
            end
        end
        if #pairs < CONFIG.CALIB_MIN_PAIRS then break end
        local a2, err, res, used = fitAffine(pairs)
        if not a2 then break end
        bestAff, bestRes, bestPairs = a2, res, pairs
        aff = a2
        radius = math.max(CONFIG.MATCH_RADIUS_MIN, radius * 0.7)
    end
    return bestAff, bestRes, bestPairs
end

local function calibrate(force)
    if not force and S.affine then return true end
    if not force and S.calibTried then return false end
    local ctrl = S.ctrl
    if not valid(ctrl) then S.status = "sem controller do mapa"; return false end
    local cache = nil
    pcall(function() cache = ctrl.MapIconsCache end)
    if cache == nil then S.status = "sem MapIconsCache"; return false end

    -- O mapa zera X/Y até ser aberto; sem posições não há o que alinhar.
    local icons = gatherIconMapPoints(cache)
    if #icons < CONFIG.CALIB_MIN_PAIRS then
        S.status = string.format("calibração adiada: só %d ícones com posição (abra o mapa)", #icons)
        return false
    end
    if not force and S.nextCalibAt and os.clock() < S.nextCalibAt then return false end
    S.nextCalibAt = os.clock() + 15

    local clusters, derr = readDummyClusters()
    S.calibTried = true -- leitura pesada; não repetir sozinho
    if not clusters or #clusters == 0 then
        S.status = "calibração: " .. tostring(derr)
        log(S.status)
        return false
    end
    log(string.format("calibração: %d clusters de mundo, %d ícones de mapa", #clusters, #icons))
    local aff, res, pairs = icpCalibrate(clusters, icons)
    if not aff then
        S.status = "calibração falhou: " .. tostring(res)
        log(S.status)
        return false
    end
    if res and res > CONFIG.CALIB_MAX_RESIDUAL then
        S.status = string.format("calibração descartada: resíduo %.1f com %d pares", res, #(pairs or {}))
        log(S.status)
        return false
    end
    -- Critério conservador: exige inliers suficientes. O teste offline com as posições
    -- da sessão 1 mostrou que um casamento errado ainda produz resíduo baixo.
    local inliers = 0
    for _, p in ipairs(pairs or {}) do
        local q = project(p.world, aff)
        local dx, dy = q.X - p.map.X, q.Y - p.map.Y
        if math.sqrt(dx * dx + dy * dy) <= CONFIG.CALIB_INLIER_ERR then inliers = inliers + 1 end
    end
    if inliers < CONFIG.CALIB_MIN_INLIERS then
        S.status = string.format("calibração descartada: %d inliers (< %d)", inliers, CONFIG.CALIB_MIN_INLIERS)
        log(S.status)
        return false
    end
    if CONFIG.CHECK_ANCHORS then
        for _, a in ipairs(CONFIG.ANCHORS or {}) do
            local q = project(a.world, aff)
            local dx, dy = q.X - a.map.X, q.Y - a.map.Y
            local d = math.sqrt(dx * dx + dy * dy)
            log(string.format("âncora (%.0f,%.0f): erro %.0f (tol %.0f)", a.world.X, a.world.Y, d, CONFIG.ANCHOR_TOLERANCE))
            if d > CONFIG.ANCHOR_TOLERANCE then
                S.status = string.format("calibração descartada: âncora com erro %.0f", d)
                log(S.status)
                return false
            end
        end
    end
    S.affine = aff
    S.calibResidual = res
    S.pairs = pairs or {}
    S.status = string.format("calibrado: %d pares, resíduo %.1f", #S.pairs, res or 0)
    log(S.status)
    log(string.format("afim: A=%.6f B=%.6f C=%.2f D=%.6f E=%.6f F=%.2f",
        aff.A, aff.B, aff.C, aff.D, aff.E, aff.F))
    for i = 1, math.min(#S.pairs, 12) do
        local p = S.pairs[i]
        log(string.format("  par %s: mundo %.0f,%.0f -> mapa %.1f,%.1f (%.1f)",
            tostring(p.id), p.world.X, p.world.Y, p.map.X, p.map.Y, p.dist or 0))
    end
    return true
end

---------------------------------------------------------------------------
-- Criação/atualização dos ícones
---------------------------------------------------------------------------
local function iconClass()
    return nativeClass("/Script/NeroUI.MapIconData")
end

local function newIcon(outer)
    local cls = iconClass()
    if not cls then return nil end
    local ok, o = pcall(function() return StaticConstructObject(cls, outer, 0) end)
    if not ok or not valid(o) then return nil end
    return o
end

local function setIcon(icon, shop, pos, title, desc)
    local ok, err = pcall(function()
        icon.IconTitle = FText(title)
        icon.IconDescription = FText(desc or "")
        icon.AdditionalInfo = FText(markerFor(shop.id))
        icon.XPosition = pos.X
        icon.YPosition = pos.Y
        icon.Rotation = 0
        icon.bIsActive = S.enabled and S.markers
        icon.bIsVisible = S.enabled and S.markers
        icon.bIsOffscreen = false
        icon.bIsMissionOnly = false
        icon.bIsIconNew = false
        icon.bIsPinned = false
        icon.ZIndex = CONFIG.ICON_ZINDEX
        icon.IconCategory = CONFIG.ICON_CATEGORY
    end)
    if not ok then
        -- Antes a falha parcial ficava invisível. Loga uma vez por loja/erro (o tick roda a
        -- cada 2 s e repetiria a mesma linha).
        local msg = tostring(err)
        S.iconErr = S.iconErr or {}
        if S.iconErr[shop.id] ~= msg then
            S.iconErr[shop.id] = msg
            log("ERRO ao aplicar o ícone de " .. tostring(shop.id) .. ": " .. msg)
        end
    elseif S.iconErr and S.iconErr[shop.id] then
        S.iconErr[shop.id] = nil
    end
    if ok then S.iconPos[shop.id] = { X = pos.X, Y = pos.Y } end
    return ok
end

-- Lojas do mapa: MafiaEconomy.Shops + oficinas do MafiaBodyshop + garagens verificadas da
-- MafiaGarage (cada uma se carregada).
-- A lista é lida a cada tick (2 s), então esses módulos podem carregar depois deste.
-- A forma esperada de cada entrada é a mesma das lojas da economia:
--   { id, name, desc, loc = { X, Y, Z }, rot? }
local function shopList()
    local out = {}
    local eco = rawget(_G, "MafiaEconomy")
    if type(eco) == "table" and type(eco.Shops) == "table" then
        for _, s in ipairs(eco.Shops) do out[#out + 1] = s end
    end
    -- MafiaFood: balcões de comida e bebida (os que já têm ícone nativo vêm de fora).
    -- Entradas com fastTravel = true viram destino de viagem rápida: o provedor precisa expor
    -- FastTravelCheck(id, inMenu) e FastTravel(id). S.ftIds[id] = nome do provedor.
    local ftIds = {}
    for _, name in ipairs({ "MafiaBodyshop", "MafiaGarage", "MafiaFood" }) do
        local api = rawget(_G, name)
        if type(api) == "table" and type(api.Shops) == "function" then
            local ok, list = pcall(api.Shops)
            if ok and type(list) == "table" then
                for _, s in ipairs(list) do
                    out[#out + 1] = s
                    if type(s) == "table" and s.fastTravel == true and s.id
                        and type(api.FastTravel) == "function" then
                        ftIds[s.id] = name
                    end
                end
            end
        end
    end
    S.ftIds = ftIds
    -- Marcadores fixos de trabalho: mesma injeção estática das lojas (findOurIcon por id).
    for _, m in ipairs(S.jobMarkers or {}) do out[#out + 1] = m end
    -- MafiaEvents: local/destino do evento ativo (lista vazia sem evento). Diferente dos
    -- provedores acima, muda em jogo: os ids vistos ficam em S.eventIds e os que saem da lista
    -- são escondidos em hideStaleEventIcons (senão o ícone de um evento encerrado ficava no mapa).
    -- MafiaJobs (alvo da entrega/corrida de táxi) segue a mesma regra dinâmica.
    S.eventIdsNow = {}
    for _, name in ipairs({ "MafiaEvents", "MafiaJobs" }) do
        local me = rawget(_G, name)
        if type(me) == "table" and type(me.Shops) == "function" then
            local ok, list = pcall(me.Shops)
            if ok and type(list) == "table" then
                for _, s in ipairs(list) do
                    if type(s) == "table" and s.id then
                        out[#out + 1] = s
                        S.eventIdsNow[s.id] = true
                        S.eventIds[s.id] = 0
                    end
                end
            end
        end
    end
    if #out == 0 then return nil end
    return out
end

-- Pura (testável): "X,Y,Z" -> {X,Y,Z} em números; nil se vazio ou malformado.
local function parseJobMarker(raw)
    if type(raw) ~= "string" then return nil end
    local x, y, z = raw:match("^%s*(-?[%d%.]+)%s*,%s*(-?[%d%.]+)%s*,%s*(-?[%d%.]+)%s*$")
    x, y, z = tonumber(x), tonumber(y), tonumber(z)
    if not (x and y and z) then return nil end
    return { X = x, Y = y, Z = z }
end

-- Lidos uma vez no load (o config.ini é relido no reinício do jogo, como o resto do módulo).
S.jobMarkers = {}
do
    local bus = rawget(_G, "MFR")
    if type(bus) == "table" and type(bus.getSetting) == "function" then
        for _, key in ipairs(CONFIG.JOB_MARKER_KEYS) do
            local ok, raw = pcall(bus.getSetting, CONFIG.JOB_MARKER_SECTION, key,
                CONFIG.JOB_MARKER_DEFAULTS[key] or "")
            local loc = ok and parseJobMarker(raw) or nil
            if loc then
                S.jobMarkers[#S.jobMarkers + 1] = { id = "job_" .. key, loc = loc }
            elseif ok and type(raw) == "string" and raw:match("%S") then
                log("[jobs_markers] " .. key .. " inválido (use X,Y,Z em cm): " .. raw)
            end
        end
        if #S.jobMarkers > 0 then log("marcadores de trabalho: " .. #S.jobMarkers) end
    end
end

local function shopTitle(shop)
    return CONFIG.SHOP_TITLES[shop.id] or shop.name or shop.id
end
local function shopDesc(shop)
    local d = CONFIG.SHOP_DESCRIPTIONS[shop.id] or CONFIG.JOB_DESCRIPTIONS[shop.id]
        or (shop.foodKind and CONFIG.FOOD_KIND_DESCRIPTIONS[shop.foodKind]) or shop.desc
        or T("Loja", "Shop")
    if S.ftIds and S.ftIds[shop.id] and S.ftKey then
        d = d .. string.format(CONFIG.FT_DESC_SUFFIX, S.ftKey)
    end
    return d
end

-- Esconde os ícones de evento (MafiaEvents) que saíram da lista: o evento acabou ou trocou de
-- destino. Só ids já vistos em S.eventIds; nada é removido do array (mesma regra de hideIcons).
-- O valor é quantas passadas o id já foi escondido: ensureIcons roda em mais de um array por
-- tick (cache e data model), então o id é esquecido só depois de EVENT_HIDE_PASSES passadas.
local EVENT_HIDE_PASSES = 6
local function hideStaleEventIcons(arr)
    local stale = {}
    for id in pairs(S.eventIds) do
        if not (S.eventIdsNow and S.eventIdsNow[id]) then stale[#stale + 1] = id end
    end
    for _, id in ipairs(stale) do
        local icon = findOurIcon(arr, id)
        if valid(icon) then
            pcall(function() icon.bIsActive = false; icon.bIsVisible = false end)
        end
        S.iconSig[id] = nil
        S.eventIds[id] = (S.eventIds[id] or 0) + 1
        if S.eventIds[id] >= EVENT_HIDE_PASSES then S.eventIds[id] = nil end
    end
end

-- Garante os ícones no array (cache ou data model). Não Remove nada do jogo:
-- se desabilitado, marca os nossos como invisíveis.
local function ensureIcons(arr, outer)
    if arr == nil then return 0, 0 end
    local shops = shopList()
    hideStaleEventIcons(arr)
    if not shops then return 0, 0 end
    local made, updated = 0, 0
    for _, shop in ipairs(shops) do
        if shop.id and shop.loc then
            local icon = findOurIcon(arr, shop.id)
            local pos = project(shop.loc)
            if not pos then S.status = "sem transformação"; return made, updated end
            local title, desc = shopTitle(shop), shopDesc(shop)
            local sig = string.format("%.1f,%.1f|%s|%s|%s|%s", pos.X, pos.Y, title, desc,
                tostring(S.enabled), tostring(S.markers))
            if valid(icon) then
                -- O jogo recalcula X/Y dos ícones do cache (visto em 2026-11-29: os nossos
                -- voltavam para ~4092/5460, a origem do mundo projetada). A assinatura sozinha
                -- não percebe isso; a posição atual também entra na decisão.
                local drift = false
                pcall(function()
                    drift = math.abs(icon.XPosition - pos.X) > 1 or math.abs(icon.YPosition - pos.Y) > 1
                end)
                if drift or S.iconSig[shop.id] ~= sig then
                    if setIcon(icon, shop, pos, title, desc) then
                        if drift and S.iconSig[shop.id] == sig then
                            S.driftFixes = (S.driftFixes or 0) + 1
                            if S.driftFixes <= 3 or S.driftFixes % 50 == 0 then
                                log(string.format("posição de %s reposta (o jogo moveu o ícone; %d reposições)",
                                    shop.id, S.driftFixes))
                            end
                        end
                        S.iconSig[shop.id] = sig
                        updated = updated + 1
                    end
                end
            else
                S.iconSig[shop.id] = nil
                local ni = newIcon(outer or S.dataModel or S.ctrl)
                if ni then
                    if setIcon(ni, shop, pos, title, desc) then
                        if arrayAppend(arr, ni) then
                            S.iconSig[shop.id] = sig
                            made = made + 1
                        else
                            -- não deu para anexar: pelo menos esconde o objeto criado
                            pcall(function() ni.bIsActive = false; ni.bIsVisible = false end)
                        end
                    end
                end
            end
        end
    end
    -- Ícones nossos cujo id saiu da lista (ex.: barraca removida do config.ini): esconde.
    -- Eventos têm a regra própria acima. Limpa a assinatura para voltar se o id reaparecer.
    local live = {}
    for _, shop in ipairs(shops) do if shop.id then live[markerFor(shop.id)] = true end end
    for i = 1, arrayLen(arr) do
        local e = arr[i]
        if isOurIcon(e) then
            local a, vis = nil, false
            pcall(function() a = e.AdditionalInfo:ToString(); vis = e.bIsVisible end)
            local id = a and a:sub(#CONFIG.MARKER_KEY + 2)
            if a and not live[a] and vis and not S.eventIds[id] then
                pcall(function() e.bIsActive = false; e.bIsVisible = false end)
                S.iconSig[id] = nil
                log("ícone sem loja escondido: " .. tostring(id))
            end
        end
    end
    return made, updated
end

local function hideIcons(arr)
    if arr == nil then return 0 end
    S.iconSig = {}
    local n = 0
    for i = 1, arrayLen(arr) do
        local e = arr[i]
        -- Só os nossos (AdditionalInfo "MafiaMapMarkers:..."). Os ícones nativos do jogo,
        -- inclusive "The_Fence_-_South", nunca são alterados nem escondidos.
        if isOurIcon(e) then
            pcall(function() e.bIsActive = false; e.bIsVisible = false end)
            n = n + 1
        end
    end
    return n
end

-- Repõe X/Y dos nossos ícones que o jogo jogou para a origem do mundo projetada (o campo de
-- mundo oculto do UMapIconData é zero nos nossos; ver notes/map-markers.md "Achado lateral").
-- Só escreve posição: nada de shopList/criação. Usado pelo guarda do mapa aberto (abaixo), que
-- roda com o jogo pausado, quando o tick de 2 s não roda e o ícone ficava "no meio do mapa".
local function repinIcons(arr)
    local n = 0
    for i = 1, arrayLen(arr) do
        local e = arr[i]
        if isOurIcon(e) then
            local s = nil
            pcall(function() s = e.AdditionalInfo:ToString() end)
            local p = type(s) == "string" and S.iconPos[s:sub(#CONFIG.MARKER_KEY + 2)] or nil
            if p then
                pcall(function()
                    if math.abs(e.XPosition - p.X) > 1 or math.abs(e.YPosition - p.Y) > 1 then
                        e.XPosition, e.YPosition = p.X, p.Y
                        n = n + 1
                    end
                end)
            end
        end
    end
    return n
end

local function currentCache()
    local ctrl = S.ctrl
    if not valid(ctrl) then return nil end
    local cache = nil
    pcall(function() cache = ctrl.MapIconsCache end)
    if cache == nil then return nil end
    return cache
end

---------------------------------------------------------------------------
-- Descoberta do controller (uma vez por mundo; nada de FindAllOf em loop)
---------------------------------------------------------------------------
local function worldKey()
    local w = getWorld()
    if not w then return nil end
    return addrOf(w)
end

local function findControllerOnce(reason)
    local w = getWorld()
    if not w then
        log("controller do mapa: sem mundo para procurar" .. (reason and (" (" .. reason .. ")") or ""))
        return nil
    end
    local wk = addrOf(w)
    if valid(S.ctrl) and S.ctrlAddr == addrOf(S.ctrl) and S.ctrlWorld == wk then return S.ctrl end
    local ok, list = pcall(FindAllOf, "PauseMenuMapTabController")
    if ok and type(list) == "table" then
        for i = 1, #list do
            local c = list[i]
            if valid(c) then
                S.ctrl, S.ctrlAddr, S.ctrlWorld = c, addrOf(c), wk
                log("controller do mapa encontrado" .. (reason and (" (" .. reason .. ")") or ""))
                return c
            end
        end
    end
    if not ok then log("FindAllOf do controller falhou: " .. tostring(list)) end
    log("controller do mapa não encontrado" .. (reason and (" (" .. reason .. ")") or "")
        .. "; o NotifyOnNewObject avisa quando existir")
    return nil
end

-- Descoberta no load: uma busca pontual; se falhar, UMA tentativa atrasada única.
-- Depois disso, só o NotifyOnNewObject. A geração invalida o callback numa recarga.
local function searchControllerAtLoad()
    if findControllerOnce("carga") then return end
    local gen = _G.MAFIAMAP_GEN
    local ok, err = pcall(ExecuteInGameThreadWithDelay, CONFIG.FIND_RETRY_MS, function()
        if gen ~= (rawget(_G, "MAFIAMAP_GEN") or 0) then return end
        findControllerOnce("tentativa atrasada")
    end)
    if not ok then log("não agendei a tentativa atrasada do controller: " .. tostring(err)) end
end

-- Novo controller a cada mundo: NotifyOnNewObject evita FindAllOf dentro do loop.
-- Um callback de geração antiga (recarga) retorna true para se remover.
local function registerControllerNotify()
    local gen = rawget(_G, "MAFIAMAP_GEN") or 0
    if rawget(_G, "MAFIAMAP_NOTIFY") == gen then return end
    _G.MAFIAMAP_NOTIFY = gen
    local ok = pcall(NotifyOnNewObject, "/Script/NeroUI.PauseMenuMapTabController", function(obj)
        if gen ~= (rawget(_G, "MAFIAMAP_GEN") or 0) then return true end
        if valid(obj) then
            S.ctrl, S.ctrlAddr = obj, addrOf(obj)
            S.ctrlWorld = worldKey()
            log("controller do mapa pronto (novo objeto)")
        end
    end)
    if not ok then
        _G.MAFIAMAP_NOTIFY = nil
        log("NotifyOnNewObject do controller falhou")
    end
end

local function worldChanged()
    local wk = worldKey()
    if wk ~= S.lastWorld then
        S.lastWorld = wk
        S.ctrl, S.ctrlAddr, S.ctrlWorld = nil, nil, nil
        S.dataModel, S.dmAddr = nil, nil
        S.affine, S.pairs, S.calibTried, S.calibResidual = nil, {}, false, nil
        S.needCalib = false
        S.iconSig = {}
        -- O controller da UI pode sobreviver à troca de mundo (mesmo objeto, novo mundo).
        -- O NotifyOnNewObject só avisa de objetos NOVOS; sem esta busca pontual o módulo
        -- ficava "aguardando o mapa" para sempre depois de um world change. É UMA busca por
        -- troca de mundo, nunca no tick.
        if S.enabled then findControllerOnce("mundo novo") end
        return true
    end
    return false
end

---------------------------------------------------------------------------
-- Tick
---------------------------------------------------------------------------
local registerMapHook -- definido abaixo; o tick tenta registrar de novo se falhou
local ftStep          -- viagem rápida (seção própria, abaixo)

local function tick()
    if worldChanged() then
        if S.enabled then log("mundo novo; reinjetando marcadores") end
    end
    if not S.enabled then
        local cache = currentCache()
        if cache then hideIcons(cache) end
        local dm = S.dataModel
        if valid(dm) then
            local arr = nil
            pcall(function() arr = dm.MapIcons end)
            if arr then hideIcons(arr) end
        end
        S.status = "desligado"
        return
    end
    if not getPlayer() then S.status = "sem jogador"; return end
    -- Viagem pedida no mapa: se os passos adiados não fecharam o menu, viaja ao despausar.
    if S.ftPending and not gamePaused() and os.clock() - S.ftPending.at > 1 then try("viagem rápida", ftStep) end
    if gamePaused() then S.status = "jogo pausado"; return end

    -- Caminho normal: NotifyOnNewObject. A busca foi uma no load (e, se falhou, uma única
    -- tentativa atrasada); o tick NÃO chama FindAllOf.
    local ctrl = S.ctrl
    if not valid(ctrl) then S.status = "aguardando o mapa carregar (NotifyOnNewObject)"; return end
    local cache = currentCache()
    if not cache then S.status = "sem MapIconsCache"; return end

    local hook = rawget(_G, "MAFIAMAP_HOOK")
    if not hook or hook.gen ~= _G.MAFIAMAP_GEN then
        if not S.nextHookAt or os.clock() >= S.nextHookAt then
            S.nextHookAt = os.clock() + 10
            registerMapHook()
        end
    end

    if S.needCalib then
        S.needCalib = false
        calibrate(false)
    end
    if not S.affine then
        -- sem o mapa aberto as posições do cache são 0; a calibração só vale depois.
        calibrate(false)
    end

    local made, updated = ensureIcons(cache, S.ctrl)
    local dm = S.dataModel
    if valid(dm) then
        local arr = nil
        pcall(function() arr = dm.MapIcons end)
        if arr then
            local m2, u2 = ensureIcons(arr, dm)
            made, updated = made + m2, updated + u2
        end
    end
    if not S.affine then
        S.status = string.format("fallback aproximado; %d criados, %d atualizados (abra o mapa p/ calibrar)", made, updated)
    else
        S.status = string.format("%d criados, %d atualizados", made, updated)
    end
end

---------------------------------------------------------------------------
-- Hook nativo do mapa: quando o mapa abre, as posições são calculadas.
-- A calibração é PESADA (GetActorDescs) -> só marca a flag; o tick faz depois.
---------------------------------------------------------------------------
registerMapHook = function()
    local key = "/Script/NeroUI.PauseMenuMapTabDataModel:OnMapInitialized"
    local prev = rawget(_G, "MAFIAMAP_HOOK")
    if prev and prev.key == key and prev.gen == (rawget(_G, "MAFIAMAP_GEN") or 0) then
        return -- já registrado por esta carga
    end
    if prev and type(prev.pre) == "function" and type(prev.post) == "function" then
        pcall(UnregisterHook, prev.key, prev.pre, prev.post)
    end
    local gen = rawget(_G, "MAFIAMAP_GEN") or 0
    local function pre() end
    local function post(ctx)
        if gen ~= (rawget(_G, "MAFIAMAP_GEN") or 0) then return end
        local ok, dm = pcall(function() return ctx:get() end)
        if not ok or not valid(dm) then return end
        S.dataModel, S.dmAddr = dm, addrOf(dm)
        S.needCalib = true
        -- O tick não roda com o jogo pausado (mapa aberto): reposiciona os nossos já aqui,
        -- no cache e no array do data model (só escreve nos que saíram do lugar).
        pcall(function()
            local cache = currentCache()
            if cache then ensureIcons(cache, S.ctrl) end
            local arr = dm.MapIcons
            if arr then ensureIcons(arr, dm) end
        end)
    end
    local ok, a, b = pcall(RegisterHook, key, pre, post)
    if ok then
        _G.MAFIAMAP_HOOK = { key = key, pre = pre, post = post, gen = gen }
        log("hook OnMapInitialized registrado")
    else
        log("não consegui registrar o hook do mapa: " .. tostring(a))
    end
end

---------------------------------------------------------------------------
-- Viagem rápida até os nossos ícones (build 24975580, ver notes/map-markers.md)
--
-- O que é nativo: o mapa confirma a viagem pelo botão de ação do banner de descrição
-- (UMapIconDescriptionDataModel.MapIconActionButton / MapIconActionHoldButton, ambos
-- UNeroUIButtonModel). O controller C++ então publica Msg.NeroUI.Map.FastTravelAction
-- (FNeroUIFastTravelActionMessageData { FName LocationID }) para o BP_FastTravelManager, que
-- procura o LocationID no TMap TeleportLocations (proibido ler). A ação de cada ícone
-- (EMapIconAction) fica num campo NÃO refletido do UMapIconData, então os nossos ícones têm
-- ação None e o handler nativo não faz nada com eles.
--
-- O que este módulo faz: o botão do banner não aparece para os nossos (o Noesis redesenha).
-- O hook pós /Script em FocusIcon guarda o ícone nosso focado; a tecla do teclado da ação
-- nativa IA_UIMapIconHoldAction (lida do IMC_Default_UI: F) é registrada por RegisterKeyBind e,
-- com o mapa aberto e um ícone nosso focado, pede a viagem: fecha o menu de pausa (GoBack do
-- view model) e, já despausado, chama o provedor (MafiaFood.FastTravel: checagens, fade nativo,
-- teleporte a pé no chão). Hook pós em MapIconData:OnLoaded repõe X/Y dos nossos.
---------------------------------------------------------------------------
local function iconShopId(icon)
    if not isOurIcon(icon) then return nil end
    local s = nil
    pcall(function() s = icon.AdditionalInfo:ToString() end)
    if type(s) ~= "string" then return nil end
    return s:sub(#CONFIG.MARKER_KEY + 2)
end

local function ftProvider(shopId)
    local name = shopId and S.ftIds and S.ftIds[shopId]
    if not name then return nil end
    local api = rawget(_G, name)
    if type(api) == "table" and type(api.FastTravel) == "function" then return api, name end
    return nil
end

local function ftToast(text, kind)
    local ui = rawget(_G, "MafiaUI")
    if type(ui) == "table" and type(ui.Toast) == "function" then pcall(ui.Toast, text, 3, kind or "warn") end
end

-- O data model guardado só é usado se ainda for um PauseMenuMapTabDataModel no mesmo endereço.
local function liveDataModel()
    local dm = S.dataModel
    if not valid(dm) or addrOf(dm) ~= S.dmAddr then return nil end
    local cls = nativeClass("/Script/NeroUI.PauseMenuMapTabDataModel")
    local ok, isA = pcall(function() return cls and dm:IsA(cls) end)
    if not (ok and isA == true) then return nil end
    return dm
end

local function bannerButtons(dm)
    local banner, a, h = nil, nil, nil
    pcall(function() banner = dm.DescriptionBanner end)
    if not valid(banner) then return nil end
    pcall(function() a = banner.MapIconActionButton end)
    pcall(function() h = banner.MapIconActionHoldButton end)
    return banner, valid(a) and a or nil, valid(h) and h or nil
end

local function buttonInfo(b)
    if not valid(b) then return "nil" end
    local t, ia, vis, en, hold = "?", "?", "?", "?", "?"
    pcall(function() t = b.Title:ToString() end)
    pcall(function() ia = b.InputAction:ToString() end)
    pcall(function() vis = tostring(b.bIsVisible) end)
    pcall(function() en = tostring(b.bIsEnabled) end)
    pcall(function() hold = tostring(b.bIsHoldButton) end)
    return string.format("'%s' input=%s vis=%s en=%s hold=%s", t, ia, vis, en, hold)
end

-- Ícone focado no data model (bIsFocused é refletido). Só roda no aperto de um botão.
local function focusedIcon(dm)
    local arr = nil
    pcall(function() arr = dm.MapIcons end)
    for i = 1, arrayLen(arr) do
        local e = arr[i]
        if valid(e) then
            local f = false
            pcall(function() f = e.bIsFocused end)
            if f == true then return e end
        end
    end
    return nil
end

-- Tecla da viagem: a do teclado da ação nativa IA_UIMapIconHoldAction no IMC_Default_UI (lida uma
-- vez na carga; o asset é carregado com a UI). Nome de tecla sem Key.<nome> no UE4SS -> fallback.
local function resolveFtKey()
    local found = nil
    pcall(function()
        local imc = StaticFindObject(CONFIG.FT_IMC)
        if not valid(imc) then return end
        local m = imc.Mappings
        for i = 1, #m do
            local e = m[i]
            local an, kn = nil, nil
            -- Mapeamento sem ação: Action nulo. GetFName num UObject nulo derruba o jogo
            -- (crash de 2026-11-29 13:34:43, pcall não protege): valid() antes.
            local act = nil
            pcall(function() act = e.Action end)
            if valid(act) then pcall(function() an = act:GetFName():ToString() end) end
            if an == CONFIG.FT_KEY_ACTION then
                pcall(function() kn = e.Key.KeyName:ToString() end)
                if type(kn) == "string" and not kn:find("^Gamepad") and not kn:find("Mouse") then
                    found = kn
                    return
                end
            end
        end
    end)
    local source = "IMC_Default_UI"
    if not (found and Key and Key[found:upper()]) then
        if found then log("tecla nativa " .. found .. " sem Key.<nome> no UE4SS; usando " .. CONFIG.FT_KEY_FALLBACK) end
        found, source = CONFIG.FT_KEY_FALLBACK, "fallback"
    end
    S.ftKey, S.ftKeySource = found:upper(), source
    log(string.format("viagem rápida: tecla %s (%s, ação %s)", S.ftKey, source, CONFIG.FT_KEY_ACTION))
end

-- Estado do botão nativo de segurar (o C++ pode atualizá-lo com a tecla presa, mesmo oculto).
local function holdState(dm)
    local _, _, h = bannerButtons(dm)
    if not h then return nil end
    local held, prog = nil, nil
    pcall(function() held = h.bIsButtonHeld; prog = h.PressAndHoldProgress end)
    return held, prog
end

local function closePauseMenu()
    local ctrl = S.ctrl
    if not valid(ctrl) then return false, "sem controller" end
    local presenter, vm = nil, nil
    pcall(function() presenter = ctrl:GetOuter() end)
    if not valid(presenter) then return false, "sem presenter" end
    pcall(function() vm = presenter.BaseViewModel end)
    if not valid(vm) then return false, "sem view model" end
    local ok, err = pcall(function() vm:GoBack() end)
    return ok, err
end

local function scheduleFtStep(ms)
    local gen = rawget(_G, "MAFIAMAP_GEN") or 0
    local ok, err = pcall(ExecuteInGameThreadWithDelay, ms, function()
        if gen ~= (rawget(_G, "MAFIAMAP_GEN") or 0) then return end
        try("viagem rápida", ftStep)
    end)
    if not ok then log("não agendei o passo da viagem rápida: " .. tostring(err)) end
end

ftStep = function()
    local p = S.ftPending
    if not p then return end
    if os.clock() - p.at > 60 then S.ftPending = nil; log("viagem rápida expirou (mapa não fechou)"); return end
    if gamePaused() then
        if p.tries >= CONFIG.FT_CLOSE_TRIES then
            -- Sem fechar pelo código: a viagem acontece quando o jogador fechar o mapa (tick).
            if not p.warned then p.warned = true; log("não fechei o menu de pausa; viajo ao fechar o mapa") end
            return
        end
        p.tries = p.tries + 1
        local ok, err = closePauseMenu()
        if not ok then log("GoBack do menu de pausa: " .. tostring(err)) end
        scheduleFtStep(CONFIG.FT_CLOSE_STEP_MS)
        return
    end
    S.ftPending = nil
    if not p.ok then ftToast(p.why); return end
    local api = ftProvider(p.id)
    if not api then log("viagem rápida: provedor sumiu para " .. tostring(p.id)); return end
    local ok, a, b = pcall(api.FastTravel, p.id)
    if not ok then log("ERRO na viagem rápida: " .. tostring(a)) elseif a ~= true then log("viagem rápida não saiu: " .. tostring(b)) end
end

--- Pedido de viagem (confirmação no mapa ou teste). Checa já (no menu) e viaja ao despausar.
local function requestFastTravel(shopId, source)
    if S.ftPending then return false, "viagem já pedida" end
    local api, name = ftProvider(shopId)
    if not api then return false, "ícone sem viagem rápida" end
    local ok, why = true, nil
    if type(api.FastTravelCheck) == "function" then
        local okC, a, b = pcall(api.FastTravelCheck, shopId, true)
        ok, why = okC and a == true, okC and b or "erro na checagem"
    end
    S.ftPending = { id = shopId, ok = ok, why = why, tries = 0, at = os.clock() }
    log(string.format("viagem rápida pedida (%s): %s via %s%s", tostring(source), shopId, name,
        ok and "" or (" — recusada: " .. tostring(why))))
    scheduleFtStep(80)
    return true
end

local function onFocusIcon(ctx, iconParam)
    local dm, icon = nil, nil
    pcall(function() dm = ctx:get() end)
    pcall(function() icon = iconParam:get() end)
    if not valid(dm) then return end
    if not (S.dataModel and addrOf(S.dataModel) == addrOf(dm)) then S.dataModel, S.dmAddr = dm, addrOf(dm) end
    local id = valid(icon) and iconShopId(icon) or nil
    if id and ftProvider(id) and S.enabled then
        S.ftFocus = id
        if not S.ftBannerLogged then
            S.ftBannerLogged = true
            local _, a, h = bannerButtons(dm)
            log("banner do mapa: ação " .. buttonInfo(a) .. " | segurar " .. buttonInfo(h))
        end
    else
        S.ftFocus = nil
    end
end

local function onUnfocusIcon(_, iconParam)
    local icon = nil
    pcall(function() icon = iconParam:get() end)
    local id = valid(icon) and iconShopId(icon) or nil
    if id and id == S.ftFocus then S.ftFocus = nil end
end

-- O jogo recalcula X/Y do ícone ao carregar (UMapIconData:OnLoaded, nativo): repõe os nossos.
local function onIconLoaded(ctx)
    local icon = nil
    pcall(function() icon = ctx:get() end)
    local id = valid(icon) and iconShopId(icon) or nil
    local p = id and S.iconPos[id]
    if not p then return end
    pcall(function() icon.XPosition = p.X; icon.YPosition = p.Y end)
end

--- Ícone nosso com viagem focado no mapa aberto, ou nil, motivo. Nada com o mapa fechado,
--- sem foco nosso ou com um ícone nativo focado.
local function focusedFtId()
    if not S.enabled then return nil, "desligado" end
    if not gamePaused() then return nil, "mapa fechado" end
    local dm = liveDataModel()
    if not dm then return nil, "sem data model" end
    local vis = true
    pcall(function() vis = dm.IsMapVisible end)
    if vis == false then return nil, "mapa invisível" end
    local ctrl, presenter, vm = S.ctrl, nil, nil
    if not valid(ctrl) then return nil, "sem controller" end
    pcall(function() presenter = ctrl:GetOuter() end)
    if not valid(presenter) then return nil, "sem presenter" end
    pcall(function() vm = presenter.BaseViewModel end)
    if not valid(vm) then return nil, "menu de pausa fechado" end
    local icon = focusedIcon(dm)
    local id
    if icon then id = iconShopId(icon) else id = S.ftFocus end -- foco ilegível: último FocusIcon nosso
    if not id then return nil, "foco não é nosso" end
    if not ftProvider(id) then return nil, "ícone sem viagem" end
    return id, dm
end

-- Tecla apertada (game thread). Se o botão nativo de segurar reportar a tecla presa, exige
-- FT_HOLD_S segurando; se não reportar nada em 300 ms, vale o aperto (modo "toque").
local function onFtKey()
    if S.ftPending or S.ftHolding then return end
    local id, why = focusedFtId()
    if not id then
        if S.ftFocus then log("tecla da viagem ignorada: " .. tostring(why)) end
        return
    end
    local gen = rawget(_G, "MAFIAMAP_GEN") or 0
    local t0, sawHeld = os.clock(), false
    S.ftHolding = id
    local poll
    poll = function()
        if gen ~= (rawget(_G, "MAFIAMAP_GEN") or 0) then S.ftHolding = nil; return end
        local nowId, ndm = focusedFtId()
        if nowId ~= id then S.ftHolding = nil; return end
        local held, prog = holdState(ndm)
        local dt = os.clock() - t0
        if held == true then sawHeld = true end
        if sawHeld then
            if held ~= true then S.ftHolding = nil; return end -- soltou antes do tempo
            if dt >= CONFIG.FT_HOLD_S or (type(prog) == "number" and prog >= 0.99) then
                S.ftHolding, S.ftMode = nil, "segurar"
                requestFastTravel(id, "tecla (segurar)")
                return
            end
        elseif dt >= 0.3 then
            S.ftHolding, S.ftMode = nil, "toque"
            requestFastTravel(id, "tecla (toque)")
            return
        end
        ExecuteInGameThreadWithDelay(CONFIG.FT_HOLD_POLL_MS, function()
            local ok, err = pcall(poll)
            if not ok then S.ftHolding = nil; log("ERRO ao segurar a tecla: " .. tostring(err)) end
        end)
    end
    local ok, err = pcall(poll)
    if not ok then S.ftHolding = nil; log("ERRO ao segurar a tecla: " .. tostring(err)) end
end

-- Uma inscrição por tecla no processo (RegisterKeyBind não tem remoção); a recarga troca só o
-- despacho em _G.MAFIAMAP_DISPATCH. O callback do UE4SS roda fora do game thread: corpo mínimo.
local function registerFtKey()
    _G.MAFIAMAP_DISPATCH = rawget(_G, "MAFIAMAP_DISPATCH") or {}
    _G.MAFIAMAP_DISPATCH.ft = function() try("tecla da viagem", onFtKey) end
    _G.MAFIAMAP_KEYS = rawget(_G, "MAFIAMAP_KEYS") or {}
    local k = S.ftKey
    if not k or _G.MAFIAMAP_KEYS[k] then return end
    local ok, err = pcall(RegisterKeyBind, Key[k], function()
        ExecuteInGameThread(function()
            local d = rawget(_G, "MAFIAMAP_DISPATCH")
            if type(d) == "table" and type(d.ft) == "function" then d.ft() end
        end)
    end)
    if ok then _G.MAFIAMAP_KEYS[k] = true; log("tecla " .. k .. " registrada para a viagem rápida")
    else log("RegisterKeyBind " .. k .. " falhou: " .. tostring(err)) end
end

local function registerFastTravelHooks()
    local gen = rawget(_G, "MAFIAMAP_GEN") or 0
    local prev = rawget(_G, "MAFIAMAP_FT_HOOKS")
    if prev and prev.gen == gen then return end
    if prev and type(prev.list) == "table" then
        for _, hk in ipairs(prev.list) do pcall(UnregisterHook, hk.key, hk.pre, hk.post) end
    end
    local list = {}
    local function add(key, fn)
        local function cb(...)
            if gen ~= (rawget(_G, "MAFIAMAP_GEN") or 0) then return end
            local ok, err = pcall(fn, ...)
            if not ok then log("ERRO no hook " .. key .. ": " .. tostring(err)) end
        end
        local ok, preId, postId = pcall(RegisterHook, key, function() end, cb)
        if ok then
            list[#list + 1] = { key = key, pre = preId, post = postId }
        else
            log("hook da viagem rápida falhou (" .. key .. "): " .. tostring(preId))
        end
    end
    -- Todos pós. O hook em NeroUIButtonModel:OnButtonAction saiu: nunca disparou no teste do
    -- usuário (o botão do banner fica oculto para ícones com ação None).
    add("/Script/NeroUI.PauseMenuMapTabDataModel:FocusIcon", onFocusIcon)
    add("/Script/NeroUI.PauseMenuMapTabDataModel:UnfocusIcon", onUnfocusIcon)
    add("/Script/NeroUI.MapIconData:OnLoaded", onIconLoaded)
    _G.MAFIAMAP_FT_HOOKS = { gen = gen, list = list }
    log("hooks da viagem rápida: " .. #list .. "/3")
end

---------------------------------------------------------------------------
-- Recarga: cancela loop anterior, limpa hook antigo e gera nova geração
---------------------------------------------------------------------------
_G.MAFIAMAP_GEN = (rawget(_G, "MAFIAMAP_GEN") or 0) + 1

local function setEnabled(v)
    S.enabled = v == true
    log(S.enabled and "ligado" or "desligado")
    local cache = currentCache()
    if cache then
        if S.enabled then ensureIcons(cache, S.ctrl) else hideIcons(cache) end
    end
end

local function setMarkers(v)
    CONFIG.MARKERS = v == true
    S.markers = CONFIG.MARKERS
    local cache = currentCache()
    if cache then
        if S.enabled and S.markers then ensureIcons(cache, S.ctrl) else hideIcons(cache) end
    end
end

do
    local bus = rawget(_G, "MFR")
    if type(bus) == "table" and type(bus.registerModule) == "function" then
        bus.registerModule({
            id = CONFIG.MODULE_ID,
            name = T("Marcadores no mapa", "Map markers"),
            isEnabled = function() return S.enabled == true end,
            setEnabled = setEnabled,
            options = {
                { id = "markers", name = T("Mostrar no mapa nativo", "Show on the game map"), kind = "bool",
                  get = function() return S.markers == true end,
                  set = function(v) setMarkers(v == true) end },
            },
        })
    end
end

if rawget(_G, "MAFIAMAP_loop") then pcall(CancelDelayedAction, _G.MAFIAMAP_loop) end
local gen = _G.MAFIAMAP_GEN
local handle
handle = LoopInGameThreadWithDelay(CONFIG.TICK_MS, function()
    if _G.MAFIAMAP_GEN ~= gen then
        if handle then pcall(CancelDelayedAction, handle) end
        return true
    end
    try("tick", tick)
    return false
end)
_G.MAFIAMAP_loop = handle

-- Guarda do mapa aberto: com o jogo pausado o tick acima não roda, e o jogo pode recalcular
-- X/Y dos nossos ícones depois do OnMapInitialized (relato de 2026-11-30: um ícone nosso, o
-- de cima da pilha, aparecia "no meio do mapa"). A cada MAP_GUARD_MS, só com o mapa visível,
-- repõe as posições no array do data model e no cache. Sem mapa aberto não faz nada.
if rawget(_G, "MAFIAMAP_guard") then pcall(CancelDelayedAction, _G.MAFIAMAP_guard) end
local guardHandle
guardHandle = LoopInGameThreadWithDelay(CONFIG.MAP_GUARD_MS, function()
    if _G.MAFIAMAP_GEN ~= gen then
        if guardHandle then pcall(CancelDelayedAction, guardHandle) end
        return true
    end
    if not (S.enabled and S.markers and S.dataModel and gamePaused()) then return false end
    try("guarda do mapa", function()
        local dm = liveDataModel()
        if not dm then return end
        local visible = false
        pcall(function() visible = dm.IsMapVisible == true end)
        if not visible then return end
        local n = 0
        pcall(function() n = n + repinIcons(dm.MapIcons) end)
        local cache = currentCache()
        if cache then n = n + repinIcons(cache) end
        if n > 0 then
            S.guardFixes = (S.guardFixes or 0) + n
            if S.guardFixes <= 3 or S.guardFixes % 50 == 0 then
                log(string.format("mapa aberto: %d ícone(s) recolocado(s) (%d no total)", n, S.guardFixes))
            end
        end
    end)
    return false
end)
_G.MAFIAMAP_guard = guardHandle

registerControllerNotify()
registerMapHook()
resolveFtKey()
registerFastTravelHooks()
registerFtKey()
searchControllerAtLoad()

_G.MafiaMapMarkers = {
    State = S,
    Config = CONFIG,
    -- Viagem rápida: ids habilitados, pedido manual (mesmo caminho da confirmação no mapa,
    -- sem o banner) e estado dos hooks.
    FastTravelIds = function()
        shopList()
        local out = {}
        for id, name in pairs(S.ftIds or {}) do out[#out + 1] = id .. "=" .. name end
        table.sort(out)
        return out
    end,
    RequestFastTravel = function(shopId) return requestFastTravel(shopId, "API") end,
    FastTravelStatus = function()
        local hk = rawget(_G, "MAFIAMAP_FT_HOOKS")
        return { hooks = hk and #hk.list or 0, hooksGen = hk and hk.gen, gen = _G.MAFIAMAP_GEN,
                 focus = S.ftFocus, pending = S.ftPending and S.ftPending.id, key = S.ftKey,
                 keySource = S.ftKeySource, keyRegistered = (rawget(_G, "MAFIAMAP_KEYS") or {})[S.ftKey or ""] == true,
                 mode = S.ftMode, driftFixes = S.driftFixes, guardFixes = S.guardFixes }
    end,
    Status = function() return S.status, S.affine, S.pairs, S.calibResidual end,
    Refresh = function() try("refresh", tick); return S.status end,
    Calibrate = function() local ok = calibrate(true); return ok, S.status end,
    Test = function()
        local cache = currentCache()
        if not cache then return false, "sem cache" end
        local ok = calibrate(true)
        local made, updated = ensureIcons(cache, S.ctrl)
        return ok, S.status, made, updated
    end,
    Clusters = function()
        local cl, err = readDummyClusters()
        if not cl then return nil, err end
        return cl, #cl
    end,
    -- Teste puro: roda o ICP com uma lista de ícones {id,X,Y} (não altera o estado).
    TestICP = function(icons)
        if type(icons) ~= "table" or #icons < CONFIG.CALIB_MIN_PAIRS then
            return false, "ícones insuficientes"
        end
        local cl, err = readDummyClusters()
        if not cl then return false, tostring(err) end
        local aff, res, pairs = icpCalibrate(cl, icons)
        if not aff then return false, tostring(res) end
        return true, aff, res, pairs
    end,
    Dump = function()
        local cache = currentCache()
        if not cache then return "sem cache" end
        local out = {}
        for i = 1, arrayLen(cache) do
            local e = cache[i]
            if isOurIcon(e) then
                local t, a, d = "?", "", ""
                pcall(function() t = e.IconTitle:ToString() end)
                pcall(function() a = e.AdditionalInfo:ToString() end)
                pcall(function() d = e.IconDescription:ToString() end)
                out[#out + 1] = string.format("%d %s x=%.1f y=%.1f | %s | desc: %s",
                    i, t, e.XPosition, e.YPosition, tostring(a), d)
            end
        end
        return table.concat(out, "\n")
    end,
}

log("carregado (enabled=" .. tostring(S.enabled) .. ", markers=" .. tostring(S.markers) .. ")")
if not shopList() then log("MafiaEconomy ainda não carregou; aguardando em runtime") end
