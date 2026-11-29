-- GERADO por scripts/build-freeride.ps1 a partir de mods/lua/MafiaAI/Scripts/main.lua. Não editar.
-- MafiaAI: IA mais esperta para policiais e gangsters JÁ engajados (Fase 1).
--
-- Objetivo: os NPCs de Carabinieri e Bandit que JÁ estão em combate/busca com o jogador
-- continuam a perseguição de forma coerente. O problema que esta fase corrige: quando o
-- jogador se agacha, a percepção nativa do jogo pode deixar de vê-lo, e o policial que
-- estava atrás dele "esquece" o jogador parado no meio da rua. A Fase 1 reacende a
-- consciência nativa APENAS para quem já teve contato, e faz o NPC procurar na última
-- posição conhecida quando perde a visão.
--
-- O que esta fase NÃO faz (de propósito):
--   * não cria hostilidade nova: nunca chama SetFactionOfAgent, nunca muda facção, nunca
--     chama SetAgentToFullyAwareForTarget em NPC sem contato recente com o jogador;
--   * não toca em civis, NPCs de missão/história/cinemática (filtro por classe, nome e tags);
--   * não mexe no nível de procurado nem no MafiaPolice ("nunca deixa o jogador procurado");
--   * não implementa táticas de esquadrão (flanquear, formação, rádio entre agentes),
--     combate corpo a corpo, tiro próprio, mira ou dano: quem luta é a IA nativa do jogo;
--   * não altera o navmesh nem a IA de navegação: só usa MoveToLocation no navmesh existente.
-- Fase 2 (ideias, NÃO implementadas): flanqueamento coordenado por grupo, cobertura
-- compartilhada, comunicação entre agentes (um vê, os outros recebem a posição), busca em
-- dupla com papéis, reação a corpos encontrados, investigação de ruído com pontos de
-- interesse do navmesh.
--
-- Fonte dos fatos de API (ver notes/police.md, notes/pedestrians.md e notes/AGENT_BRIEF.md):
--   * GetAllActorsOfClass(world, /Script/Nero.NeroNPCCharacter, out) devolve os NPCs;
--   * BP_NeroNPCAIController_C > NeroAINPCController > H13NPCAIController > H13AIControllerBase;
--   * AController:GetAIPerceptionComponent + GetCurrentlyPerceivedActors(AISense_Sight, out)
--     e AController:LineOfSightTo(player, {0,0,0}, false) funcionam ao vivo;
--   * UNeroAIFunctionLibrary:SetAgentToFullyAwareForTarget(ch, player, {}, true, false)
--     funciona ao vivo (Result = tabela vazia);
--   * GetMoveStatus() == 0 = parado; MoveToLocation de 8 argumentos é o usado pelo MafiaPolice;
--   * UAISense_Hearing:ReportNoiseEvent é estático BlueprintCallable, NÃO verificado neste
--     jogo: fica atrás de CONFIG.NativeNoise (padrão ligado) e de pcall, com log único de falha;
--   * H13AIPerceptionAndAwarenessLibrary:GetLastKnownPositionLocation NÃO foi verificado ao
--     vivo: fica atrás de CONFIG.NativeLkp (padrão DESLIGADO), com fallback para a LKP
--     guardada em Lua. Ligue só depois de confirmar ao vivo que a assinatura devolve FVector.
--
-- Segurança (AGENT_BRIEF.md):
--   * nunca FindAllOf/FindFirstOf; a varredura é GetAllActorsOfClass a cada ~2 s, no máximo;
--   * StaticFindObject/LoadAsset só para classes/CDOs nativos (/Script/...), uma vez por
--     caminho e com falha guardada (nunca em loop apertado);
--   * todo UObject é conferido (IsValid/IsAlive/Controller) imediatamente antes de cada uso;
--     registros são refeitos a cada varredura e caem quando o ator sai da lista;
--   * todo acesso ao jogo roda em pcall; um agente com erro não derruba o tick;
--   * nada de TMap do jogo, structs complexos montados à mão ou gravação de propriedades
--     nativas: só leitura de propriedades simples e chamadas de UFUNCTION.
--
-- Teste pela ponte (sem loop/menu): _G.MAFIAAI_TEST_MODE = true antes do dofile; depois
-- _G.MafiaAI.Tick() roda um passo e _G.MafiaAI.Status() lê o estado.
-- Menu F12 (MFR.registerModule): liga/desliga o módulo e as opções crouch_reacquire,
-- search, hearing e debug. Os valores ficam na seção [ai] do config.ini.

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

