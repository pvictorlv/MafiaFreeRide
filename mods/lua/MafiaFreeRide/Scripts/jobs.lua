-- GERADO por scripts/build-freeride.ps1 a partir de mods/lua/MafiaJobs/Scripts/main.lua. Não editar.
-- MafiaJobs: trabalhos livres no Free Ride (Fatia A de notes/jobs.md).
--
--   ENTREGAS (contato: Pasquale, no pátio do Pasquali) - a pé ao lado do Pasquale, "E: falar"
--     abre o pizzino (MafiaUI.Confirm) com carga, destino, pagamento e prazo. Aceito, o jogador
--     traz um carro ao pátio, a carga entra (carga abstrata, R3) e ele dirige até o destino.
--     Variantes: comum (T1), frágil (T1, batidas quebram a carga), contrabando (T2, policial que vê
--     o jogador gera "contraband_seen" no barramento).
--   MODO TÁXI (estilo San Andreas) - só num BP_ShubertSixTaxi_C. Ao entrar no táxi, "E: começar
--     turno de táxi"; o turno dá corridas em sequência (passageiro na calçada à frente -> destino
--     200-600 m -> pagamento com gorjeta -> próxima corrida). Acaba ao sair do táxi por AbandonSec,
--     no F12 ("Cancelar trabalho / encerrar turno"), com procurado >= II ou com o táxi destruído.
--   PONTO DE TÁXI - [jobs_markers] taxi_stand=X,Y,Z (+ taxi_stand_yaw) no config.ini: um táxi
--     estacionado nasce quando o jogador chega a 150 m; some/destruído = repõe depois de N minutos
--     com o jogador longe. Sem coordenada = desligado.
--
-- Decisões que prevalecem: notes/jobs.md "Decisões do usuário (2026-11-28)"; contrato entre mods
-- no fim do mesmo documento. Nenhuma tecla além do E (H é da gangue, MafiaAllies).
--
-- Regras de memória (notes/AGENT_BRIEF.md, crash da ponte 2026-11-28): NENHUM UObject é guardado
-- entre ticks. Atores criados levam tags únicas (MafiaJobs*_<nonce><n>) e são reencontrados por
-- GetAllActorsWithTag no tick; o estado guarda só endereço/nome/tag/posições em números. Ouvintes
-- do barramento só comparam endereços de objetos que o emissor acabou de passar e marcam flags.
-- Troca de mundo (endereço + nome) ou de pawn invalida o trabalho sem tocar em ator nenhum.
-- Recarga (Ctrl+R): o Cleanup da versão anterior só destrói atores por tag, e só se o mundo atual
-- for o mesmo em que eles nasceram. Jogo pausado: o relógio do mod (S.clock) para; nada fica velho
-- porque nada é guardado.
--
-- API _G.MafiaJobs: Tick(), Status(), Cancel(), Cleanup(reason), SetEnabled(v), IsEnabled(),
-- ClaimsInteract() (true quando o prompt do contato está na tela: o desmanche deve ceder o E),
-- Logic (funções puras, testadas em tests/jobs_logic_test.lua), Config, State.
-- Eventos emitidos: job_started {line, variant, tier}, job_completed {line, variant, tier, pay, rep},
-- job_failed {line, variant, reason}, taxi_shift {active, fares, earnings}, contraband_seen
-- {location, byPlayer}. Ouvidos: vehicle_exploded, civilian_killed, player_seen_by_police.
-- Teste pela ponte: _G.MAFIAJOBS_TEST_MODE = true antes do dofile (sem tecla nem loop; Tick()
-- manual). Testes puros: _G.MAFIAJOBS_LOGIC_ONLY = true; dofile devolve { Logic, CONFIG }.

---------------------------------------------------------------------------
-- Configuração (dados puros; [jobs] do config.ini sobrepõe: chave = nome em snake_case,
-- ex.: OfferHoldSec -> offer_hold_sec, PayMult -> pay_mult). Distâncias em metros salvo
-- indicação; velocidades de par/prazo em cm/s como no rascunho e na spec.
---------------------------------------------------------------------------
local CONFIG = {
    ModuleId = "jobs",
    Enabled = true,
    Missions = false,              -- padrão do projeto: só Free Ride
    TickMs = 250,
    NativeDestination = true,      -- marcador 3D + GPS nativos no alvo atual (MafiaUI.SetDestination)

    PayMult = 1.0,                 -- [jobs] pay_mult (F12)
    PayMultValues = { 0.5, 0.75, 1, 1.25, 1.5, 2 },
    TierThresholds = { 4, 10 },    -- tier = 1 + (rep >= 4) + (rep >= 10)
    TierMult = { 1.0, 1.35, 1.75 },
    RepSuccess = 1, RepPerfect = 2, RepFail = 1,
    PerfectTimeFrac = 0.5,         -- entrega "perfeita": sobra >= metade do prazo e carga intacta

    OfferHoldSec = 180,            -- recusar mantém a mesma oferta (anti-rerrolagem)
    ContactCooldownSec = 45,
    CancelGraceSec = 30,           -- primeiro cancelamento logo após aceitar não custa reputação
    ContactRadius = 3.5,           -- m, a pé, do Pasquale
    ContactScanRadius = 30,        -- m do ponto do contato: só então procura o NPC por tag
    PasqualeTag = "MafiaEconomyFenceNpc",  -- NPC criado pelo MafiaEconomy (só leitura)
    -- Ponto do contato quando [jobs_markers] contact_deliveries está vazio: o NPC nasce no
    -- fence_pasquali +2,5 m em X (notes/economy.md).
    ContactDeliveriesDefault = { X = -102131, Y = 81582, Z = 3604 },
    ChopShopPoint = { X = -102381, Y = 81582, Z = 3604 },  -- fence_pasquali (MafiaEconomy)
    ChopCarRadius = 14,            -- m: carro vazio perto do ponto = o E é do desmanche

    -- Entregas
    DeliveryMinDist = 300, DeliveryMaxDist = 800,
    DeliveryBase = 60, DeliveryPerMeter = 0.10, DeliveryTimeBonus = 0.15,
    LimitSpeed = 800, LimitBuffer = 60,     -- prazo = d*100/LimitSpeed + LimitBuffer (s)
    LoadRadius = 60,               -- m do contato para a carga entrar no carro
    LoadTimeoutSec = 240,          -- sem carro no pátio nesse tempo: cancela sem penalidade
    ImpactDeltaKmh = 20, ImpactHealthDelta = 0.05, ImpactLoss = 0.15,
    FragileFailBelow = 0.4,
    SmuggleReportCooldown = 20,
    SeenFreshSec = 2,
    -- Denúncia anônima de contrabando (crime contraband_tip do MafiaPolice, conta mesmo com
    -- procurado 0): sorteada uma vez por carga, disparada entre 25% e 75% do trajeto.
    ContrabandTipChance = 0.35, ContrabandTipMinFrac = 0.25, ContrabandTipMaxFrac = 0.75,
    LastCarExpireSec = 10,         -- s a pé até esquecer o último carro perto do desmanche
    PlayerStartReadsPerCall = 24,  -- máx. leituras de posição de PlayerStart por chamada

    -- Táxi
    TaxiClassName = "BP_ShubertSixTaxi_C",
    TaxiClass = "/Game/Nero/Vehicles/ShubertSix/BP_ShubertSixTaxi.BP_ShubertSixTaxi_C",
    TaxiMinDist = 200, TaxiMaxDist = 600,
    TaxiBase = 45, TaxiPerMeter = 0.08, TaxiSpeedTip = 0.20, TaxiStateTip = 0.10,
    TaxiHealthTipMaxDrop = 0.10,
    ParSpeed = 650, ParBuffer = 18,
    PickupMinDist = 60, PickupMaxDist = 250, PickupDesired = 120, PickupDz = 25,
    PickupAheadDot = 0.3, CurbOffset = 3.5,  -- m para a direita da rua
    PickupRadius = 10, PickupTimeoutSec = 180,
    FareDelaySec = 8, ShiftStartDelaySec = 2,
    ShiftEndWanted = 2,            -- procurado >= II encerra o turno
    VipComplaints = 3,
    ClientSpawnTimeoutSec = 7, ClientSeatTimeoutSec = 10, ClientSeatRetrySec = 2,
    ClientExitFallbackSec = 2.5, ClientLingerSec = 20, ClientMaxLingerSec = 120,
    ClientForgetDist = 150, MaxLeftovers = 4,

    -- Comum às duas linhas
    AbandonSec = 5, AbandonDist = 30,
    MinCarHealth = 0.10, WreckHealth = 0.02,
    ArriveRadius = 15, ArriveMaxKmh = 20,
    DestMaxDz = 45, DestRelaxedDz = 150,
    DestTagExclude = { "race", "horse", "stealth", "challenge" },
    SpawnZOffset = 50,

    -- Ponto de táxi
    StandEnabled = true,
    StandSpawnRange = 150, StandMinSpawnDist = 60, StandKeepRadius = 30,
    StandRespawnMin = 5, StandMaxAlive = 3, StandCheckSec = 3, StandZOffset = 60,
    StandTag = "MafiaJobsStandTaxi",
    -- Protecao no MafiaTraffic: curta e renovada enquanto o carro esta em uso. Fica abaixo do
    -- WorldRespawnDelaySec (10 s) do trafego: numa troca de mundo ela vence antes de ele tentar
    -- recriar o taxi (antes: 3600 s e 120 s de tentativas no log).
    ProtectSec = 8, ProtectRefreshSec = 2,

    HudY = 54, HudZ = 45, HudScale = 1.10, ToastSec = 3,

    NpcSpawners = {
        "/Game/Nero/Core/Spawners/Characters/Civilian/Townsfolk/BP_Spawner_Char_Civ_Townsfolk_Regular_Male.BP_Spawner_Char_Civ_Townsfolk_Regular_Male_C",
        "/Game/Nero/Core/Spawners/Characters/Civilian/Townsfolk/BP_Spawner_Char_Civ_Townsfolk_Regular_Female.BP_Spawner_Char_Civ_Townsfolk_Regular_Female_C",
    },
    MissionTagSubstrings = {
        "mission", "quest", "objective", "story", "cine", "scripted",
        "job", "activity", "chase", "plot", "checkpoint", "nocarjack",
    },

    -- Variantes: minTier, weight (sorteio), mult (M_var). [jobs] variant_<id>_mult/_weight/_min_tier.
    DeliveryVariantOrder = { "comum", "fragil", "contrabando" },
    DeliveryVariants = {
        comum = { minTier = 1, weight = 2, mult = 1.0 },
        fragil = { minTier = 1, weight = 1, mult = 1.3 },
        contrabando = { minTier = 2, weight = 1, mult = 1.8 },
    },
    TaxiVariantOrder = { "comum", "notavel" },
    TaxiVariants = {
        comum = { minTier = 1, weight = 3, mult = 1.0 },
        notavel = { minTier = 2, weight = 1, mult = 1.8 },
    },
    -- Preenchidos por loadSettings a partir de [jobs_markers].
    TaxiStand = nil, TaxiStandYaw = 0, ContactDeliveries = nil,
}