---------------------------------------------------------------------------
-- CONFIG: valores ajustáveis. Os que têm opção no F12 são lidos do config.ini
-- na carga e podem ser mudados ao vivo pelo menu (só grava o ini, não o CONFIG).
---------------------------------------------------------------------------
local CONFIG = {
    ModuleId = "ai",                   -- seção do config.ini e id do menu F12
    StartEnabled = true,

    -- Ritmo. O tick é de 500 ms; a varredura de atores é mais cara e roda a cada 2 s.
    UpdateIntervalMs = 500,
    ScanIntervalMs = 2000,

    -- Teto de agentes vivos tratados por varredura (os demais ficam de fora até a próxima).
    MAX_AGENTS = 12,

    -- Portão de contato: só age em quem já engajou o jogador nos últimos 40 s.
    -- Contato = percepção nativa agora, consciência > AwarenessMin, ou tiro do jogador nos
    -- últimos ShotContactSec a até ShotContactRadiusCm com linha de visão.
    CONTACT_MEMORY_SEC = 40,
    ShotContactSec = 10,
    ShotContactRadiusCm = 3000,
    AwarenessMin = 0.01,

    -- Reaquisição (o conserto do agachado). O NPC sem perceber o jogador, mas com contato
    -- recente, recebe ciência total de novo se o jogador está perto e à vista.
    CrouchReacquire = true,            -- opção F12 crouch_reacquire
    CLOSE_RADIUS_CM = 2200,            -- cm: raio do teste "colado" (FOV de 90 graus)
    CloseNoFovRadiusCm = 800,           -- cm: abaixo disto o FOV não importa
    SIGHT_RADIUS_CM = 4200,             -- cm: raio do teste "à vista" (FOV de 60 graus)
    FOV_SIGHT_COS = math.cos(math.rad(60)),  -- dot mínimo para o teste de 60 graus
    REACQUIRE_INTERVAL = 1.0,           -- s: no máximo uma reaquisição por agente neste intervalo
    AwarenessThreshold = 0.01,

    -- Busca após perder a vista: vai à última posição conhecida (LKP) e procura em volta.
    Search = true,                      -- opção F12 search
    SEARCH_AFTER_SEC = 2,               -- s: só procura depois de 2 s sem contato
    SEARCH_TIMEOUT = 35,                -- s: desiste de procurar depois disto (era 20: curto demais)
    SEARCH_ORDER_INTERVAL = 3.5,        -- s: no máximo uma ordem de movimento por agente
    SEARCH_IDLE_FORCE_SEC = 4,          -- s: parado, espera isto desde a última ordem nossa
    SEARCH_RADIUS = 600,                -- cm: menor raio do ponto de busca em volta da LKP
    SEARCH_RADIUS_MAX = 1400,           -- cm: maior raio do ponto de busca em volta da LKP
    SEARCH_ANGLE_STEP = 2.399963229728653,  -- rad: ângulo áureo, espalha os pontos
    MoveAcceptance = 100.0,             -- cm: raio de aceitação do MoveToLocation

    -- Audição de tiros. O evento shots_fired do barramento sempre atualiza a LKP; a opção
    -- liga/desliga a investigação. ReportNoiseEvent é opcional e não verificado neste jogo.
    Hearing = true,                     -- opção F12 hearing
    HEARING_RADIUS_CM = 7000,           -- cm: alcance do tiro ouvido
    NativeNoise = false,                -- não verificado neste jogo: ligar só após teste ao vivo
    NativeLkp = false,                  -- usa GetLastKnownPositionLocation nativo (não verificado)

    Debug = false,                      -- opção F12 debug: logs de scan/reaquisição/busca
}

local S = {
    enabled = CONFIG.StartEnabled,
    agents = {},          -- lista de registros da última varredura (máx. MAX_AGENTS)
    records = {},         -- [endereço] = registro, preserva o estado entre varreduras
    pendingShots = {},    -- tiros recebidos do barramento e ainda não processados no tick
    classCache = {},      -- [caminho /Script] = UClass/CDO (cache permanente)
    lastScanAt = nil,
    worldAddr = nil,
    lastPlayerShotAt = nil,
    lastPlayerShotLoc = nil,
    noiseLogDone = false,
    menuRegistered = false,
}

local MOD = "[MafiaAI] "
local function log(msg)
    print(MOD .. tostring(msg) .. "\n")
    if _G.MAFIAAI_TEST_MODE then
        _G.MAFIAAI_logbuf = _G.MAFIAAI_logbuf or {}
        table.insert(_G.MAFIAAI_logbuf, tostring(msg))
    end
end
local function dbg(msg)
    if CONFIG.Debug or _G.MAFIAAI_TEST_MODE then log(msg) end
end

---------------------------------------------------------------------------
-- Acesso ao mundo/jogador sem FindAllOf (mesmo caminho de MafiaPolice/MafiaPedestrians).
-- O UEHelpers do MafiaFreeRide já é corrigido; isto também vale quando o módulo roda avulso.
---------------------------------------------------------------------------
local function okObj(o)
    if o == nil or type(o) ~= "userdata" then return false end
    local ok, r = pcall(function() return o:IsValid() end)
    return ok and r == true
end

local function alive(a)
    if not okObj(a) then return false end
    local ok, dying = pcall(function() return a.bActorIsBeingDestroyed end)
    return ok and dying ~= true
end

local function safeWorld()
    local engine = UEHelpers.GetEngine()
    if not okObj(engine) then return nil end
    local vp = engine.GameViewport
    if not okObj(vp) then return nil end
    local w = vp.World
    if okObj(w) then return w end
    return nil
end

local GS = {
    GetGameplayStatics = function() return UEHelpers.GetGameplayStatics() end,
    GetWorld = function() return safeWorld() end,
    GetPlayerController = function()
        local w = safeWorld()
        if not w then return nil end
        local pc = UEHelpers.GetGameplayStatics():GetPlayerController(w, 0)
        if okObj(pc) then return pc end
        return nil
    end,
    GetPlayer = function()
        local w = safeWorld()
        if not w then return nil end
        local p = UEHelpers.GetGameplayStatics():GetPlayerPawn(w, 0)
        if okObj(p) then return p end
        return nil
    end,
}

local function addrOf(o)
    if o == nil then return nil end
    local ok, a = pcall(function() return o:GetAddress() end)
    if ok and a and a ~= 0 then return a end
    return nil
end

local function sameObj(a, b)
    local x, y = addrOf(a), addrOf(b)
    return x ~= nil and x == y
end

local function nameOf(o)
    local ok, n = pcall(function() return o:GetFName():ToString() end)
    if ok and type(n) == "string" then return n end
    return nil
end

local function classOf(actor)
    local ok, c = pcall(function() return actor:GetClass() end)
    if not ok or not okObj(c) then return nil end
    return nameOf(c)
end

local function controllerOf(actor)
    if not alive(actor) then return nil end
    local ok, c = pcall(function() return actor.Controller end)
    if ok and alive(c) then return c end
    return nil
end

-- Morto = componente de vida nativo diz que não está vivo. Sem o componente, assume vivo.
local function charAlive(ch)
    if not alive(ch) then return false end
    local ok, hc = pcall(function() return ch.NeroHealthComponent end)
    if ok and okObj(hc) then
        local ok2, a = pcall(function() return hc:IsAlive() end)
        if ok2 and a == false then return false end
    end
    return true
end

local function locationOf(a)
    if not alive(a) then return nil end
    local ok, l = pcall(function() return a:K2_GetActorLocation() end)
    if not ok or l == nil then return nil end
    local x, y, z = tonumber(l.X), tonumber(l.Y), tonumber(l.Z)
    if not (x and y and z) then return nil end
    return { X = x, Y = y, Z = z }
end

local function vec(x, y, z) return { X = x, Y = y, Z = z } end

local function dist3(a, b)
    local dx, dy, dz = a.X - b.X, a.Y - b.Y, a.Z - b.Z
    return math.sqrt(dx * dx + dy * dy + dz * dz)
end

local function clamp(v, lo, hi)
    if v < lo then return lo end
    if v > hi then return hi end
    return v
end

-- Tempo de jogo (para na pausa, recomeça a cada mapa). Nunca os.clock() para lógica.
local function now()
    local gs, w = GS.GetGameplayStatics(), GS.GetWorld()
    if okObj(gs) and okObj(w) then
        local ok, t = pcall(function() return gs:GetTimeSeconds(w) end)
        if ok and type(t) == "number" then return t end
    end
    return os.time()
end

---------------------------------------------------------------------------
-- Classes e CDOs nativos (/Script/...): cache permanente, cada caminho é buscado no
-- máximo uma vez por carga. StaticFindObject só aqui, para objetos que com certeza
-- existem (nativos); assets /Game não passam por este caminho.
---------------------------------------------------------------------------
local MISSING = {}
local function cdo(path)
    local c = S.classCache[path]
    if c ~= nil then return c end
    if MISSING[path] then return nil end
    local ok, loaded = pcall(LoadAsset, path)
    local v = (ok and okObj(loaded)) and loaded or nil
    if not v then
        local ok2, found = pcall(StaticFindObject, path)
        v = (ok2 and okObj(found)) and found or nil
    end
    if v then
        S.classCache[path] = v
        return v
    end
    MISSING[path] = true
    log("não encontrado: " .. path)
    return nil
end

local SIGHT_PATH = "/Script/AIModule.AISense_Sight"
local NPC_BASE_PATH = "/Script/Nero.NeroNPCCharacter"
local AI_LIB_PATH = "/Script/NeroAI.Default__NeroAIFunctionLibrary"
local AI_CORE_LIB_PATH = "/Script/H13AICore.Default__H13AIFunctionLibrary"
local AWARE_PATHS = {
    "/Script/NeroAI.NeroAIAwarenessComponent",
    "/Script/H13AIPerceptionAndAwareness.H13AIAwarenessComponent",
}

local function aiLib() return cdo(AI_LIB_PATH) end
local function aiCoreLib() return cdo(AI_CORE_LIB_PATH) end

---------------------------------------------------------------------------
-- Leituras de estado do jogador
---------------------------------------------------------------------------
-- Agachado: CustomMovementMode 6/7/8/24 (CrouchWalk/CrouchRun/CrouchStrafe/CrouchSprint)
-- ou a flag nativa bIsCrouched. Valores verificados ao vivo.
local CROUCH_MODES = { [6] = true, [7] = true, [8] = true, [24] = true }
local function isCrouched(player)
    local ok, mode = pcall(function() return player.CharacterMovement.CustomMovementMode end)
    if ok and type(mode) == "number" and CROUCH_MODES[mode] then return true end
    local ok2, b = pcall(function() return player.bIsCrouched end)
    return ok2 and b == true
end

-- Vetor de frente do pawn, achatado no plano XY. Devolve o dot com a direção do jogador
-- (1 = na frente, 0 = 90 graus, -1 = atrás). nil se o vetor não puder ser lido.
local function fovDot(ch, charLoc, playerLoc)
    local ok, f = pcall(function() return ch:GetActorForwardVector() end)
    if not ok or f == nil then return nil end
    local fx, fy = tonumber(f.X), tonumber(f.Y)
    if not fx or not fy then return nil end
    local dx, dy = playerLoc.X - charLoc.X, playerLoc.Y - charLoc.Y
    local flen = math.sqrt(fx * fx + fy * fy)
    local dlen = math.sqrt(dx * dx + dy * dy)
    if flen < 1e-6 or dlen < 1e-6 then return 1.0 end
    return (fx * dx + fy * dy) / (flen * dlen)
end

-- AIController:LineOfSightTo(player, origem, bAlternateChecks) — verificado ao vivo.
local function lineOfSight(ctrl, target)
    if not alive(ctrl) or not alive(target) then return false end
    local ok, r = pcall(function() return ctrl:LineOfSightTo(target, vec(0, 0, 0), false) end)
    return ok and r == true
end