---------------------------------------------------------------------------
-- Lógica pura (sem UE): máquinas de estado, fórmulas, reputação. Testada fora do jogo.
---------------------------------------------------------------------------
local Logic = {}
do
    local function clamp(x, a, b) if x < a then return a elseif x > b then return b end return x end
    local function round(x) return math.floor(x + 0.5) end
    Logic.clamp, Logic.round = clamp, round

    -- Tabelas explícitas de transição (estado -> evento -> próximo estado).
    Logic.MACHINES = {
        delivery = {
            initial = "idle",
            transitions = {
                idle = { offer = "offered" },
                offered = { accept = "loading", decline = "idle", expire = "idle", abort = "idle" },
                loading = { loaded = "driving", fail = "failed", cancel = "cancelled", abort = "idle" },
                driving = { arrive = "success", fail = "failed", cancel = "cancelled", abort = "idle" },
                success = { done = "cooldown" },
                failed = { done = "cooldown" },
                cancelled = { done = "cooldown" },
                cooldown = { ready = "idle", abort = "idle" },
            },
        },
        taxi = {
            initial = "off",
            transitions = {
                off = { enter_taxi = "ready" },
                ready = { start = "seeking", leave = "off", abort = "off" },
                seeking = { spawned = "pickup", fare_failed = "interval", end_shift = "off", abort = "off" },
                pickup = { near = "boarding", fare_failed = "interval", end_shift = "off", abort = "off" },
                boarding = { seated = "riding", fare_failed = "interval", end_shift = "off", abort = "off" },
                riding = { arrive = "interval", fare_failed = "interval", end_shift = "off", abort = "off" },
                interval = { next = "seeking", end_shift = "off", abort = "off" },
            },
        },
    }

    --- Cria uma máquina no estado inicial da definição `name`.
    function Logic.newMachine(name)
        local def = Logic.MACHINES[name]
        assert(def, "máquina desconhecida: " .. tostring(name))
        return { name = name, state = def.initial, since = 0 }
    end

    --- true se `event` é válido no estado atual.
    function Logic.can(m, event)
        local row = Logic.MACHINES[m.name].transitions[m.state]
        return row ~= nil and row[event] ~= nil
    end

    --- Aplica `event`. Retorna ok, de, para. Evento inválido não muda nada (ok = false).
    function Logic.fire(m, event, now)
        local row = Logic.MACHINES[m.name].transitions[m.state]
        local to = row and row[event]
        if not to then return false, m.state, m.state end
        local from = m.state
        m.state = to
        m.since = now or m.since
        return true, from, to
    end

    --- Tier 1..(#thresholds+1) da reputação.
    function Logic.tierOf(rep, thresholds)
        rep = tonumber(rep) or 0
        local t = 1
        for i = 1, #thresholds do if rep >= thresholds[i] then t = i + 1 end end
        return t
    end

    --- Nova reputação após um resultado: "perfect", "success", "fail", "betrayal", outro = igual.
    function Logic.applyRep(rep, outcome, cfg)
        rep = math.max(0, math.floor(tonumber(rep) or 0))
        if outcome == "perfect" then return rep + cfg.RepPerfect end
        if outcome == "success" then return rep + cfg.RepSuccess end
        if outcome == "fail" then return math.max(0, rep - cfg.RepFail) end
        if outcome == "betrayal" then return 0 end
        return rep
    end

    --- Prazo da entrega (s): T_lim = d*100/LimitSpeed + LimitBuffer.
    function Logic.deliveryLimitSec(distM, cfg)
        return distM * 100 / cfg.LimitSpeed + cfg.LimitBuffer
    end

    --- P = round((B_d + k_d*d) * M_tier * M_var * I * (1 + tb*r) * pay_mult).
    ---@param p table {distM, tier, variant, integrity?, timeLeft?, timeLimit?}
    function Logic.deliveryPay(p, cfg)
        local v = cfg.DeliveryVariants[p.variant]
        local mv = v and v.mult or 1
        local tm = cfg.TierMult[p.tier] or 1
        local I = clamp(tonumber(p.integrity) or 1, 0, 1)
        local r = 0
        if p.timeLimit and p.timeLimit > 0 then r = clamp((p.timeLeft or 0) / p.timeLimit, 0, 1) end
        local raw = (cfg.DeliveryBase + cfg.DeliveryPerMeter * p.distM) * tm * mv * I
            * (1 + cfg.DeliveryTimeBonus * r) * cfg.PayMult
        return math.max(0, round(raw)), { r = r, I = I }
    end

    --- Tempo de par da corrida (s): d*100/ParSpeed + ParBuffer.
    function Logic.taxiParSec(distM, cfg)
        return distM * 100 / cfg.ParSpeed + cfg.ParBuffer
    end

    --- P = round((B_t + k_t*d) * M_tier * M_var * (1 + tip_s*s + tip_h*h) * pay_mult).
    ---@param p table {distM, tier, variant, elapsed, healthDrop}
    ---@return integer total, integer base, table parts
    function Logic.taxiPay(p, cfg)
        local v = cfg.TaxiVariants[p.variant]
        local mv = v and v.mult or 1
        local tm = cfg.TierMult[p.tier] or 1
        local par = Logic.taxiParSec(p.distM, cfg)
        local s = clamp(1 - ((p.elapsed or 0) - par) / par, 0, 1)
        local h = ((p.healthDrop or 0) < cfg.TaxiHealthTipMaxDrop) and 1 or 0
        local core = (cfg.TaxiBase + cfg.TaxiPerMeter * p.distM) * tm * mv * cfg.PayMult
        local total = round(core * (1 + cfg.TaxiSpeedTip * s + cfg.TaxiStateTip * h))
        local base = round(core)
        return math.max(0, total), math.max(0, base), { s = s, h = h, par = par }
    end

    --- Variantes liberadas no tier, na ordem dada.
    function Logic.allowedVariants(order, variants, tier)
        local list = {}
        for _, id in ipairs(order) do
            local v = variants[id]
            if v and (v.weight or 0) > 0 and tier >= (v.minTier or 1) then list[#list + 1] = id end
        end
        return list
    end

    --- Sorteio ponderado determinístico: r em [0,1).
    function Logic.pickVariant(order, variants, tier, r)
        local list = Logic.allowedVariants(order, variants, tier)
        if #list == 0 then return nil end
        local total = 0
        for _, id in ipairs(list) do total = total + variants[id].weight end
        local x = clamp(r or 0, 0, 0.999999) * total
        for _, id in ipairs(list) do
            x = x - variants[id].weight
            if x < 0 then return id end
        end
        return list[#list]
    end

    --- Direção cardeal (convenção: +X = norte, +Y = leste; a confirmar no mapa).
    local CARD = { "N", "NE", "E", "SE", "S", "SW", "W", "NW" }
    function Logic.cardinal(dx, dy)
        local deg = math.deg(math.atan(dy, dx)) % 360
        return CARD[math.floor(((deg + 22.5) % 360) / 45) + 1]
    end

    --- Batida: queda de velocidade (km/h) ou de saúde entre dois ticks acima do limiar.
    function Logic.isImpact(prev, cur, cfg)
        if type(prev) ~= "table" or type(cur) ~= "table" then return false end
        local dv = ((prev.speed or 0) - (cur.speed or 0)) * 0.036
        local dh = (prev.health or 0) - (cur.health or 0)
        return dv >= cfg.ImpactDeltaKmh or (prev.health ~= nil and cur.health ~= nil and dh >= cfg.ImpactHealthDelta)
    end

    --- "X,Y,Z" -> {X,Y,Z} ou nil.
    function Logic.parseVec(s)
        if type(s) ~= "string" then return nil end
        local x, y, z = s:match("^%s*(-?[%d%.]+)%s*,%s*(-?[%d%.]+)%s*,%s*(-?[%d%.]+)%s*$")
        x, y, z = tonumber(x), tonumber(y), tonumber(z)
        if not (x and y and z) then return nil end
        return { X = x, Y = y, Z = z }
    end

    --- "4,10" -> {4,10}.
    function Logic.parseList(s)
        local out = {}
        if type(s) ~= "string" then return out end
        for n in s:gmatch("[^,%s]+") do
            local v = tonumber(n)
            if v then out[#out + 1] = v end
        end
        return out
    end

    --- OfferHoldSec -> offer_hold_sec.
    function Logic.snake(k)
        return (k:gsub("(%l)(%u)", "%1_%2"):gsub("(%u)(%u%l)", "%1_%2"):lower())
    end

    function Logic.isTaxiClass(name, cfg) return name == cfg.TaxiClassName end

    --- Sorteio da denúncia de contrabando: fração do trajeto em que ela sai, ou nil.
    ---@param r1 number sorteio da chance em [0,1)
    ---@param r2 number sorteio do momento em [0,1)
    function Logic.rollContrabandTip(r1, r2, cfg)
        if (r1 or 1) >= cfg.ContrabandTipChance then return nil end
        local a, b = cfg.ContrabandTipMinFrac, cfg.ContrabandTipMaxFrac
        return a + (b - a) * clamp(r2 or 0, 0, 1)
    end

    --- Progresso do trajeto (0..1) pela distância restante até o destino.
    function Logic.progress(startDist, curDist)
        if not startDist or startDist <= 0 then return 1 end
        return clamp(1 - (curDist or startDist) / startDist, 0, 1)
    end

    --- Último carro ainda conta como "perto do desmanche"? (expira a pé)
    function Logic.lastCarFresh(lastCarAt, now, cfg)
        return lastCarAt ~= nil and now - lastCarAt <= cfg.LastCarExpireSec
    end

    --- Cancelamento sem penalidade? (uma vez por sessão, dentro da carência).
    function Logic.cancelIsFree(elapsedSec, graceUsed, cfg)
        return (not graceUsed) and elapsedSec <= cfg.CancelGraceSec
    end
end

if rawget(_G, "MAFIAJOBS_LOGIC_ONLY") == true then
    return { Logic = Logic, CONFIG = CONFIG }
end

---------------------------------------------------------------------------
-- Runtime (UE4SS)
---------------------------------------------------------------------------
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

local TEST_MODE = rawget(_G, "MAFIAJOBS_TEST_MODE") == true
if TEST_MODE then _G.MAFIAJOBS_logbuf = {} end
local OWNER = "MafiaJobs"

local function log(msg)
    local line = "[MafiaJobs] " .. tostring(msg)
    print(line .. "\n")
    if TEST_MODE then
        local buf = _G.MAFIAJOBS_logbuf
        buf[#buf + 1] = line
    end
end

math.randomseed(os.time())

-- Recarga no mesmo estado Lua: cancela o loop anterior e chama o Cleanup dele ANTES de trocar a
-- API. O Cleanup anterior só age por tag e só no mesmo mundo (ver cleanupAll).
if rawget(_G, "MAFIAJOBS_loop") then
    pcall(CancelDelayedAction, _G.MAFIAJOBS_loop)
    _G.MAFIAJOBS_loop = nil
end
_G.MAFIAJOBS_loopGen = nil
do
    local prevApi = rawget(_G, "MafiaJobs")
    if type(prevApi) == "table" and type(prevApi.Cleanup) == "function" then
        local ok, err = pcall(prevApi.Cleanup, "recarga")
        if not ok then log("Cleanup anterior falhou: " .. tostring(err)) end
    end
end

---------------------------------------------------------------------------
-- Configuração do config.ini
---------------------------------------------------------------------------
local function bus()
    local b = rawget(_G, "MFR")
    if type(b) == "table" then return b end
    return nil
end

local function setting(section, key, default)
    local b = bus()
    if b and type(b.getSetting) == "function" then
        local ok, v = pcall(b.getSetting, section, key, default)
        if ok and v ~= nil and type(v) == type(default) then return v end
    end
    return default
end

local function loadSettings()
    local mid = CONFIG.ModuleId
    for k, v in pairs(CONFIG) do
        if type(v) == "number" or type(v) == "boolean" then CONFIG[k] = setting(mid, Logic.snake(k), v) end
    end
    local th = Logic.parseList(setting(mid, "tier_thresholds", ""))
    if #th >= 2 then CONFIG.TierThresholds = th end
    local tm = Logic.parseList(setting(mid, "tier_mult", ""))
    if #tm >= 3 then CONFIG.TierMult = tm end
    for _, grp in ipairs({ CONFIG.DeliveryVariants, CONFIG.TaxiVariants }) do
        for id, v in pairs(grp) do
            v.mult = setting(mid, "variant_" .. id .. "_mult", v.mult)
            v.weight = setting(mid, "variant_" .. id .. "_weight", v.weight)
            v.minTier = setting(mid, "variant_" .. id .. "_min_tier", v.minTier)
        end
    end
    CONFIG.PayMult = Logic.clamp(CONFIG.PayMult, 0.25, 4)
    -- [jobs_markers] (o mesmo que o MafiaMapMarkers lê). taxi_stand vazio no ini = ponto desligado.
    -- Padrão: rua da garagem de San Celeste, onde a sonda de 2026-11-28 assentou um táxi nivelado
    -- (notes/jobs-probes.md, build 24975580). O mesmo padrão está no MafiaMapMarkers.
    CONFIG.TaxiStand = Logic.parseVec(setting("jobs_markers", "taxi_stand", "-7843,-57825,15567"))
    CONFIG.TaxiStandYaw = tonumber(setting("jobs_markers", "taxi_stand_yaw", "-125")) or 0
    CONFIG.ContactDeliveries = Logic.parseVec(setting("jobs_markers", "contact_deliveries", ""))
        or CONFIG.ContactDeliveriesDefault
end
loadSettings()

---------------------------------------------------------------------------
-- Utilitários de UObject (pcall não protege access violation: sempre valid() antes)
---------------------------------------------------------------------------
local function valid(o)
    if o == nil or type(o) ~= "userdata" then return false end
    local ok, r = pcall(function() return o:IsValid() end)
    return ok and r == true
end

local function alive(o)
    if not valid(o) then return false end
    local ok, dead = pcall(function() return o.bActorIsBeingDestroyed end)
    return not (ok and dead == true)
end

-- GetAddress só lê o ponteiro do userdata (não desreferencia o UObject).
local function addrOf(o)
    if o == nil or type(o) ~= "userdata" then return nil end
    local ok, a = pcall(function() return o:GetAddress() end)
    return ok and a or nil
end

local function fullName(o)
    if not valid(o) then return "?" end
    local ok, n = pcall(function() return o:GetFullName() end)
    return ok and n or "?"
end

local function addTag(actor, tag)
    if not alive(actor) then return end
    local ok, has = pcall(function() return actor:ActorHasTag(FName(tag)) end)
    if ok and has then return end
    pcall(function()
        local tags = actor.Tags
        tags[#tags + 1] = FName(tag)
    end)
end

local function destroy(actor)
    if alive(actor) then pcall(function() actor:K2_DestroyActor() end) end
end

local function vec(l) return { X = l.X, Y = l.Y, Z = l.Z } end

local function locOf(a)
    if not alive(a) then return nil end
    local ok, l = pcall(function() return a:K2_GetActorLocation() end)
    if ok and l then return vec(l) end
    return nil
end

local function dist3(a, b)
    if type(a) ~= "table" or type(b) ~= "table" then return math.huge end
    local dx, dy, dz = a.X - b.X, a.Y - b.Y, (a.Z or 0) - (b.Z or 0)
    return math.sqrt(dx * dx + dy * dy + dz * dz)
end

local function dist2(a, b)
    if type(a) ~= "table" or type(b) ~= "table" then return math.huge end
    local dx, dy = a.X - b.X, a.Y - b.Y
    return math.sqrt(dx * dx + dy * dy)
end

-- Classes nativas (/Script vivem o processo inteiro): cache permanente.
local NATIVE = {}
local function native(path)
    local o = NATIVE[path]
    if valid(o) then return o end
    local ok, found = pcall(StaticFindObject, path)
    if ok and valid(found) then NATIVE[path] = found; return found end
    return nil
end

-- Classes Blueprint (/Game): LoadAsset uma vez + fixação no RootSet (regra do GC, crash 19:35).
local RF_INTERNAL_ROOTSET = 0x40000000
local RF_INTERNAL_UNREACHABLE = 0x10000000
local ASSETS = {}

local function condemned(o)
    local ok, r = pcall(function() return o:HasAnyInternalFlags(RF_INTERNAL_UNREACHABLE) end)
    return (not ok) or r == true
end

local function pinLibrary()
    local lib = rawget(_G, "MAFIAJOBS_PIN")
    if valid(lib) then return lib end
    local libCls = native("/Script/Engine.ObjectLibrary")
    local pkg = nil
    pcall(function()
        local engine = UEHelpers.GetEngine()
        local vp = valid(engine) and engine.GameViewport or nil
        local w = valid(vp) and vp.World or nil
        local gi = valid(w) and w.OwningGameInstance or nil
        local eng = valid(gi) and gi:GetOuter() or nil
        local p = valid(eng) and eng:GetOuter() or nil
        if valid(p) and p:GetFullName() == "Package /Engine/Transient" then pkg = p end
    end)
    if not (valid(libCls) and valid(pkg)) then return nil end
    local ok, created = pcall(StaticConstructObject, libCls, pkg, FName("MafiaJobs_Pin"), 0, RF_INTERNAL_ROOTSET)
    if not ok or not valid(created) then log("ERRO: não criou o objeto de fixação"); return nil end
    local ok2, rooted = pcall(function() return created:HasAnyInternalFlags(RF_INTERNAL_ROOTSET) end)
    if not (ok2 and rooted) then log("ERRO: fixação fora do RootSet"); return nil end
    _G.MAFIAJOBS_PIN = created
    return created
end

local function pinObject(o)
    local lib = pinLibrary()
    if not lib then return false end
    local ok, done = pcall(function()
        local arr = lib.Objects
        local a = o:GetAddress()
        for i = 1, #arr do
            local e = arr[i]
            if e ~= nil and e:GetAddress() == a then return true end
        end
        arr[#arr + 1] = o
        local arr2 = lib.Objects
        local last = arr2[#arr2]
        return last ~= nil and last:GetAddress() == a
    end)
    return ok and done == true
end

-- Carrega e fixa uma classe /Game. Só é chamada pelo pré-carregamento (fora do tick).
local function loadAndPin(path)
    local ok, loaded = pcall(LoadAsset, path)
    if not ok or not valid(loaded) or condemned(loaded) then return nil, "LoadAsset falhou" end
    if not pinObject(loaded) then return nil, "não fixou no RootSet" end
    ASSETS[path] = loaded
    return loaded
end

-- No tick só se lê o cache do pré-carregamento (nunca LoadAsset em código repetido).
local function gameAsset(path)
    local o = ASSETS[path]
    if o ~= nil and valid(o) and not condemned(o) then return o end
    return nil
end

---------------------------------------------------------------------------
-- Mundo, jogador, contexto
---------------------------------------------------------------------------
local function world()
    local ok, engine = pcall(function() return UEHelpers.GetEngine() end)
    if not (ok and valid(engine)) then return nil end
    local vp = engine.GameViewport
    if not valid(vp) then return nil end
    local w = vp.World
    if valid(w) then return w end
    return nil
end

local function worldKeyOf(w)
    if not valid(w) then return nil end
    return tostring(addrOf(w)) .. "|" .. fullName(w)
end

local function player()
    local w = world()
    if not valid(w) then return nil end
    local ok, p = pcall(function() return UEHelpers.GetGameplayStatics():GetPlayerPawn(w, 0) end)
    if ok and valid(p) then return p end
    return nil
end

local function playerController()
    local w = world()
    if not valid(w) then return nil end
    local ok, pc = pcall(function() return UEHelpers.GetGameplayStatics():GetPlayerController(w, 0) end)
    if ok and valid(pc) then return pc end
    return nil
end

local function gamePaused()
    local gs, w = UEHelpers.GetGameplayStatics(), world()
    if not (valid(gs) and valid(w)) then return true end
    local ok, p = pcall(function() return gs:IsGamePaused(w) end)
    return ok and p == true
end

local function menuOpen()
    local m = rawget(_G, "MafiaMenu")
    if type(m) == "table" and type(m.IsOpen) == "function" then
        local ok, r = pcall(m.IsOpen)
        return ok and r == true
    end
    return false
end

local function confirmOpen()
    local u = rawget(_G, "MafiaUI")
    if type(u) == "table" and type(u.IsConfirmOpen) == "function" then
        local ok, r = pcall(u.IsConfirmOpen)
        return ok and r == true
    end
    return false
end

local function inputBlocked()
    local pc = playerController()
    if not valid(pc) then return false end
    local okA, a = pcall(function() return pc:IsMoveInputIgnored() end)
    if okA and a == true then return true end
    local okB, b = pcall(function() return pc:IsInputEnabled() end)
    if okB and b == false then return true end
    return false
end

local function missionSubsystem()
    local w = world()
    if not valid(w) then return nil end
    local lib = native("/Script/Engine.Default__SubsystemBlueprintLibrary")
    local cls = native("/Script/H13MissionSystem.H13MissionSubsystem")
    if not (valid(lib) and valid(cls)) then return nil end
    local ok, sub = pcall(function() return lib:GetWorldSubsystem(w, cls) end)
    if ok and valid(sub) then return sub end
    return nil
end

local S -- estado (abaixo)

local function context()
    local t = os.clock()
    if S.modeCache and t - S.modeAt < 3 then return S.modeCache end
    local sub = missionSubsystem()
    local tag, jobActive = nil, false
    if valid(sub) then
        pcall(function()
            local pm = sub:GetProgressionMode()
            if pm ~= nil then tag = pm.TagName:ToString() end
        end)
        pcall(function() jobActive = sub:IsActiveJobActivity() == true end)
    end
    local mission = tag ~= nil and not tag:lower():find("freeride", 1, true)
    local c = { tag = tag, mission = mission, jobActive = jobActive }
    S.modeCache, S.modeAt = c, t
    return c
end

local function outOfFreeRide()
    local c = context()
    return (c.mission and not CONFIG.Missions) or c.jobActive
end

local function wantedLevel()
    local pol = rawget(_G, "MafiaPolice")
    if type(pol) == "table" and type(pol.GetLevel) == "function" then
        local ok, r = pcall(pol.GetLevel)
        if ok then return tonumber(r) or 0 end
    end
    return 0
end

-- Atores com uma tag, buscados de novo a cada chamada (iteração da engine, nunca FindAllOf).
local function actorsWithTag(tag)
    local w, gs = world(), UEHelpers.GetGameplayStatics()
    if not (valid(w) and valid(gs)) then return {} end
    local out = {}
    local ok = pcall(function() gs:GetAllActorsWithTag(w, FName(tag), out) end)
    local list = {}
    if ok then
        for i = 1, #out do
            local a = out[i]
            if type(a) == "userdata" and a.get then a = a:get() end
            if alive(a) then list[#list + 1] = a end
        end
    end
    return list
end
local function findOne(tag) return actorsWithTag(tag)[1] end

local function tagsOf(actor)
    local list = {}
    local ok, tags = pcall(function() return actor.Tags end)
    if ok and tags then
        for i = 1, #tags do
            local ok2, s = pcall(function() return tags[i]:ToString() end)
            if ok2 and s then list[#list + 1] = s end
        end
    end
    return list
end

local function vehicleBlockedTag(v)
    for _, s in ipairs(tagsOf(v)) do
        local l = s:lower()
        if l:find("police", 1, true) then return s end
        for _, m in ipairs(CONFIG.MissionTagSubstrings) do
            if l:find(m, 1, true) and not s:find("^MafiaJobs") then return s end
        end
    end
    return nil
end

local function healthRatio(v)
    if not alive(v) then return nil end
    local ok, r = pcall(function() return v:GetHealthRatio() end)
    if ok and type(r) == "number" then return r end
    return nil
end

local function speedOf(v)
    if not alive(v) then return 0 end
    local ok, s = pcall(function() return v:GetSpeedometerVelocity() end)
    if ok and type(s) == "number" then return math.abs(s) end
    return 0
end

local function isVehicle(a)
    local cls = native("/Script/H13Vehicles.H13Vehicle")
    if not (cls and valid(a)) then return false end
    local ok, r = pcall(function() return a:IsA(cls) end)
    return ok and r == true
end

-- Veículo em que o jogador está (pai do anexo, como no MafiaEconomy; sem varrer carros).
local function playerVehicle(p)
    if not alive(p) then return nil end
    local parent = nil
    pcall(function() parent = p:GetAttachParentActor() end)
    if valid(parent) and isVehicle(parent) then return parent end
    return nil
end

-- Nome da classe lido a cada consulta (endereço pode ser reaproveitado; sem cache).
local function classNameOf(v)
    if not alive(v) then return nil end
    local ok, n = pcall(function() return v:GetClass():GetFName():ToString() end)
    if ok and type(n) == "string" then return n end
    return nil
end

local function seatsOf(v)
    if not alive(v) then return {} end
    local ok, seats = pcall(function() return v:GetVehicleSeatsComponent() end)
    if not (ok and valid(seats)) then return {} end
    local okN, n = pcall(function() return seats:GetSeatsCount() end)
    if not (okN and type(n) == "number") then return {} end
    local list = {}
    for i = 0, n - 1 do
        local okS, seat = pcall(function() return seats:GetSeat(i) end)
        if okS and valid(seat) then list[#list + 1] = seat end
    end
    return list
end

local function freePassengerSeat(v)
    for _, seat in ipairs(seatsOf(v)) do
        local okD, isDriver = pcall(function() return seat:IsDriverSeat() end)
        local okC, seated = pcall(function() return seat.SeatedCharacter end)
        if not (okD and isDriver == true) and not (okC and alive(seated)) then return seat end
    end
    return nil
end

local function seatWith(v, npcAddr)
    if not npcAddr then return nil end
    for _, seat in ipairs(seatsOf(v)) do
        local ok, seated = pcall(function() return seat.SeatedCharacter end)
        if ok and alive(seated) and addrOf(seated) == npcAddr then return seat end
    end
    return nil
end

local function protectVehicle(v, seconds)
    local tr = rawget(_G, "MafiaTraffic")
    if type(tr) == "table" and type(tr.ProtectVehicle) == "function" and alive(v) then
        local ok, err = pcall(tr.ProtectVehicle, v, seconds)
        if not ok then log("MafiaTraffic.ProtectVehicle falhou: " .. tostring(err)) end
    end
end

local function emit(event, data)
    local b = bus()
    if b and type(b.emit) == "function" then
        local ok, err = pcall(b.emit, event, data)
        if not ok then log("emit " .. event .. " falhou: " .. tostring(err)) end
    end
end

---------------------------------------------------------------------------
-- Estado (novo a cada carga; nunca guarda UObject)
---------------------------------------------------------------------------
S = {
    enabled = CONFIG.Enabled,
    clock = 0, lastReal = nil,
    worldKey = nil, pawnAddr = nil, swept = false,
    delivery = Logic.newMachine("delivery"),
    taxi = Logic.newMachine("taxi"),
    job = nil,           -- entrega aceita
    offer = nil,         -- oferta mantida por OfferHoldSec
    shift = nil,         -- turno de táxi
    leftovers = {},      -- { tag, taxiTag, since, exitTried }
    hud = {}, objective = nil, objectiveOwned = false,
    prompt = nil, promptText = nil, promptShown = nil,
    contact = nil,       -- { pos, at }
    lastCar = nil,       -- { addr, loc }
    cooldownUntil = 0, graceUsed = false,
    pendingAcceptUntil = nil,
    db = nil,
    stand = { respawnAt = nil, spawnedOnce = false, nextCheck = 0 },
    pending = {},
    assets = { done = false, npc = nil, taxi = nil },  -- pré-carregamento (fora do tick)
    psCache = nil,
    nonce = string.format("%04d", math.random(0, 9999)),
    seq = 0,
    menuRegistered = false, lastMenuTry = -100,
    modeCache = nil, modeAt = 0,
}

local function newTag(prefix)
    S.seq = S.seq + 1
    return string.format("%s_%s%d", prefix, S.nonce, S.seq)
end

---------------------------------------------------------------------------
-- Reputação (MafiaFreeRide/jobs/jobs.json; gravação atômica como a garagem)
---------------------------------------------------------------------------
local DB_SCHEMA = 1
local JSON = {}
do
    local function isArray(t)
        local n = 0
        for k in pairs(t) do
            if type(k) ~= "number" or k < 1 or k % 1 ~= 0 then return false end
            n = n + 1
        end
        return true, n
    end
    local function esc(s)
        return (s:gsub('[%c"\\]', function(c)
            if c == '"' then return '\\"' elseif c == "\\" then return "\\\\" end
            return string.format("\\u%04x", c:byte())
        end))
    end
    local function enc(v, out)
        local t = type(v)
        if t == "boolean" then out[#out + 1] = v and "true" or "false"
        elseif t == "number" then
            if v ~= v or v == math.huge or v == -math.huge then out[#out + 1] = "0"
            elseif v % 1 == 0 then out[#out + 1] = string.format("%d", v)
            else out[#out + 1] = string.format("%.4f", v) end
        elseif t == "string" then out[#out + 1] = '"' .. esc(v) .. '"'
        elseif t == "table" then
            local arr, n = isArray(v)
            if arr and n > 0 then
                out[#out + 1] = "["
                for i = 1, n do enc(v[i], out); if i < n then out[#out + 1] = "," end end
                out[#out + 1] = "]"
            else
                local keys = {}
                for k in pairs(v) do keys[#keys + 1] = tostring(k) end
                table.sort(keys)
                out[#out + 1] = "{"
                for i, k in ipairs(keys) do
                    out[#out + 1] = '"' .. esc(k) .. '":'
                    enc(v[k], out)
                    if i < #keys then out[#out + 1] = "," end
                end
                out[#out + 1] = "}"
            end
        else out[#out + 1] = "null" end
    end
    function JSON.encode(v) local out = {}; enc(v, out); return table.concat(out) end
    function JSON.decode(s)
        local pos = 1
        local function ws() pos = s:find("[^ \t\r\n]", pos) or (#s + 1) end
        local function err(m) error(string.format("JSON: %s na posição %d", m, pos), 0) end
        local val
        local function str()
            pos = pos + 1
            local out = {}
            while true do
                local c = s:sub(pos, pos)
                if c == "" then err("string sem fim") end
                if c == '"' then pos = pos + 1; break end
                if c == "\\" then
                    local e = s:sub(pos + 1, pos + 1)
                    local map = { n = "\n", r = "\r", t = "\t", ['"'] = '"', ["\\"] = "\\", ["/"] = "/" }
                    if map[e] then out[#out + 1] = map[e]; pos = pos + 2
                    elseif e == "u" then
                        local h = tonumber(s:sub(pos + 2, pos + 5), 16) or 63
                        out[#out + 1] = h < 128 and string.char(h) or "?"
                        pos = pos + 6
                    else err("escape inválido") end
                else out[#out + 1] = c; pos = pos + 1 end
            end
            return table.concat(out)
        end
        function val()
            ws()
            local c = s:sub(pos, pos)
            if c == "{" then
                pos = pos + 1; local t = {}
                ws(); if s:sub(pos, pos) == "}" then pos = pos + 1; return t end
                while true do
                    ws(); if s:sub(pos, pos) ~= '"' then err("chave esperada") end
                    local k = str(); ws()
                    if s:sub(pos, pos) ~= ":" then err(": esperado") end
                    pos = pos + 1
                    t[k] = val(); ws()
                    local d = s:sub(pos, pos); pos = pos + 1
                    if d == "}" then return t end
                    if d ~= "," then err(", ou } esperado") end
                end
            elseif c == "[" then
                pos = pos + 1; local t = {}
                ws(); if s:sub(pos, pos) == "]" then pos = pos + 1; return t end
                while true do
                    t[#t + 1] = val(); ws()
                    local d = s:sub(pos, pos); pos = pos + 1
                    if d == "]" then return t end
                    if d ~= "," then err(", ou ] esperado") end
                end
            elseif c == '"' then return str()
            elseif s:sub(pos, pos + 3) == "true" then pos = pos + 4; return true
            elseif s:sub(pos, pos + 4) == "false" then pos = pos + 5; return false
            elseif s:sub(pos, pos + 3) == "null" then pos = pos + 4; return nil
            else
                local n = s:match("^-?%d+%.?%d*[eE]?[-+]?%d*", pos)
                if not n or n == "" then err("valor inválido") end
                pos = pos + #n
                return tonumber(n) or err("número inválido")
            end
        end
        local r = val(); ws()
        if pos <= #s then err("lixo no fim") end
        return r
    end
end
Logic.JSON = JSON

local savePathCache = nil
local function savePath()
    local override = rawget(_G, "MAFIAJOBS_SAVE_PATH")
    if type(override) == "string" then return override end
    if savePathCache then return savePathCache end
    local b = bus()
    local base
    if b and type(b.configPath) == "string" then
        base = b.configPath:gsub("[^/\\]+$", "")
    else
        local src = debug.getinfo(1, "S").source:gsub("^@", "")
        base = (src:match("^(.*[/\\])") or "./") .. "../"
    end
    -- jobs/ pode não existir (Lua não cria pasta sem os.execute): grava ao lado do config.ini.
    local probe = base .. "jobs/.write_test"
    local f = io.open(probe, "wb")
    if f then
        f:close(); os.remove(probe)
        savePathCache = base .. "jobs/jobs.json"
    else
        savePathCache = base .. "jobs_saved.json"
    end
    return savePathCache
end

local function readFile(p)
    local f = io.open(p, "rb")
    if not f then return nil end
    local t = f:read("*a")
    f:close()
    return t
end

local function emptyDb() return { schema = DB_SCHEMA, rep = { deliveries = 0, taxi = 0 }, stats = {} } end

local function loadDb()
    local path = savePath()
    for _, p in ipairs({ path, path .. ".bak", path .. ".tmp" }) do
        local text = readFile(p)
        if text then
            local ok, d = pcall(JSON.decode, text)
            if ok and type(d) == "table" and type(d.rep) == "table" then
                d.stats = type(d.stats) == "table" and d.stats or {}
                log("reputação lida de " .. p)
                return d
            end
            local bad = p .. ".corrupt-" .. os.date("%Y%m%d-%H%M%S")
            os.rename(p, bad)
            log("AVISO: " .. p .. " ilegível (" .. tostring(d) .. "); movido para " .. bad)
        end
    end
    return emptyDb()
end

local function db()
    if not S.db then S.db = loadDb() end
    return S.db
end

local function saveDb()
    if TEST_MODE and not rawget(_G, "MAFIAJOBS_SAVE_PATH") then return false end
    local d = db()
    d.schema = DB_SCHEMA
    d.savedAt = os.date("%Y-%m-%d %H:%M:%S")
    local text = JSON.encode(d)
    local path = savePath()
    local tmp, bak = path .. ".tmp", path .. ".bak"
    local f, err = io.open(tmp, "wb")
    if not f then log("ERRO ao gravar " .. tmp .. ": " .. tostring(err)); return false end
    local okw, werr = f:write(text)
    f:close()
    if not okw then log("ERRO ao gravar: " .. tostring(werr)); os.remove(tmp); return false end
    os.remove(bak)
    local hadOld = os.rename(path, bak)
    local okr, rerr = os.rename(tmp, path)
    if not okr then
        if hadOld then os.rename(bak, path) end
        log("ERRO ao trocar " .. path .. ": " .. tostring(rerr))
        return false
    end
    if hadOld then os.remove(bak) end
    return true
end

local function lineName(line)
    if line == "taxi" then return T("Táxi", "Taxi") end
    return T("Entregas", "Deliveries")
end

local ROMAN = { "I", "II", "III", "IV" }

local function repOf(line) return tonumber(db().rep[line]) or 0 end
local function tierOfLine(line) return Logic.tierOf(repOf(line), CONFIG.TierThresholds) end

local toast -- abaixo

--- Aplica o resultado na reputação da linha, grava e avisa ao subir de tier.
local function addRep(line, outcome)
    local d = db()
    local before = repOf(line)
    local after = Logic.applyRep(before, outcome, CONFIG)
    d.rep[line] = after
    local st = d.stats[line] or { done = 0, failed = 0, earned = 0 }
    d.stats[line] = st
    if outcome == "success" or outcome == "perfect" then st.done = (st.done or 0) + 1
    elseif outcome == "fail" then st.failed = (st.failed or 0) + 1 end
    saveDb()
    local t0, t1 = Logic.tierOf(before, CONFIG.TierThresholds), Logic.tierOf(after, CONFIG.TierThresholds)
    log(string.format("reputação %s: %d -> %d (%s)", line, before, after, outcome))
    if t1 > t0 then
        toast(string.format(T("Rispetto: %s %s", "Rispetto: %s %s"), lineName(line), ROMAN[t1] or tostring(t1)), "success")
    end
    return after
end

local function addEarned(line, n)
    local d = db()
    local st = d.stats[line] or { done = 0, failed = 0, earned = 0 }
    d.stats[line] = st
    st.earned = (st.earned or 0) + n
end

---------------------------------------------------------------------------
-- HUD, objetivo, prompt e avisos
---------------------------------------------------------------------------
local function ui()
    local u = rawget(_G, "MafiaUI")
    if type(u) == "table" then return u end
    return nil
end

-- HUD próprio (reserva quando o MafiaUI não tem SetObjective). O widget só é tocado se o
-- mundo atual for o mesmo em que foi criado.
local function hudAlive()
    local h = S.hud
    if S.worldKey == nil or h.worldKey ~= S.worldKey then return false end
    return valid(h.widget) and valid(h.text)
end

local function hudEnsure()
    if hudAlive() then return true end
    local h = S.hud
    if h.failedAt and os.clock() - h.failedAt < 30 then return false end
    local ok, err = pcall(function()
        local w = world()
        if not valid(w) then error("sem mundo") end
        local gi = UEHelpers.GetGameplayStatics():GetGameInstance(w)
        if not valid(gi) then error("sem GameInstance") end
        local uwCls = native("/Script/UMG.UserWidget")
        local wtCls = native("/Script/UMG.WidgetTree")
        local cpCls = native("/Script/UMG.CanvasPanel")
        local tbCls = native("/Script/UMG.TextBlock")
        if not (uwCls and wtCls and cpCls and tbCls) then error("classes UMG ausentes") end
        local wdg = StaticConstructObject(uwCls, gi, 0)
        if not valid(wdg) then error("UserWidget não construído") end
        local tree = StaticConstructObject(wtCls, wdg, 0)
        if not valid(tree) then error("WidgetTree não construída") end
        wdg.WidgetTree = tree
        local canvas = StaticConstructObject(cpCls, tree, 0)
        tree.RootWidget = canvas
        local text = StaticConstructObject(tbCls, tree, 0)
        if not (valid(canvas) and valid(text)) then error("Canvas/TextBlock não construídos") end
        local slot = canvas:AddChildToCanvas(text)
        if valid(slot) then
            slot:SetAnchors({ Minimum = { X = 0.5, Y = 0 }, Maximum = { X = 0.5, Y = 0 } })
            slot:SetAlignment({ X = 0.5, Y = 0 })
            slot:SetAutoSize(true)
            slot:SetPosition({ X = 0, Y = CONFIG.HudY })
        end
        text:SetJustification(1)
        text:SetRenderScale({ X = CONFIG.HudScale, Y = CONFIG.HudScale })
        text:SetRenderTransformPivot({ X = 0.5, Y = 0 })
        local u = ui()
        if u and type(u.StyleText) == "function" then pcall(u.StyleText, text, "hud") end
        wdg:AddToViewport(CONFIG.HudZ)
        wdg:SetVisibility(1) -- Collapsed
        S.hud = { widget = wdg, text = text, line = nil, shown = false, worldKey = S.worldKey }
    end)
    if not ok then
        log("HUD indisponível: " .. tostring(err))
        S.hud = { failedAt = os.clock() }
        return false
    end
    return true
end

local function hudShow(line)
    if not hudEnsure() then return end
    local h = S.hud
    if h.line ~= line then
        h.line = line
        pcall(function() h.text:SetText(FText(tostring(line))) end)
    end
    if not h.shown then
        pcall(function() h.widget:SetVisibility(3) end) -- HitTestInvisible
        h.shown = true
    end
end

local function hudHide()
    local h = S.hud
    if h.shown and hudAlive() then pcall(function() h.widget:SetVisibility(1) end) end
    h.shown = false
    h.line = nil
end

local function hudDestroy()
    if hudAlive() then pcall(function() S.hud.widget:RemoveFromParent() end) end
    S.hud = {}
end

--- Linha de objetivo: MissionHUD nativo via MafiaUI.SetObjective; senão o HUD próprio.
local function setObjective(title, sub)
    local key = tostring(title) .. "\n" .. tostring(sub or "")
    if S.objective == key then return end
    S.objective = key
    local u = ui()
    -- Só vale com o MissionHUD nativo ligado no MafiaUI (CONFIG.MissionHUD, F12).
    local nativeHud = u ~= nil and type(u.Config) == "table" and u.Config.MissionHUD == true
    if nativeHud and type(u.SetObjective) == "function" then
        local ok, r = pcall(u.SetObjective, OWNER, title, sub or "")
        if ok and r == true then
            S.objectiveOwned = true
            hudHide()
            return
        end
    end
    hudShow((sub and sub ~= "") and (title .. "  ·  " .. sub) or title)
end

--- Destino nativo (marcador 3D com distância + rota do GPS) via MafiaUI.SetDestination, o
--- mesmo da escolta do MafiaEvents. loc nil tira o destino (só se for nosso). Idempotente: o
--- MafiaUI só recria o alvo se o ponto andar mais de 3 m. Chamado do tick (game thread).
local function setDestination(loc)
    -- O mesmo ponto vai para o mapa de pausa (MafiaJobs.Shops -> MafiaMapMarkers).
    S.mapTarget = type(loc) == "table" and { X = loc.X, Y = loc.Y, Z = loc.Z } or nil
    local u = ui()
    if CONFIG.NativeDestination and type(loc) == "table" and u and type(u.SetDestination) == "function" then
        local ok, r = pcall(u.SetDestination, OWNER, { X = loc.X, Y = loc.Y, Z = loc.Z }, "jobs")
        if ok and r == true then S.destinationOwned = true; return end
    end
    if S.destinationOwned and u and type(u.ClearDestination) == "function" then pcall(u.ClearDestination, OWNER) end
    S.destinationOwned = false
end

local function clearObjective()
    setDestination(nil)
    if S.objective == nil and not S.objectiveOwned and not S.hud.shown then return end
    S.objective = nil
    local u = ui()
    if S.objectiveOwned and u and type(u.ClearObjective) == "function" then pcall(u.ClearObjective, OWNER) end
    S.objectiveOwned = false
    hudHide()
end

local function showPrompt(kind, text)
    -- reafirma a cada 2 s (outro mod pode ter escondido o prompt compartilhado do MafiaUI)
    if S.prompt == kind and S.promptText == text and S.clock - (S.promptAt or 0) < 2 then return end
    local fresh = S.prompt ~= kind or S.promptText ~= text
    S.prompt, S.promptText, S.promptAt = kind, text, S.clock
    local u = ui()
    if u and type(u.Prompt) == "function" then
        local ok, r = pcall(u.Prompt, text, "E", "jobs") -- dono: linha própria (empilha com a garagem)
        if ok and r == true then
            S.promptShown = "ui"
            if fresh then log("prompt E na tela (MafiaUI): " .. kind) end
            return
        end
        if fresh then log("MafiaUI.Prompt recusou (" .. tostring(r) .. "); usando o HUD próprio") end
    end
    S.promptShown = "hud"
    if not S.objective then hudShow("[E] " .. text) end
end

local function hidePrompt()
    if not S.prompt then return end
    local how = S.promptShown
    S.prompt, S.promptText, S.promptShown = nil, nil, nil
    local u = ui()
    if how == "ui" and u and type(u.Prompt) == "function" then pcall(u.Prompt, nil, nil, "jobs") end
    if how == "hud" and not S.objective then hudHide() end
end

toast = function(text, kind)
    local u = ui()
    if u and type(u.Toast) == "function" then
        local ok, r = pcall(u.Toast, tostring(text), CONFIG.ToastSec, kind)
        if ok and r == true then return end
    end
    -- reserva: a linha do HUD próprio por ToastSec (se não houver objetivo nela)
    log("aviso: " .. tostring(text))
    if not S.objective then
        hudShow(tostring(text))
        S.hudToastUntil = S.clock + CONFIG.ToastSec
    end
end

local function cardinalName(id)
    local names = {
        N = T("norte", "north"), NE = T("nordeste", "northeast"), E = T("leste", "east"),
        SE = T("sudeste", "southeast"), S = T("sul", "south"), SW = T("sudoeste", "southwest"),
        W = T("oeste", "west"), NW = T("noroeste", "northwest"),
    }
    return names[id] or id
end

local function directionText(from, to)
    if type(from) ~= "table" or type(to) ~= "table" then return "" end
    -- arredonda a 10 m: o objetivo só é reescrito quando o texto muda
    return string.format(T("%d m a %s", "%d m %s"), math.floor(dist2(from, to) / 1000 + 0.5) * 10,
        cardinalName(Logic.cardinal(to.X - from.X, to.Y - from.Y)))
end

local function variantName(line, id)
    if line == "taxi" then
        if id == "notavel" then return T("Passageiro notável", "Notable passenger") end
        return T("Passageiro comum", "Regular passenger")
    end
    if id == "fragil" then return T("Frágil (vinho e azeite)", "Fragile (wine and olive oil)") end
    if id == "contrabando" then return T("Contrabando", "Contraband") end
    return T("Mercadoria comum", "General goods")
end

local function fmtTime(sec)
    sec = math.max(0, math.floor(sec + 0.5))
    return string.format("%d:%02d", math.floor(sec / 60), sec % 60)
end

---------------------------------------------------------------------------
-- Pagamento (sempre pelo MafiaEconomy; sem ele nenhum trabalho é oferecido)
---------------------------------------------------------------------------
local function economy()
    local e = rawget(_G, "MafiaEconomy")
    if type(e) == "table" and type(e.AddMoney) == "function" then return e end
    return nil
end

local function money(e)
    if type(e.GetMoney) ~= "function" then return nil end
    local ok, m = pcall(e.GetMoney)
    if ok and type(m) == "number" then return m end
    return nil
end

local function pay(n)
    n = math.floor(n + 0.5)
    if n <= 0 then return true end
    local e = economy()
    if not e then return false end
    local before = money(e)
    local ok, r = pcall(e.AddMoney, n)
    local after = money(e)
    log(string.format("pagamento %d D: saldo %s -> %s", n, tostring(before), tostring(after)))
    return ok and r ~= false
end

---------------------------------------------------------------------------
-- Destinos (amostras de rua do MafiaTraffic; reserva: PlayerStarts, cache por mundo)
---------------------------------------------------------------------------
local function roadSamples()
    local tr = rawget(_G, "MafiaTraffic")
    if type(tr) == "table" and type(tr.GetRoadSamples) == "function" then
        local ok, r = pcall(tr.GetRoadSamples)
        if ok and type(r) == "table" then return r end
    end
    return {}
end

-- Cache por mundo, montado aos poucos: no máximo PlayerStartReadsPerCall leituras de posição
-- por chamada (regra do crash 15:41: não ler struct de dezenas de atores de uma vez).
local function playerStarts()
    local c = S.psCache
    if c and c.worldKey == S.worldKey and c.done then return c.list end
    local w = world()
    local cls = native("/Script/Engine.PlayerStart")
    if not (valid(w) and valid(cls)) then return c and c.list or {} end
    if not (c and c.worldKey == S.worldKey) then
        c = { worldKey = S.worldKey, list = {}, next = 1, done = false }
        S.psCache = c
    end
    local out = {}
    pcall(function() UEHelpers.GetGameplayStatics():GetAllActorsOfClass(w, cls, out) end)
    local list, reads, i = c.list, 0, c.next
    while i <= #out and reads < CONFIG.PlayerStartReadsPerCall do
        local a = out[i]
        if type(a) == "userdata" and a.get then a = a:get() end
        if alive(a) then
            local tag = ""
            pcall(function() tag = a.PlayerStartTag:ToString() end)
            local l, skip = tag:lower(), false
            for _, x in ipairs(CONFIG.DestTagExclude) do
                if l:find(x, 1, true) then skip = true; break end
            end
            if not skip then
                reads = reads + 1
                local loc = locOf(a)
                if loc then list[#list + 1] = loc end
            end
        end
        i = i + 1
    end
    c.next = i
    c.done = i > #out
    return list
end

--- Ponto de destino a [minM, maxM] da origem, mesmo nível; nil se nada servir.
local function pickDestination(origin, minM, maxM)
    local minD, maxD = minM * 100, maxM * 100
    local desired = (minD + maxD) * 0.5
    local samples = roadSamples()
    local function scan(list, maxDz)
        local best, bestScore = nil, -math.huge
        for i = 1, #list do
            local p = list[i]
            if type(p) == "table" and type(p.X) == "number" and type(p.Y) == "number" then
                local d = dist2(origin, p)
                local dz = math.abs((p.Z or origin.Z) - origin.Z)
                if d >= minD and d <= maxD and dz <= maxDz then
                    local score = -math.abs(d - desired) * 0.001 + math.random() * 2
                    if score > bestScore then bestScore, best = score, { X = p.X, Y = p.Y, Z = p.Z or origin.Z } end
                end
            end
        end
        return best
    end
    return scan(samples, CONFIG.DestMaxDz * 100)
        or scan(playerStarts(), CONFIG.DestMaxDz * 100)
        or scan(samples, CONFIG.DestRelaxedDz * 100)
        or scan(playerStarts(), CONFIG.DestRelaxedDz * 100)
end

--- Ponto de embarque: amostra de rua à frente do táxi, deslocada para a calçada da direita.
local function pickPickup(tloc, yawDeg)
    local fx, fy = math.cos(math.rad(yawDeg)), math.sin(math.rad(yawDeg))
    local samples = roadSamples()
    local minD, maxD = CONFIG.PickupMinDist * 100, CONFIG.PickupMaxDist * 100
    local best, bestScore, bestI = nil, -math.huge, nil
    for i = 1, #samples do
        local p = samples[i]
        if type(p) == "table" and type(p.X) == "number" and type(p.Y) == "number" then
            local dx, dy = p.X - tloc.X, p.Y - tloc.Y
            local d = math.sqrt(dx * dx + dy * dy)
            local dz = math.abs((p.Z or tloc.Z) - tloc.Z)
            if d >= minD and d <= maxD and dz <= CONFIG.PickupDz * 100 then
                local dot = (dx * fx + dy * fy) / d
                if dot >= CONFIG.PickupAheadDot then
                    local score = -math.abs(d - CONFIG.PickupDesired * 100) * 0.01 + dot * 50 + math.random() * 20
                    if score > bestScore then bestScore, best, bestI = score, p, i end
                end
            end
        end
    end
    local off = CONFIG.CurbOffset * 100
    if best then
        -- direção da rua pela amostra vizinha (o array vem em ordem ao longo do spline)
        local nb = samples[bestI + 1] or samples[bestI - 1]
        local rx, ry = -fy, fx
        if type(nb) == "table" and type(nb.X) == "number" and dist2(nb, best) < 3000 and dist2(nb, best) > 1 then
            local ddx, ddy = nb.X - best.X, nb.Y - best.Y
            if samples[bestI + 1] ~= nb then ddx, ddy = -ddx, -ddy end
            if ddx * fx + ddy * fy < 0 then ddx, ddy = -ddx, -ddy end
            local n = math.sqrt(ddx * ddx + ddy * ddy)
            rx, ry = -ddy / n, ddx / n
        end
        return { X = best.X + rx * off, Y = best.Y + ry * off, Z = best.Z or tloc.Z }, true
    end
    -- sem amostras: 60 m à frente, na direita do táxi
    local ahead = CONFIG.PickupMinDist * 100
    return { X = tloc.X + fx * ahead - fy * off, Y = tloc.Y + fy * ahead + fx * off, Z = tloc.Z }, false
end

---------------------------------------------------------------------------
-- Passageiros (spawner do jogo, reencontrados por tag)
---------------------------------------------------------------------------
local function spawnNpcSpawner(point, spawnerTag)
    local ready = {}
    for _, path in ipairs(CONFIG.NpcSpawners) do
        local c = gameAsset(path)
        if c then ready[#ready + 1] = c end
    end
    if #ready == 0 then return false, "spawner de cliente indisponível" end
    local cls = ready[math.random(#ready)]
    local w = world()
    if not valid(w) then return false, "sem mundo" end
    local ok, sp = pcall(function()
        return w:SpawnActor(cls, { X = point.X, Y = point.Y, Z = point.Z + CONFIG.SpawnZOffset }, { Pitch = 0, Yaw = 0, Roll = 0 })
    end)
    if not (ok and alive(sp)) then return false, "não criou o spawner do cliente" end
    addTag(sp, "MafiaJobsSpawner")
    addTag(sp, spawnerTag)
    local comp = nil
    pcall(function() comp = sp.ActorSpawner end)
    if valid(comp) then
        local okA, auto = pcall(function() return comp.bAutoSpawn end)
        if okA and not auto then pcall(function() comp:SpawnAsynchronous() end) end
    end
    return true
end

--- Instância pronta do spawner com a tag (solta e destrói o spawner). nil, "gone" se o spawner sumiu.
local function collectSpawned(spawnerTag, tags)
    local sp = findOne(spawnerTag)
    if not sp then return nil, "gone" end
    local comp = nil
    pcall(function() comp = sp.ActorSpawner end)
    if not valid(comp) then return nil, "gone" end
    local inst = nil
    pcall(function() inst = comp:GetSpawnedActorInstance() end)
    if not alive(inst) then return nil end
    pcall(function() comp:RemoveSpawnedActorInstance(inst) end)
    pcall(function() if comp:HasPendingSpawnRequest() then comp:CancelSpawn() end end)
    destroy(sp)
    for _, t in ipairs(tags) do addTag(inst, t) end
    return inst
end

local function destroySpawners(tag)
    for _, sp in ipairs(actorsWithTag(tag)) do
        local comp = nil
        pcall(function() comp = sp.ActorSpawner end)
        if valid(comp) then
            pcall(function() if comp:HasPendingSpawnRequest() then comp:CancelSpawn() end end)
            local inst = nil
            pcall(function() inst = comp:GetSpawnedActorInstance() end)
            if alive(inst) then
                pcall(function() comp:RemoveSpawnedActorInstance(inst) end)
                destroy(inst)
            end
        end
        destroy(sp)
    end
end

--- Tira o passageiro do táxi (se sentado) e o deixa ir embora; a limpeza fica com updateLeftovers.
local function releaseClient(clientTag, taxiTag)
    if not clientTag then return end
    local npc = findOne(clientTag)
    if npc then
        local taxi = taxiTag and findOne(taxiTag) or nil
        local seat = taxi and seatWith(taxi, addrOf(npc)) or nil
        if seat then
            local launched = false
            local cdo = native("/Script/Nero.Default__NeroVehicleDismountAsyncAction")
            if valid(cdo) then
                local ok, action = pcall(function() return cdo:DismountCharacterFromVehicle(npc, npc, true, true) end)
                if ok and valid(action) then
                    pcall(function() action:Activate() end)
                    launched = true
                end
            end
            if not launched then pcall(function() seat:ExitSeatAndTeleportOut(npc) end) end
        end
    end
    S.leftovers[#S.leftovers + 1] = { tag = clientTag, taxiTag = taxiTag, since = S.clock, exitTried = false }
end

local function updateLeftovers(ploc)
    while #S.leftovers > CONFIG.MaxLeftovers do
        local l = table.remove(S.leftovers, 1)
        destroy(findOne(l.tag))
    end
    for i = #S.leftovers, 1, -1 do
        local l = S.leftovers[i]
        local npc = findOne(l.tag)
        local remove = npc == nil
        if npc then
            local age = S.clock - l.since
            if not l.exitTried and age >= CONFIG.ClientExitFallbackSec and l.taxiTag then
                l.exitTried = true
                local taxi = findOne(l.taxiTag)
                local seat = taxi and seatWith(taxi, addrOf(npc)) or nil
                if seat then pcall(function() seat:ExitSeatAndTeleportOut(npc) end) end
            end
            local far = dist3(locOf(npc), ploc) > CONFIG.ClientForgetDist * 100
            if (far and age > CONFIG.ClientLingerSec) or age > CONFIG.ClientMaxLingerSec then
                destroy(npc)
                remove = true
            end
        end
        if remove then table.remove(S.leftovers, i) end
    end
end

---------------------------------------------------------------------------
-- Entregas (máquina S.delivery)
---------------------------------------------------------------------------
local FAIL_TEXT -- mensagens por motivo (abaixo)

local function fireDelivery(event)
    local ok, from, to = Logic.fire(S.delivery, event, S.clock)
    if ok then log(string.format("entrega: %s -(%s)-> %s", from, event, to))
    else log(string.format("entrega: evento %s ignorado em %s", event, from)) end
    return ok
end

--- Encerra a entrega. result: "success" | "fail" | "cancel" | "abort" (silencioso, sem rep).
local function endDelivery(result, reason, opts)
    local job = S.job
    if not job then return end
    opts = opts or {}
    S.job = nil
    clearObjective()
    local event = ({ success = "arrive", fail = "fail", cancel = "cancel", abort = "abort" })[result]
    fireDelivery(event)
    if result == "abort" then
        log("entrega abortada: " .. tostring(reason))
        emit("job_failed", { line = "deliveries", variant = job.variant, tier = job.tier, reason = reason })
        return
    end
    if result == "success" then
        local timeLeft = math.max(0, job.deadline - S.clock)
        local P, parts = Logic.deliveryPay({
            distM = job.distM, tier = job.tier, variant = job.variant,
            integrity = job.integrity, timeLeft = timeLeft, timeLimit = job.limitSec,
        }, CONFIG)
        local okPay = pay(P)
        local perfect = parts.I >= 0.999 and parts.r >= CONFIG.PerfectTimeFrac
        local rep = addRep("deliveries", perfect and "perfect" or "success")
        addEarned("deliveries", P); saveDb()
        log(string.format("entrega concluída: %s T%d %.0f m I=%.2f r=%.2f -> %d D (%s)",
            job.variant, job.tier, job.distM, parts.I, parts.r, P, okPay and "pago" or "FALHA no pagamento"))
        if okPay then toast(string.format(T("Entrega feita: +%d Dinari", "Delivery done: +%d Dinari"), P), "money")
        else toast(T("Entrega feita, mas o pagamento falhou.", "Delivery done, but the payment failed."), "warn") end
        emit("job_completed", { line = "deliveries", variant = job.variant, tier = job.tier, pay = P, rep = rep })
    else
        local free = opts.noPenalty == true
        if result == "cancel" and not free then
            free = Logic.cancelIsFree(S.clock - job.acceptedAt, S.graceUsed, CONFIG)
            if free then S.graceUsed = true end
        end
        if not free then addRep("deliveries", "fail") end
        log(string.format("entrega %s: %s (%s)", result == "cancel" and "cancelada" or "falhou",
            tostring(reason), free and "sem penalidade" or "-rep"))
        toast(FAIL_TEXT(reason), "warn")
        emit("job_failed", { line = "deliveries", variant = job.variant, tier = job.tier, reason = reason })
    end
    fireDelivery("done")
    S.cooldownUntil = S.clock + CONFIG.ContactCooldownSec
end

FAIL_TEXT = function(reason)
    local m = {
        ["carro destruido"] = T("O carro foi destruído. A carga se perdeu.", "The car was destroyed. The cargo is lost."),
        ["carro sumiu"] = T("O carro da carga sumiu. Entrega perdida.", "The cargo car is gone. Delivery lost."),
        ["carro abandonado"] = T("Você abandonou o carro da carga.", "You abandoned the cargo car."),
        ["carga quebrou"] = T("A carga quebrou com as batidas.", "The cargo broke in the crashes."),
        ["tempo esgotado"] = T("Tempo esgotado. Entrega perdida.", "Time's up. Delivery lost."),
        ["sem carro"] = T("Você não trouxe um carro. Entrega desfeita.", "You never brought a car. Delivery called off."),
        ["cancelado"] = T("Entrega cancelada.", "Delivery cancelled."),
        ["jogador morreu"] = T("Você morreu. Trabalho perdido.", "You died. Job lost."),
    }
    return m[reason] or T("Trabalho cancelado.", "Job cancelled.")
end

local function newOffer(contactPos)
    local tier = tierOfLine("deliveries")
    local variant = Logic.pickVariant(CONFIG.DeliveryVariantOrder, CONFIG.DeliveryVariants, tier, math.random())
    if not variant then return nil end
    local dest = pickDestination(contactPos, CONFIG.DeliveryMinDist, CONFIG.DeliveryMaxDist)
    if not dest then return nil end
    local distM = dist2(contactPos, dest) / 100
    local limitSec = Logic.deliveryLimitSec(distM, CONFIG)
    local lo = Logic.deliveryPay({ distM = distM, tier = tier, variant = variant, timeLeft = 0, timeLimit = limitSec }, CONFIG)
    local hi = Logic.deliveryPay({ distM = distM, tier = tier, variant = variant, timeLeft = limitSec, timeLimit = limitSec }, CONFIG)
    return {
        tier = tier, variant = variant, dest = dest, distM = distM, limitSec = limitSec,
        payLo = lo, payHi = hi, from = contactPos, expires = S.clock + CONFIG.OfferHoldSec,
    }
end

local function acceptOffer()
    local o = S.offer
    if not o or S.delivery.state ~= "offered" then return end
    if not fireDelivery("accept") then return end
    S.offer = nil
    S.pendingAcceptUntil = nil
    S.job = {
        line = "deliveries", variant = o.variant, tier = o.tier, dest = o.dest, distM = o.distM,
        limitSec = o.limitSec, acceptedAt = S.clock, integrity = 1, carTag = newTag("MafiaJobsCargoCar"),
        carAddr = nil, deadline = nil, outSince = nil, prev = nil, lastSmuggle = -math.huge,
    }
    log(string.format("entrega aceita: %s T%d, %.0f m, prazo %.0f s", o.variant, o.tier, o.distM, o.limitSec))
    emit("job_started", { line = "deliveries", variant = o.variant, tier = o.tier })
    toast(T("Traga um carro ao pátio para carregar a encomenda.", "Bring a car to the yard to load the goods."), "info")
end

local function declineOffer()
    if S.delivery.state == "offered" then fireDelivery("decline") end
    S.pendingAcceptUntil = nil
end

local function ticketBody(o)
    return string.format(T(
        "Carga: %s\nDestino: %s\nPagamento: %d a %d Dinari\nPrazo: %s depois de carregar\nTraga um carro ao pátio.",
        "Cargo: %s\nDestination: %s\nPay: %d to %d Dinari\nTime limit: %s after loading\nBring a car to the yard."),
        variantName("deliveries", o.variant), directionText(o.from, o.dest), o.payLo, o.payHi, fmtTime(o.limitSec))
end

--- E perto do Pasquale.
local function talkToContact()
    if S.shift then
        toast(T("Encerre o turno de táxi primeiro.", "End the taxi shift first."), "warn"); return
    end
    local u = ui()
    if S.job then
        local function cancel() endDelivery("cancel", "cancelado") end
        if u and type(u.Confirm) == "function" then
            local ok, opened = pcall(u.Confirm, T("Desistir da entrega?", "Give up the delivery?"),
                T("Pasquale: \"Termine o que começou.\"", "Pasquale: \"Finish what you started.\""), cancel, nil)
            if ok and opened then return end
        end
        toast(T("Pasquale: \"Termine o que começou.\"", "Pasquale: \"Finish what you started.\""), "info")
        return
    end
    if not economy() then toast(T("Contato indisponível.", "Contact unavailable."), "warn"); return end
    if S.delivery.state == "cooldown" or S.clock < S.cooldownUntil then
        toast(T("Pasquale: \"Volte daqui a pouco.\"", "Pasquale: \"Come back in a bit.\""), "info"); return
    end
    if wantedLevel() > 0 then
        toast(T("Pasquale: \"Com a polícia atrás de você? Não.\"", "Pasquale: \"With the cops on you? No.\""), "warn"); return
    end
    if rawget(_G, "CARTHEFT_job") ~= nil then
        toast(T("Termine o roubo primeiro.", "Finish the theft first."), "warn"); return
    end
    local cp = S.contact and S.contact.pos or CONFIG.ContactDeliveries
    if not (S.offer and S.clock < S.offer.expires) then
        S.offer = newOffer(cp)
        if not S.offer then
            toast(T("Pasquale não tem entregas para agora.", "Pasquale has no deliveries right now."), "info")
            log("sem oferta: sem variante ou destino")
            return
        end
    end
    if S.delivery.state == "idle" then fireDelivery("offer") end
    local title = T("Pizzino do Pasquale", "Pasquale's note")
    if u and type(u.Confirm) == "function" then
        local ok, opened = pcall(u.Confirm, title, ticketBody(S.offer), acceptOffer, declineOffer)
        if ok and opened then return end
    end
    -- Sem diálogo: o bilhete vai num aviso e um segundo E aceita.
    if S.pendingAcceptUntil and S.clock < S.pendingAcceptUntil then acceptOffer(); return end
    S.pendingAcceptUntil = S.clock + 10
    toast(ticketBody(S.offer) .. "\n" .. T("E de novo para aceitar.", "E again to accept."), "info")
end

local function stepDelivery(p, ploc, pv)
    local job = S.job
    local state = S.delivery.state
    if state == "loading" then
        if S.clock - job.acceptedAt > CONFIG.LoadTimeoutSec then
            endDelivery("cancel", "sem carro", { noPenalty = true }); return
        end
        local cp = S.contact and S.contact.pos or CONFIG.ContactDeliveries
        if pv and dist2(ploc, cp) <= CONFIG.LoadRadius * 100 then
            local blocked = vehicleBlockedTag(pv)
            local hr = healthRatio(pv)
            if blocked then
                setDestination(cp)
                setObjective(T("Entrega: carro errado", "Delivery: wrong car"),
                    T("Este carro não serve. Use um carro comum.", "This car won't do. Use a regular one."))
                return
            elseif hr and hr < CONFIG.MinCarHealth then
                setDestination(cp)
                setObjective(T("Entrega: carro errado", "Delivery: wrong car"),
                    T("O carro está destruído demais.", "This car is too badly damaged."))
                return
            end
            addTag(pv, job.carTag)
            job.carAddr = addrOf(pv)
            job.deadline = S.clock + job.limitSec
            job.prev = { speed = speedOf(pv), health = hr }
            job.startDist = dist3(ploc, job.dest)
            if job.variant == "contrabando" then
                job.tipFrac = Logic.rollContrabandTip(math.random(), math.random(), CONFIG)
                log("denúncia de contrabando: " .. (job.tipFrac and string.format("em %.0f%% do trajeto", job.tipFrac * 100) or "não sorteada"))
            end
            protectVehicle(pv, math.ceil(job.limitSec + 300))
            fireDelivery("loaded")
            toast(string.format(T("Carga no carro. Destino: %s.", "Cargo loaded. Destination: %s."),
                directionText(ploc, job.dest)), "info")
            if job.variant == "contrabando" then
                toast(T("Contrabando: não deixe a polícia ver.", "Contraband: don't let the police see it."), "warn")
            end
            return
        end
        setDestination(cp)
        setObjective(T("Entrega: carregue a encomenda", "Delivery: load the goods"),
            string.format(T("Dirija um carro até o pátio do Pasquali (%s)", "Drive a car to Pasquali's yard (%s)"),
                fmtTime(CONFIG.LoadTimeoutSec - (S.clock - job.acceptedAt))))
        return
    end
    if state ~= "driving" then return end

    local car = findOne(job.carTag)
    if not car then endDelivery("fail", "carro sumiu"); return end
    local hr = healthRatio(car)
    if S.pending.cargoCarExploded or (hr and hr <= CONFIG.WreckHealth) then
        endDelivery("fail", "carro destruido"); return
    end
    if S.clock > job.deadline then endDelivery("fail", "tempo esgotado"); return end
    local inCar = pv ~= nil and addrOf(pv) == job.carAddr
    local carLoc = inCar and ploc or locOf(car)
    if not inCar then
        job.outSince = job.outSince or S.clock
        if S.clock - job.outSince > CONFIG.AbandonSec and dist3(ploc, carLoc) > CONFIG.AbandonDist * 100 then
            endDelivery("fail", "carro abandonado"); return
        end
        job.prev = nil
        setDestination(carLoc)
        setObjective(T("Entrega: volte ao carro", "Delivery: get back in the car"),
            string.format(T("A carga ficou no carro (%s)", "The cargo is in the other car (%s)"), directionText(ploc, carLoc)))
        return
    end
    job.outSince = nil
    local spd = speedOf(car)
    local cur = { speed = spd, health = hr }
    if job.variant == "fragil" and Logic.isImpact(job.prev, cur, CONFIG) then
        job.integrity = math.max(0, job.integrity - CONFIG.ImpactLoss)
        log(string.format("batida: integridade %.2f", job.integrity))
        if job.integrity < CONFIG.FragileFailBelow then endDelivery("fail", "carga quebrou"); return end
        toast(string.format(T("Cuidado com a carga! (%d%%)", "Careful with the cargo! (%d%%)"),
            math.floor(job.integrity * 100 + 0.5)), "warn")
    end
    job.prev = cur
    if job.variant == "contrabando" and S.pending.seenAt and S.clock - S.pending.seenAt <= CONFIG.SeenFreshSec
        and S.clock - job.lastSmuggle >= CONFIG.SmuggleReportCooldown then
        job.lastSmuggle = S.clock
        emit("contraband_seen", { location = { X = ploc.X, Y = ploc.Y, Z = ploc.Z }, byPlayer = true })
        log("contrabando visto: contraband_seen emitido")
        toast(T("A polícia viu a carga!", "The police saw the cargo!"), "warn")
    end
    local toDest = dist3(carLoc, job.dest)
    if job.tipFrac and not job.tipped and Logic.progress(job.startDist, toDest) >= job.tipFrac then
        job.tipped = true
        emit("contraband_tip", { location = { X = ploc.X, Y = ploc.Y, Z = ploc.Z }, byPlayer = true })
        log("contraband_tip emitido")
        toast(T("Alguém denunciou a carga à polícia!", "Someone tipped off the police about the cargo!"), "warn")
    end
    if toDest <= CONFIG.ArriveRadius * 100 and spd * 0.036 <= CONFIG.ArriveMaxKmh then
        endDelivery("success", "chegou"); return
    end
    local sub = directionText(ploc, job.dest) .. "  ·  " .. fmtTime(job.deadline - S.clock)
    if job.variant == "fragil" then sub = sub .. string.format("  ·  %d%%", math.floor(job.integrity * 100 + 0.5)) end
    setDestination(job.dest)
    setObjective(string.format(T("Entrega: %s", "Delivery: %s"), variantName("deliveries", job.variant)), sub)
end

---------------------------------------------------------------------------
-- Modo táxi (máquina S.taxi)
---------------------------------------------------------------------------
local function fireTaxi(event)
    local ok, from, to = Logic.fire(S.taxi, event, S.clock)
    if ok then log(string.format("táxi: %s -(%s)-> %s", from, event, to))
    else log(string.format("táxi: evento %s ignorado em %s", event, from)) end
    return ok
end

local function isTaxiVehicle(v) return v ~= nil and Logic.isTaxiClass(classNameOf(v), CONFIG) end

local function dropFare(sh)
    local f = sh.fare
    if not f then return end
    sh.fare = nil
    destroySpawners(f.spawnerTag)
    releaseClient(f.clientTag, sh.taxiTag)
end

local function fareFailed(sh, reason, penalty)
    local f = sh.fare
    if f and f.boarded then
        if penalty then addRep("taxi", "fail") end
        emit("job_failed", { line = "taxi", variant = f.variant, tier = f.tier, reason = reason })
    end
    log("corrida perdida: " .. tostring(reason))
    dropFare(sh)
    fireTaxi("fare_failed")
    sh.nextAt = S.clock + CONFIG.FareDelaySec
end

--- Fim do turno. silent = sem tocar em atores (troca de mundo).
local function endShift(reason, msg, silent)
    local sh = S.shift
    if not sh then return end
    S.shift = nil
    if sh.fare and sh.fare.boarded then
        emit("job_failed", { line = "taxi", variant = sh.fare.variant, tier = sh.fare.tier, reason = reason })
    end
    if not silent then dropFare(sh) end
    fireTaxi(silent and "abort" or "end_shift")
    clearObjective()
    log(string.format("turno de táxi encerrado (%s): %d corridas, %d D", tostring(reason), sh.fares, sh.earned))
    emit("taxi_shift", { active = false, fares = sh.fares, earnings = sh.earned, reason = reason })
    if not silent then
        local stats = string.format(T("Turno encerrado: %d corridas, +%d Dinari.", "Shift over: %d fares, +%d Dinari."),
            sh.fares, sh.earned)
        toast(msg and (msg .. " " .. stats) or stats, sh.earned > 0 and "money" or "info")
    end
end

local function startShift(p, pv)
    if S.taxi.state ~= "ready" or S.shift then return end
    if S.job then toast(T("Termine a entrega primeiro.", "Finish the delivery first."), "warn"); return end
    if not economy() then toast(T("Contato indisponível.", "Contact unavailable."), "warn"); return end
    if wantedLevel() > 0 then toast(T("Com a polícia atrás de você, ninguém entra no táxi.", "With the cops on you, nobody gets in."), "warn"); return end
    if not isTaxiVehicle(pv) then return end
    local hr = healthRatio(pv)
    if hr and hr < CONFIG.MinCarHealth then toast(T("O carro está destruído demais.", "This car is too badly damaged."), "warn"); return end
    local tag = newTag("MafiaJobsShiftTaxi")
    addTag(pv, tag)
    protectVehicle(pv, CONFIG.ProtectSec)
    S.shift = { taxiTag = tag, taxiAddr = addrOf(pv), fares = 0, earned = 0, fare = nil,
        nextAt = S.clock + CONFIG.ShiftStartDelaySec, outSince = nil, spawnFails = 0, protectAt = S.clock }
    hidePrompt()
    fireTaxi("start")
    emit("taxi_shift", { active = true, fares = 0, earnings = 0 })
    toast(T("Turno de táxi começou. Procure passageiros na calçada.", "Taxi shift started. Look for fares on the curb."), "info")
end

local function beginFare(sh, taxi, tloc)
    local yaw = 0
    pcall(function() yaw = taxi:K2_GetActorRotation().Yaw end)
    local point = pickPickup(tloc, tonumber(yaw) or 0)
    local dest = pickDestination(point, CONFIG.TaxiMinDist, CONFIG.TaxiMaxDist)
    if not dest then
        sh.nextAt = S.clock + CONFIG.FareDelaySec
        setDestination(nil)
        setObjective(T("Táxi: sem corridas por aqui", "Taxi: no fares around here"),
            T("Dirija para outra parte da cidade", "Drive to another part of town"))
        return
    end
    local tier = tierOfLine("taxi")
    local variant = Logic.pickVariant(CONFIG.TaxiVariantOrder, CONFIG.TaxiVariants, tier, math.random()) or "comum"
    local f = {
        tier = tier, variant = variant, pickup = point, dest = dest, distM = dist2(point, dest) / 100,
        spawnerTag = newTag("MafiaJobsSpawner"), clientTag = newTag("MafiaJobsClient"),
        clientAddr = nil, spawnAt = S.clock, boarded = false, complaints = 0,
    }
    local ok, err = spawnNpcSpawner(point, f.spawnerTag)
    if not ok then
        log("passageiro não nasceu: " .. tostring(err))
        sh.nextAt = S.clock + CONFIG.FareDelaySec
        return
    end
    sh.fare = f
    log(string.format("corrida: %s T%d, embarque a %.0f m, destino %.0f m", variant, tier, dist2(tloc, point) / 100, f.distM))
end

local function stepShift(p, ploc, pv)
    local sh = S.shift
    local taxi = findOne(sh.taxiTag)
    if not taxi then endShift("táxi sumiu", T("O táxi sumiu.", "The taxi is gone.")); return end
    local hr = healthRatio(taxi)
    if S.pending.taxiExploded or (hr and hr <= CONFIG.WreckHealth) then
        endShift("táxi destruído", T("O táxi foi destruído.", "The taxi was destroyed.")); return
    end
    if S.clock - (sh.protectAt or -1e9) >= CONFIG.ProtectRefreshSec then
        sh.protectAt = S.clock
        protectVehicle(taxi, CONFIG.ProtectSec)
    end
    local inTaxi = pv ~= nil and addrOf(pv) == sh.taxiAddr
    if not inTaxi then
        sh.outSince = sh.outSince or S.clock
        if S.clock - sh.outSince > CONFIG.AbandonSec then endShift("saiu do táxi", T("Você saiu do táxi.", "You left the taxi.")); return end
    else
        sh.outSince = nil
    end
    if wantedLevel() >= CONFIG.ShiftEndWanted then
        endShift("procurado", T("Procurado demais para trabalhar.", "Too wanted to work.")); return
    end
    local tloc = inTaxi and ploc or locOf(taxi)
    if not tloc then return end
    local spd = speedOf(taxi)
    local state = S.taxi.state
    local f = sh.fare

    if state == "interval" then
        setDestination(nil)
        setObjective(T("Táxi: procurando passageiro", "Taxi: looking for a fare"), "")
        if S.clock >= sh.nextAt then fireTaxi("next") end
        return
    end
    if state == "seeking" then
        setDestination(nil)
        setObjective(T("Táxi: procurando passageiro", "Taxi: looking for a fare"), "")
        if not f then
            if S.clock >= sh.nextAt and inTaxi then beginFare(sh, taxi, tloc) end
            return
        end
        local inst, gone = collectSpawned(f.spawnerTag, { "MafiaJobsClient", f.clientTag, "MFR_Scripted" })
        if inst then
            f.clientAddr = addrOf(inst)
            f.pickAt = S.clock
            fireTaxi("spawned")
            toast(T("Passageiro esperando na calçada.", "A fare is waiting on the curb."), "info")
        elseif gone or S.clock - f.spawnAt > CONFIG.ClientSpawnTimeoutSec then
            fareFailed(sh, "passageiro não nasceu", false)
        end
        return
    end
    -- pickup / boarding / riding precisam da corrida e do passageiro vivo
    if not f then fireTaxi("fare_failed"); sh.nextAt = S.clock + CONFIG.FareDelaySec; return end
    local npc = findOne(f.clientTag)
    if not npc or f.died then
        fareFailed(sh, f.died and "passageiro morreu" or "passageiro sumiu", f.died and f.boarded)
        if f.died then toast(T("O passageiro morreu.", "The passenger died."), "warn") end
        return
    end
    if state == "pickup" then
        local nloc = locOf(npc)
        if S.clock - f.pickAt > CONFIG.PickupTimeoutSec then fareFailed(sh, "passageiro desistiu", false); return end
        setDestination(nloc)
        setObjective(T("Pegue o passageiro", "Pick up the passenger"), directionText(tloc, nloc))
        if inTaxi and dist3(tloc, nloc) <= CONFIG.PickupRadius * 100 and spd * 0.036 <= CONFIG.ArriveMaxKmh then
            local seat = freePassengerSeat(taxi)
            if not seat then fareFailed(sh, "sem banco livre", false); return end
            pcall(function() seat:EnterSeat(npc) end)
            f.boardAt, f.nextSeatTry = S.clock, S.clock + CONFIG.ClientSeatRetrySec
            fireTaxi("near")
        end
        return
    end
    if state == "boarding" then
        setDestination(nil)
        setObjective(T("Pegue o passageiro", "Pick up the passenger"), T("Entrando...", "Getting in..."))
        if seatWith(taxi, f.clientAddr) then
            f.boarded, f.rideStart, f.health0, f.prev = true, S.clock, hr or 1, { speed = spd, health = hr }
            fireTaxi("seated")
            emit("job_started", { line = "taxi", variant = f.variant, tier = f.tier })
            toast(string.format(T("Leve o passageiro: %s.", "Take the passenger: %s."), directionText(tloc, f.dest)), "info")
            return
        end
        if S.clock >= f.nextSeatTry then
            f.nextSeatTry = S.clock + CONFIG.ClientSeatRetrySec
            local seat = freePassengerSeat(taxi)
            if seat then pcall(function() seat:EnterSeat(npc) end) end
        end
        if S.clock - f.boardAt > CONFIG.ClientSeatTimeoutSec then fareFailed(sh, "passageiro não entrou", false) end
        return
    end
    if state == "riding" then
        local cur = { speed = spd, health = hr }
        if f.variant == "notavel" and inTaxi and Logic.isImpact(f.prev, cur, CONFIG) then
            f.complaints = f.complaints + 1
            if f.complaints >= CONFIG.VipComplaints then
                toast(T("O passageiro desceu reclamando. Sem pagamento.", "The passenger got out complaining. No pay."), "warn")
                fareFailed(sh, "reclamações", true); return
            end
            toast(string.format(T("O passageiro reclamou da direção (%d/%d).", "The passenger complained about your driving (%d/%d)."),
                f.complaints, CONFIG.VipComplaints), "warn")
        end
        f.prev = cur
        if inTaxi and dist3(tloc, f.dest) <= CONFIG.ArriveRadius * 100 and spd * 0.036 <= CONFIG.ArriveMaxKmh then
            local elapsed = S.clock - f.rideStart
            local total, base, parts = Logic.taxiPay({
                distM = f.distM, tier = f.tier, variant = f.variant, elapsed = elapsed,
                healthDrop = math.max(0, (f.health0 or 1) - (hr or f.health0 or 1)),
            }, CONFIG)
            local okPay = pay(total)
            local perfect = parts.s >= 1 and parts.h == 1
            local rep = addRep("taxi", perfect and "perfect" or "success")
            addEarned("taxi", total); saveDb()
            sh.fares, sh.earned = sh.fares + 1, sh.earned + (okPay and total or 0)
            log(string.format("corrida concluída: %s T%d %.0f m em %.0f s (par %.0f) s=%.2f h=%d -> %d D",
                f.variant, f.tier, f.distM, elapsed, parts.par, parts.s, parts.h, total))
            if okPay then
                local tip = total - base
                toast(tip > 0 and string.format(T("Corrida: +%d Dinari (gorjeta %d)", "Fare: +%d Dinari (tip %d)"), total, tip)
                    or string.format(T("Corrida: +%d Dinari", "Fare: +%d Dinari"), total), "money")
            else
                toast(T("Corrida feita, mas o pagamento falhou.", "Fare done, but the payment failed."), "warn")
            end
            emit("job_completed", { line = "taxi", variant = f.variant, tier = f.tier, pay = total, rep = rep })
            dropFare(sh)
            fireTaxi("arrive")
            sh.nextAt = S.clock + CONFIG.FareDelaySec
            return
        end
        setDestination(f.dest)
        setObjective(T("Leve o passageiro", "Take the passenger"), directionText(tloc, f.dest))
    end
end

-- Táxi destruído demais para um turno: não oferece o prompt.
local function taxiWrecked(v)
    local hr = healthRatio(v)
    return hr ~= nil and hr <= CONFIG.MinCarHealth
end

local function updateTaxi(p, ploc, pv, eligible)
    local m = S.taxi
    if S.assets.npc ~= true and not S.shift then return end -- sem spawner de passageiro: desligado
    if m.state == "off" then
        if pv and isTaxiVehicle(pv) and not S.job and not taxiWrecked(pv) then fireTaxi("enter_taxi") end
    end
    if m.state == "ready" then
        if not (pv and isTaxiVehicle(pv)) or S.job or taxiWrecked(pv) then
            fireTaxi("leave")
            if S.prompt == "taxi" then hidePrompt() end
            return
        end
        if eligible then showPrompt("taxi", T("Começar turno de táxi", "Start taxi shift"))
        elseif S.prompt == "taxi" then hidePrompt() end
        return
    end
    if S.shift then stepShift(p, ploc, pv) end
end

---------------------------------------------------------------------------
-- Ponto de táxi
---------------------------------------------------------------------------
local function spawnStandTaxi()
    local st = CONFIG.TaxiStand
    local cls = gameAsset(CONFIG.TaxiClass)
    local w = world()
    if not (cls and valid(w)) then return false end
    local ok, v = pcall(function()
        return w:SpawnActor(cls, { X = st.X, Y = st.Y, Z = st.Z + CONFIG.StandZOffset },
            { Pitch = 0, Yaw = CONFIG.TaxiStandYaw, Roll = 0 })
    end)
    if not (ok and alive(v)) then log("táxi do ponto não nasceu"); return false end
    addTag(v, CONFIG.StandTag)
    pcall(function() v:BlockAllPlayerInteractions(false) end)
    pcall(function() v.bStartEngineOnEntry = true end)
    protectVehicle(v, CONFIG.ProtectSec)
    S.stand.spawnedOnce = true
    S.stand.respawnAt = nil
    log("táxi do ponto criado")
    return true
end

local function updateStand(ploc, pv)
    local st = CONFIG.TaxiStand
    if not (st and CONFIG.StandEnabled and S.assets.taxi == true) or S.clock < S.stand.nextCheck then return end
    S.stand.nextCheck = S.clock + CONFIG.StandCheckSec
    local d = dist2(ploc, st)
    local pvAddr = pv and addrOf(pv) or nil
    local taxis = actorsWithTag(CONFIG.StandTag)
    -- Recarga do módulo: S.stand volta a zero, mas o táxi do ponto da carga anterior segue vivo
    -- (com a tag). Adota-o: conta como já criado, e só repõe pelo timer de StandRespawnMin.
    if not S.stand.adopted then
        S.stand.adopted = true
        if #taxis > 0 and not S.stand.spawnedOnce then
            S.stand.spawnedOnce = true
            log(string.format("táxi do ponto readotado (%d com a tag)", #taxis))
        end
    end
    -- Proteção curta renovada a cada StandCheckSec (o táxi do turno é renovado no stepShift).
    for _, v in ipairs(taxis) do
        local hr = healthRatio(v)
        if not (hr and hr <= CONFIG.WreckHealth) then protectVehicle(v, CONFIG.ProtectSec) end
    end
    if d > CONFIG.StandSpawnRange * 100 then
        -- longe: carcaça de táxi do ponto que ninguém dirige é removida
        for _, v in ipairs(taxis) do
            local hr = healthRatio(v)
            if hr and hr <= CONFIG.WreckHealth and addrOf(v) ~= pvAddr then destroy(v) end
        end
        return
    end
    local near = 0
    for _, v in ipairs(taxis) do
        local hr = healthRatio(v)
        if dist2(locOf(v), st) <= CONFIG.StandKeepRadius * 100 and not (hr and hr <= CONFIG.WreckHealth) then near = near + 1 end
    end
    if near > 0 then S.stand.respawnAt = nil; return end
    if S.stand.spawnedOnce and not S.stand.respawnAt then
        S.stand.respawnAt = S.clock + CONFIG.StandRespawnMin * 60
        log(string.format("táxi do ponto sumiu; repõe em %d min", CONFIG.StandRespawnMin))
    end
    if S.stand.respawnAt and S.clock < S.stand.respawnAt then return end
    if d < CONFIG.StandMinSpawnDist * 100 or #taxis >= CONFIG.StandMaxAlive then return end
    spawnStandTaxi()
end

---------------------------------------------------------------------------
-- Contato (Pasquale): prompt só a pé ao lado dele e sem carro vazio perto do desmanche
---------------------------------------------------------------------------
local function contactPos(ploc)
    local cp = CONFIG.ContactDeliveries
    if dist2(ploc, cp) > CONFIG.ContactScanRadius * 100 then S.contact = nil; return nil end
    if S.contact and S.clock - S.contact.at < 1.0 then return S.contact.pos end
    local npc = findOne(CONFIG.PasqualeTag)
    S.contact = { pos = npc and locOf(npc) or nil, at = S.clock }
    return S.contact.pos
end

local function carNearChopShop()
    local c = S.lastCar
    if c == nil then return false end
    if not Logic.lastCarFresh(c.at, S.clock, CONFIG) then S.lastCar = nil; return false end
    return dist2(c.loc, CONFIG.ChopShopPoint) <= CONFIG.ChopCarRadius * 100
end

local function updateContactPrompt(ploc, pv, eligible)
    local want = false
    if eligible and not pv and not S.shift then
        local npcPos = contactPos(ploc)
        want = npcPos ~= nil and dist3(ploc, npcPos) <= CONFIG.ContactRadius * 100 and not carNearChopShop()
    end
    if want then showPrompt("contact", T("Falar com Pasquale", "Talk to Pasquale"))
    elseif S.prompt == "contact" then hidePrompt() end
end

---------------------------------------------------------------------------
-- Limpeza, troca de mundo, varredura
---------------------------------------------------------------------------
local CLIENT_TAGS = { "MafiaJobsClient", "MafiaJobsSpawner", "MafiaJobsCargo" }

--- Esquece tudo sem tocar em ator nem widget (mundo trocou: os objetos antigos podem estar liberados).
local function forgetAll(reason)
    if S.job then
        log("trabalho invalidado: " .. reason)
        emit("job_failed", { line = "deliveries", variant = S.job.variant, tier = S.job.tier, reason = reason })
        S.job = nil
    end
    if S.shift then endShift(reason, nil, true) end
    S.delivery = Logic.newMachine("delivery")
    S.taxi = Logic.newMachine("taxi")
    S.offer, S.contact, S.lastCar, S.psCache = nil, nil, nil, nil
    S.leftovers, S.pending = {}, {}
    S.hud, S.objective, S.objectiveOwned = {}, nil, false
    S.stand = { respawnAt = nil, spawnedOnce = false, nextCheck = 0 }
    S.swept = false
    S.modeCache = nil
    if S.prompt then hidePrompt() end
    local u = ui()
    if u and type(u.ClearObjective) == "function" then pcall(u.ClearObjective, OWNER) end
    -- O MafiaUI só toca no alvo se o mundo ainda for o dele; noutro mundo só esquece.
    if u and type(u.ClearDestination) == "function" then pcall(u.ClearDestination, OWNER) end
    S.destinationOwned = false
    S.mapTarget = nil
end

local function sweepOrphans()
    if S.swept then return end
    S.swept = true
    for _, tag in ipairs(CLIENT_TAGS) do
        for _, a in ipairs(actorsWithTag(tag)) do
            log("órfão de carga anterior: " .. tag .. " " .. fullName(a))
            destroy(a)
        end
    end
end

--- Limpeza total. Só destrói atores (por tag, buscados agora) se o mundo atual for o mesmo
--- do estado; nunca destrói carros (o do jogador, o táxi do turno ou o do ponto).
local function cleanupAll(reason)
    local w = world()
    local same = S.worldKey ~= nil and worldKeyOf(w) == S.worldKey
    if same then
        if S.shift then endShift(reason, nil, false) end
        if S.job then endDelivery("abort", reason) end
        for _, tag in ipairs(CLIENT_TAGS) do
            for _, a in ipairs(actorsWithTag(tag)) do destroy(a) end
        end
        S.leftovers = {}
        if S.prompt then hidePrompt() end
        clearObjective()
        hudDestroy()
    else
        forgetAll(reason)
    end
    log("limpo (" .. tostring(reason) .. (same and "" or ", mundo diferente: nada tocado") .. ")")
end

--- Carrega e fixa as classes /Game uma vez (no load e ao ligar; nunca no tick). Devolve false
--- só se ainda não há como fixar (sem mundo/GameInstance); falha de asset desliga o recurso
--- e não é tentada de novo.
local function preloadAssets()
    if S.assets.done then return true end
    if not pinLibrary() then return false end
    local nOk = 0
    for _, path in ipairs(CONFIG.NpcSpawners) do
        local o, err = loadAndPin(path)
        if o then nOk = nOk + 1 else log("ERRO ao carregar " .. path .. ": " .. tostring(err)) end
    end
    S.assets.npc = nOk > 0
    if not S.assets.npc then log("modo táxi DESLIGADO: nenhum spawner de passageiro carregou") end
    local t, err = loadAndPin(CONFIG.TaxiClass)
    S.assets.taxi = t ~= nil
    if not t then log("ponto de táxi DESLIGADO: " .. tostring(err)) end
    S.assets.done = true
    log(string.format("classes pré-carregadas: passageiros=%d/%d, táxi=%s", nOk, #CONFIG.NpcSpawners, tostring(S.assets.taxi)))
    return true
end

local function setEnabled(v)
    S.enabled = v == true
    log(S.enabled and "ligado" or "desligado")
    if S.enabled then pcall(preloadAssets) else cleanupAll("desligado") end
end

local function cancelCurrent()
    if S.shift then endShift("cancelado no F12", nil, false); return true end
    if S.job then endDelivery("cancel", "cancelado"); return true end
    toast(T("Nenhum trabalho ativo.", "No active job."), "info")
    return false
end

---------------------------------------------------------------------------
-- Menu F12
---------------------------------------------------------------------------
local function payLabels()
    local labels = {}
    for _, v in ipairs(CONFIG.PayMultValues) do
        labels[v] = (string.format("x%.2f", v):gsub("0+$", ""):gsub("%.$", ""))
    end
    return labels
end

local function registerMenu()
    local b = bus()
    if not (b and type(b.registerModule) == "function") then return false end
    local ok = pcall(b.registerModule, {
        id = CONFIG.ModuleId,
        name = T("Trabalhos (entregas e táxi)", "Jobs (deliveries and taxi)"),
        isEnabled = function() return S.enabled end,
        setEnabled = function(v) setEnabled(v) end,
        options = {
            {
                id = "missions", name = T("Também nas missões", "Also during missions"), kind = "bool",
                get = function() return CONFIG.Missions == true end,
                set = function(v) CONFIG.Missions = v == true end,
            },
            {
                id = "pay_mult", name = T("Pagamento dos trabalhos", "Job pay"), kind = "choice",
                values = CONFIG.PayMultValues, labels = payLabels(),
                get = function() return CONFIG.PayMult end,
                set = function(v) CONFIG.PayMult = Logic.clamp(tonumber(v) or 1, 0.25, 4) end,
            },
            {
                id = "stand_enabled", name = T("Ponto de táxi", "Taxi stand"), kind = "bool",
                get = function() return CONFIG.StandEnabled == true end,
                set = function(v) CONFIG.StandEnabled = v == true end,
            },
            {
                -- Ação: o menu só tem bool/choice; ligar cancela e o valor volta a "não".
                id = "cancel_job", name = T("Cancelar trabalho / encerrar turno", "Cancel job / end shift"), kind = "bool",
                get = function() return false end,
                set = function(v) if v == true then cancelCurrent() end end,
            },
        },
    })
    S.menuRegistered = ok
    if ok then log("registrado no menu F12 (jobs)") end
    return ok
end

---------------------------------------------------------------------------
-- Tick
---------------------------------------------------------------------------
local function tick()
    local w = world()
    if not valid(w) then S.lastReal = nil; return end
    local now = os.clock()
    if gamePaused() then S.lastReal = now; return end
    local dt = S.lastReal and math.min(now - S.lastReal, 1.0) or 0
    S.lastReal = now
    S.clock = S.clock + math.max(0, dt)

    local wk = worldKeyOf(w)
    if wk ~= S.worldKey then
        if S.worldKey then forgetAll("mundo recarregou") end
        S.worldKey = wk
        S.pawnAddr = nil
    end
    if not S.menuRegistered and now - S.lastMenuTry > 5 then S.lastMenuTry = now; registerMenu() end
    -- Recarga (Ctrl+R) com um destino nosso no MafiaUI: o estado novo não sabe dele; tira uma vez.
    if not S.destChecked then
        S.destChecked = true
        local u = ui()
        if not S.destinationOwned and u and type(u.DestinationOwner) == "function"
            and u.DestinationOwner() == OWNER and type(u.ClearDestination) == "function" then
            pcall(u.ClearDestination, OWNER)
        end
    end
    if not S.enabled then return end

    local p = player()
    if not alive(p) then return end
    local pa = addrOf(p)
    if S.pawnAddr and pa ~= S.pawnAddr then
        log("pawn trocou (morte/respawn)")
        if S.job then endDelivery("fail", "jogador morreu", { noPenalty = true }) end
        if S.shift then endShift("jogador morreu", T("Você morreu.", "You died."), false) end
    end
    S.pawnAddr = pa
    sweepOrphans()
    local ploc = locOf(p)
    if not ploc then return end
    local pv = playerVehicle(p)
    if pv and dist2(ploc, CONFIG.ChopShopPoint) < 30000 then S.lastCar = { addr = addrOf(pv), loc = ploc, at = S.clock } end

    if outOfFreeRide() then
        if S.job then endDelivery("abort", "missão começou") end
        if S.shift then endShift("missão começou", nil, false) end
        if S.prompt then hidePrompt() end
        return
    end
    -- IsMoveInputIgnored pode ficar true dirigindo: o teste de input só vale a pé.
    local eligible = not menuOpen() and not confirmOpen() and (pv ~= nil or not inputBlocked())

    updateLeftovers(ploc)
    if S.delivery.state == "offered" and S.offer and (S.clock >= S.offer.expires) then
        fireDelivery("expire"); S.offer = nil
    end
    if S.delivery.state == "cooldown" and S.clock >= S.cooldownUntil then fireDelivery("ready") end
    if S.job then stepDelivery(p, ploc, pv) end
    updateTaxi(p, ploc, pv, eligible)
    updateContactPrompt(ploc, pv, eligible)
    updateStand(ploc, pv)
    S.pending.cargoCarExploded, S.pending.taxiExploded = nil, nil
    if S.hudToastUntil and S.clock >= S.hudToastUntil then
        S.hudToastUntil = nil
        if not S.objective and S.promptShown ~= "hud" then hudHide() end
    end
end

---------------------------------------------------------------------------
-- Tecla E, barramento, API e loop
---------------------------------------------------------------------------
local function onKey(name)
    if name ~= "e" or not S.enabled or menuOpen() or confirmOpen() then return false end
    -- MafiaEvents: com o aviso de um evento de rua na tela, o E é do evento.
    local ev = rawget(_G, "MafiaEvents")
    if type(ev) == "table" and type(ev.ClaimsInteract) == "function" then
        local oke, evClaimed = pcall(ev.ClaimsInteract)
        if oke and evClaimed then return false end
    end
    if S.prompt == "contact" then talkToContact(); return true end
    if S.prompt == "taxi" then
        local p = player()
        startShift(p, playerVehicle(p))
        return true
    end
    return false
end

local function status()
    local j, sh = S.job, S.shift
    return {
        enabled = S.enabled, clock = S.clock,
        delivery = S.delivery.state, taxi = S.taxi.state,
        variant = j and j.variant or nil, integrity = j and j.integrity or nil,
        deadlineLeft = (j and j.deadline) and (j.deadline - S.clock) or nil,
        offer = S.offer and { variant = S.offer.variant, distM = S.offer.distM, payLo = S.offer.payLo, payHi = S.offer.payHi } or nil,
        shift = sh and { fares = sh.fares, earned = sh.earned, fare = sh.fare and sh.fare.variant or nil } or nil,
        rep = { deliveries = repOf("deliveries"), taxi = repOf("taxi") },
        prompt = S.prompt, leftovers = #S.leftovers, stand = CONFIG.TaxiStand ~= nil,
    }
end

_G.MafiaJobs = {
    Config = CONFIG,
    State = S,
    Logic = Logic,
    OnKey = onKey,
    Tick = tick,
    -- Alvo atual (embarque, destino, pátio ou carro da carga) no mapa de pausa, lido pelo
    -- MafiaMapMarkers como os eventos do MafiaEvents. Vazio sem trabalho.
    Shops = function()
        local t = S.mapTarget
        if not (S.enabled and type(t) == "table") then return {} end
        local title, sub = tostring(S.objective or ""):match("^(.-)\n(.*)$")
        return { {
            id = "mafiajobs_target",
            name = (title and title ~= "") and title or T("Trabalho", "Job"),
            desc = sub or "",
            loc = { X = t.X, Y = t.Y, Z = t.Z },
        } }
    end,
    Status = status,
    Cancel = cancelCurrent,
    Cleanup = function(reason) cleanupAll(reason or "API") end,
    SetEnabled = setEnabled,
    IsEnabled = function() return S.enabled end,
    --- true quando o prompt do contato está na tela (o desmanche deve ceder o E).
    ClaimsInteract = function() return S.prompt == "contact" end,
}

-- Ouvintes: só comparam endereços do objeto que o emissor acabou de passar e marcam flags; o
-- tick revalida tudo por tag.
do
    local b = bus()
    if b and type(b.on) == "function" then
        b.on("vehicle_exploded", OWNER, function(data)
            if type(data) ~= "table" then return end
            local a = addrOf(data.vehicle)
            if not a then return end
            if S.job and S.job.carAddr == a then S.pending.cargoCarExploded = true end
            if S.shift and S.shift.taxiAddr == a then S.pending.taxiExploded = true end
        end)
        b.on("civilian_killed", OWNER, function(data)
            if type(data) ~= "table" then return end
            local f = S.shift and S.shift.fare
            if f and f.clientAddr and addrOf(data.victim) == f.clientAddr then f.died = true end
        end)
        b.on("vehicle_sold", OWNER, function()
            S.lastCar = nil -- o carro vendido no desmanche some: o contato volta a ter o E
        end)
        b.on("player_seen_by_police", OWNER, function()
            S.pending.seenAt = S.clock
        end)
    end
end

-- E: registrado uma vez por estado Lua (flag nova: o rascunho registrava H/J/K/L com outra flag;
-- esses binds antigos, se existirem neste estado, despacham nomes que o OnKey ignora).
if not TEST_MODE and not rawget(_G, "MAFIAJOBS_KEYS_E") then
    _G.MAFIAJOBS_KEYS_E = true
    RegisterKeyBind(Key.E, function()
        ExecuteInGameThread(function()
            local api = rawget(_G, "MafiaJobs")
            if type(api) == "table" and type(api.OnKey) == "function" then
                local ok, err = pcall(api.OnKey, "e")
                if not ok then print("[MafiaJobs] ERRO na tecla E: " .. tostring(err) .. "\n") end
            end
        end)
    end)
end

registerMenu()

-- Pré-carregamento: um loop próprio (não o tick) que só espera haver mundo para fixar as
-- classes; termina na primeira tentativa que chega a carregar (sucesso ou falha).
if not TEST_MODE then
    local pgen = {}
    _G.MAFIAJOBS_preloadGen = pgen
    local ph
    ph = LoopInGameThreadWithDelay(3000, function()
        if _G.MAFIAJOBS_preloadGen ~= pgen or S.assets.done then
            if ph then pcall(CancelDelayedAction, ph) end
            return true
        end
        if S.enabled then
            local ok, err = pcall(preloadAssets)
            if not ok then log("ERRO no pré-carregamento: " .. tostring(err)); S.assets.done = true end
        end
        return false
    end)
end

if not TEST_MODE then
    local gen = {}
    _G.MAFIAJOBS_loopGen = gen
    local handle
    handle = LoopInGameThreadWithDelay(CONFIG.TickMs, function()
        if _G.MAFIAJOBS_loopGen ~= gen then
            if handle then pcall(CancelDelayedAction, handle) end
            return true
        end
        local ok, err = pcall(tick)
        if not ok then log("ERRO no tick: " .. tostring(err)) end
        return false
    end)
    _G.MAFIAJOBS_loop = handle
end

log(string.format("carregado: entregas (Pasquale), modo táxi, ponto de táxi %s%s",
    CONFIG.TaxiStand and "ligado" or "sem coordenada", TEST_MODE and " [modo de teste]" or ""))