-- Percepção nativa de visão do jogador (AISense_Sight). Não usa FindAllOf.
local function perceivesPlayer(rec, player)
    local c = rec.ctrl
    local sight = cdo(SIGHT_PATH)
    if not sight or not alive(c) then return false end
    local seen = false
    pcall(function()
        local pc = c:GetAIPerceptionComponent()
        if not okObj(pc) then return end
        local out = {}
        pc:GetCurrentlyPerceivedActors(sight, out)
        for _, e in ipairs(out) do
            local a = (type(e) == "userdata" and e.get) and e:get() or e
            if okObj(a) and sameObj(a, player) then
                seen = true
                break
            end
        end
    end)
    return seen
end

-- O NPC percebe algum hostil que não seja o jogador? Usado para não atrapalhar quem já
-- está lutando com outra pessoa. Atitude 2 = Hostile (verificado no MafiaPolice).
local function perceivesOtherHostile(rec, player)
    local c = rec.ctrl
    local sight = cdo(SIGHT_PATH)
    if not sight or not alive(c) then return false end
    local lib = aiCoreLib()
    local other = false
    pcall(function()
        local pc = c:GetAIPerceptionComponent()
        if not okObj(pc) then return end
        local out = {}
        pc:GetCurrentlyPerceivedActors(sight, out)
        for _, e in ipairs(out) do
            local a = (type(e) == "userdata" and e.get) and e:get() or e
            if okObj(a) and not sameObj(a, player) then
                if lib then
                    local okAtt, att = pcall(function() return lib:GetTeamAttitude(c, a) end)
                    if okAtt and att == 2 then
                        other = true
                        break
                    end
                else
                    -- Sem a biblioteca de atitude, não arrisca mandar buscar por cima de uma luta.
                    other = true
                    break
                end
            end
        end
    end)
    return other
end

-- Componente de consciência (UH13AIAwarenessComponent/UNeroAIAwarenessComponent). Não é
-- exposto como propriedade tipada no dump: procura por classe no controller e no pawn,
-- uma vez por registro. GetCharacterAwareness pode dar 0 durante o combate (AwarenessBlockedTags
-- contém a tag de combate), por isso é só UM dos sinais do portão de contato.
local function awarenessOf(rec)
    if okObj(rec.aware) then return rec.aware end
    rec.aware = nil
    if rec.awareTried then return nil end
    for _, path in ipairs(AWARE_PATHS) do
        local cls = cdo(path)
        if cls then
            local owners = { rec.ctrl, rec.char }
            for _, owner in ipairs(owners) do
                if alive(owner) then
                    local ok, comp = pcall(function() return owner:GetComponentByClass(cls) end)
                    if ok and okObj(comp) then
                        rec.aware = comp
                        return comp
                    end
                end
            end
        end
    end
    rec.awareTried = true
    return nil
end

local function awarenessScore(rec, player)
    local comp = awarenessOf(rec)
    if not comp then return 0 end
    local ok, v = pcall(function() return comp:GetCharacterAwareness(player) end)
    if ok and type(v) == "number" and v == v then return v end
    return 0
end

---------------------------------------------------------------------------
-- Filtro de atores: só Carabinieri e Bandit, vivos, com controller, fora de missão.
---------------------------------------------------------------------------
local PROTECTED_WORDS = { "Mission", "Story", "Cinematic", "Cutscene" }

local function hasProtectedWord(s)
    if type(s) ~= "string" then return false end
    for _, w in ipairs(PROTECTED_WORDS) do
        if s:find(w, 1, true) then return true end
    end
    return false
end

local function isProtected(actor, className)
    if hasProtectedWord(className) then return true end
    if hasProtectedWord(nameOf(actor)) then return true end
    -- Tags do ator: mesma leitura usada pelo MafiaPolice (TArray<FName> como tabela).
    local okTags = pcall(function()
        local tags = actor.Tags
        if tags == nil then return end
        for i = 1, #tags do
            local t = tags[i]
            local s = nil
            if type(t) == "string" then
                s = t
            else
                local ok2, v = pcall(function() return t:ToString() end)
                if ok2 and type(v) == "string" then s = v end
            end
            if hasProtectedWord(s) then error("protegido", 0) end
        end
    end)
    return not okTags  -- error("protegido") marca a tag protegida; outro erro é conservador
end

-- Membro da gangue do MafiaAllies (classe BP_Bandit_*, aliado do jogador): nunca é agente
-- daqui. Bug 2026-11-28: o aliado segue e vê o jogador o tempo todo, contava como "contato", e
-- a reaquisição chamava SetAgentToFullyAwareForTarget(aliado, JOGADOR), trocando o alvo de
-- combate dele (o policial) pelo jogador amigo; a busca ainda o mandava para a LKP do jogador.
-- Tag de ator (mesmo padrão do MafiaCivilianCombat), não global de outro mod.
local function isGangMember(actor)
    local ok, r = pcall(function()
        return actor:ActorHasTag(FName("MafiaAlliesMember")) or actor:ActorHasTag(FName("MafiaAllies"))
    end)
    return ok and r == true
end

-- Ator de evento do MafiaEvents (tag de ator "MFR_Event", hostis e vítimas): o evento dirige
-- o alvo e a reação dele; a reaquisição daqui não pode sobrescrever isso. Também por tag.
local function isEventActor(actor)
    local ok, r = pcall(function() return actor:ActorHasTag(FName("MFR_Event")) end)
    return ok and r == true
end

local function wantedClass(className)
    if type(className) ~= "string" then return false end
    return className:find("Carabinieri", 1, true) ~= nil
        or className:find("Bandit", 1, true) ~= nil
end

local function isPlayerController(c)
    local pc = GS.GetPlayerController()
    return okObj(pc) and sameObj(c, pc)
end

-- Varredura (2 s): GetAllActorsOfClass na classe base nativa, filtra por nome de classe e
-- revalida tudo. Preserva o registro por endereço (contato/LKP/throttles sobrevivem à
-- varredura); registros de atores que saíram da lista são descartados.
local function scanAgents()
    local world, gs = GS.GetWorld(), GS.GetGameplayStatics()
    if not okObj(world) or not okObj(gs) then
        S.agents, S.records = {}, {}
        return
    end
    local base = cdo(NPC_BASE_PATH)
    if not base then return end
    local out = {}
    local ok = pcall(function() gs:GetAllActorsOfClass(world, base, out) end)
    if not ok then
        S.agents, S.records = {}, {}
        return
    end
    local agents, records = {}, {}
    for _, e in ipairs(out) do
        if #agents >= CONFIG.MAX_AGENTS then break end
        local actor = (type(e) == "userdata" and e.get) and e:get() or e
        if alive(actor) and charAlive(actor) then
            local cname = classOf(actor)
            if wantedClass(cname) and not isProtected(actor, cname) and not isGangMember(actor)
                and not isEventActor(actor) then
                local c = controllerOf(actor)
                if c and not isPlayerController(c) then
                    local addr = addrOf(actor)
                    if addr then
                        local rec = S.records[addr]
                        local actorName = nameOf(actor)
                        -- Endereço reciclado por outro ator: não herda contato/LKP/facção.
                        if rec and (actorName == nil or rec.name ~= actorName) then
                            rec = nil
                        end
                        if not rec then
                            rec = {
                                addr = addr,
                                name = actorName,
                                searchIndex = 0,
                                lastContactAt = -math.huge,
                                lastReacquireAt = -math.huge,
                                lastOrderAt = -math.huge,
                                awareTried = false,
                            }
                        end
                        rec.name = actorName
                        rec.char = actor
                        rec.ctrl = c
                        rec.className = cname
                        rec.slot = rec.slot or (#agents + 1)
                        records[addr] = rec
                        agents[#agents + 1] = rec
                    end
                end
            end
        end
    end
    S.agents, S.records = agents, records
    dbg(string.format("scan: %d agente(s) Carabinieri/Bandit", #agents))
end

---------------------------------------------------------------------------
-- Tiro ouvido (evento MFR shots_fired {location, shooter, byPlayer})
-- O callback do barramento NÃO toca em UObject: só copia números/tabela e enfileira.
-- O tick processa a fila; a validação do atirador acontece lá.
---------------------------------------------------------------------------
local function onShot(data)
    if not S.enabled or type(data) ~= "table" then return end
    local loc = data.location
    if loc == nil then return end
    local x, y, z = nil, nil, nil
    pcall(function()
        x, y, z = loc.X, loc.Y, loc.Z
    end)
    x, y, z = tonumber(x), tonumber(y), tonumber(z)
    if not (x and y and z) then return end
    local byPlayer = data.byPlayer
    if byPlayer == nil then byPlayer = true end -- emissor antigo: o MCC só emitia tiro do jogador
    S.pendingShots[#S.pendingShots + 1] = {
        loc = vec(x, y, z),
        at = nil,                    -- preenchido no tick (tempo de jogo, sem tocar no jogo aqui)
        byPlayer = byPlayer == true,
        shooter = data.shooter,      -- revalidado no tick antes de qualquer uso
    }
    if #S.pendingShots > 8 then table.remove(S.pendingShots, 1) end
end

-- Ruído nativo opcional (UAISense_Hearing:ReportNoiseEvent). Não verificado neste jogo:
-- pcall + log único de falha. NÃO mexe no nível de procurado; só alimenta a audição da IA.
local function reportNativeNoise(world, shot)
    if not okObj(world) then return end
    local sense = cdo("/Script/AIModule.Default__Sense_Hearing")
    if not sense then return end
    local shooter = nil
    if alive(shot.shooter) then shooter = shot.shooter end
    local ok, err = pcall(function()
        sense:ReportNoiseEvent(world, vec(shot.loc.X, shot.loc.Y, shot.loc.Z), 1.0, shooter, 0.0,
            FName("Mod.Gunshot"))
    end)
    if not ok and not S.noiseLogDone then
        S.noiseLogDone = true
        log("ReportNoiseEvent indisponível: " .. tostring(err))
    end
end

-- Processa a fila de tiros: guarda o horário, alimenta o portão de contato do jogador e,
-- para cada agente dentro do raio e diferente do atirador, aponta a LKP para o tiro. Se o
-- agente está parado, investiga o local (mesmo MoveToLocation da busca). Isso NÃO dá ciência
-- do jogador nem hostilidade: só um ponto de interesse para o NPC olhar.
local function processShots(t, world)
    if #S.pendingShots == 0 then return end
    for _, shot in ipairs(S.pendingShots) do
        shot.at = t
        if shot.byPlayer then
            S.lastPlayerShotAt = t
            S.lastPlayerShotLoc = vec(shot.loc.X, shot.loc.Y, shot.loc.Z)
        end
        if CONFIG.Hearing then
            if CONFIG.NativeNoise then reportNativeNoise(world, shot) end
            local shooterAddr = nil
            if alive(shot.shooter) then shooterAddr = addrOf(shot.shooter) end
            for _, rec in ipairs(S.agents) do
                pcall(function()
                    local ch = rec.char
                    if not alive(ch) or not charAlive(ch) then return end
                    if shooterAddr ~= nil and rec.addr == shooterAddr then return end -- não investiga o próprio tiro
                    local charLoc = locationOf(ch)
                    if not charLoc then return end
                    -- Só quem já engajou o jogador reage ao som; NPC calmo/missão não pode ser
                    -- desviado da IA nativa por um tiro qualquer (portão de contato).
                    if t - (rec.lastContactAt or -math.huge) > CONFIG.CONTACT_MEMORY_SEC then return end
                    if dist3(charLoc, shot.loc) > CONFIG.HEARING_RADIUS_CM then return end
                    rec.lkp = vec(shot.loc.X, shot.loc.Y, shot.loc.Z)
                    rec.heardAt = t
                    local c = controllerOf(ch)
                    if not c then return end
                    rec.ctrl = c
                    local idle = false
                    pcall(function() idle = c:GetMoveStatus() == 0 end)
                    local sinceOrder = t - (rec.lastOrderAt or -math.huge)
                    if idle and sinceOrder >= CONFIG.SEARCH_ORDER_INTERVAL then
                        rec.lastOrderAt = t
                        pcall(function()
                            c:MoveToLocation(vec(shot.loc.X, shot.loc.Y, shot.loc.Z),
                                CONFIG.MoveAcceptance, false, true, true, false, nil, false)
                        end)
                        dbg("tiro ouvido: " .. tostring(rec.className) .. " -> investigar")
                    end
                end)
            end
        end
    end
    S.pendingShots = {}
end

---------------------------------------------------------------------------
-- Ponto de busca em volta da última posição conhecida (LKP)
---------------------------------------------------------------------------
local function searchLkp(rec, player)
    if CONFIG.NativeLkp then
        local lib = cdo("/Script/H13AIPerceptionAndAwareness.Default__H13AIPerceptionAndAwarenessLibrary")
        if lib and alive(rec.ctrl) then
            local ok, v = pcall(function() return lib:GetLastKnownPositionLocation(rec.ctrl, player) end)
            if ok and v ~= nil then
                local x, y, z = nil, nil, nil
                pcall(function()
                    x, y, z = v.X, v.Y, v.Z
                end)
                x, y, z = tonumber(x), tonumber(y), tonumber(z)
                if x and y and z then return vec(x, y, z) end
            end
        end
    end
    return rec.lkp
end

-- Próximo ponto de busca: círculo de SEARCH_RADIUS..SEARCH_RADIUS_MAX em volta da LKP.
-- O ângulo vem do índice por agente (ângulo áureo) para os pontos não se repetirem.
local function searchDest(rec, lkp)
    local idx = (rec.searchIndex or 0) + 1
    rec.searchIndex = idx
    local angle = idx * CONFIG.SEARCH_ANGLE_STEP + (rec.slot or 0) * 0.7
    local span = CONFIG.SEARCH_RADIUS_MAX - CONFIG.SEARCH_RADIUS
    local radius = clamp(CONFIG.SEARCH_RADIUS + (idx % 5) * (span / 4),
        CONFIG.SEARCH_RADIUS, CONFIG.SEARCH_RADIUS_MAX)
    return vec(lkp.X + math.cos(angle) * radius, lkp.Y + math.sin(angle) * radius, lkp.Z)
end

---------------------------------------------------------------------------
-- Ciclo de um agente
---------------------------------------------------------------------------
local function processAgent(rec, player, playerLoc, crouched, t)
    local ch = rec.char
    if not alive(ch) or not charAlive(ch) then return end
    local c = controllerOf(ch)
    if not c then return end
    rec.ctrl = c
    local charLoc = locationOf(ch)
    if not charLoc then return end

    -- A) Contato: percepção nativa agora, consciência nativa > limiar ou tiro do jogador
    -- recente com linha de visão. O tiro cobre o caso em que o agachado some da percepção.
    local perceived = perceivesPlayer(rec, player)
    local aware = awarenessScore(rec, player)
    local shotContact = false
    if S.lastPlayerShotAt then
        local sinceShot = t - S.lastPlayerShotAt
        if sinceShot >= 0 and sinceShot <= CONFIG.ShotContactSec
            and dist3(charLoc, playerLoc) <= CONFIG.ShotContactRadiusCm then
            shotContact = lineOfSight(c, player)
        end
    end
    local contacted = perceived or aware > CONFIG.AwarenessMin or shotContact
    if contacted then
        rec.lastContactAt = t
        rec.lkp = vec(playerLoc.X, playerLoc.Y, playerLoc.Z)
        if perceived then rec.lastPerceivedAt = t end
    end

    local age = t - (rec.lastContactAt or -math.huge)
    if age > CONFIG.CONTACT_MEMORY_SEC then return end  -- (B) sem contato recente, não age

    -- C) Reaquisição: o NPC já engajou, mas não está percebendo o jogador agora. Se ele
    -- está perto e à vista, devolve a ciência nativa do alvo. bAllowAwarenessDecay = true
    -- para a IA nativa poder acalmar de novo quando o jogador realmente sumir.
    if CONFIG.CrouchReacquire and not perceived
        and (t - (rec.lastReacquireAt or -math.huge)) >= CONFIG.REACQUIRE_INTERVAL then
        local d = dist3(charLoc, playerLoc)
        if d <= CONFIG.SIGHT_RADIUS_CM then
            local dot = fovDot(ch, charLoc, playerLoc)
            local close = d <= CONFIG.CLOSE_RADIUS_CM
                and ((dot ~= nil and dot >= 0) or d <= CONFIG.CloseNoFovRadiusCm)
            local sight = dot ~= nil and dot >= CONFIG.FOV_SIGHT_COS
            if (close or sight) and lineOfSight(c, player) then
                rec.lastReacquireAt = t
                local lib = aiLib()
                local ok = false
                if lib then
                    ok = pcall(function()
                        lib:SetAgentToFullyAwareForTarget(ch, player, {}, true, false)
                    end)
                end
                if ok then
                    dbg(string.format("reaquire: %s (%s) -> aware",
                        tostring(rec.className), crouched and "agachado" or "em pe"))
                else
                    dbg("reaquire falhou: " .. tostring(rec.className))
                end
            end
        end
    end

    -- D) Busca após perder a vista: 2..SEARCH_TIMEOUT (35 s) sem contato, sem outro hostil
    -- percebido e com a IA parada (ou há mais de SEARCH_IDLE_FORCE_SEC sem ordem nossa). Uma
    -- ordem a cada SEARCH_ORDER_INTERVAL (3,5 s). O destino é a LKP guardada (ou a nativa).
    if CONFIG.Search and age >= CONFIG.SEARCH_AFTER_SEC and age <= CONFIG.SEARCH_TIMEOUT
        and not perceived then
        if not perceivesOtherHostile(rec, player) then
            local idle = false
            pcall(function() idle = c:GetMoveStatus() == 0 end)
            local sinceOrder = t - (rec.lastOrderAt or -math.huge)
            if (idle or sinceOrder > CONFIG.SEARCH_IDLE_FORCE_SEC)
                and sinceOrder >= CONFIG.SEARCH_ORDER_INTERVAL then
                local lkp = searchLkp(rec, player)
                if lkp then
                    local dest = searchDest(rec, lkp)
                    rec.lastOrderAt = t
                    pcall(function()
                        c:MoveToLocation(dest, CONFIG.MoveAcceptance, false, true, true, false, nil, false)
                    end)
                    dbg("busca: " .. tostring(rec.className) .. " -> ultima posicao")
                end
            end
        end
    end
end

---------------------------------------------------------------------------
-- Tick e estado
---------------------------------------------------------------------------
local function Tick()
    if not S.enabled then return end
    local world = GS.GetWorld()
    local gs = GS.GetGameplayStatics()
    if not okObj(world) or not okObj(gs) then return end
    -- Jogo pausado (menu/foco perdido): a IA nativa também está parada; não emite ordens.
    local paused = false
    pcall(function() paused = gs:IsGamePaused(world) == true end)
    if paused then return end
    local player = GS.GetPlayer()
    if not alive(player) then return end
    local playerLoc = locationOf(player)
    if not playerLoc then return end
    local t = now()

    -- Troca de mapa: esquece tudo sem tocar nos atores (a engine já destruiu).
    local wa = addrOf(world)
    if S.worldAddr ~= nil and S.worldAddr ~= wa then
        S.agents, S.records, S.pendingShots = {}, {}, {}
        S.lastScanAt, S.lastPlayerShotAt = nil, nil
        dbg("troca de mundo: estado limpo")
    end
    S.worldAddr = wa

    -- Varredura periódica (a lista de atores é a única leitura "cara" do tick).
    if not S.lastScanAt or (t - S.lastScanAt) * 1000 >= CONFIG.ScanIntervalMs then
        S.lastScanAt = t
        scanAgents()
    end

    -- Tiros primeiro: o portão de contato deste tick já enxerga o tiro do jogador e a
    -- audição aponta a LKP antes da busca.
    processShots(t, world)

    local crouched = isCrouched(player)
    for _, rec in ipairs(S.agents) do
        local ok, err = pcall(processAgent, rec, player, playerLoc, crouched, t)
        if not ok then dbg("erro no agente: " .. tostring(err)) end
    end
end

local function safeTick()
    local ok, err = pcall(Tick)
    if not ok then log("ERRO no tick: " .. tostring(err)) end
end

local function setEnabled(v)
    v = v == true
    if S.enabled == v then return end
    S.enabled = v
    if not v then
        S.agents, S.records, S.pendingShots = {}, {}, {}
        S.lastScanAt = nil
        S.lastPlayerShotAt = nil
    end
    log(v and "ligado" or "desligado")
end

local function setCrouchReacquire(v)
    CONFIG.CrouchReacquire = v == true
    log("reagir ao agachado: " .. (CONFIG.CrouchReacquire and "ligado" or "desligado"))
end

local function setSearch(v)
    CONFIG.Search = v == true
    log("procurar ao perder de vista: " .. (CONFIG.Search and "ligado" or "desligado"))
end

local function setHearing(v)
    CONFIG.Hearing = v == true
    log("investigar tiros: " .. (CONFIG.Hearing and "ligado" or "desligado"))
end

local function setDebug(v)
    CONFIG.Debug = v == true
    log("logs de depuração: " .. (CONFIG.Debug and "ligado" or "desligado"))
end

local function Agents()
    local t = now()
    local out = {}
    for _, rec in ipairs(S.agents) do
        out[#out + 1] = {
            class = rec.className,
            address = rec.addr,
            slot = rec.slot,
            contactAge = rec.lastContactAt and (t - rec.lastContactAt) or nil,
            heardAge = rec.heardAt and (t - rec.heardAt) or nil,
            lastOrderAge = rec.lastOrderAt and (t - rec.lastOrderAt) or nil,
            lkp = rec.lkp and vec(rec.lkp.X, rec.lkp.Y, rec.lkp.Z) or nil,
        }
    end
    return out
end

local function Status()
    local t = now()
    return {
        enabled = S.enabled,
        crouchReacquire = CONFIG.CrouchReacquire,
        search = CONFIG.Search,
        hearing = CONFIG.Hearing,
        debug = CONFIG.Debug,
        nativeNoise = CONFIG.NativeNoise,
        nativeLkp = CONFIG.NativeLkp,
        agents = #S.agents,
        lastScanAge = S.lastScanAt and (t - S.lastScanAt) or nil,
        lastPlayerShotAge = S.lastPlayerShotAt and (t - S.lastPlayerShotAt) or nil,
        pendingShots = #S.pendingShots,
        detail = Agents(),
    }
end

-- Leitura do config.ini (seção "ai"). Sem MFR (módulo avulso), usa os padrões do CONFIG.
local function readSetting(key, default)
    local bus = rawget(_G, "MFR")
    if type(bus) == "table" and type(bus.getSetting) == "function" then
        local ok, v = pcall(bus.getSetting, CONFIG.ModuleId, key, default)
        if ok and type(v) == type(default) then return v end
    end
    return default
end

-- Números de ajuste fino (opcionais, config.ini seção "ai"); valor inválido mantém o padrão.
local function readNumber(key, default)
    local v = readSetting(key, default)
    if type(v) == "number" and v > 0 then return v end
    return default
end

S.enabled = readSetting("enabled", CONFIG.StartEnabled)
CONFIG.CrouchReacquire = readSetting("crouch_reacquire", CONFIG.CrouchReacquire)
CONFIG.Search = readSetting("search", CONFIG.Search)
CONFIG.Hearing = readSetting("hearing", CONFIG.Hearing)
CONFIG.Debug = readSetting("debug", CONFIG.Debug)
CONFIG.CONTACT_MEMORY_SEC = readNumber("contact_memory", CONFIG.CONTACT_MEMORY_SEC)
CONFIG.REACQUIRE_INTERVAL = readNumber("reacquire_interval", CONFIG.REACQUIRE_INTERVAL)
CONFIG.CLOSE_RADIUS_CM = readNumber("close_radius", CONFIG.CLOSE_RADIUS_CM)
CONFIG.SIGHT_RADIUS_CM = readNumber("sight_radius", CONFIG.SIGHT_RADIUS_CM)
CONFIG.SEARCH_TIMEOUT = readNumber("search_timeout", CONFIG.SEARCH_TIMEOUT)
CONFIG.SEARCH_ORDER_INTERVAL = readNumber("search_order_interval", CONFIG.SEARCH_ORDER_INTERVAL)
CONFIG.SEARCH_IDLE_FORCE_SEC = readNumber("search_idle_force", CONFIG.SEARCH_IDLE_FORCE_SEC)
CONFIG.HEARING_RADIUS_CM = readNumber("hearing_radius", CONFIG.HEARING_RADIUS_CM)

-- API pública (para a ponte de teste e para o MafiaFreeRide).
_G.MafiaAI = {
    State = S,
    Config = CONFIG,
    Tick = Tick,
    Status = Status,
    Agents = Agents,
    SetEnabled = setEnabled,
    SetCrouchReacquire = setCrouchReacquire,
    SetSearch = setSearch,
    SetHearing = setHearing,
    SetDebug = setDebug,
    Shutdown = function() setEnabled(false) end,
    Scan = function() scanAgents() return #S.agents end,
}

-- Barramento MFR: uma inscrição por dono; recarregar o módulo substitui a anterior.
do
    local bus = rawget(_G, "MFR")
    if type(bus) == "table" and type(bus.on) == "function" then
        bus.on("shots_fired", "MafiaAI", onShot)
    end
end

-- Menu F12 (MafiaFreeRide). A mudança de opção vale no próximo tick (<= 500 ms).
do
    local bus = rawget(_G, "MFR")
    if type(bus) == "table" and type(bus.registerModule) == "function"
        and not _G.MAFIAAI_TEST_MODE and not S.menuRegistered then
        S.menuRegistered = true
        bus.registerModule({
            id = CONFIG.ModuleId,
            name = T("IA mais esperta", "Smarter AI"),
            isEnabled = function() return S.enabled == true end,
            setEnabled = setEnabled,
            options = {
                {
                    id = "crouch_reacquire", name = T("Reagir ao jogador agachado", "React to crouching player"), kind = "bool",
                    get = function() return CONFIG.CrouchReacquire == true end,
                    set = function(v) setCrouchReacquire(v) end,
                },
                {
                    id = "search", name = T("Procurar após perder de vista", "Search after losing sight"), kind = "bool",
                    get = function() return CONFIG.Search == true end,
                    set = function(v) setSearch(v) end,
                },
                {
                    id = "hearing", name = T("Investigar tiros", "Investigate gunshots"), kind = "bool",
                    get = function() return CONFIG.Hearing == true end,
                    set = function(v) setHearing(v) end,
                },
                {
                    id = "debug", name = T("Logs de depuração", "Debug logs"), kind = "bool",
                    get = function() return CONFIG.Debug == true end,
                    set = function(v) setDebug(v) end,
                },
            },
        })
    end
end

-- Loop próprio com cancelamento por geração (recarga por dofile cancela o anterior).
if not _G.MAFIAAI_TEST_MODE then
    if _G.MAFIAAI_loop then pcall(CancelDelayedAction, _G.MAFIAAI_loop) end
    local gen = {}
    _G.MAFIAAI_loopGen = gen
    local handle
    handle = LoopInGameThreadWithDelay(CONFIG.UpdateIntervalMs, function()
        if _G.MAFIAAI_loopGen ~= gen then
            if handle then pcall(CancelDelayedAction, handle) end
            return true
        end
        safeTick()
        return false
    end)
    _G.MAFIAAI_loop = handle
end

log("carregado (" .. (S.enabled and "ligado" or "desligado") .. "; menu F12)"
    .. (_G.MAFIAAI_TEST_MODE and " (modo de teste: sem loop)" or ""))
