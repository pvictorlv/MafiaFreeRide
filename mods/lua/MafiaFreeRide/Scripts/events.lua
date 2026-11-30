-- GERADO por scripts/build-freeride.ps1 a partir de mods/lua/MafiaEvents/Scripts/main.lua. Não editar.
-- MafiaEvents: eventos aleatórios de rua no Free Ride (estilo GTA V/VI). Design: notes/events.md.
--
--   EMBOSCADA a pé (ambush_foot) e de carro (ambush_car): bandidos (spawners Bandit do jogo) vêm
--     atrás do jogador. Aviso com carência (AmbushGraceSec) antes de abrirem fogo; atirar neles
--     ou chegar perto encurta a carência. Matar todos = carteira do líder; sumir = "despistou".
--   ROUBO na rua (rob_street) e na loja (rob_shop): ladrão + vítima de mãos para cima. O
--     jogador se aproxima: o ladrão foge (RobFleeChance) ou briga. Ladrão morto = "E Pegar" no
--     corpo; "E Devolver" perto da vítima (recompensa) ou ficar com o dinheiro (> 40 m).
--   BRIGA de rua (fight): dois civis trocam socos roteirizados (montagens + HP simulado) com
--     uma roda de curiosos. Assistir até o fim, apartar ("E Apartar", gorjeta) ou espantar.
--   PEDIDO DE AJUDA: um civil vem até o jogador ("E Ouvir"). help_shop: tirar dois capangas
--     de uma loja; help_escort: escoltar até um destino (seguidores no meio do caminho);
--     help_trap: escolta que é armadilha (TrapChance, nunca duas seguidas).
--
-- Diretor: 1 evento por vez, só no Free Ride (sem missão, trabalho, cinemática, pausa, menu,
-- procurado, combate recente), espaçado por MinGapSec..MaxGapSec, antirrepetição de tipo,
-- variante e local. Toda decisão sai no log com [events] debug = 1.
--
-- Regras de memória (notes/AGENT_BRIEF.md): NENHUM UObject é guardado entre ticks. Cada evento
-- tem uma tag própria (MFR_Event_<nonce><n>); os atores dele são reencontrados no tick por
-- GetAllActorsWithTag e casados por endereço. Ouvintes do barramento só copiam números e
-- endereços. Classes e montagens /Game são carregadas UMA vez (fora do tick) e fixadas.
--
-- Tags de ator: todos "MFR_Event" + "MFR_Event_<id>"; hostis também "MFR_EventHostile";
-- vítimas/clientes "MFR_EventVictim" + "MFR_Scripted" (o MCC não aplica a reação dele).
--
-- API _G.MafiaEvents: Force(variant), Status(), End(reason), Cleanup(reason),
-- SelfDefenseActive(), IsEventActor(actor), Shops(), ClaimsInteract(), Tick(), OnKey(name),
-- SetEnabled(v), IsEnabled(), Logic, CONFIG, State.
-- Emitidos: event_started {variant}, event_finished {variant, outcome, pay}.
-- Ouvidos: shots_fired, civilian_killed, civilian_threatened, vehicle_sold, job_completed.
-- Teste pela ponte: _G.MAFIAEVENTS_TEST_MODE = true antes do dofile (sem tecla nem loop; Tick()
-- manual). Testes puros: _G.MAFIAEVENTS_LOGIC_ONLY = true; dofile devolve { Logic, CONFIG }.

---------------------------------------------------------------------------
-- Configuração ([events] do config.ini sobrepõe: chave = snake_case, ex.: MinGapSec ->
-- min_gap_sec). Distâncias em cm (como as chaves do ini), tempos em s.
---------------------------------------------------------------------------
local CONFIG = {
    ModuleId = "events",
    Enabled = true,
    Debug = 0,                       -- 1 = uma linha de log por decisão do diretor
    TickMs = 250,                    -- tick do evento ativo
    DirectorSec = 5,                 -- verificação do diretor

    -- Ritmo
    MinGapSec = 240, MaxGapSec = 420,
    BaseChance = 0.05, Ramp = 0.04,  -- p = BaseChance + Ramp * (t - MinGap) / 60
    FirstEventDelaySec = 120,
    CombatQuietSec = 30,             -- sem tiro/morte por perto nesse tempo
    CombatNoticeRadius = 6000,       -- tiro de NPC a menos disso conta como combate

    -- Tipos
    EnableAmbush = true, EnableRobbery = true, EnableFight = true, EnableHelp = true,
    WeightAmbush = 20, WeightRobbery = 30, WeightFight = 25, WeightHelp = 25,
    NightAmbushMult = 1.5, NightStart = 20, NightEnd = 5,
    FightDayStart = 8, FightDayEnd = 23,
    RobberyMaxKmh = 30, HelpMaxKmh = 3,
    AmbushBiasMult = 2.0, AmbushBiasSec = 60,  -- depois de vender carro / receber trabalho
    AmbushFailMult = 0.5,            -- evento falho/ignorado: emboscada pesa metade na próxima
    VariantMemory = 3,               -- variante não repete entre as últimas N

    -- Locais
    SpawnMin = 4000, SpawnMax = 8000,
    SpawnAttempts = 12, ViewDotMax = 0.25, SpawnMaxDz = 600, -- 12 = leque de 30° até a volta inteira (ruas estreitas: só 6 falhava, 2026-11-29)
    NavExtent = { X = 500, Y = 500, Z = 1000 }, NavSnapMax = 400, SpawnZOffset = 100,
    SiteMemoryCount = 3, SiteRadius = 20000, SiteMemorySec = 600,

    -- Abandono / fuga / limpeza
    AbandonDist = 12000, AbandonSec = 15,
    EscapeDist = 12000, EscapeSec = 10,
    DespawnAfterSec = 30, DespawnForceSec = 120, DespawnForceDist = 6000,
    LeftoverMaxSec = 240,
    SpawnTimeoutSec = 10,
    SelfDefenseTailSec = 10,

    -- Ameaça
    ThreatMax = 3, ThreatStepEvents = 3, ThreatDecaySec = 1200,
    MaxHostiles = 4,

    -- Recompensas (D) e multiplicador
    RewardMult = 1.0,
    RewardAmbush = { 40, 90 }, RewardRobReturn = { 30, 60 }, RewardRobKeep = { 60, 140 },
    RewardFightTip = { 10, 25 }, RewardShop = { 60, 120 }, RewardEscort = { 50, 100 },

    -- Emboscada
    AmbushGraceSec = 4, AmbushWarnDist = 2500, AmbushProvokeDist = 3000, AmbushCloseDist = 900,
    AmbushSpawnMin = 5000, AmbushSpawnMax = 7000,
    CarTrailMin = 6000, CarTrailMax = 14000, CarStopDist = 1800, CarDriveTimeoutSec = 45,
    CarSpeedLimit = 1400, CarDismountTimeoutSec = 4, CarStoppedKmh = 2,
    CrumbStep = 500, CrumbMax = 80,

    -- Roubo
    RobNoticeDist = 6000, RobTriggerDist = 800, RobFleeChance = 0.7, RobIgnoreSec = 45,
    RobEscapeDist = 10000, RobEscapeSec = 60, RobLootRadius = 250, RobReturnRadius = 350,
    RobKeepDist = 4000, RobCarryMaxSec = 180, RobLootExpireSec = 90,

    -- Briga
    FightDurationMin = 40, FightDurationMax = 70, FightNoticeDist = 4000, FightBreakDist = 300,
    FightHitMin = 1.2, FightHitMax = 2.0, FightDamageMin = 8, FightDamageMax = 18,
    FightReactDelay = 0.35, FightCrowdMin = 2, FightCrowdMax = 4, FightCrowdRadius = 500,
    FightTipChance = 1.0,

    -- Ajuda
    HelpSpawnMin = 3000, HelpSpawnMax = 5000, HelpAskDist = 400, HelpAskSec = 20,
    HelpApproachSec = 60, HelpShopMin = 5000, HelpShopMax = 7000, HelpShopEngageDist = 1500,
    HelpShopClearDist = 8000, EscortMin = 15000, EscortMax = 25000, EscortArriveDist = 1200,
    EscortFollowDist = 300, EscortRunDist = 600, EscortRunSpeed = 480, EscortWalkSpeed = 200,
    EscortGraceSec = 3, TrapChance = 0.15, TrapCooldownSec = 1200,
    TrapHostiles = 3,

    MoveOrderSec = 1.0,              -- MoveToLocation por ator no máximo a cada N s
    NativeDestination = true,        -- marcador 3D + GPS nativos no local/destino (MafiaUI.SetDestination)

    -- Alcance (teste ao vivo 2026-11-29: jogador dentro de casa, NPCs sem caminho até ele)
    RequireReachable = true,         -- diretor: o ponto de spawn precisa de caminho no navmesh até o jogador
    PlayerNavMaxDz = 200,            -- jogador a mais disso (cm) do navmesh projetado = fora (sem evento)
    StuckSec = 15, StuckProgress = 200, StuckMinDist = 1500, -- NPC que não se aproxima: inalcançável
    AmbushApproachMaxSec = 90,       -- emboscada que não chega: termina calada (nunca avisa de longe)
    HelpAskGiveUpDist = 5000,        -- pedido de ajuda: jogador se afasta mais que isso = ignorado

    -- Vozes (Wwise, AkAudioEvent do DIALOG_SYSTEMIC). [events] voices = true/false (F12).
    Voices = true,
    VoiceNpcGapSec = 2.5,            -- mínimo entre falas do mesmo NPC (e nunca sobrepostas)
    VoiceGlobalGapSec = 0.8,         -- no máximo uma fala do mod a cada N s
    VoiceTauntSec = 6,               -- provocação na briga a cada ~N s sem fala
    -- Gritos repetidos (F12 "Gritos das vítimas"): vítima do roubo, quem pede ajuda, lojista
    -- ameaçado e quem é perseguido na escolta gritam enquanto a situação dura; a vítima chora se
    -- o ladrão foge. Só com o jogador a até ShoutHearDist. Intervalos em s ({mín, máx}).
    VictimShouts = true,
    ShoutHearDist = 6000,            -- cm (60 m)
    ShoutVictimSec = { 3, 5 },       -- vítima de roubo / lojista sob ameaça
    ShoutPleaSec = { 6, 9 },         -- pedido de ajuda (aproximando / esperando resposta)
    ShoutPanicSec = { 4, 6 },        -- perseguida na escolta / lojista durante o tiroteio
    ToastSec = 4,

    -- Spawners (caminho completo do objeto _C). Bandit e Townsfolk Regular verificados ao vivo.
    Spawners = {
        pistolero = "/Game/Nero/Core/Spawners/Characters/Bandits/BP_Spawner_Char_Bandit_Pistolero.BP_Spawner_Char_Bandit_Pistolero_C",
        longgunner = "/Game/Nero/Core/Spawners/Characters/Bandits/BP_Spawner_Char_Bandit_Longgunner.BP_Spawner_Char_Bandit_Longgunner_C",
        shotgunner = "/Game/Nero/Core/Spawners/Characters/Bandits/BP_Spawner_Char_Bandit_Shotgunner.BP_Spawner_Char_Bandit_Shotgunner_C",
        civ_male = "/Game/Nero/Core/Spawners/Characters/Civilian/Townsfolk/BP_Spawner_Char_Civ_Townsfolk_Regular_Male.BP_Spawner_Char_Civ_Townsfolk_Regular_Male_C",
        civ_female = "/Game/Nero/Core/Spawners/Characters/Civilian/Townsfolk/BP_Spawner_Char_Civ_Townsfolk_Regular_Female.BP_Spawner_Char_Civ_Townsfolk_Regular_Female_C",
        -- Comerciante: usado pelo MafiaPedestrians; reserva = civ_male.
        civ_merchant = "/Game/Nero/Core/Spawners/Characters/Civilian/Townsfolk/BP_Spawner_Char_Civ_Townsfolk_Merchant_Male.BP_Spawner_Char_Civ_Townsfolk_Merchant_Male_C",
        car = "/Game/Nero/Core/Spawners/Vehicles/BP_Spawner_Vehicle_EckhartSolitaire.BP_Spawner_Vehicle_EckhartSolitaire_C",
    },
    -- Montagens: listas em ordem de preferência; todas existem em extracted/filelists/ALL_assets.txt.
    -- A primeira que carregar e for UAnimMontage vale; nenhuma = o recurso segue sem animação.
    Montages = {
        handsUp = {
            "/Game/Nero/Anims/Script/Chapter/Montages/DLC02/GamblersThreatened/AM_Sc_Ch_DLC02_GamblersThreatened_StandHandsUp_01_Scared.AM_Sc_Ch_DLC02_GamblersThreatened_StandHandsUp_01_Scared",
            "/Game/Nero/Anims/Script/Chapter/Montages/DLC02/GamblersThreatened/AM_Sc_Ch_DLC02_GamblersThreatened_StandHandsUp_01_Idle.AM_Sc_Ch_DLC02_GamblersThreatened_StandHandsUp_01_Idle",
        },
        punch = {
            "/Game/Nero/Anims/Game/Male/Hero/NW/AM_hero_nw_combat_melee_fist.AM_hero_nw_combat_melee_fist",
            "/Game/Nero/Anims/Game/Male/Enemy/Knife/AM_melee_fist_perfectdodge_followup.AM_melee_fist_perfectdodge_followup",
            "/Game/Nero/Anims/Game/Male/Hero/NW/AM_hero_nw_alert_melee_attack.AM_hero_nw_alert_melee_attack",
        },
        hit = {
            "/Game/Nero/Anims/Game/Male/Shared/Hitreacts/AM_shared_1h_alert_hit_light_f_head_01.AM_shared_1h_alert_hit_light_f_head_01",
            "/Game/Nero/Anims/Game/Male/Shared/Hitreacts/AM_shared_1h_alert_hit_light_f_chest_01.AM_shared_1h_alert_hit_light_f_chest_01",
            "/Game/Nero/Anims/Game/Male/Shared/HitReacts/AM_shared_1h_alert_hit_heavy_f_chest_01.AM_shared_1h_alert_hit_heavy_f_chest_01",
        },
        heavy = {
            "/Game/Nero/Anims/Game/Male/Shared/HitReacts/AM_shared_1h_alert_hit_heavy_f_chest_01.AM_shared_1h_alert_hit_heavy_f_chest_01",
        },
        knockdown = {
            "/Game/Nero/Anims/Civilians/Reactions/AM_Civ_Male_Calm_React_Knockdown_F.AM_Civ_Male_Calm_React_Knockdown_F",
            "/Game/Nero/Anims/Civilians/Reactions/AM_Civ_Male_Calm_React_Knockdown_B.AM_Civ_Male_Calm_React_Knockdown_B",
            "/Game/Nero/Anims/Game/Male/Shared/HitReacts/AM_shared_1h_alert_hit_heavy_f_chest_01.AM_shared_1h_alert_hit_heavy_f_chest_01",
        },
        callHelp = {   -- feminina; homem pede sem gesto
            "/Game/Nero/Anims/Script/Chapter/Montages/Ch_15/FemCallHelp/AM_FemCallHelp.AM_FemCallHelp",
        },
    },
    -- Falas: caminho = Root .. cat .. "/" .. voz .. "_" .. cat .. "_" .. take (pacote.objeto).
    -- Vozes por tipo de NPC (a do NPC é fixa no evento inteiro); beats -> categoria + takes.
    -- Todas as combinações existem em extracted/filelists/ALL_assets.txt (conferido).
    VoiceLines = {
        Root = "/Game/Nero/WwiseAudio/Events/Lexicon/DIALOG_SYSTEMIC/",
        Speakers = {
            enemy = { "vo_genericenemy1", "vo_genericenemy2" },
            brute = { "vo_genericbrute1" },
            fighter = { "vo_genericbrute1", "vo_rural_male_1" },
            civ_male = { "vo_town_male_1", "vo_town_male_3" },
            civ_female = { "vo_town_female_1", "vo_town_female_2" },
        },
        Beats = {
            hostile_warn = { cat = "greeting", takes = { "010", "020" }, voices = { "enemy", "brute" } },
            hostile_attack = { cat = "taunting", takes = { "010", "020" }, voices = { "enemy", "brute" } },
            hostile_spot = { cat = "canseetarget", takes = { "010", "020" }, voices = { "enemy", "brute" } },
            hostile_rally = { cat = "rallyingallies", takes = { "010", "020" }, voices = { "enemy", "brute" } },
            fight_taunt = { cat = "duelsnpctauntshort", takes = { "010", "020", "030" }, voices = { "fighter" } },
            fight_exert = { cat = "duelsnpclightattackexert", takes = { "010", "020" }, voices = { "fighter" } },
            fight_exert_heavy = { cat = "duelsnpcheavyattackexert", takes = { "010", "020" }, voices = { "fighter" } },
            fight_hit = { cat = "duelsnpclighthitreact", takes = { "010", "020" }, voices = { "fighter" } },
            fight_hit_heavy = { cat = "duelsnpcheavyhitreact", takes = { "010", "020" }, voices = { "fighter" } },
            civ_panic = { cat = "paniccower", takes = { "010", "020", "030" }, voices = { "civ_male", "civ_female" } },
            -- choro: a categoria é por gênero (wi_crying_m / wi_crying_f), um take por voz
            civ_cry_m = { cat = "wi_crying_m", takes = { "010" }, voices = { "civ_male" } },
            civ_cry_f = { cat = "wi_crying_f", takes = { "010" }, voices = { "civ_female" } },
            civ_curse = { cat = "greetinghostile", takes = { "010", "020" }, voices = { "civ_male", "civ_female" } },
            civ_thanks = { cat = "greetingfriendly", takes = { "010", "020" }, voices = { "civ_male", "civ_female" } },
        },
    },
}

-- Variantes, tipo de cada uma e ordem dos tipos no sorteio.
local VARIANTS = { "ambush_foot", "ambush_car", "rob_street", "rob_shop", "fight", "help_shop", "help_escort", "help_trap" }
local TYPE_OF = {
    ambush_foot = "ambush", ambush_car = "ambush", rob_street = "robbery", rob_shop = "robbery",
    fight = "fight", help_shop = "help", help_escort = "help", help_trap = "help",
}
local TYPE_ORDER = { "ambush", "robbery", "fight", "help" }

---------------------------------------------------------------------------
-- Lógica pura (sem UE): diretor, sorteios, memória de locais, ameaça, recompensas, geometria,
-- máquinas de estado. Testada em tests/events_logic_test.lua.
---------------------------------------------------------------------------
local Logic = {}
do
    local function clamp(x, a, b) if x < a then return a elseif x > b then return b end return x end
    local function round(x) return math.floor(x + 0.5) end
    Logic.clamp, Logic.round = clamp, round
    Logic.VARIANTS, Logic.TYPE_OF, Logic.TYPE_ORDER = VARIANTS, TYPE_OF, TYPE_ORDER

    --- OfferHoldSec -> offer_hold_sec.
    function Logic.snake(k)
        return (k:gsub("(%l)(%u)", "%1_%2"):gsub("(%u)(%u%l)", "%1_%2"):lower())
    end

    -- Fases de cada variante (estado -> evento -> próximo). "done" é terminal; abort e fail
    -- valem em qualquer fase não terminal (acrescentados abaixo).
    Logic.MACHINES = {
        ambush_foot = { initial = "spawning", transitions = {
            spawning = { spawned = "approach" },
            approach = { near = "warn", provoked = "hostile" },
            warn = { grace = "hostile", provoked = "hostile" },
            hostile = { cleared = "done", escaped = "done" },
        } },
        ambush_car = { initial = "spawning", transitions = {
            spawning = { spawned = "boarding" },
            boarding = { seated = "driving", out = "warn" },
            driving = { arrived = "dismount", provoked = "dismount" },
            dismount = { out = "warn" },
            warn = { grace = "hostile", provoked = "hostile" },
            hostile = { cleared = "done", escaped = "done" },
        } },
        robbery = { initial = "spawning", transitions = {
            spawning = { spawned = "robbing" },
            robbing = { noticed = "alert", flee = "fleeing", fight = "fighting", killed = "loot", ignored = "leaving" },
            alert = { flee = "fleeing", fight = "fighting", killed = "loot", ignored = "leaving" },
            fleeing = { killed = "loot", escaped = "done" },
            fighting = { killed = "loot", escaped = "done" },
            loot = { picked = "carrying", expired = "done" },
            carrying = { returned = "done", kept = "done" },
            leaving = { gone = "done" },
        } },
        fight = { initial = "spawning", transitions = {
            spawning = { spawned = "brawling" },
            brawling = { finished = "aftermath", broken = "aftermath", scattered = "aftermath" },
            aftermath = { gone = "done" },
        } },
        help_shop = { initial = "spawning", transitions = {
            spawning = { spawned = "approach" },
            approach = { reached = "asking", ignored = "done" },
            asking = { accepted = "goto", ignored = "done" },
            ["goto"] = { engaged = "clearing" },
            clearing = { cleared = "done" },
        } },
        help_escort = { initial = "spawning", transitions = {
            spawning = { spawned = "approach" },
            approach = { reached = "asking", ignored = "done" },
            asking = { accepted = "escort", ignored = "done" },
            escort = { halfway = "pursued", arrived = "done", died = "done" },
            pursued = { arrived = "done", died = "done" },
        } },
        help_trap = { initial = "spawning", transitions = {
            spawning = { spawned = "approach" },
            approach = { reached = "asking", ignored = "done" },
            asking = { accepted = "escort", ignored = "done" },
            escort = { arrived = "sprung", died = "done" },
            sprung = { grace = "hostile" },
            hostile = { cleared = "done", escaped = "done" },
        } },
    }
    for _, def in pairs(Logic.MACHINES) do
        def.transitions.done = {}
        for st, row in pairs(def.transitions) do
            if st ~= "done" then row.abort = "done"; row.fail = "done" end
        end
    end

    --- Máquina de estado da variante (roubos compartilham a definição "robbery").
    function Logic.machineName(variant)
        if variant == "rob_street" or variant == "rob_shop" then return "robbery" end
        return variant
    end

    --- Cria a máquina da variante no estado inicial.
    function Logic.newMachine(variant)
        local name = Logic.machineName(variant)
        local def = Logic.MACHINES[name]
        assert(def, "variante desconhecida: " .. tostring(variant))
        return { name = name, state = def.initial, since = 0 }
    end

    --- true se o evento é válido na fase atual.
    function Logic.can(m, event)
        local row = Logic.MACHINES[m.name].transitions[m.state]
        return row ~= nil and row[event] ~= nil
    end

    --- Aplica o evento. Devolve ok, de, para. Evento inválido não muda nada.
    function Logic.fire(m, event, now)
        local row = Logic.MACHINES[m.name].transitions[m.state]
        local to = row and row[event]
        if not to then return false, m.state, m.state end
        local from = m.state
        m.state, m.since = to, now or m.since
        return true, from, to
    end

    --- Portões do diretor. ctx: enabled, mission, job, cutscene, paused, menu, alive,
    --- interior, wanted, sinceCombat, active, sinceWorld. Devolve ok, motivo.
    function Logic.canStart(ctx, cfg)
        if not ctx.enabled then return false, "desligado" end
        if ctx.paused then return false, "pausado" end
        if not ctx.alive then return false, "sem jogador" end
        if ctx.mission then return false, "missão" end
        if ctx.job then return false, "trabalho ativo" end
        if ctx.cutscene then return false, "cinemática" end
        if ctx.menu then return false, "menu aberto" end
        if ctx.interior then return false, "interior" end
        if (ctx.wanted or 0) > 0 then return false, "procurado" end
        if ctx.active then return false, "evento ativo" end
        if (ctx.sinceWorld or 0) < cfg.FirstEventDelaySec then return false, "mundo recém-carregado" end
        if (ctx.sinceCombat or math.huge) < cfg.CombatQuietSec then return false, "combate recente" end
        return true, "ok"
    end

    --- Chance de começar nesta verificação, dado o tempo desde o último evento.
    function Logic.startChance(since, cfg)
        if since < cfg.MinGapSec then return 0 end
        if since >= cfg.MaxGapSec then return 1 end
        return clamp(cfg.BaseChance + cfg.Ramp * (since - cfg.MinGapSec) / 60, 0, 1)
    end

    --- Hora (0..24) é noite? Faixa que atravessa a meia-noite.
    function Logic.isNight(hour, cfg)
        if type(hour) ~= "number" then return false end
        local a, b = cfg.NightStart, cfg.NightEnd
        if a > b then return hour >= a or hour < b end
        return hour >= a and hour < b
    end

    --- Pesos por tipo. ctx: hour, onFoot, kmh, lastType, ambushPenalty, ambushBias, enable{}.
    function Logic.typeWeights(ctx, cfg)
        local w = {
            ambush = cfg.EnableAmbush and cfg.WeightAmbush or 0,
            robbery = cfg.EnableRobbery and cfg.WeightRobbery or 0,
            fight = cfg.EnableFight and cfg.WeightFight or 0,
            help = cfg.EnableHelp and cfg.WeightHelp or 0,
        }
        if Logic.isNight(ctx.hour, cfg) then w.ambush = w.ambush * cfg.NightAmbushMult end
        if ctx.ambushBias then w.ambush = w.ambush * cfg.AmbushBiasMult end
        if ctx.ambushPenalty then w.ambush = w.ambush * cfg.AmbushFailMult end
        local kmh = ctx.kmh or 0
        if not ctx.onFoot and kmh >= cfg.RobberyMaxKmh then w.robbery = 0 end
        if not ctx.onFoot and kmh >= cfg.HelpMaxKmh then w.help = 0 end
        if type(ctx.hour) == "number" and (ctx.hour < cfg.FightDayStart or ctx.hour >= cfg.FightDayEnd) then w.fight = 0 end
        if ctx.lastType and w[ctx.lastType] then w[ctx.lastType] = 0 end
        return w
    end

    --- Sorteio ponderado determinístico (r em [0,1)) na ordem dada. nil se tudo pesa 0.
    function Logic.pickWeighted(weights, order, r)
        local total = 0
        for _, k in ipairs(order) do total = total + math.max(0, weights[k] or 0) end
        if total <= 0 then return nil end
        local x = clamp(r or 0, 0, 0.999999) * total
        for _, k in ipairs(order) do
            local wk = math.max(0, weights[k] or 0)
            if wk > 0 then
                x = x - wk
                if x < 0 then return k end
            end
        end
        for i = #order, 1, -1 do if (weights[order[i]] or 0) > 0 then return order[i] end end
        return nil
    end

    --- A variante saiu entre as últimas n do histórico (lista, mais recente no fim)?
    function Logic.recentVariant(history, variant, n)
        local h = history or {}
        for i = #h, math.max(1, #h - n + 1), -1 do
            if h[i] == variant then return true end
        end
        return false
    end

    --- A armadilha pode sair agora? (cooldown e nunca duas seguidas)
    function Logic.trapAllowed(now, lastTrapAt, lastVariant, cfg)
        if lastVariant == "help_trap" then return false end
        if lastTrapAt and now - lastTrapAt < cfg.TrapCooldownSec then return false end
        return true
    end

    --- Variante do tipo. ctx: history, trail (carro possível), now, lastTrapAt. r1/r2 em [0,1).
    function Logic.pickVariant(kind, ctx, cfg, r1, r2)
        local hist = ctx.history or {}
        local last = hist[#hist]
        local opts
        if kind == "ambush" then opts = ctx.trail and { "ambush_foot", "ambush_car" } or { "ambush_foot" }
        elseif kind == "robbery" then opts = { "rob_street", "rob_shop" }
        elseif kind == "fight" then opts = { "fight" }
        elseif kind == "help" then opts = { "help_shop", "help_escort" }
        else return nil end
        local free = {}
        for _, v in ipairs(opts) do
            if not Logic.recentVariant(hist, v, cfg.VariantMemory) then free[#free + 1] = v end
        end
        if #free == 0 then return nil end
        local v = free[math.floor(clamp(r1 or 0, 0, 0.999999) * #free) + 1]
        if kind == "help" and (r2 or 1) < cfg.TrapChance and Logic.trapAllowed(ctx.now or 0, ctx.lastTrapAt, last, cfg)
            and not Logic.recentVariant(hist, "help_trap", cfg.VariantMemory) then
            v = "help_trap"
        end
        return v
    end

    local function d2(a, b)
        local dx, dy = a.X - b.X, a.Y - b.Y
        return math.sqrt(dx * dx + dy * dy)
    end
    Logic.dist2 = d2

    --- O ponto está a menos de SiteRadius de um dos locais lembrados ainda frescos?
    function Logic.siteBlocked(sites, p, now, cfg)
        for _, s in ipairs(sites or {}) do
            if now - s.at < cfg.SiteMemorySec and d2(s, p) < cfg.SiteRadius then return true end
        end
        return false
    end

    --- Lembra o local (mantém os SiteMemoryCount mais recentes). Muda e devolve a lista.
    function Logic.rememberSite(sites, p, now, cfg)
        sites[#sites + 1] = { X = p.X, Y = p.Y, Z = p.Z or 0, at = now }
        while #sites > cfg.SiteMemoryCount do table.remove(sites, 1) end
        return sites
    end

    --- Ameaça depois de um evento resolvido (violent = terminou em tiroteio/morte).
    --- t = {level, violent, quietAt}. Muda e devolve t.
    function Logic.threatResolved(t, violent, now, cfg)
        if violent then
            t.violent = (t.violent or 0) + 1
            if t.violent >= cfg.ThreatStepEvents then
                t.violent = 0
                t.level = math.min(cfg.ThreatMax, (t.level or 0) + 1)
            end
        end
        t.quietAt = now
        return t
    end

    --- Queda da ameaça: -1 a cada ThreatDecaySec sem evento violento. Muda e devolve t.
    function Logic.threatDecay(t, now, cfg)
        t.quietAt = t.quietAt or now
        while (t.level or 0) > 0 and now - t.quietAt >= cfg.ThreatDecaySec do
            t.level = t.level - 1
            t.quietAt = t.quietAt + cfg.ThreatDecaySec
        end
        if (t.level or 0) == 0 and now - t.quietAt >= cfg.ThreatDecaySec then t.quietAt = now end
        return t
    end

    --- Composição do grupo hostil: lista de tipos de spawner (o primeiro é o líder).
    function Logic.hostileMix(variant, threat, cfg)
        threat = clamp(threat or 0, 0, cfg.ThreatMax)
        local n
        if variant == "ambush_car" then n = 3
        elseif variant == "help_trap" then n = cfg.TrapHostiles
        elseif variant == "ambush_foot" then n = 2 + ((threat >= 1) and 1 or 0) + ((threat >= 3) and 1 or 0)
        elseif variant == "help_escort" or variant == "help_shop" or variant == "rob_shop" then n = 2
        else n = 1 end
        n = clamp(n, 1, cfg.MaxHostiles)
        local list = {}
        for i = 1, n do list[i] = "pistolero" end
        if threat >= 2 then list[1] = "shotgunner" end
        if threat >= 1 and n >= 2 then list[n] = "longgunner" end
        return list
    end

    --- Valor de recompensa: round(lo + (hi-lo)*r) * RewardMult.
    function Logic.reward(range, r, cfg)
        if type(range) ~= "table" then return 0 end
        local lo, hi = range[1] or 0, range[2] or range[1] or 0
        return math.max(0, round((lo + (hi - lo) * clamp(r or 0, 0, 1)) * (cfg.RewardMult or 1)))
    end

    --- Ponto fora da vista? dot(câmera horizontal, direção ao ponto) < ViewDotMax.
    function Logic.outOfView(camFwd, from, p, cfg)
        if not camFwd then return true end
        local dx, dy = p.X - from.X, p.Y - from.Y
        local fl = math.sqrt(camFwd.X * camFwd.X + camFwd.Y * camFwd.Y)
        local len = math.sqrt(dx * dx + dy * dy)
        if len < 1 or fl < 1e-6 then return false end
        return (dx * camFwd.X + dy * camFwd.Y) / (len * fl) < cfg.ViewDotMax
    end

    --- Ponto no anel (centro, ângulo em rad, distância).
    function Logic.ringPoint(c, angle, dist)
        return { X = c.X + math.cos(angle) * dist, Y = c.Y + math.sin(angle) * dist, Z = c.Z }
    end

    --- Ângulo de tentativa i (1..n): começa atrás da câmera e abre em leque alternado de 30° (até 90°).
    function Logic.attemptAngle(camYawRad, i, jitter)
        local back = (camYawRad or 0) + math.pi
        local k = math.floor(i / 2)
        local sign = (i % 2 == 0) and 1 or -1
        return back + sign * k * (math.pi / 6) + (jitter or 0)
    end

    --- Acumula tempo longe (> dist). acc = {far}. Devolve true quando passa de sec.
    function Logic.farTimer(acc, d, limit, dt, sec)
        if d > limit then acc.far = (acc.far or 0) + dt else acc.far = 0 end
        return acc.far >= sec
    end

    --- Passo da briga: dano em [min,max] por r, vezes scale; devolve novo HP (>= floor, padrão 0).
    function Logic.fightHit(hp, r, cfg, scale, floor)
        local dmg = (cfg.FightDamageMin + (cfg.FightDamageMax - cfg.FightDamageMin) * clamp(r or 0, 0, 1)) * (scale or 1)
        return math.max(floor or 0, hp - dmg)
    end

    --- Escala do dano para o nocaute cair perto de `duration`: com golpes médios alternados,
    --- cada lutador apanha duration / intervaloMédio / 2 vezes. (Sem escala: ~20 s, visto ao vivo.)
    function Logic.fightDamageScale(duration, cfg)
        local meanInt = (cfg.FightHitMin + cfg.FightHitMax) / 2
        local meanDmg = (cfg.FightDamageMin + cfg.FightDamageMax) / 2
        local hits = duration / meanInt / 2
        if hits <= 0 or meanDmg <= 0 then return 1 end
        return clamp(100 / (hits * meanDmg), 0.05, 1)
    end

    --- NPC que não se aproxima: acc = {best, t}. true quando, a mais de StuckMinDist, a
    --- distância não cai StuckProgress em StuckSec. Com `ploc` (posição do jogador), o relógio
    --- zera quando o jogador se move mais que StuckProgress: quem anda enquanto o NPC vem
    --- não faz a distância cair, e isso não é NPC travado (os prazos/abandono cobrem o resto).
    function Logic.stuckTimer(acc, d, dt, cfg, ploc)
        if ploc then
            local pr = acc.pref
            local dx, dy = pr and (ploc.X - pr.X) or 0, pr and (ploc.Y - pr.Y) or 0
            if not pr or dx * dx + dy * dy > cfg.StuckProgress * cfg.StuckProgress then
                acc.pref = { X = ploc.X, Y = ploc.Y }
                acc.best, acc.t = d, 0
                return false
            end
        end
        if d <= cfg.StuckMinDist then acc.best, acc.t = d, 0; return false end
        if acc.best == nil or d < acc.best - cfg.StuckProgress then
            acc.best, acc.t = d, 0
        else
            acc.t = (acc.t or 0) + dt
        end
        return acc.t >= cfg.StuckSec
    end

    --- Intervalo até o próximo golpe.
    function Logic.fightInterval(r, cfg)
        return cfg.FightHitMin + (cfg.FightHitMax - cfg.FightHitMin) * clamp(r or 0, 0, 1)
    end

    --- Fim da briga: alguém zerou ou o tempo acabou. Devolve índice do perdedor (1/2) ou nil.
    function Logic.fightLoser(hp1, hp2, elapsed, duration)
        if hp1 <= 0 then return 1 end
        if hp2 <= 0 then return 2 end
        if elapsed >= duration then return (hp1 <= hp2) and 1 or 2 end
        return nil
    end

    --- Progresso de trajeto (0..1) pela distância restante.
    function Logic.progress(startDist, curDist)
        if not startDist or startDist <= 0 then return 1 end
        return clamp(1 - (curDist or startDist) / startDist, 0, 1)
    end

    --- Índice da migalha de rastro para o carro nascer: a mais recente entre minD e maxD do
    --- jogador. crumbs = lista de {X,Y,Z} (mais recente no fim). nil se nenhuma serve.
    function Logic.trailStart(crumbs, p, minD, maxD)
        for i = #crumbs, 1, -1 do
            local d = d2(crumbs[i], p)
            if d >= minD and d <= maxD then return i end
        end
        return nil
    end

    --- Caminho completo (pacote.objeto) do AkAudioEvent de uma fala.
    function Logic.voicePath(lines, cat, speaker, take)
        local name = speaker .. "_" .. cat .. "_" .. take
        return lines.Root .. cat .. "/" .. name .. "." .. name
    end

    --- Todos os caminhos usados pela tabela (para pré-carregar uma vez), sem repetição, ordenados.
    function Logic.voiceAssetList(lines)
        local seen, list = {}, {}
        for _, beat in pairs(lines.Beats) do
            for _, group in ipairs(beat.voices) do
                for _, sp in ipairs(lines.Speakers[group] or {}) do
                    for _, take in ipairs(beat.takes) do
                        local pth = Logic.voicePath(lines, beat.cat, sp, take)
                        if not seen[pth] then seen[pth] = true; list[#list + 1] = pth end
                    end
                end
            end
        end
        table.sort(list)
        return list
    end

    --- Grupo de voz pelo spawner (gênero do civil, líder com escopeta = brute).
    function Logic.voiceGroupFor(spawnerKey)
        if spawnerKey == "shotgunner" then return "brute" end
        if spawnerKey == "pistolero" or spawnerKey == "longgunner" then return "enemy" end
        if spawnerKey == "civ_female" then return "civ_female" end
        if spawnerKey == "civ_male" or spawnerKey == "civ_merchant" then return "civ_male" end
        return nil
    end

    --- Voz fixa do NPC: n-ésima do grupo (n = sequência do ator), determinística.
    function Logic.pickSpeaker(lines, group, n)
        local list = lines.Speakers[group]
        if not list or #list == 0 then return nil end
        return list[((n or 1) - 1) % #list + 1]
    end

    --- Pode falar agora? state = {lastAt, npc = {key -> livre a partir de}}. Não muda nada.
    function Logic.voiceAllowed(state, key, now, cfg)
        if now - (state.lastAt or -math.huge) < cfg.VoiceGlobalGapSec then return false, "global" end
        local busy = state.npc and state.npc[key]
        if busy and now < busy then return false, "npc" end
        return true
    end

    --- Registra a fala (ritmo global e do NPC).
    function Logic.voiceMark(state, key, now, cfg)
        state.lastAt = now
        state.npc = state.npc or {}
        state.npc[key] = now + cfg.VoiceNpcGapSec
    end

    --- Ordem de tentativa dos takes: começa em r e evita repetir o último do NPC.
    function Logic.takeOrder(takes, last, r)
        local n = #takes
        local order = {}
        if n == 0 then return order end
        local start = math.floor(clamp(r or 0, 0, 0.999999) * n) + 1
        for i = 0, n - 1 do order[#order + 1] = takes[(start - 1 + i) % n + 1] end
        if n > 1 and order[1] == last then table.insert(order, table.remove(order, 1)) end
        return order
    end

    --- Capangas da loja que ainda prendem o evento. list = { {alive, engaged, fleeing, dist} }:
    --- engajado vivo conta sempre; em fuga não conta; parado conta se está a < HelpShopClearDist.
    function Logic.shopThugsLeft(list, cfg)
        local n = 0
        for _, t in ipairs(list or {}) do
            if t.alive and (t.engaged or (not t.fleeing and (t.dist or math.huge) < cfg.HelpShopClearDist)) then n = n + 1 end
        end
        return n
    end

    --- Carteira do líder: só se alguém foi morto (sem inimigo morto, sem recompensa).
    function Logic.combatReward(kills, r, cfg)
        if (kills or 0) <= 0 then return 0 end
        return Logic.reward(cfg.RewardAmbush, r, cfg)
    end

    --- Resultado conta como "violento" para a ameaça?
    function Logic.isViolent(outcome)
        return outcome == "cleared" or outcome == "killed" or outcome == "trap_cleared"
    end

    --- Resultado conta como falho/ignorado (pena na próxima emboscada)?
    function Logic.isFailure(outcome)
        return outcome == "ignored" or outcome == "failed" or outcome == "escaped_thief"
            or outcome == "client_died" or outcome == "abandoned"
    end
end

if rawget(_G, "MAFIAEVENTS_LOGIC_ONLY") == true then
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
    local cached, checkedAt, lib = nil, -math.huge, nil
    local function engineLang()
        -- CDO /Script: buscado só até o primeiro acerto e guardado para sempre (vive o processo).
        if lib == nil then
            local found = StaticFindObject("/Script/Engine.Default__KismetInternationalizationLibrary")
            if not found or not found:IsValid() then return nil end
            lib = found
        end
        if not lib:IsValid() then return nil end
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

local TEST_MODE = rawget(_G, "MAFIAEVENTS_TEST_MODE") == true
if TEST_MODE then _G.MAFIAEVENTS_logbuf = {} end
local OWNER = "MafiaEvents"
local PROMPT_OWNER = "events"
local ROOT_TAG, HOSTILE_TAG, VICTIM_TAG, SCRIPTED_TAG = "MFR_Event", "MFR_EventHostile", "MFR_EventVictim", "MFR_Scripted"
local RELEASED_TAG = "MFR_EventReleased"
local PAUSE_TAG = "MafiaEvents_Hold"

local function log(msg)
    local line = "[MafiaEvents] " .. tostring(msg)
    print(line .. "\n")
    if TEST_MODE then
        local buf = _G.MAFIAEVENTS_logbuf
        buf[#buf + 1] = line
    end
end

local function dbg(msg)
    if (tonumber(CONFIG.Debug) or 0) >= 1 then log("[debug] " .. tostring(msg)) end
end

math.randomseed(os.time())

-- Recarga no mesmo estado Lua: cancela o loop anterior e chama o Cleanup dele ANTES de trocar a
-- API. O Cleanup anterior só age por tag e só no mesmo mundo.
if rawget(_G, "MAFIAEVENTS_loop") then
    pcall(CancelDelayedAction, _G.MAFIAEVENTS_loop)
    _G.MAFIAEVENTS_loop = nil
end
_G.MAFIAEVENTS_loopGen = nil
do
    local prevApi = rawget(_G, "MafiaEvents")
    if type(prevApi) == "table" and type(prevApi.Cleanup) == "function" then
        local ok, err = pcall(prevApi.Cleanup, "recarga")
        if not ok then log("Cleanup anterior falhou: " .. tostring(err)) end
    end
end

---------------------------------------------------------------------------
-- Configuração do config.ini ([events])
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

local function saveSetting(key, value)
    local b = bus()
    if b and type(b.setSetting) == "function" then pcall(b.setSetting, CONFIG.ModuleId, key, value) end
end

local function loadSettings()
    local mid = CONFIG.ModuleId
    for k, v in pairs(CONFIG) do
        if type(v) == "number" or type(v) == "boolean" then CONFIG[k] = setting(mid, Logic.snake(k), v) end
    end
    -- chaves curtas do brief
    CONFIG.EnableAmbush = setting(mid, "enable_ambush", CONFIG.EnableAmbush)
    CONFIG.EnableRobbery = setting(mid, "enable_robbery", CONFIG.EnableRobbery)
    CONFIG.EnableFight = setting(mid, "enable_fight", CONFIG.EnableFight)
    CONFIG.EnableHelp = setting(mid, "enable_help", CONFIG.EnableHelp)
    CONFIG.MinGapSec = math.max(30, CONFIG.MinGapSec)
    CONFIG.MaxGapSec = math.max(CONFIG.MinGapSec, CONFIG.MaxGapSec)
    CONFIG.SpawnMax = math.max(CONFIG.SpawnMin + 500, CONFIG.SpawnMax)
    CONFIG.RewardMult = Logic.clamp(CONFIG.RewardMult, 0, 5)
    CONFIG.ThreatMax = Logic.clamp(math.floor(CONFIG.ThreatMax), 0, 3)
    CONFIG.MaxHostiles = Logic.clamp(math.floor(CONFIG.MaxHostiles), 1, 4)
    CONFIG.FightDurationMax = math.max(CONFIG.FightDurationMin, CONFIG.FightDurationMax)
    CONFIG.HelpAskGiveUpDist = math.max(CONFIG.HelpAskGiveUpDist, CONFIG.HelpAskDist * 2)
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

local function hasTag(actor, tag)
    if not alive(actor) then return false end
    local ok, r = pcall(function() return actor:ActorHasTag(FName(tag)) end)
    return ok and r == true
end

local function addTag(actor, tag)
    if not alive(actor) or hasTag(actor, tag) then return end
    pcall(function()
        local tags = actor.Tags
        tags[#tags + 1] = FName(tag)
    end)
end

-- Troca uma tag por outra no mesmo índice (TArray<FName> do ator; escrita de elemento existente).
local function replaceTag(actor, from, to)
    if not hasTag(actor, from) then return false end
    local done = false
    pcall(function()
        local tags = actor.Tags
        for i = 1, #tags do
            local okS, s = pcall(function() return tags[i]:ToString() end)
            if okS and s == from then tags[i] = FName(to); done = true; return end
        end
    end)
    return done
end

local function destroy(actor)
    if alive(actor) then pcall(function() actor:K2_DestroyActor() end) end
end

local function vec(l) return { X = l.X, Y = l.Y, Z = l.Z } end

local function locOf(a)
    if not alive(a) then return nil end
    local ok, l = pcall(function() return a:K2_GetActorLocation() end)
    if ok and l ~= nil then
        local okV, v = pcall(vec, l)
        if okV and type(v) == "table" and type(v.X) == "number" then return v end
    end
    return nil
end

local function dist3(a, b)
    if type(a) ~= "table" or type(b) ~= "table" then return math.huge end
    local dx, dy, dz = a.X - b.X, a.Y - b.Y, (a.Z or 0) - (b.Z or 0)
    return math.sqrt(dx * dx + dy * dy + dz * dz)
end

local function dist2(a, b)
    if type(a) ~= "table" or type(b) ~= "table" then return math.huge end
    return Logic.dist2(a, b)
end

local function yawTo(from, to)
    return math.deg(math.atan(to.Y - from.Y, to.X - from.X))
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

-- Assets /Game: LoadAsset uma vez + fixação no RootSet (regra do GC, crash 19:35).
local RF_INTERNAL_ROOTSET = 0x40000000
local RF_INTERNAL_UNREACHABLE = 0x10000000
local ASSETS = {}

local function condemned(o)
    local ok, r = pcall(function() return o:HasAnyInternalFlags(RF_INTERNAL_UNREACHABLE) end)
    return (not ok) or r == true
end

local function pinLibrary()
    local lib = rawget(_G, "MAFIAEVENTS_PIN")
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
    local ok, created = pcall(StaticConstructObject, libCls, pkg, FName("MafiaEvents_Pin"), 0, RF_INTERNAL_ROOTSET)
    if not ok or not valid(created) then log("ERRO: não criou o objeto de fixação"); return nil end
    local ok2, rooted = pcall(function() return created:HasAnyInternalFlags(RF_INTERNAL_ROOTSET) end)
    if not (ok2 and rooted) then log("ERRO: fixação fora do RootSet"); return nil end
    _G.MAFIAEVENTS_PIN = created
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

-- Carrega e fixa um asset /Game pelo caminho completo do objeto. Só no pré-carregamento.
local function loadAndPin(path, mustBeClass)
    local ok, loaded = pcall(LoadAsset, path)
    if not ok or not valid(loaded) or condemned(loaded) then return nil, "LoadAsset falhou" end
    if mustBeClass then
        local montageCls = native("/Script/Engine.AnimMontage")
        local okA, isM = pcall(function() return montageCls ~= nil and loaded:IsA(montageCls) end)
        if mustBeClass == "montage" and not (okA and isM == true) then return nil, "não é UAnimMontage" end
        if mustBeClass == "akevent" then
            local akCls = native("/Script/AkAudio.AkAudioEvent")
            local okK, isK = pcall(function() return akCls ~= nil and loaded:IsA(akCls) end)
            if not (okK and isK == true) then return nil, "não é AkAudioEvent" end
        end
    end
    if not pinObject(loaded) then return nil, "não fixou no RootSet" end
    ASSETS[path] = loaded
    return loaded
end

-- No tick só se lê o cache do pré-carregamento (nunca LoadAsset em código repetido).
local function gameAsset(path)
    if not path then return nil end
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

local function statics()
    local ok, gs = pcall(function() return UEHelpers.GetGameplayStatics() end)
    if ok and valid(gs) then return gs end
    return nil
end

local function player()
    local w, gs = world(), statics()
    if not (valid(w) and gs) then return nil end
    local ok, p = pcall(function() return gs:GetPlayerPawn(w, 0) end)
    if ok and valid(p) then return p end
    return nil
end

local function playerController()
    local w, gs = world(), statics()
    if not (valid(w) and gs) then return nil end
    local ok, pc = pcall(function() return gs:GetPlayerController(w, 0) end)
    if ok and valid(pc) then return pc end
    return nil
end

local function gamePaused()
    local gs, w = statics(), world()
    if not (gs and valid(w)) then return true end
    local ok, p = pcall(function() return gs:IsGamePaused(w) end)
    return ok and p == true
end

local function apiCall(name, fn, ...)
    local m = rawget(_G, name)
    if type(m) == "table" and type(m[fn]) == "function" then
        local ok, r = pcall(m[fn], ...)
        if ok then return r end
    end
    return nil
end

local function menuOpen() return apiCall("MafiaMenu", "IsOpen") == true end
local function confirmOpen() return apiCall("MafiaUI", "IsConfirmOpen") == true end
local function looting()
    local m = rawget(_G, "MCC_API")
    if type(m) == "table" and type(m.isLooting) == "function" then
        local ok, r = pcall(m.isLooting)
        return ok and r == true
    end
    return false
end

local function cinematic()
    local pc = playerController()
    if not valid(pc) then return false end
    local ok, c = pcall(function() return pc.bCinematicMode end)
    return ok and c == true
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

-- Trabalho do MafiaJobs em curso (entrega aceita ou turno de táxi)?
local function modJobActive()
    local st = apiCall("MafiaJobs", "Status")
    if type(st) ~= "table" then return false end
    if st.shift ~= nil then return true end
    local d = st.delivery
    return d ~= nil and d ~= "idle" and d ~= "cooldown" and d ~= "offered"
end

local function wantedLevel()
    local r = apiCall("MafiaPolice", "GetLevel")
    return tonumber(r) or 0
end

-- Interior: só se algum mod expuser (MafiaInteriors.IsInside/PlayerInside); senão false.
local function inInterior()
    for _, fn in ipairs({ "IsInside", "PlayerInside", "IsPlayerInside" }) do
        local r = apiCall("MafiaInteriors", fn)
        if r == true then return true end
    end
    return false
end

-- Atores com uma tag, buscados de novo a cada chamada (iteração da engine, nunca FindAllOf).
local function actorsWithTag(tag)
    local w, gs = world(), statics()
    if not (valid(w) and gs) then return {} end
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

local function isVehicle(a)
    local cls = native("/Script/H13Vehicles.H13Vehicle")
    if not (cls and valid(a)) then return false end
    local ok, r = pcall(function() return a:IsA(cls) end)
    return ok and r == true
end

local function playerVehicle(p)
    if not alive(p) then return nil end
    local parent = nil
    pcall(function() parent = p:GetAttachParentActor() end)
    if valid(parent) and isVehicle(parent) then return parent end
    return nil
end

local function speedKmh(v)
    if not alive(v) then return 0 end
    local ok, s = pcall(function() return v:GetSpeedometerVelocity() end)
    if ok and type(s) == "number" then return math.abs(s) * 0.036 end
    return 0
end

local function isPlayerVehicle(v)
    if not isVehicle(v) then return false end
    local ok, r = pcall(function() return v:IsPlayerInVehicle() end)
    return ok and r == true
end

-- Câmera: posição e direção (Pedestrians.playerContext). nil se indisponível.
local function camera()
    local pc = playerController()
    if not valid(pc) then return nil end
    local okC, cm = pcall(function() return pc.PlayerCameraManager end)
    if not (okC and valid(cm)) then return nil end
    local ok1, l = pcall(function() return cm:GetCameraLocation() end)
    local ok2, r = pcall(function() return cm:GetCameraRotation() end)
    if not (ok1 and ok2 and l ~= nil and r ~= nil) then return nil end
    local okV, res = pcall(function()
        local yaw, pitch = math.rad(r.Yaw), math.rad(r.Pitch)
        return { loc = vec(l), yaw = yaw,
            fwd = { X = math.cos(pitch) * math.cos(yaw), Y = math.cos(pitch) * math.sin(yaw), Z = math.sin(pitch) } }
    end)
    if okV then return res end
    return nil
end

local function inView(cam, p)
    if not cam then return false end
    return not Logic.outOfView(cam.fwd, cam.loc, p, CONFIG)
end

local function emit(event, data)
    local b = bus()
    if b and type(b.emit) == "function" then
        local ok, err = pcall(b.emit, event, data)
        if not ok then log("emit " .. event .. " falhou: " .. tostring(err)) end
    end
end

---------------------------------------------------------------------------
-- NPCs: controle, facção, movimento, montagens
---------------------------------------------------------------------------
local function controllerOf(ch)
    if not alive(ch) then return nil end
    local ok, c = pcall(function() return ch.Controller end)
    if ok and alive(c) then return c end
    return nil
end

local function charAlive(ch)
    if not alive(ch) then return false end
    local ok, hc = pcall(function() return ch.NeroHealthComponent end)
    if ok and valid(hc) then
        local ok2, a = pcall(function() return hc:IsAlive() end)
        if ok2 and a == false then return false end
    end
    return true
end

--- Tira o NPC do congelamento por significância (LOD de IA nativo: tag H13.Perf.Frozen, ticks de
--- ator/movimento/controller desligados longe e fora da vista; MoveTo falha ou não anda).
--- Verificado ao vivo 2026-11-29: as regras são instâncias por ator (em /Engine/Transient, endereços
--- diferentes por civil); desligar NeroSignificanceRuleCiviliansFreeze + H13SignificanceRuleMovement
--- deste ator e religar o tick fez o MoveToLocation passar de 0 (Failed) a 2 e o civil andar.
local function keepAwake(ch)
    if not alive(ch) then return 0 end
    local cls = native("/Script/H13SignificanceSystem.H13SignificanceComponent")
    if not cls then return 0 end
    local n = 0
    pcall(function()
        local sc = ch:GetComponentByClass(cls)
        if not valid(sc) then return end
        local arr = sc.SignificanceComponentData
        for k = 1, #arr do
            local rules = arr[k].Config.SignificanceRules
            for j = 1, #rules do
                local r = rules[j]
                if valid(r) then
                    local cn = r:GetClass():GetFName():ToString()
                    if cn:find("Freeze", 1, true) or cn:find("RuleMovement", 1, true) then
                        r.bDisableRule = true
                        n = n + 1
                    end
                end
            end
        end
    end)
    pcall(function() ch:SetActorTickEnabled(true) end)
    pcall(function() local m = ch.CharacterMovement; if valid(m) then m:SetComponentTickEnabled(true) end end)
    pcall(function() local c = ch.Controller; if valid(c) then c:SetActorTickEnabled(true) end end)
    return n
end

local function pauseBrain(ch, paused)
    local c = controllerOf(ch)
    if not c then return false end
    return pcall(function()
        if paused then
            c:AddBrainPauseTag(FName(PAUSE_TAG), ch, true)
            c:StopMovement()
        else
            c:RemoveBrainPauseTag(FName(PAUSE_TAG))
        end
    end)
end

local function moveTo(ch, dest, radius)
    local c = controllerOf(ch)
    if not (c and dest) then return false end
    return pcall(function()
        c:MoveToLocation({ X = dest.X, Y = dest.Y, Z = dest.Z }, radius or 80, false, true, true, false, nil, false)
    end)
end

local function stopMove(ch)
    local c = controllerOf(ch)
    if c then pcall(function() c:StopMovement() end) end
end

local function aiLib() return native("/Script/NeroAI.Default__NeroAIFunctionLibrary") end

-- Hostil: facção Bandits (5) e ciente do jogador (Pedestrians.makeHostile, verificado).
local function makeHostile(ch, p)
    local lib = aiLib()
    if not (lib and alive(ch) and alive(p)) then return false end
    pauseBrain(ch, false)
    pcall(function() lib:SetFactionOfAgent(ch, 5) end)
    local ok = pcall(function() lib:SetAgentToFullyAwareForTarget(ch, p, {}, false, false) end)
    return ok
end

local function faceYaw(ch, yaw)
    if not alive(ch) then return end
    pcall(function() ch:K2_SetActorRotation({ Pitch = 0, Yaw = yaw, Roll = 0 }, false) end)
end

local MONT = {}   -- role -> caminho escolhido no pré-carregamento

local function montage(role)
    return gameAsset(MONT[role])
end

-- Toca a montagem no pawn (PlayAnimMontage, verificado). Sem montagem: false, sem erro.
local function playMontage(ch, role, rate)
    local m = montage(role)
    if not (m and alive(ch)) then return false end
    local ok, r = pcall(function() return ch:PlayAnimMontage(m, rate or 1.0, FName("None")) end)
    return ok and type(r) == "number" and r > 0
end

local function montagePlaying(ch)
    if not alive(ch) then return false end
    local playing = false
    pcall(function()
        local mesh = ch.Mesh
        if not valid(mesh) then return end
        local ai = mesh:GetAnimInstance()
        if not valid(ai) then return end
        local cur = ai:GetCurrentActiveMontage()
        playing = valid(cur)
    end)
    return playing
end

-- Fuga de civil do evento: tira MFR_Scripted (o MCC volta a reagir) e pede a fuga nativa;
-- sem MCC, solta o cérebro e manda correr para longe.
local function civFlee(ch, from)
    if not charAlive(ch) then return end
    pauseBrain(ch, false)
    replaceTag(ch, SCRIPTED_TAG, RELEASED_TAG)
    local m = rawget(_G, "MCC_API")
    local fled = false
    if type(m) == "table" and type(m.fleeFrom) == "function" and from then
        local ok, r = pcall(m.fleeFrom, ch, from)
        fled = ok and r == true
    end
    if not fled then
        local l = locOf(ch)
        if l and from then
            local a = math.atan(l.Y - from.Y, l.X - from.X)
            moveTo(ch, Logic.ringPoint(l, a, 4000), 150)
        end
    end
end

-- Civil sai andando (sem pânico): solta o cérebro e anda para longe do ponto.
local function walkAway(ch, from, dist)
    if not charAlive(ch) then return end
    local l = locOf(ch)
    if not l then return end
    local a = from and math.atan(l.Y - from.Y, l.X - from.X) or (math.random() * math.pi * 2)
    moveTo(ch, Logic.ringPoint(l, a, dist or 3000), 150)
end

---------------------------------------------------------------------------
-- Vozes (Wwise): AkGameplayStatics.PostEventAtLocation no local do NPC lido agora; eventos
-- carregados e fixados no pré-carregamento (nunca no tick). Asset que falhou = silêncio.
---------------------------------------------------------------------------
local VOICE = { lastAt = -math.huge, npc = {}, last = {} }

local function akLibrary()
    return native("/Script/AkAudio.Default__AkGameplayStatics")
end

--- Fala do NPC do registro (voz fixa rec.voice) no beat dado. false = pulada.
local function speak(ev, rec, beat)
    if not CONFIG.Voices or not (ev and rec and rec.voice and rec.addr) then return false end
    local def = CONFIG.VoiceLines.Beats[beat]
    if not def then return false end
    -- a voz do NPC precisa servir para o beat (civil não usa fala de bandido)
    local fits = false
    for _, g in ipairs(def.voices) do
        for _, sp in ipairs(CONFIG.VoiceLines.Speakers[g] or {}) do if sp == rec.voice then fits = true end end
    end
    if not fits then return false end
    local key = ev.tag .. ":" .. rec.role
    if not Logic.voiceAllowed(VOICE, key, S.clock, CONFIG) then return false end
    local a = ev.live and ev.live[rec.addr]
    if not alive(a) then return false end
    local loc = locOf(a)
    local lib, w = akLibrary(), world()
    if not (loc and lib and valid(w)) then return false end
    for _, take in ipairs(Logic.takeOrder(def.takes, VOICE.last[key], math.random())) do
        local akEv = gameAsset(Logic.voicePath(CONFIG.VoiceLines, def.cat, rec.voice, take))
        if akEv then
            local ok, id = pcall(function()
                return lib:PostEventAtLocation(akEv, { X = loc.X, Y = loc.Y, Z = loc.Z + 60 }, { Pitch = 0, Yaw = 0, Roll = 0 }, w)
            end)
            Logic.voiceMark(VOICE, key, S.clock, CONFIG)
            VOICE.last[key] = take
            dbg(string.format("voz %s %s_%s: %s", beat, rec.voice, take, ok and tostring(id) or "falhou"))
            return ok
        end
    end
    return false
end

-- Primeiro registro vivo do tipo (líder = o primeiro criado).
local function firstAlive(ev, kind)
    for _, rec in ipairs(ev.actors) do
        if rec.kind == kind and rec.phase == "live" and not rec.dead and ev.live and alive(ev.live[rec.addr]) then return rec end
    end
    return nil
end

---------------------------------------------------------------------------
-- Navmesh e pontos de spawn
---------------------------------------------------------------------------
local function projectToNav(p)
    local nav, w = native("/Script/NavigationSystem.Default__NavigationSystemV1"), world()
    if not (nav and valid(w) and p) then return nil end
    local out = {}
    local ok, r = pcall(function()
        return nav:K2_ProjectPointToNavigation(w, { X = p.X, Y = p.Y, Z = p.Z }, out, nil, nil, CONFIG.NavExtent)
    end)
    if ok and r == true and type(out) == "table" and type(out.X) == "number" and type(out.Y) == "number"
        and type(out.Z) == "number" then
        return { X = out.X, Y = out.Y, Z = out.Z }
    end
    return nil
end

-- Ponto fora da vista a [minD, maxD] do centro, no navmesh, quase no mesmo nível. Até
-- SpawnAttempts tentativas (atrás da câmera primeiro). nil se nada servir (o evento é pulado).
-- Há caminho completo no navmesh de a até b? (FindPathToLocationSynchronously, como o MafiaPolice;
-- o UNavigationPath devolvido é usado na hora e não é guardado.)
local function pathOk(a, b)
    local nav, w = native("/Script/NavigationSystem.Default__NavigationSystemV1"), world()
    if not (nav and valid(w) and a and b) then return false end
    local ok, good = pcall(function()
        local path = nav:FindPathToLocationSynchronously(w, { X = a.X, Y = a.Y, Z = a.Z }, { X = b.X, Y = b.Y, Z = b.Z }, nil, nil)
        if not valid(path) then return false end
        if path:IsPartial() then return false end
        return #path.PathPoints >= 2
    end)
    return ok and good == true
end

local function spawnPoint(center, minD, maxD, cam, allowInView)
    for i = 1, CONFIG.SpawnAttempts do
        local yaw = cam and cam.yaw or (math.random() * math.pi * 2)
        local a = Logic.attemptAngle(yaw, i, (math.random() - 0.5) * 0.4)
        local d = minD + math.random() * (maxD - minD)
        local raw = Logic.ringPoint(center, a, d)
        local snapped = projectToNav(raw)
        if snapped and dist2(snapped, raw) <= CONFIG.NavSnapMax
            and math.abs(snapped.Z - center.Z) <= CONFIG.SpawnMaxDz
            and (allowInView or not cam or Logic.outOfView(cam.fwd, cam.loc, snapped, CONFIG))
            and (not S.reachTarget or pathOk(snapped, S.reachTarget)) then
            return snapped
        end
    end
    return nil
end

-- Ponto no navmesh perto de p (para posicionar NPCs lado a lado). Sem navmesh: o próprio p.
local function nearPoint(p, angle, d)
    local raw = Logic.ringPoint(p, angle, d)
    local s = projectToNav(raw)
    if s and dist2(s, raw) <= CONFIG.NavSnapMax then return s end
    return raw
end

---------------------------------------------------------------------------
-- Estado (novo a cada carga; nunca guarda UObject)
---------------------------------------------------------------------------
S = {
    enabled = CONFIG.Enabled,
    clock = 0, lastReal = nil,
    worldKey = nil, worldAt = 0, pawnAddr = nil, swept = false,
    ev = nil,                  -- evento ativo
    lastEventAt = -math.huge,  -- início do último evento (ignorados contam para o ritmo)
    nextDirectorAt = 0,
    history = {}, lastType = nil, ambushPenalty = false,
    lastTrapAt = nil, ambushBiasUntil = 0,
    sites = {},
    threat = { level = 0, violent = 0, quietAt = 0 },
    leftovers = {},            -- { tag, since, spared = {addr=true} }
    crumbs = {},
    shots = {},                -- { X, Y, Z, at, byPlayer } dos últimos segundos
    lastCombatAt = -math.huge,
    deadCivs = {},             -- endereço -> true (civilian_killed)
    threatened = {},           -- endereço -> clock (civilian_threatened)
    selfDefenseUntil = 0,
    prompt = nil, promptText = nil, promptAt = 0,
    objective = nil, objectiveOwned = false,
    assets = { done = false, classes = 0, montages = 0 },
    nonce = string.format("%04d", math.random(0, 9999)), seq = 0,
    menuRegistered = false, lastMenuTry = -100,
    modeCache = nil, modeAt = 0,
    lastGate = nil,
}

local function newTag()
    S.seq = S.seq + 1
    return string.format("MFR_Event_%s%d", S.nonce, S.seq)
end

---------------------------------------------------------------------------
-- Interface: aviso, fala, objetivo, prompt (MafiaUI; sem ele, só log)
---------------------------------------------------------------------------
local function ui()
    local u = rawget(_G, "MafiaUI")
    if type(u) == "table" then return u end
    return nil
end

local function toast(text, kind, seconds)
    local u = ui()
    if u and type(u.Toast) == "function" then
        local ok, r = pcall(u.Toast, tostring(text), seconds or CONFIG.ToastSec, kind or "info")
        if ok and r ~= false then return end
    end
    log("aviso: " .. tostring(text))
end

-- Fala de NPC como aviso: Nome: "frase".
local function say(who, line, kind)
    toast(string.format('%s: "%s"', who, line), kind or "info", CONFIG.ToastSec + 1)
end

local function setObjective(title, sub)
    local key = tostring(title) .. "\n" .. tostring(sub or "")
    if S.objective == key then return end
    local fresh = S.objective == nil or not S.objective:find(tostring(title), 1, true)
    S.objective = key
    local u = ui()
    if u and type(u.SetObjective) == "function" then
        local ok, r = pcall(u.SetObjective, OWNER, title, sub or "")
        if ok and r ~= false then S.objectiveOwned = true; return end
    end
    -- Sem objetivo nativo: o título vira aviso uma vez (a contagem não é repetida).
    if fresh then toast(title .. ((sub and sub ~= "") and (" · " .. sub) or ""), "info") end
end

--- Destino nativo (marcador 3D com distância + GPS) no local do evento, via
--- MafiaUI.SetDestination. Segue ev.mapLoc (o mesmo ponto do mapa: local do roubo/loja,
--- destino da escolta, vítima no "Devolver"). Idempotente; o MafiaUI só recria com > 3 m.
local function syncDestination(ev)
    local u = ui()
    local loc = CONFIG.NativeDestination and ev and ev.mapLoc or nil
    if loc and u and type(u.SetDestination) == "function" then
        local ok, r = pcall(u.SetDestination, OWNER, loc, ev.mapName)
        S.destinationOwned = (ok and r == true) or S.destinationOwned
        return
    end
    if S.destinationOwned and u and type(u.ClearDestination) == "function" then pcall(u.ClearDestination, OWNER) end
    S.destinationOwned = false
end

local function clearObjective()
    syncDestination(nil)
    if S.objective == nil and not S.objectiveOwned then return end
    S.objective = nil
    local u = ui()
    if S.objectiveOwned and u and type(u.ClearObjective) == "function" then pcall(u.ClearObjective, OWNER) end
    S.objectiveOwned = false
end

local function showPrompt(kind, text)
    -- reafirma a cada 2 s (outro mod pode ter escondido o prompt compartilhado)
    if S.prompt == kind and S.promptText == text and S.clock - S.promptAt < 2 then return end
    S.prompt, S.promptText, S.promptAt = kind, text, S.clock
    local u = ui()
    if u and type(u.Prompt) == "function" then pcall(u.Prompt, text, "E", PROMPT_OWNER) end
end

local function hidePrompt()
    if not S.prompt then return end
    S.prompt, S.promptText = nil, nil
    local u = ui()
    if u and type(u.Prompt) == "function" then pcall(u.Prompt, nil, nil, PROMPT_OWNER) end
end

local function distText(from, to)
    return string.format(T("%d m", "%d m"), math.floor(dist2(from, to) / 1000 + 0.5) * 10)
end

---------------------------------------------------------------------------
-- Pagamento (MafiaEconomy)
---------------------------------------------------------------------------
local function pay(n, why)
    n = math.floor((n or 0) + 0.5)
    if n <= 0 then return 0 end
    local e = rawget(_G, "MafiaEconomy")
    if not (type(e) == "table" and type(e.AddMoney) == "function") then
        log("sem MafiaEconomy: recompensa de " .. n .. " D não paga (" .. tostring(why) .. ")")
        return 0
    end
    local ok, r = pcall(e.AddMoney, n)
    if not ok or r == false then log("AddMoney falhou: " .. tostring(r)); return 0 end
    log(string.format("recompensa %d D (%s)", n, tostring(why)))
    toast(string.format("+%d D", n), "money", 3)
    return n
end

---------------------------------------------------------------------------
-- Atores do evento: registros sem UObject (endereço + tag), casados no tick
---------------------------------------------------------------------------
local function collectSpawned(spawnerTag)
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
    return inst
end

-- Cancela pendências e destrói os spawners ainda vivos com a tag (instâncias já soltas ficam).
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
            destroy(sp)
        end
    end
end

--- Pede um ator ao spawner do jogo. kind: "hostile" | "civ" | "car". Devolve o registro.
local function spawnActor(ev, role, kind, spawnerKey, point, yaw)
    local path = CONFIG.Spawners[spawnerKey]
    local cls = gameAsset(path)
    if not cls and spawnerKey == "civ_merchant" then cls = gameAsset(CONFIG.Spawners.civ_male) end
    if not cls then dbg("spawner indisponível: " .. tostring(spawnerKey)); return nil end
    local w = world()
    if not valid(w) then return nil end
    local z = point.Z + ((kind == "car") and 60 or CONFIG.SpawnZOffset)
    local ok, sp = pcall(function()
        return w:SpawnActor(cls, { X = point.X, Y = point.Y, Z = z }, { Pitch = 0, Yaw = yaw or 0, Roll = 0 })
    end)
    if not (ok and alive(sp)) then dbg("SpawnActor falhou: " .. tostring(spawnerKey)); return nil end
    S.seq = S.seq + 1
    local spTag = ev.tag .. "_s" .. S.seq
    addTag(sp, ROOT_TAG); addTag(sp, ev.tag); addTag(sp, spTag)
    local comp = nil
    pcall(function() comp = sp.ActorSpawner end)
    if not valid(comp) then destroy(sp); return nil end
    local okA, auto = pcall(function() return comp.bAutoSpawn end)
    if not (okA and auto == true) then pcall(function() comp:SpawnAsynchronous() end) end
    local rec = { role = role, kind = kind, spawnerTag = spTag, phase = "spawning", at = S.clock,
        yaw = yaw, point = { X = point.X, Y = point.Y, Z = point.Z }, moveAt = -100, hold = kind ~= "car" }
    local group = Logic.voiceGroupFor(spawnerKey)
    if group then rec.voice = Logic.pickSpeaker(CONFIG.VoiceLines, group, S.seq) end
    ev.actors[#ev.actors + 1] = rec
    ev.roles[role] = rec
    return rec
end

-- Conjunto vivo do evento (uma busca por tick): endereço -> ator.
local function refreshLive(ev)
    local m = {}
    for _, a in ipairs(actorsWithTag(ev.tag)) do
        local ad = addrOf(a)
        if ad then m[ad] = a end
    end
    ev.live = m
end

local function actorOf(ev, rec)
    if not (rec and rec.addr and ev.live) then return nil end
    local a = ev.live[rec.addr]
    if alive(a) then return a end
    return nil
end

-- Vivo de verdade: no conjunto, com saúde (bandido) e sem civilian_killed (civil).
local function recAlive(ev, rec)
    if not rec or rec.phase ~= "live" or rec.dead then return false end
    local a = actorOf(ev, rec)
    if not a then return false end
    if S.deadCivs[rec.addr] then rec.dead = true; return false end
    if rec.kind ~= "car" and not charAlive(a) then rec.dead = true; return false end
    return true
end

-- Coleta as instâncias prontas e aplica tags/pausa. Devolve prontos, pendentes.
local function updateSpawns(ev)
    local ready, pending = 0, 0
    for _, rec in ipairs(ev.actors) do
        if rec.phase == "spawning" then
            local inst, gone = collectSpawned(rec.spawnerTag)
            if inst then
                addTag(inst, ROOT_TAG); addTag(inst, ev.tag)
                if rec.kind == "hostile" then addTag(inst, HOSTILE_TAG) end
                if rec.kind == "civ" then addTag(inst, VICTIM_TAG); addTag(inst, SCRIPTED_TAG) end
                rec.addr, rec.phase = addrOf(inst), "live"
                -- endereço reaproveitado: marcas antigas de morte/ameaça não valem para o novo ator
                if rec.addr then S.deadCivs[rec.addr] = nil; S.threatened[rec.addr] = nil end
                if rec.kind ~= "car" then rec.awake = keepAwake(inst) end
                if rec.hold then rec.paused = pauseBrain(inst, true) end
                if rec.yaw and rec.kind ~= "car" then faceYaw(inst, rec.yaw) end
                ev.live = ev.live or {}
                if rec.addr then ev.live[rec.addr] = inst end
                dbg("ator pronto: " .. rec.role .. " " .. fullName(inst) .. " (regras de congelamento desligadas: " .. tostring(rec.awake or 0) .. ")")
                ready = ready + 1 -- pronto neste mesmo tick também conta (senão: spawn_failed falso)
            elseif gone or S.clock - rec.at > CONFIG.SpawnTimeoutSec then
                rec.phase = "failed"
                destroySpawners(rec.spawnerTag) -- cancela pendência; instância tardia não fica solta
                dbg("spawn falhou: " .. rec.role .. (gone and " (spawner sumiu)" or " (timeout)"))
            else
                pending = pending + 1
            end
        elseif rec.phase == "live" then
            ready = ready + 1
            -- o controller pode chegar depois da instância: reaplica a pausa até pegar
            if rec.hold and not rec.paused then
                local a = actorOf(ev, rec)
                if a then rec.paused = pauseBrain(a, true) end
            end
        end
    end
    return ready, pending
end

local function recsOf(ev, kind)
    local list = {}
    for _, rec in ipairs(ev.actors) do if rec.kind == kind and rec.phase == "live" then list[#list + 1] = rec end end
    return list
end

local function aliveCount(ev, kind)
    local n = 0
    for _, rec in ipairs(recsOf(ev, kind)) do if recAlive(ev, rec) then n = n + 1 end end
    return n
end

-- Ordem de movimento limitada a uma por MoveOrderSec por ator.
local function order(ev, rec, dest, radius, force)
    if not force and S.clock - (rec.moveAt or -100) < CONFIG.MoveOrderSec then return end
    local a = actorOf(ev, rec)
    if not a then return end
    rec.moveAt = S.clock
    moveTo(a, dest, radius)
end

local function recLoc(ev, rec)
    local a = actorOf(ev, rec)
    if not a then return rec.lastLoc end
    local l = locOf(a)
    if l then rec.lastLoc = l end
    return l or rec.lastLoc
end

--- Grito repetido do NPC (beat de pânico) a cada range = {mín, máx} s, só com o jogador a até
--- ShoutHearDist. Fala pulada pelo ritmo global tenta de novo em 0,5 s. false = não gritou.
local function shout(ev, rec, beat, range, ploc)
    if not (CONFIG.VictimShouts and rec and ploc) or S.clock < (rec.shoutAt or 0) then return false end
    if not recAlive(ev, rec) then return false end
    local l = recLoc(ev, rec)
    if not (l and dist2(l, ploc) <= CONFIG.ShoutHearDist) then return false end
    local ok = speak(ev, rec, beat)
    rec.shoutAt = S.clock + (ok and (range[1] + math.random() * (range[2] - range[1])) or 0.5)
    return ok
end

--- Choro da vítima (fim ruim do evento). A categoria muda com o gênero da voz.
local function cry(ev, rec)
    if not (CONFIG.VictimShouts and rec and recAlive(ev, rec)) then return false end
    -- O evento acaba neste tick: o choro não espera o ritmo (o grito anterior pode ter sido agora).
    if VOICE.npc and ev.tag and rec.role then VOICE.npc[ev.tag .. ":" .. rec.role] = nil end
    VOICE.lastAt = -math.huge
    return speak(ev, rec, "civ_cry_f") or speak(ev, rec, "civ_cry_m")
end

-- Algum tiro do jogador (ou qualquer tiro, se anyShooter) a menos de r de p, depois de `since`?
local function shotNear(p, r, since, anyShooter)
    if not p then return false end
    for _, s in ipairs(S.shots) do
        if s.at >= (since or 0) and (anyShooter or s.byPlayer) and dist2(s, p) < r then return true end
    end
    return false
end

local function threatenedSince(addr, since)
    local t = addr and S.threatened[addr]
    return t ~= nil and t >= (since or 0)
end

-- Torna hostis os bandidos vivos do evento (fim da carência).
local function engage(ev, ctx, recs)
    for _, rec in ipairs(recs or recsOf(ev, "hostile")) do
        if recAlive(ev, rec) and not rec.engaged then
            rec.engaged, rec.hold = true, false
            makeHostile(actorOf(ev, rec), ctx.p)
        end
    end
    ev.engaged = true
end

local function hostileSub(ev)
    local n = aliveCount(ev, "hostile")
    return string.format(T("%d restante(s)", "%d left"), n)
end

-- Fase hostil comum: resolvida quando todos morrem; despistada longe por EscapeSec.
-- Devolve "cleared", "escaped" ou nil.
local function hostileStatus(ev, ctx, dt)
    local nearest, any = math.huge, false
    for _, rec in ipairs(recsOf(ev, "hostile")) do
        if recAlive(ev, rec) then
            any = true
            local l = recLoc(ev, rec)
            if l then nearest = math.min(nearest, dist2(l, ctx.ploc)) end
        end
    end
    if not any then return "cleared" end
    ev.escape = ev.escape or {}
    if Logic.farTimer(ev.escape, nearest, CONFIG.EscapeDist, dt, CONFIG.EscapeSec) then return "escaped" end
    return nil
end

---------------------------------------------------------------------------
-- Textos (falas como avisos Nome: "frase")
---------------------------------------------------------------------------
local function who(id)
    if id == "victim" then return T("Vítima", "Victim") end
    if id == "thief" then return T("Ladrão", "Thief") end
    if id == "passer" then return T("Transeunte", "Passer-by") end
    if id == "shopkeeper" then return T("Lojista", "Shopkeeper") end
    if id == "bandit" then return T("Bandido", "Bandit") end
    if id == "brawler" then return T("Brigão", "Brawler") end
    if id == "you" then return T("Você", "You") end
    return "?"
end

local function variantTitle(v)
    if v == "ambush_foot" or v == "ambush_car" then return T("Emboscada", "Ambush") end
    if v == "rob_street" then return T("Roubo na rua", "Street robbery") end
    if v == "rob_shop" then return T("Assalto à loja", "Shop holdup") end
    if v == "fight" then return T("Briga de rua", "Street brawl") end
    if v == "help_shop" then return T("Capangas na loja", "Thugs at the shop") end
    return T("Pedido de ajuda", "Plea for help")
end

---------------------------------------------------------------------------
-- Núcleo do evento: transição, fim, sobras
---------------------------------------------------------------------------
local function fire(ev, event)
    local ok, from, to = Logic.fire(ev.m, event, S.clock)
    if ok then
        ev.phaseAt = S.clock
        dbg(string.format("%s: %s --%s--> %s", ev.variant, from, event, to))
    else
        dbg(string.format("%s: evento %s inválido em %s", ev.variant, event, from))
    end
    return ok
end

local function killsOf(ev)
    local n = 0
    for _, rec in ipairs(ev.actors) do if rec.kind == "hostile" and rec.dead then n = n + 1 end end
    return n
end

local function seatsOf(v)
    if not alive(v) then return nil end
    local ok, s = pcall(function() return v:GetVehicleSeatsComponent() end)
    if ok and valid(s) then return s end
    return nil
end

local function seatAt(v, i)
    local seats = seatsOf(v)
    if not seats then return nil end
    local ok, s = pcall(function() return seats:GetSeat(i) end)
    if ok and valid(s) then return s end
    return nil
end

local function seatedAddrs(v)
    local set, n = {}, 0
    local seats = seatsOf(v)
    if not seats then return set, 0 end
    local okN, count = pcall(function() return seats:GetSeatsCount() end)
    if not (okN and type(count) == "number") then return set, 0 end
    for i = 0, count - 1 do
        local seat = seatAt(v, i)
        if seat then
            local ok, sc = pcall(function() return seat.SeatedCharacter end)
            if ok and alive(sc) then
                local a = addrOf(sc)
                if a then set[a] = true; n = n + 1 end
            end
        end
    end
    return set, n
end

local function stopCar(v)
    if not alive(v) then return end
    pcall(function()
        if v:IsFollowingSpline() then v:StopFollowingSplinePath() end
        v:SetBrake(1); v:SetHandbrake(1)
    end)
end

local endEvent -- (abaixo)

--- Encerra o evento ativo. outcome: cleared, escaped, returned, kept, escaped_thief, ignored,
--- watched, broken, scattered, helped, escorted, client_died, trap_cleared, abandoned,
--- spawn_failed, failed, aborted:<motivo>. opts: silent (mundo trocou: nada é tocado), msg, kind.
endEvent = function(outcome, opts)
    local ev = S.ev
    if not ev then return end
    opts = opts or {}
    S.ev = nil
    ev.m.state = "done"
    hidePrompt()
    clearObjective()
    local kills = opts.silent and 0 or killsOf(ev)
    local violent = kills > 0 or Logic.isViolent(outcome)
    if outcome ~= "spawn_failed" then
        Logic.threatResolved(S.threat, violent, S.clock, CONFIG)
        S.ambushPenalty = Logic.isFailure(outcome)
        S.lastType = TYPE_OF[ev.variant]
        if ev.variant == "help_trap" then S.lastTrapAt = S.clock end
    end
    if ev.engaged then S.selfDefenseUntil = S.clock + CONFIG.SelfDefenseTailSec end
    if opts.msg then toast(opts.msg, opts.kind or "info") end
    emit("event_finished", { variant = ev.variant, outcome = outcome, pay = ev.paid or 0 })
    log(string.format("evento %s encerrado: %s (pago %d D, mortos %d, ameaça %d)", ev.variant, outcome,
        ev.paid or 0, kills, S.threat.level or 0))
    if opts.silent then return end
    -- Atores: spawners pendentes saem já; vivos são soltos e somem fora da vista (sobras).
    destroySpawners(ev.tag)
    refreshLive(ev)
    local away = S.lastPloc
    for _, rec in ipairs(ev.actors) do
        local a = actorOf(ev, rec)
        if a then
            if rec.kind == "holder" then
                destroy(a)
            elseif rec.kind == "car" then
                if not isPlayerVehicle(a) then stopCar(a) end
            elseif recAlive(ev, rec) and not rec.fled then
                if rec.kind == "hostile" then
                    pauseBrain(a, true)
                    walkAway(a, away, 4000)
                else
                    pauseBrain(a, false)
                    walkAway(a, away, 3000)
                end
            end
        end
    end
    S.leftovers[#S.leftovers + 1] = { tag = ev.tag, since = S.clock, spared = {} }
end

-- Sobras: atores vivos somem fora da vista depois de DespawnAfterSec; corpos ficam com o jogo;
-- o carro com o jogador dentro nunca é destruído (fica protegido no MafiaTraffic).
local function updateLeftovers(ctx)
    if S.clock - (S.leftAt or -10) < 1 then return end
    S.leftAt = S.clock
    for i = #S.leftovers, 1, -1 do
        local g = S.leftovers[i]
        local age = S.clock - g.since
        local remaining = 0
        for _, a in ipairs(actorsWithTag(g.tag)) do
            local ad = addrOf(a)
            if ad and not g.spared[ad] then
                if isVehicle(a) and isPlayerVehicle(a) then
                    g.spared[ad] = true
                    -- tira as tags do evento: a varredura de órfãos (recarga) não destrói o carro dele
                    replaceTag(a, g.tag, RELEASED_TAG)
                    replaceTag(a, ROOT_TAG, RELEASED_TAG)
                    local tr = rawget(_G, "MafiaTraffic")
                    if type(tr) == "table" and type(tr.ProtectVehicle) == "function" then pcall(tr.ProtectVehicle, a, 600) end
                    log("carro do evento ficou com o jogador")
                elseif S.deadCivs[ad] or not charAlive(a) then
                    -- corpo: fica com o jogo
                else
                    remaining = remaining + 1
                    if age >= CONFIG.DespawnAfterSec then
                        local l = locOf(a)
                        local far = l and dist2(l, ctx.ploc) or math.huge
                        local hidden = l and not inView(ctx.cam, l)
                        if hidden or (age >= CONFIG.DespawnForceSec and far > CONFIG.DespawnForceDist)
                            or (age >= CONFIG.LeftoverMaxSec and far > 3000) then
                            destroy(a)
                            remaining = remaining - 1
                        end
                    end
                end
            end
        end
        if remaining <= 0 then table.remove(S.leftovers, i) end
    end
end

-- Aviso de emboscada: para os bandidos, objetivo e carência.
local function ambushWarn(ev, ctx)
    ev.warnAt = S.clock
    toast(T("Aqueles homens estão armados. Vieram atrás de você.", "Those men are armed. They came for you."), "warn")
    speak(ev, firstAlive(ev, "hostile"), "hostile_warn")
    setObjective(variantTitle(ev.variant), T("Eles vão atirar", "They are about to shoot"))
    for _, rec in ipairs(recsOf(ev, "hostile")) do
        local a = actorOf(ev, rec)
        if a then
            stopMove(a)
            local l = recLoc(ev, rec)
            if l then faceYaw(a, yawTo(l, ctx.ploc)) end
        end
    end
end

local function ambushEngage(ev, ctx)
    engage(ev, ctx)
    say(who("bandit"), T("Alguém mandou lembranças.", "Somebody sends his regards."), "warn")
    local leader = firstAlive(ev, "hostile")
    if not speak(ev, leader, "hostile_attack") then speak(ev, leader, "hostile_rally") end
    setObjective(variantTitle(ev.variant), hostileSub(ev))
end

-- Provocação durante aproximação/aviso: bandido morto, tiro do jogador perto ou colado.
local function ambushProvoked(ev, ctx)
    local nearest, provoked = math.huge, false
    for _, rec in ipairs(recsOf(ev, "hostile")) do
        if not recAlive(ev, rec) then
            provoked = true
        else
            local l = recLoc(ev, rec)
            if l then
                nearest = math.min(nearest, dist2(l, ctx.ploc))
                if shotNear(l, CONFIG.AmbushProvokeDist, ev.startAt) then provoked = true end
            end
        end
    end
    if nearest < CONFIG.AmbushCloseDist then provoked = true end
    return provoked, nearest
end

-- Aviso -> hostil -> resolvido (comum às emboscadas e à armadilha).
local function stepCombat(ev, ctx, dt, rewardWhy, clearedOutcome)
    local st = ev.m.state
    if st == "warn" or st == "sprung" then
        local provoked = ambushProvoked(ev, ctx)
        local grace = (st == "sprung") and CONFIG.EscortGraceSec or CONFIG.AmbushGraceSec
        if provoked or S.clock - (ev.warnAt or S.clock) >= grace then
            fire(ev, (st == "warn" and provoked) and "provoked" or "grace")
            ambushEngage(ev, ctx)
        end
        return
    end
    if st == "hostile" then
        local r = hostileStatus(ev, ctx, dt)
        setObjective(variantTitle(ev.variant), hostileSub(ev))
        if r == "cleared" then
            fire(ev, "cleared")
            local reward = Logic.combatReward(killsOf(ev), math.random(), CONFIG)
            if reward > 0 then
                ev.paid = (ev.paid or 0) + pay(reward, rewardWhy)
                toast(T("Você revistou o líder e achou a carteira dele.", "You searched the leader and found his wallet."), "loot")
            end
            endEvent(clearedOutcome or "cleared")
        elseif r == "escaped" then
            fire(ev, "escaped")
            endEvent("escaped", { msg = T("Você os despistou.", "You lost them."), kind = "success" })
        end
    end
end

-- Espera os spawns. Devolve true quando todos estão prontos; encerra se nenhum nasceu.
local function spawnsReady(ev, minimum)
    local ready, pending = updateSpawns(ev)
    if pending > 0 then return false end
    if ready < (minimum or 1) then endEvent("spawn_failed"); return false end
    return true
end

local HANDLERS = {}

---------------------------------------------------------------------------
-- Emboscada a pé
---------------------------------------------------------------------------
local function spawnHostileGroup(ev, at, faceTo, roleBase)
    local mix = Logic.hostileMix(ev.variant, S.threat.level, CONFIG)
    local face = yawTo(at, faceTo)
    local n = 0
    for i, kind in ipairs(mix) do
        local p = (i == 1) and at or nearPoint(at, math.rad(face + 90 + i * 70), 200)
        if spawnActor(ev, (roleBase or "h") .. i, "hostile", kind, p, face) then n = n + 1 end
    end
    return n
end

HANDLERS.ambush_foot = {
    start = function(ev, ctx)
        local pt = spawnPoint(ctx.ploc, CONFIG.AmbushSpawnMin, CONFIG.AmbushSpawnMax, ctx.cam)
        if not pt then return false, "sem ponto de spawn" end
        ev.site = pt
        if spawnHostileGroup(ev, pt, ctx.ploc) == 0 then return false, "spawner indisponível" end
        return true
    end,
    step = function(ev, ctx, dt)
        local st = ev.m.state
        if st == "spawning" then
            if spawnsReady(ev, 1) then fire(ev, "spawned"); ev.approachAt = S.clock end
            return
        end
        updateSpawns(ev)
        if st == "approach" then
            local provoked, nearest = ambushProvoked(ev, ctx)
            if provoked or nearest < CONFIG.AmbushWarnDist then
                ambushWarn(ev, ctx)
                fire(ev, provoked and "provoked" or "near")
                if provoked then ambushEngage(ev, ctx) end
                return
            end
            ev.stuck = ev.stuck or {}
            if Logic.stuckTimer(ev.stuck, nearest, dt, CONFIG, ctx.ploc) or S.clock - ev.approachAt > CONFIG.AmbushApproachMaxSec then
                endEvent("unreachable") -- nunca chegaram: sem aviso de longe, somem fora da vista
                return
            end
            ev.anchor = ev.site
            for i, rec in ipairs(recsOf(ev, "hostile")) do
                if recAlive(ev, rec) then
                    order(ev, rec, Logic.ringPoint(ctx.ploc, i * 2.1, 500), 200)
                end
            end
            return
        end
        stepCombat(ev, ctx, dt, "emboscada")
    end,
}

---------------------------------------------------------------------------
-- Emboscada de carro (padrão da viatura do MafiaPolice: spawner de carro + equipe sentada +
-- FollowSplinePath no rastro do jogador; desembarque só parado)
---------------------------------------------------------------------------
local function makeHolder(ev)
    local w = world()
    local actorCls, splineCls = native("/Script/Engine.Actor"), native("/Script/Engine.SplineComponent")
    local kml = native("/Script/Engine.Default__KismetMathLibrary")
    if not (valid(w) and actorCls and splineCls and kml) then return false end
    local ok, holder = pcall(function() return w:SpawnActor(actorCls, { X = 0, Y = 0, Z = 0 }, { Pitch = 0, Yaw = 0, Roll = 0 }) end)
    if not (ok and alive(holder)) then return false end
    addTag(holder, ROOT_TAG); addTag(holder, ev.tag)
    local okC, comp = pcall(function()
        local xf = kml:MakeTransform({ X = 0, Y = 0, Z = 0 }, { Pitch = 0, Yaw = 0, Roll = 0 }, { X = 1, Y = 1, Z = 1 })
        return holder:AddComponentByClass(splineCls, false, xf, false)
    end)
    if not (okC and valid(comp)) then destroy(holder); return false end
    local rec = { role = "holder", kind = "holder", phase = "live", addr = addrOf(holder), at = S.clock }
    ev.actors[#ev.actors + 1] = rec
    ev.roles.holder = rec
    ev.live[rec.addr] = holder
    return true
end

local function holderSpline(ev)
    local h = actorOf(ev, ev.roles.holder)
    if not h then return nil end
    local cls = native("/Script/Engine.SplineComponent")
    local sp = nil
    pcall(function() sp = h:K2_GetRootComponent() end)
    if not (valid(sp) and cls) then return nil end
    local ok, isS = pcall(function() return sp:IsA(cls) end)
    if ok and isS then return sp end
    return nil
end

local function driveCar(ev, car, ctx)
    local sp = holderSpline(ev)
    local cl = locOf(car)
    if not (sp and cl) then return false end
    local pts = { cl }
    -- trecho do rastro a partir do ponto mais perto do carro
    local best, bestD = nil, math.huge
    for i, c in ipairs(ev.path) do
        local d = dist2(c, cl)
        if d < bestD then best, bestD = i, d end
    end
    for i = (best or (#ev.path + 1)), #ev.path do
        local c = ev.path[i]
        if dist2(c, pts[#pts]) > 300 then pts[#pts + 1] = { X = c.X, Y = c.Y, Z = c.Z } end
    end
    if dist2(ctx.ploc, pts[#pts]) > 300 then pts[#pts + 1] = { X = ctx.ploc.X, Y = ctx.ploc.Y, Z = ctx.ploc.Z } end
    if #pts < 2 then return false end
    local ok = pcall(function()
        sp:SetSplinePoints(pts, 1, true)
        car:StartEngine(true)
        car:SetAIStyle(0)
        car:SetAISpeedLimit(CONFIG.CarSpeedLimit)
        car:SetBrake(0); car:SetHandbrake(0)
        car:FollowSplinePath(sp, 1, true, true, false, false)
    end)
    ev.repathAt = S.clock
    return ok
end

-- Saída animada do jogo (UNeroVehicleDismountAsyncAction), como na viatura.
local function crewStartDismount(ev)
    local act = native("/Script/Nero.Default__NeroVehicleDismountAsyncAction")
    if not act then return false end
    for _, rec in ipairs(recsOf(ev, "hostile")) do
        local a = actorOf(ev, rec)
        if rec.seated and a and charAlive(a) then
            pcall(function()
                local x = act:DismountCharacterFromVehicle(a, a, true, true)
                if valid(x) then x:Activate() end
            end)
        end
    end
    return true
end

HANDLERS.ambush_car = {
    start = function(ev, ctx)
        local crumbs, j = S.crumbs, nil
        for i = #crumbs, 1, -1 do
            local d = dist2(crumbs[i], ctx.ploc)
            if d >= CONFIG.CarTrailMin and d <= CONFIG.CarTrailMax
                and Logic.outOfView(ctx.cam and ctx.cam.fwd, ctx.cam and ctx.cam.loc or ctx.ploc, crumbs[i], CONFIG) then
                j = i; break
            end
        end
        if not j then return false, "sem rastro do jogador" end
        local c = crumbs[j]
        local nxt = crumbs[j + 1] or ctx.ploc
        ev.path = {}
        for i = j, #crumbs do ev.path[#ev.path + 1] = { X = crumbs[i].X, Y = crumbs[i].Y, Z = crumbs[i].Z } end
        ev.site = { X = c.X, Y = c.Y, Z = c.Z }
        if not spawnActor(ev, "car", "car", "car", c, yawTo(c, nxt)) then return false, "spawner de carro indisponível" end
        return true
    end,
    step = function(ev, ctx, dt)
        local st = ev.m.state
        local carRec = ev.roles.car
        if st == "spawning" then
            local ready, pending = updateSpawns(ev)
            if pending > 0 then return end
            if ready == 0 then endEvent("spawn_failed"); return end
            local car = actorOf(ev, carRec)
            local cl = car and locOf(car)
            if not cl then endEvent("spawn_failed"); return end
            local yaw = carRec.yaw or 0
            local mix = Logic.hostileMix("ambush_car", S.threat.level, CONFIG)
            for i, kind in ipairs(mix) do
                local side = math.rad(yaw + ((i % 2 == 1) and 90 or -90))
                local back = (i > 2) and -250 or 0
                local p = { X = cl.X + math.cos(side) * 300 + math.cos(math.rad(yaw)) * back,
                    Y = cl.Y + math.sin(side) * 300 + math.sin(math.rad(yaw)) * back, Z = cl.Z }
                local rec = spawnActor(ev, "h" .. i, "hostile", kind, p, yaw)
                if rec then rec.seat = i - 1 end
            end
            fire(ev, "spawned")
            ev.boardAt = S.clock
            return
        end
        local car = actorOf(ev, carRec)
        if not car then
            -- sem carro: vira emboscada a pé
            if st == "boarding" or st == "driving" or st == "dismount" then
                if st == "boarding" then fire(ev, "out") else ev.m.state = "warn" end
                ambushWarn(ev, ctx)
            end
            stepCombat(ev, ctx, dt, "emboscada de carro")
            return
        end
        if isPlayerVehicle(car) and (st == "boarding" or st == "driving" or st == "dismount") then
            ev.m.state = "warn"; ambushWarn(ev, ctx)
            return
        end
        if st == "boarding" then
            local _, pending = updateSpawns(ev)
            local seated, driver = 0, false
            for _, rec in ipairs(recsOf(ev, "hostile")) do
                local a = actorOf(ev, rec)
                if a and not rec.seated and rec.seat then
                    local seat = seatAt(car, rec.seat)
                    if seat then
                        local ok = pcall(function() seat:EnterSeat(a) end)
                        if ok then rec.seated = true end
                    end
                end
                if rec.seated then
                    seated = seated + 1
                    if rec.seat == 0 then driver = true end
                end
            end
            local timeout = S.clock - ev.boardAt > CONFIG.SpawnTimeoutSec
            if (pending == 0 or timeout) and aliveCount(ev, "hostile") == 0 then
                endEvent("spawn_failed") -- nenhum bandido nasceu: sem evento (o carro some fora da vista)
                return
            end
            if pending == 0 or timeout then
                if driver and makeHolder(ev) and driveCar(ev, car, ctx) then
                    fire(ev, "seated")
                    ev.driveAt = S.clock
                    dbg(string.format("carro partiu com %d bandidos", seated))
                else
                    -- não sentou/sem spline: desce quem sentou e vira chegada "do carro estacionado"
                    local seats = seatsOf(car)
                    if seats and seated > 0 then pcall(function() seats:EjectAllCharacters() end) end
                    for _, rec in ipairs(recsOf(ev, "hostile")) do rec.seated = false end
                    fire(ev, "out")
                    ambushWarn(ev, ctx)
                end
            end
            return
        end
        if st == "driving" then
            local cl = locOf(car)
            local d = cl and dist2(cl, ctx.ploc) or math.huge
            -- o rastro continua: o carro segue o jogador que se mexe
            local lastP = ev.path[#ev.path]
            if not lastP or dist2(lastP, ctx.ploc) > CONFIG.CrumbStep then
                ev.path[#ev.path + 1] = { X = ctx.ploc.X, Y = ctx.ploc.Y, Z = ctx.ploc.Z }
                if #ev.path > CONFIG.CrumbMax then table.remove(ev.path, 1) end
            end
            local driverAlive = false
            for _, rec in ipairs(recsOf(ev, "hostile")) do
                if rec.seat == 0 and rec.seated and recAlive(ev, rec) then driverAlive = true end
            end
            local provoked = shotNear(cl, CONFIG.AmbushProvokeDist, ev.startAt) or not driverAlive
            if d < CONFIG.CarStopDist or provoked or S.clock - ev.driveAt > CONFIG.CarDriveTimeoutSec then
                stopCar(car)
                fire(ev, provoked and "provoked" or "arrived")
                ev.stopAt = S.clock
                return
            end
            if S.clock - (ev.repathAt or 0) > 3 then driveCar(ev, car, ctx) end
            return
        end
        if st == "dismount" then
            local kmh = speedKmh(car)
            local stopped = kmh < CONFIG.CarStoppedKmh
            if not ev.dismountAt then
                if stopped or S.clock - ev.stopAt > 6 then
                    stopCar(car)
                    crewStartDismount(ev)
                    ev.dismountAt = S.clock
                end
                return
            end
            local set, n = seatedAddrs(car)
            local anySeated = false
            for _, rec in ipairs(recsOf(ev, "hostile")) do
                if rec.addr and set[rec.addr] then anySeated = true end
            end
            if anySeated and S.clock - ev.dismountAt >= CONFIG.CarDismountTimeoutSec and stopped then
                local seats = seatsOf(car)
                if seats then pcall(function() seats:EjectAllCharacters() end) end
                anySeated = false
            end
            if not anySeated or S.clock - ev.dismountAt > 15 then
                if anySeated then dbg("bandidos ainda sentados (" .. n .. "): hostis no carro") end
                for _, rec in ipairs(recsOf(ev, "hostile")) do rec.seated = false end
                fire(ev, "out")
                ambushWarn(ev, ctx)
            end
            return
        end
        updateSpawns(ev)
        stepCombat(ev, ctx, dt, "emboscada de carro")
    end,
}

---------------------------------------------------------------------------
-- Roubo (rua e loja)
---------------------------------------------------------------------------
local function keepHandsUp(ev, rec)
    if not recAlive(ev, rec) then return end
    if S.clock - (rec.animAt or -10) < 1 then return end
    rec.animAt = S.clock
    local a = actorOf(ev, rec)
    if a and not montagePlaying(a) then playMontage(a, "handsUp") end
end

local function thiefFlee(ev, ctx, rec)
    rec.fleeing = true
    local l = recLoc(ev, rec)
    if l then
        local a = math.atan(l.Y - ctx.ploc.Y, l.X - ctx.ploc.X)
        rec.fleeTo = Logic.ringPoint(l, a, 6000)
        order(ev, rec, rec.fleeTo, 200, true)
    end
end

local function robberyStart(ev, ctx)
    local pt = spawnPoint(ctx.ploc, CONFIG.SpawnMin, CONFIG.SpawnMax, ctx.cam)
    if not pt then return false, "sem ponto de spawn" end
    ev.site = pt
    local a = math.random() * math.pi * 2
    local tp = nearPoint(pt, a, 120)
    local victimKey = (ev.variant == "rob_shop") and "civ_merchant" or ((math.random() < 0.5) and "civ_female" or "civ_male")
    if not spawnActor(ev, "victim", "civ", victimKey, pt, yawTo(pt, tp)) then return false, "spawner de civil indisponível" end
    if not spawnActor(ev, "thief", "hostile", "pistolero", tp, yawTo(tp, pt)) then return false, "spawner de ladrão indisponível" end
    if ev.variant == "rob_shop" then
        local lp = nearPoint(pt, a + 2.2, 350)
        spawnActor(ev, "lookout", "hostile", (S.threat.level >= 2) and "shotgunner" or "pistolero", lp, yawTo(lp, ctx.ploc))
    end
    ev.mapName = variantTitle(ev.variant)
    ev.mapDesc = T("Alguém está sendo roubado.", "Someone is being robbed.")
    return true
end

local function robberyStep(ev, ctx, dt)
    local st = ev.m.state
    local victim, thief, lookout = ev.roles.victim, ev.roles.thief, ev.roles.lookout
    if st == "spawning" then
        if spawnsReady(ev, 2) then
            if not (recAlive(ev, victim) and recAlive(ev, thief)) then endEvent("spawn_failed"); return end
            fire(ev, "spawned")
        end
        return
    end
    updateSpawns(ev)
    if st == "robbing" or st == "alert" then
        keepHandsUp(ev, victim)
        local tl = recLoc(ev, thief)
        local d = tl and dist2(tl, ctx.ploc) or math.huge
        if not recAlive(ev, thief) then
            if not thief.dead then endEvent("escaped_thief"); return end -- sumiu (não morreu)
            ev.lootLoc = thief.lastLoc or ev.site
            ev.engaged = true
            fire(ev, "killed")
            toast(T("O ladrão largou o dinheiro.", "The thief dropped the money."), "loot")
            setObjective(variantTitle(ev.variant), T("Pegue o dinheiro", "Grab the money"))
            return
        end
        if st == "robbing" and d < CONFIG.RobNoticeDist then
            fire(ev, "noticed")
            ev.noticed = true
            ev.mapLoc = ev.site
            say(who("victim"), T("Socorro! Ele levou o meu dinheiro!", "Help! He took my money!"), "warn")
            speak(ev, victim, "civ_panic")
            setObjective(variantTitle(ev.variant), T("Detenha o ladrão", "Stop the thief"))
            return
        end
        shout(ev, victim, "civ_panic", CONFIG.ShoutVictimSec, ctx.ploc)
        local triggered = d < CONFIG.RobTriggerDist or shotNear(tl, CONFIG.AmbushProvokeDist, ev.startAt)
            or (lookout and lookout.phase == "live" and not recAlive(ev, lookout))
        if triggered then
            ev.engaged = true
            if lookout and recAlive(ev, lookout) then engage(ev, ctx, { lookout }) end
            if math.random() < CONFIG.RobFleeChance then
                thiefFlee(ev, ctx, thief)
                fire(ev, "flee")
                setObjective(variantTitle(ev.variant), T("O ladrão está fugindo", "The thief is running"))
            else
                engage(ev, ctx, { thief })
                fire(ev, "fight")
                say(who("thief"), T("Isto não é da sua conta!", "This is none of your business!"), "warn")
                speak(ev, thief, "hostile_attack")
                setObjective(variantTitle(ev.variant), T("O ladrão vai reagir", "The thief is fighting back"))
            end
            ev.chaseAt = S.clock
            return
        end
        if S.clock - ev.startAt > CONFIG.RobIgnoreSec then
            fire(ev, "ignored")
            if ev.noticed then toast(T("Melhor não se meter.", "Best not to get involved."), "info") end
            hidePrompt(); clearObjective(); ev.mapLoc = nil
            if recAlive(ev, thief) then walkAway(actorOf(ev, thief), ctx.ploc, 4000) end
            return
        end
        -- o ladrão encara a vítima
        if S.clock - (ev.faceAt or -10) > 2 and tl then
            ev.faceAt = S.clock
            local vl = recLoc(ev, victim)
            if vl then faceYaw(actorOf(ev, thief), yawTo(tl, vl)) end
        end
        return
    end
    if st == "leaving" then
        if S.clock - ev.phaseAt > 10 then fire(ev, "gone"); endEvent("ignored") end
        return
    end
    if st == "fleeing" or st == "fighting" then
        ev.mapLoc = thief.lastLoc or ev.site
        if not recAlive(ev, thief) then
            if not thief.dead then
                fire(ev, "escaped")
                cry(ev, victim)
                endEvent("escaped_thief", { msg = T("Ele fugiu com o dinheiro.", "He got away with the money."), kind = "warn" })
                return
            end
            ev.lootLoc = thief.lastLoc or ev.site
            fire(ev, "killed")
            toast(T("O ladrão largou o dinheiro.", "The thief dropped the money."), "loot")
            setObjective(variantTitle(ev.variant), T("Pegue o dinheiro", "Grab the money"))
            return
        end
        local tl = recLoc(ev, thief)
        local d = tl and dist2(tl, ctx.ploc) or math.huge
        ev.anchor = tl or ev.anchor
        shout(ev, victim, "civ_panic", CONFIG.ShoutVictimSec, ctx.ploc)
        if st == "fleeing" then
            if thief.fleeTo then order(ev, thief, thief.fleeTo, 200) end
            if not thief.shotRolled and shotNear(tl, 1500, ev.chaseAt) then
                thief.shotRolled = true
                if math.random() < 0.3 then engage(ev, ctx, { thief }) end -- encurralado, reage
            end
        end
        if d > CONFIG.RobEscapeDist or (st == "fleeing" and S.clock - ev.chaseAt > CONFIG.RobEscapeSec) then
            fire(ev, "escaped")
            local vic = recAlive(ev, victim)
            if vic then cry(ev, victim) end
            endEvent("escaped_thief", { msg = T("Ele fugiu com o dinheiro.", "He got away with the money."), kind = "warn" })
            if vic then dbg("vítima ficou sem o dinheiro") end
        end
        return
    end
    if st == "loot" then
        ev.mapLoc = ev.lootLoc
        ev.anchor = ev.lootLoc
        local near = ev.lootLoc and dist2(ev.lootLoc, ctx.ploc) < CONFIG.RobLootRadius and ctx.onFoot
        if near then showPrompt("pickup", T("Pegar o dinheiro", "Pick up the money")) elseif S.prompt == "pickup" then hidePrompt() end
        if ev.picked then
            hidePrompt()
            fire(ev, "picked")
            ev.carryAt = S.clock
            toast(T("Você pegou o dinheiro.", "You picked up the money."), "loot")
            if recAlive(ev, victim) then
                local a = actorOf(ev, victim)
                if a then stopMove(a); pcall(function() a:StopAnimMontage(nil) end) end
                setObjective(variantTitle(ev.variant), T("Devolva à vítima ou fique com ele", "Return it to the victim or keep it"))
            end
            return
        end
        if S.clock - ev.phaseAt > CONFIG.RobLootExpireSec then fire(ev, "expired"); endEvent("ignored") end
        return
    end
    if st == "carrying" then
        local vAlive = recAlive(ev, victim)
        local vl = vAlive and recLoc(ev, victim) or nil
        ev.mapLoc = vl
        local d = vl and dist2(vl, ctx.ploc) or math.huge
        if vAlive and d < CONFIG.RobReturnRadius and ctx.onFoot then
            showPrompt("return", T("Devolver o dinheiro", "Return the money"))
        elseif S.prompt == "return" then
            hidePrompt()
        end
        if ev.returned then
            fire(ev, "returned")
            say(who("victim"), T("Deus te abençoe. Aceite isto.", "God bless you. Take this."), "success")
            speak(ev, victim, "civ_thanks")
            ev.paid = (ev.paid or 0) + pay(Logic.reward(CONFIG.RewardRobReturn, math.random(), CONFIG), "dinheiro devolvido")
            endEvent("returned")
            return
        end
        if not vAlive or d > CONFIG.RobKeepDist or S.clock - ev.carryAt > CONFIG.RobCarryMaxSec then
            fire(ev, "kept")
            if vAlive then
                say(who("victim"), T("Você não é melhor do que ele!", "You're no better than him!"), "warn")
                speak(ev, victim, "civ_curse")
            end
            ev.paid = (ev.paid or 0) + pay(Logic.reward(CONFIG.RewardRobKeep, math.random(), CONFIG), "dinheiro do roubo")
            endEvent("kept")
        end
    end
end

HANDLERS.rob_street = { start = robberyStart, step = robberyStep }
HANDLERS.rob_shop = { start = robberyStart, step = robberyStep }

---------------------------------------------------------------------------
-- Briga de rua (roteirizada: montagens alternadas + HP simulado)
---------------------------------------------------------------------------
HANDLERS.fight = {
    start = function(ev, ctx)
        local c = spawnPoint(ctx.ploc, CONFIG.SpawnMin, CONFIG.SpawnMax, ctx.cam)
        if not c then return false, "sem ponto de spawn" end
        ev.site = c
        local a = math.random() * math.pi * 2
        local p1, p2 = nearPoint(c, a, 75), nearPoint(c, a + math.pi, 75)
        if not spawnActor(ev, "f1", "civ", "civ_male", p1, yawTo(p1, p2)) then return false, "spawner de civil indisponível" end
        if not spawnActor(ev, "f2", "civ", "civ_male", p2, yawTo(p2, p1)) then return false, "spawner de civil indisponível" end
        ev.roles.f1.voice = Logic.pickSpeaker(CONFIG.VoiceLines, "fighter", 1)
        ev.roles.f2.voice = Logic.pickSpeaker(CONFIG.VoiceLines, "fighter", 2)
        local n = math.random(CONFIG.FightCrowdMin, math.max(CONFIG.FightCrowdMin, CONFIG.FightCrowdMax))
        for i = 1, n do
            local ang = a + math.pi / 2 + (i - 1) * (2 * math.pi / n) + (math.random() - 0.5) * 0.5
            local p = nearPoint(c, ang, CONFIG.FightCrowdRadius)
            spawnActor(ev, "c" .. i, "civ", (math.random() < 0.6) and "civ_male" or "civ_female", p, yawTo(p, c))
        end
        ev.hp = { 100, 100 }
        ev.duration = CONFIG.FightDurationMin + math.random() * (CONFIG.FightDurationMax - CONFIG.FightDurationMin)
        ev.dmgScale = Logic.fightDamageScale(ev.duration, CONFIG)
        ev.mapName = variantTitle("fight")
        ev.mapDesc = T("Uma roda de briga na rua.", "A fistfight in the street.")
        return true
    end,
    step = function(ev, ctx, dt)
        local st = ev.m.state
        local f1, f2 = ev.roles.f1, ev.roles.f2
        if st == "spawning" then
            if spawnsReady(ev, 2) then
                if not (recAlive(ev, f1) and recAlive(ev, f2)) then endEvent("spawn_failed"); return end
                fire(ev, "spawned")
                ev.brawlAt, ev.nextHit = S.clock, S.clock + 1
            end
            return
        end
        updateSpawns(ev)
        local center = ev.site
        local dCenter = dist2(center, ctx.ploc)
        if st == "brawling" then
            ev.mapLoc = ev.noticed and center or nil
            if not ev.noticed and dCenter < CONFIG.FightNoticeDist then
                ev.noticed = true
                toast(T("Uma briga na praça. Juntou gente.", "A brawl in the square. A crowd is gathering."), "info")
                setObjective(variantTitle("fight"), T("Assista ou aparte a briga", "Watch or break it up"))
            end
            -- espanto: tiro perto, arma apontada para alguém da roda, alguém morto
            local scared = shotNear(center, 3000, ev.startAt, true)
            for _, rec in ipairs(ev.actors) do
                if rec.phase == "live" and (not recAlive(ev, rec) or threatenedSince(rec.addr, ev.startAt)) then scared = true end
            end
            if scared then
                fire(ev, "scattered")
                hidePrompt()
                speak(ev, firstAlive(ev, "civ"), "civ_panic")
                for _, rec in ipairs(ev.actors) do
                    if recAlive(ev, rec) then rec.fled = true; civFlee(actorOf(ev, rec), ctx.ploc) end
                end
                ev.outcome = "scattered"
                return
            end
            -- apartar
            if dCenter < CONFIG.FightBreakDist and ctx.onFoot then
                showPrompt("breakup", T("Apartar a briga", "Break up the fight"))
            elseif S.prompt == "breakup" then
                hidePrompt()
            end
            if ev.breakup then
                hidePrompt()
                fire(ev, "broken")
                say(who("you"), T("Chega! Vão pra casa.", "Enough! Go home."), "info")
                local w = (ev.hp[1] >= ev.hp[2]) and f1 or f2
                if math.random() <= CONFIG.FightTipChance then
                    say(who("brawler"), T("Ele começou. Tome, pela confusão.", "He started it. Here, for the trouble."), "success")
                    ev.paid = (ev.paid or 0) + pay(Logic.reward(CONFIG.RewardFightTip, math.random(), CONFIG), "briga apartada")
                end
                for _, rec in ipairs(ev.actors) do
                    if recAlive(ev, rec) then
                        local a = actorOf(ev, rec)
                        pauseBrain(a, false)
                        walkAway(a, center, (rec == w) and 3500 or 3000)
                    end
                end
                ev.outcome = "broken"
                return
            end
            -- golpes
            local t = S.clock - ev.brawlAt
            if ev.react and S.clock >= ev.react.at then
                local r = ev.react
                ev.react = nil
                local def = (r.def == 1) and f1 or f2
                local a = actorOf(ev, def)
                if a then playMontage(a, (r.dmg >= 15 * (ev.dmgScale or 1)) and "heavy" or "hit") end
                if r.voiceDefender then speak(ev, def, (r.dmg >= 15 * (ev.dmgScale or 1)) and "fight_hit_heavy" or "fight_hit") end
            end
            local loser = Logic.fightLoser(ev.hp[1], ev.hp[2], t, ev.duration)
            if loser and not ev.react then
                local lr, wr = (loser == 1) and f1 or f2, (loser == 1) and f2 or f1
                local la, wa = actorOf(ev, lr), actorOf(ev, wr)
                if la then playMontage(la, "knockdown") end
                speak(ev, lr, "fight_hit_heavy")
                if wa then pauseBrain(wa, false); walkAway(wa, center, 3500) end
                ev.loser = loser
                fire(ev, "finished")
                ev.outcome = "watched"
                if ev.noticed then toast(T("A briga acabou.", "The fight is over."), "info") end
                hidePrompt()
                return
            end
            if S.clock - (ev.tauntAt or ev.brawlAt) > CONFIG.VoiceTauntSec and S.clock < ev.nextHit - 0.6 then
                ev.tauntAt = S.clock
                speak(ev, (math.random() < 0.5) and f1 or f2, "fight_taunt")
            end
            if S.clock >= ev.nextHit then
                local att = (math.random() < 0.5) and 1 or 2
                if ev.hp[att] < ev.hp[3 - att] and math.random() < 0.3 then att = 3 - att end
                local def = 3 - att
                local before = ev.hp[def]
                ev.hp[def] = Logic.fightHit(ev.hp[def], math.random(), CONFIG, ev.dmgScale,
                    (t < CONFIG.FightDurationMin) and 5 or 0) -- nocaute nunca antes do mínimo
                local aa, da = actorOf(ev, (att == 1) and f1 or f2), actorOf(ev, (def == 1) and f1 or f2)
                local al, dl = aa and locOf(aa), da and locOf(da)
                if aa and al and dl then faceYaw(aa, yawTo(al, dl)); faceYaw(da, yawTo(dl, al)) end
                if aa then playMontage(aa, "punch") end
                local dmg = before - ev.hp[def]
                -- um golpe, uma voz: esforço de quem bate ou dor de quem apanha (ritmo global)
                local voiceDefender = math.random() < 0.5
                if not voiceDefender then
                    speak(ev, (att == 1) and f1 or f2, (dmg >= 15 * (ev.dmgScale or 1)) and "fight_exert_heavy" or "fight_exert")
                end
                ev.react = { at = S.clock + CONFIG.FightReactDelay, def = def, dmg = dmg, voiceDefender = voiceDefender }
                ev.nextHit = S.clock + Logic.fightInterval(math.random(), CONFIG)
            end
            return
        end
        if st == "aftermath" then
            if ev.loser and not ev.loserLeft and S.clock - ev.phaseAt > 3 then
                ev.loserLeft = true
                local lr = (ev.loser == 1) and f1 or f2
                local la = actorOf(ev, lr)
                if la then pauseBrain(la, false); walkAway(la, center, 3000) end
                for _, rec in ipairs(ev.actors) do
                    if rec.role:sub(1, 1) == "c" and recAlive(ev, rec) then
                        local a = actorOf(ev, rec)
                        pauseBrain(a, false); walkAway(a, center, 2500)
                    end
                end
            end
            if S.clock - ev.phaseAt > 6 then
                fire(ev, "gone")
                endEvent(ev.outcome or "watched")
            end
        end
    end,
}

---------------------------------------------------------------------------
-- Pedido de ajuda (comum: o civil vem até o jogador e pede; "E Ouvir")
---------------------------------------------------------------------------
local function helpStart(ev, ctx)
    local pt = spawnPoint(ctx.ploc, CONFIG.HelpSpawnMin, CONFIG.HelpSpawnMax, ctx.cam)
    if not pt then return false, "sem ponto de spawn" end
    ev.site = pt
    ev.female = math.random() < 0.6
    if not spawnActor(ev, "client", "civ", ev.female and "civ_female" or "civ_male", pt, yawTo(pt, ctx.ploc)) then
        return false, "spawner de civil indisponível"
    end
    return true
end

-- Fases comuns approach/asking. Devolve true se tratou o tick.
local function helpCommon(ev, ctx)
    local st = ev.m.state
    local client = ev.roles.client
    if st == "spawning" then
        if spawnsReady(ev, 1) then fire(ev, "spawned"); ev.approachAt = S.clock end
        return true
    end
    -- única coleta do tick nas variantes de ajuda (os handlers leem ev.spawnReady/Pending)
    ev.spawnReady, ev.spawnPending = updateSpawns(ev)
    if (st == "approach" or st == "asking") and not recAlive(ev, client) then
        endEvent("client_died"); return true
    end
    if st == "approach" then
        local cl = recLoc(ev, client)
        local d = cl and dist2(cl, ctx.ploc) or math.huge
        if d < CONFIG.HelpAskDist then
            local a = actorOf(ev, client)
            if a then stopMove(a); faceYaw(a, yawTo(cl, ctx.ploc)); playMontage(a, "callHelp") end
            say(who("passer"), T("Senhor, por favor, preciso de ajuda.", "Signore, please, I need help."), "info")
            speak(ev, client, "civ_panic")
            fire(ev, "reached")
            return true
        end
        ev.stuck = ev.stuck or {}
        if Logic.stuckTimer(ev.stuck, d, CONFIG.TickMs / 1000, CONFIG, ctx.ploc) then endEvent("unreachable"); return true end
        if S.clock - ev.approachAt > CONFIG.HelpApproachSec or (not ctx.onFoot and ctx.kmh > 20) then
            fire(ev, "ignored")
            endEvent("ignored")
            return true
        end
        shout(ev, client, "civ_panic", CONFIG.ShoutPleaSec, ctx.ploc)
        order(ev, client, ctx.ploc, 150)
        return true
    end
    if st == "asking" then
        local cl = recLoc(ev, client)
        local d = cl and dist2(cl, ctx.ploc) or math.huge
        if d < CONFIG.HelpAskDist * 2 and ctx.onFoot then
            showPrompt("listen", T("Ouvir", "Listen"))
        elseif S.prompt == "listen" then
            hidePrompt()
        end
        if not ev.accepted then shout(ev, client, "civ_panic", CONFIG.ShoutPleaSec, ctx.ploc) end
        if ev.accepted then
            hidePrompt()
            fire(ev, "accepted")
            return false -- a variante trata o aceite neste mesmo tick
        end
        if S.clock - ev.phaseAt > CONFIG.HelpAskSec or d > CONFIG.HelpAskGiveUpDist then
            fire(ev, "ignored")
            endEvent("ignored", { msg = T("Melhor não se meter.", "Best not to get involved.") })
        end
        return true
    end
    return false
end

-- Cliente segue o jogador (MoveToLocation a cada MoveOrderSec, padrão do MafiaAllies).
local function followPlayer(ev, ctx)
    local client = ev.roles.client
    local cl = recLoc(ev, client)
    if not cl then return nil end
    local d = dist2(cl, ctx.ploc)
    -- Corre quando o jogador se afasta e volta a andar perto dele (MaxWalkSpeed, como no
    -- MafiaAllies; o civil anda a ~150 por padrão e ficava para trás).
    local want = d > CONFIG.EscortRunDist and CONFIG.EscortRunSpeed or CONFIG.EscortWalkSpeed
    if client.speedSet ~= want then
        local a = actorOf(ev, client)
        local ok, cm = pcall(function() return a and a.CharacterMovement end)
        if ok and valid(cm) then
            local okW = pcall(function() cm.MaxWalkSpeed = want end)
            if okW then client.speedSet = want end
        end
    end
    if d > CONFIG.EscortFollowDist then order(ev, client, ctx.ploc, CONFIG.EscortFollowDist * 0.6) end
    return cl
end

local function escortDestination(ctx)
    local first = nil
    for _ = 1, 3 do
        local p = spawnPoint(ctx.ploc, CONFIG.EscortMin, CONFIG.EscortMax, nil, true)
        if p and not Logic.siteBlocked(S.sites, p, S.clock, CONFIG) then return p end
        first = first or p
    end
    return first -- todos perto de locais recentes: aceita o primeiro válido
end

local function escortAccept(ev, ctx)
    ev.dest = escortDestination(ctx)
    if not ev.dest then endEvent("failed", { msg = T("Ela desistiu e foi embora.", "She gave up and left.") }); return false end
    say(who("passer"), T("Tem dois homens atrás de mim desde o mercado.", "Two men have followed me since the market."), "info")
    local cl = recLoc(ev, ev.roles.client) or ctx.ploc
    ev.startDist = math.max(1, dist2(cl, ev.dest))
    ev.mapLoc = ev.dest
    ev.mapName = T("Destino da escolta", "Escort destination")
    ev.mapDesc = T("Leve a pessoa em segurança até aqui.", "Get them here safely.")
    ev.engagedEscort = true
    return true
end

local function escortStep(ev, ctx, dt, trap)
    local client = ev.roles.client
    local cl = followPlayer(ev, ctx)
    if not recAlive(ev, client) then
        if not trap or ev.m.state == "escort" then
            fire(ev, "died")
            endEvent("client_died", { msg = T("Você não conseguiu protegê-la.", "You couldn't protect her."), kind = "warn" })
            return
        end
    end
    ev.anchor = cl
    ev.followStuck = ev.followStuck or {}
    if cl and Logic.stuckTimer(ev.followStuck, dist2(cl, ctx.ploc), dt, CONFIG, ctx.ploc) then
        endEvent("unreachable", { msg = T("Ela não conseguiu acompanhar você.", "She couldn't keep up with you.") })
        return
    end
    local dd = cl and dist2(cl, ev.dest) or math.huge
    setObjective(T("Escolte até o destino", "Escort to the destination"), string.format("%d m", math.floor(dd / 1000 + 0.5) * 10))
    local arrived = dd < CONFIG.EscortArriveDist and dist2(ctx.ploc, ev.dest) < CONFIG.EscortArriveDist * 2
    if arrived then
        if trap then
            fire(ev, "arrived")
            local a = actorOf(ev, client)
            if a then client.fled = true; civFlee(a, ctx.ploc) end
            local pt = spawnPoint(ev.dest, 2500, 3500, ctx.cam) or spawnPoint(ev.dest, 2000, 3000, ctx.cam, true)
            if not pt or spawnHostileGroup(ev, pt, ctx.ploc, "t") == 0 then
                endEvent("failed", { msg = T("Ela sumiu sem dizer nada.", "She vanished without a word.") })
                return
            end
            ev.trapSpawned = true
            return
        end
        fire(ev, "arrived")
        say(who("passer"), T("Obrigada. Não sei o que teria feito sem o senhor.", "Thank you. I don't know what I'd have done without you."), "success")
        speak(ev, client, "civ_thanks")
        ev.paid = (ev.paid or 0) + pay(Logic.reward(CONFIG.RewardEscort, math.random(), CONFIG), "escolta")
        endEvent("escorted")
        return
    end
    if not trap and ev.m.state == "escort" and Logic.progress(ev.startDist, dd) >= 0.5 then
        if S.clock - (ev.pursueTryAt or -10) < 3 then return end
        ev.pursueTryAt = S.clock
        local pt = spawnPoint(ctx.ploc, 2500, 4000, ctx.cam)
        if pt and spawnHostileGroup(ev, pt, ctx.ploc, "p") > 0 then
            fire(ev, "halfway")
            ev.pursueAt = S.clock
            say(who("passer"), T("São eles! Estão vindo!", "It's them! They're coming!"), "warn")
            speak(ev, client, "civ_panic")
        end
        return
    end
    if ev.m.state == "pursued" then
        if firstAlive(ev, "hostile") then shout(ev, client, "civ_panic", CONFIG.ShoutPanicSec, ctx.ploc) end
        local ready = ev.spawnReady or 0
        if not ev.pursuitEngaged and ready > 0 and S.clock - ev.pursueAt >= CONFIG.EscortGraceSec + 1 then
            ev.pursuitEngaged = true
            engage(ev, ctx)
            speak(ev, firstAlive(ev, "hostile"), "hostile_spot")
        end
    end
end

HANDLERS.help_shop = {
    start = helpStart,
    step = function(ev, ctx, dt)
        if helpCommon(ev, ctx) then return end
        local st = ev.m.state
        if st == "goto" and not ev.shopSite then
            local sp = spawnPoint(ctx.ploc, CONFIG.HelpShopMin, CONFIG.HelpShopMax, ctx.cam)
                or spawnPoint(ctx.ploc, CONFIG.HelpShopMin, CONFIG.HelpShopMax, ctx.cam, true)
            if not sp then endEvent("failed", { msg = T("Ele desistiu e foi embora.", "He gave up and left.") }); return end
            ev.shopSite = sp
            local a = math.random() * math.pi * 2
            spawnActor(ev, "keeper", "civ", "civ_merchant", sp, a)
            for i = 1, 2 do
                local p = nearPoint(sp, a + (i == 1 and 0.6 or -0.6), 150)
                spawnActor(ev, "g" .. i, "hostile", "pistolero", p, yawTo(p, sp))
            end
            say(who("passer"), T("Uns capangas estão ameaçando o lojista ali adiante.", "Some thugs are threatening the shopkeeper up ahead."), "info")
            ev.mapLoc = sp
            ev.mapName = variantTitle("help_shop")
            ev.mapDesc = T("Capangas ameaçando um lojista.", "Thugs threatening a shopkeeper.")
            ev.gotoAt = S.clock
            return
        end
        ev.anchor = ev.shopSite
        local keeper = ev.roles.keeper
        if (ev.spawnPending or 0) == 0 and #recsOf(ev, "hostile") == 0 and S.clock - (ev.gotoAt or S.clock) > 1 then
            endEvent("failed", { msg = T("Ele desistiu e foi embora.", "He gave up and left.") })
            return
        end
        if st == "goto" then
            setObjective(variantTitle("help_shop"), distText(ctx.ploc, ev.shopSite))
            keepHandsUp(ev, keeper)
            shout(ev, keeper, "civ_panic", CONFIG.ShoutVictimSec, ctx.ploc)
            local d = dist2(ctx.ploc, ev.shopSite)
            local provoked = shotNear(ev.shopSite, 3000, ev.gotoAt)
            for _, rec in ipairs(recsOf(ev, "hostile")) do if not recAlive(ev, rec) then provoked = true end end
            if d < CONFIG.HelpShopEngageDist or provoked then
                fire(ev, "engaged")
                ev.engaged = true
                for _, rec in ipairs(recsOf(ev, "hostile")) do
                    if recAlive(ev, rec) then
                        if math.random() < CONFIG.RobFleeChance and not provoked then thiefFlee(ev, ctx, rec) else engage(ev, ctx, { rec }) end
                    end
                end
                say(who("bandit"), T("Vamos embora, rápido!", "Let's go, quickly!"), "warn")
                speak(ev, firstAlive(ev, "hostile"), "hostile_rally")
            end
            return
        end
        if st == "clearing" then
            local thugs = {}
            for _, rec in ipairs(recsOf(ev, "hostile")) do
                local isAlive = recAlive(ev, rec)
                local l = isAlive and recLoc(ev, rec) or nil
                if isAlive and rec.fleeing and rec.fleeTo and not rec.engaged then order(ev, rec, rec.fleeTo, 200) end
                thugs[#thugs + 1] = { alive = isAlive, engaged = rec.engaged == true,
                    fleeing = rec.fleeing == true and not rec.engaged, dist = l and dist2(l, ev.shopSite) or math.huge }
            end
            local left = Logic.shopThugsLeft(thugs, CONFIG)
            local nearestE = math.huge
            for i, rec in ipairs(recsOf(ev, "hostile")) do
                local t = thugs[i]
                if t and t.alive and t.engaged and rec.lastLoc then nearestE = math.min(nearestE, dist2(rec.lastLoc, ctx.ploc)) end
            end
            ev.clearStuck = ev.clearStuck or {}
            if left > 0 and nearestE < math.huge and Logic.stuckTimer(ev.clearStuck, nearestE, dt, CONFIG, ctx.ploc) then
                endEvent("unreachable", { msg = T("Os capangas desistiram e foram embora.", "The thugs gave up and left.") })
                return
            end
            setObjective(variantTitle("help_shop"), string.format(T("%d capanga(s)", "%d thug(s)"), left))
            if left > 0 then shout(ev, keeper, "civ_panic", CONFIG.ShoutPanicSec, ctx.ploc) end
            if left == 0 then
                fire(ev, "cleared")
                if recAlive(ev, keeper) then
                    local a = actorOf(ev, keeper)
                    if a then pcall(function() a:StopAnimMontage(nil) end) end
                    say(who("shopkeeper"), T("Não esquecerei disto, signore.", "I won't forget this, signore."), "success")
                    speak(ev, keeper, "civ_thanks")
                    ev.paid = (ev.paid or 0) + pay(Logic.reward(CONFIG.RewardShop, math.random(), CONFIG), "loja defendida")
                    endEvent("helped")
                else
                    endEvent("failed", { msg = T("O lojista não resistiu.", "The shopkeeper didn't make it."), kind = "warn" })
                end
            end
        end
    end,
}

HANDLERS.help_escort = {
    start = helpStart,
    step = function(ev, ctx, dt)
        if helpCommon(ev, ctx) then return end
        if ev.m.state == "escort" and not ev.dest then
            if not escortAccept(ev, ctx) then return end
            local a = actorOf(ev, ev.roles.client)
            if a then pcall(function() a:StopAnimMontage(nil) end) end
        end
        escortStep(ev, ctx, dt, false)
    end,
}

HANDLERS.help_trap = {
    start = helpStart,
    step = function(ev, ctx, dt)
        if helpCommon(ev, ctx) then return end
        local st = ev.m.state
        if st == "escort" then
            if not ev.dest then
                if not escortAccept(ev, ctx) then return end
                local a = actorOf(ev, ev.roles.client)
                if a then pcall(function() a:StopAnimMontage(nil) end) end
            end
            escortStep(ev, ctx, dt, true)
            return
        end
        if st == "sprung" then
            local ready, pending = ev.spawnReady or 0, ev.spawnPending or 0
            if pending > 0 then return end
            if ready <= 1 and aliveCount(ev, "hostile") == 0 then endEvent("failed"); return end
            if not ev.trapWarned then
                ev.trapWarned = true
                ev.warnAt = S.clock
                ev.anchor = ev.dest
                ev.mapLoc = nil
                toast(T("Era uma armadilha.", "It was a setup."), "warn")
                speak(ev, firstAlive(ev, "hostile"), "hostile_warn")
                setObjective(variantTitle("ambush_foot"), T("Eles vão atirar", "They are about to shoot"))
            end
        end
        stepCombat(ev, ctx, dt, "armadilha", "trap_cleared")
    end,
}

---------------------------------------------------------------------------
-- Início, diretor, limpeza
---------------------------------------------------------------------------
local PROMPT_STATE = { loot = "pickup", carrying = "return", brawling = "breakup", asking = "listen" }

local function selfDefenseActive()
    local ev = S.ev
    if ev and (ev.engaged or ev.m.state == "fleeing") then return true end
    return S.clock < S.selfDefenseUntil
end

local function playerCtx(p)
    local ploc = locOf(p)
    if not ploc then return nil end
    local pv = playerVehicle(p)
    local cam = camera()
    -- Câmera com posição absurda (visto ao vivo 2026-11-29: Z = -6,8e9 com o jogador como view
    -- target): o teste de "fora da vista" falhava em todo ponto. Mede a vista a partir do jogador.
    if cam and dist3(cam.loc, ploc) > 5000 then cam.loc = vec(ploc) end
    return { p = p, ploc = ploc, pv = pv, onFoot = pv == nil, kmh = pv and speedKmh(pv) or 0, cam = cam }
end

local function worldHour()
    local mw = rawget(_G, "MafiaWorld")
    local st = type(mw) == "table" and mw.State or nil
    local h = type(st) == "table" and st.hour or nil
    if type(h) == "number" then return h end
    return nil
end

local function startEvent(variant, ctx, forced)
    local h = HANDLERS[variant]
    if not h then return false, "variante desconhecida" end
    if not S.assets.done then return false, "classes ainda não carregadas" end
    if S.assets.inert then return false, "nenhum spawner carregado (inerte)" end
    local ev = {
        variant = variant, type = TYPE_OF[variant], tag = newTag(), m = Logic.newMachine(variant),
        startAt = S.clock, phaseAt = S.clock, actors = {}, roles = {}, live = {}, far = {},
        forced = forced == true, paid = 0,
    }
    local okCall, okStart, why = pcall(h.start, ev, ctx)
    if not okCall then why = tostring(okStart); okStart = false end
    if not okStart then
        destroySpawners(ev.tag)
        for _, a in ipairs(actorsWithTag(ev.tag)) do destroy(a) end
        return false, why
    end
    S.ev = ev
    S.lastEventAt = S.clock
    S.history[#S.history + 1] = variant
    while #S.history > 10 do table.remove(S.history, 1) end
    Logic.rememberSite(S.sites, ev.site or ctx.ploc, S.clock, CONFIG)
    emit("event_started", { variant = variant })
    log(string.format("evento iniciado: %s%s (ameaça %d, %d atores pedidos)", variant,
        forced and " [forçado]" or "", S.threat.level or 0, #ev.actors))
    return true
end

local function gateCtx(ctx)
    local c = context()
    return {
        enabled = S.enabled, paused = false, alive = ctx ~= nil,
        mission = c.mission, job = c.jobActive or modJobActive(), cutscene = cinematic(),
        menu = menuOpen() or confirmOpen(), interior = inInterior(), wanted = wantedLevel(),
        sinceCombat = S.clock - S.lastCombatAt, active = S.ev ~= nil, sinceWorld = S.clock - S.worldAt,
    }
end

local function director(ctx)
    local ok, why = Logic.canStart(gateCtx(ctx), CONFIG)
    if not ok then dbg("diretor: espera (" .. why .. ")"); return end
    local since = S.clock - S.lastEventAt
    local p = Logic.startChance(since, CONFIG)
    local r = math.random()
    if r >= p then dbg(string.format("diretor: sem evento (intervalo %.0f s, p=%.2f, r=%.2f)", since, p, r)); return end
    if Logic.siteBlocked(S.sites, ctx.ploc, S.clock, CONFIG) then dbg("diretor: perto de um local recente"); return end
    local navLoc = projectToNav(ctx.ploc)
    if not navLoc or math.abs(navLoc.Z - ctx.ploc.Z) > CONFIG.PlayerNavMaxDz then
        dbg("diretor: jogador fora do navmesh (interior/telhado?)")
        return
    end
    local weights = Logic.typeWeights({
        hour = worldHour(), onFoot = ctx.onFoot, kmh = ctx.kmh, lastType = S.lastType,
        ambushPenalty = S.ambushPenalty, ambushBias = S.clock < S.ambushBiasUntil,
    }, CONFIG)
    local trail = Logic.trailStart(S.crumbs, ctx.ploc, CONFIG.CarTrailMin, CONFIG.CarTrailMax) ~= nil
    for _ = 1, #TYPE_ORDER do
        local kind = Logic.pickWeighted(weights, TYPE_ORDER, math.random())
        if not kind then dbg("diretor: nenhum tipo elegível"); return end
        local v = Logic.pickVariant(kind, { history = S.history, trail = trail, now = S.clock, lastTrapAt = S.lastTrapAt },
            CONFIG, math.random(), math.random())
        if v then
            S.reachTarget = CONFIG.RequireReachable and navLoc or nil
            local okS, whyS = startEvent(v, ctx, false)
            if not okS and v == "ambush_car" then okS, whyS = startEvent("ambush_foot", ctx, false) end
            S.reachTarget = nil
            dbg(string.format("diretor: tipo %s, variante %s -> %s", kind, v, okS and "iniciado" or ("pulado: " .. tostring(whyS))))
            if okS then return end
            return -- sem ponto/spawner: tenta de novo na próxima verificação
        end
        dbg("diretor: tipo " .. kind .. " sem variante livre")
        weights[kind] = 0
    end
end

--- Esquece tudo sem tocar em ator (mundo trocou: os objetos antigos podem estar liberados).
local function forgetAll(reason)
    if S.ev then endEvent("aborted:" .. reason, { silent = true }) end
    S.leftovers, S.crumbs, S.shots, S.deadCivs, S.threatened = {}, {}, {}, {}, {}
    hidePrompt()
    clearObjective()
    S.swept = false
    S.modeCache = nil
end

local function sweepOrphans()
    if S.swept then return end
    S.swept = true
    local n = 0
    for _, a in ipairs(actorsWithTag(ROOT_TAG)) do
        if not (isVehicle(a) and isPlayerVehicle(a)) then destroy(a); n = n + 1 end
    end
    if n > 0 then log("órfãos de carga anterior removidos: " .. n) end
end

--- Limpeza total: encerra o evento e destrói os atores do mod (só no mesmo mundo do estado).
local function cleanupAll(reason)
    local w = world()
    local same = S.worldKey ~= nil and worldKeyOf(w) == S.worldKey
    if same then
        if S.ev then endEvent("aborted:" .. tostring(reason)) end
        for _, a in ipairs(actorsWithTag(ROOT_TAG)) do
            if not (isVehicle(a) and isPlayerVehicle(a)) then destroy(a) end
        end
        S.leftovers = {}
        hidePrompt()
        clearObjective()
    else
        forgetAll(tostring(reason))
    end
    log("limpo (" .. tostring(reason) .. (same and "" or ", mundo diferente: nada tocado") .. ")")
end

--- Carrega e fixa spawners e montagens uma vez (fora do tick). false = ainda sem mundo.
local function preloadAssets()
    if S.assets.done then return true end
    if not pinLibrary() then return false end
    local nC = 0
    for key, path in pairs(CONFIG.Spawners) do
        local o, err = loadAndPin(path)
        if o then nC = nC + 1 else log("spawner " .. key .. " indisponível: " .. tostring(err)) end
    end
    local nM, chosen = 0, {}
    for role, list in pairs(CONFIG.Montages) do
        for _, path in ipairs(list) do
            local o, err = loadAndPin(path, "montage")
            if o then MONT[role] = path; nM = nM + 1; break end
            dbg("montagem " .. role .. " recusada: " .. path:match("[^/]+$") .. " (" .. tostring(err) .. ")")
        end
        chosen[#chosen + 1] = role .. "=" .. (MONT[role] and MONT[role]:match("([^/.]+)$") or "nenhuma")
    end
    local nV, voiceList = 0, Logic.voiceAssetList(CONFIG.VoiceLines)
    for _, path in ipairs(voiceList) do
        local o, err = loadAndPin(path, "akevent")
        if o then nV = nV + 1 else dbg("fala indisponível: " .. path:match("[^/]+$") .. " (" .. tostring(err) .. ")") end
    end
    log(string.format("falas carregadas: %d/%d", nV, #voiceList))
    S.assets = { done = true, classes = nC, montages = nM, voices = nV, inert = nC == 0 }
    if nC == 0 then log("AVISO: nenhum spawner carregou; eventos inertes nesta sessão (diretor e Force recusam)") end
    table.sort(chosen)
    log(string.format("pré-carregado: %d spawners, montagens: %s", nC, table.concat(chosen, ", ")))
    return true
end

local function setEnabled(v)
    S.enabled = v == true
    log(S.enabled and "ligado" or "desligado")
    if S.enabled then pcall(preloadAssets) else cleanupAll("desligado") end
end

---------------------------------------------------------------------------
-- Tick
---------------------------------------------------------------------------
local function stepEvent(ctx, dt)
    local ev = S.ev
    local c = context()
    if c.mission or c.jobActive or modJobActive() then endEvent("aborted:missão"); return end
    if cinematic() then endEvent("aborted:cinemática"); return end
    if wantedLevel() > 0 and not selfDefenseActive() then endEvent("aborted:procurado"); return end
    if inInterior() then endEvent("aborted:interior"); return end
    refreshLive(ev)
    local st = ev.m.state
    if st ~= "hostile" and st ~= "spawning" and st ~= "sprung" then
        local anchor = ev.anchor or ev.site
        if anchor and Logic.farTimer(ev.far, dist2(anchor, ctx.ploc), CONFIG.AbandonDist, dt, CONFIG.AbandonSec) then
            endEvent("abandoned")
            return
        end
    end
    local ok, err = pcall(HANDLERS[ev.variant].step, ev, ctx, dt)
    if not ok then
        log("ERRO no evento " .. ev.variant .. ": " .. tostring(err))
        if S.ev == ev then endEvent("aborted:erro") end
        return
    end
    if S.ev == ev and S.prompt and (PROMPT_STATE[ev.m.state] ~= S.prompt or menuOpen() or not ctx.onFoot) then hidePrompt() end
end

local function updateCrumbs(ploc)
    local last = S.crumbs[#S.crumbs]
    if not last or dist2(last, ploc) >= CONFIG.CrumbStep then
        S.crumbs[#S.crumbs + 1] = { X = ploc.X, Y = ploc.Y, Z = ploc.Z }
        while #S.crumbs > CONFIG.CrumbMax do table.remove(S.crumbs, 1) end
    end
end

local function registerMenu() return false end -- (definida abaixo)

local force -- definida mais abaixo (API); o tick executa o disparo pedido pelo menu F12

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
        S.worldKey, S.worldAt, S.pawnAddr, S.swept = wk, S.clock, nil, false
        -- o primeiro evento pode sair FirstEventDelaySec depois da carga
        S.lastEventAt = math.max(S.lastEventAt, S.clock - CONFIG.MinGapSec + CONFIG.FirstEventDelaySec)
    end
    if not S.menuRegistered and now - S.lastMenuTry > 5 then S.lastMenuTry = now; registerMenu() end
    if not S.enabled then return end

    local p = player()
    if not alive(p) then return end
    local pa = addrOf(p)
    if S.pawnAddr and pa ~= S.pawnAddr then
        log("pawn trocou (morte/respawn)")
        if S.ev then endEvent("aborted:morte") end
    end
    S.pawnAddr = pa
    sweepOrphans()
    local ctx = playerCtx(p)
    if not ctx then return end
    S.lastPloc = ctx.ploc
    updateCrumbs(ctx.ploc)

    -- tiros: NPC perto conta como combate; lista dos últimos 5 s
    for i = #S.shots, 1, -1 do
        local s = S.shots[i]
        if not s.eval then
            s.eval = true
            if not s.byPlayer and dist2(s, ctx.ploc) < CONFIG.CombatNoticeRadius then S.lastCombatAt = math.max(S.lastCombatAt, s.at) end
        end
        if S.clock - s.at > 5 then table.remove(S.shots, i) end
    end
    Logic.threatDecay(S.threat, S.clock, CONFIG)
    updateLeftovers(ctx)

    -- Disparo pedido pelo F12: o menu pausa o jogo, então ele espera o menu fechar.
    if S.pendingForce and not menuOpen() and not confirmOpen() then
        local v = S.pendingForce
        S.pendingForce = nil
        local ok, why = force(v)
        if not ok then
            toast(T("Não foi possível iniciar o evento: ", "Could not start the event: ") .. tostring(why), "warn")
        end
        return
    end

    if S.ev then
        stepEvent(ctx, dt)
        if S.ev then syncDestination(S.ev) end
    elseif S.clock >= S.nextDirectorAt then
        S.nextDirectorAt = S.clock + CONFIG.DirectorSec
        director(ctx)
    end
end

---------------------------------------------------------------------------
-- API, menu, tecla E, barramento, loop
---------------------------------------------------------------------------
--- Dispara uma variante agora, sem os portões de ritmo (só os de segurança).
---@param variant string ambush_foot|ambush_car|rob_street|rob_shop|fight|help_shop|help_escort|help_trap
---@return boolean ok, string|nil motivo
force = function(variant)
    if not TYPE_OF[variant] then return false, "variante desconhecida: " .. tostring(variant) end
    local function refuse(why) log("Force(" .. variant .. ") recusado: " .. why); return false, why end
    if not S.enabled then return refuse(T("módulo desligado", "module disabled")) end
    local p = player()
    if not alive(p) then return refuse(T("sem jogador", "no player")) end
    if gamePaused() then return refuse(T("jogo pausado", "game paused")) end
    if context().mission then return refuse(T("missão ativa", "mission active")) end
    if cinematic() then return refuse(T("cinemática", "cutscene")) end
    if not S.worldKey then S.worldKey, S.worldAt = worldKeyOf(world()), S.clock end
    if S.ev then endEvent("aborted:forçado") end
    if not S.assets.done then pcall(preloadAssets) end
    local ctx = playerCtx(p)
    if not ctx then return false, "sem posição do jogador" end
    S.lastPloc = ctx.ploc
    local ok, why = startEvent(variant, ctx, true)
    if not ok and variant == "ambush_car" then
        log("ambush_car indisponível (" .. tostring(why) .. "); usando ambush_foot")
        ok, why = startEvent("ambush_foot", ctx, true)
    end
    if not ok then log("Force(" .. variant .. ") falhou: " .. tostring(why)) end
    return ok, why
end

--- Estado para diagnóstico (só números e textos).
local function status()
    local ev = S.ev
    local sites = {}
    for _, s in ipairs(S.sites) do sites[#sites + 1] = { X = s.X, Y = s.Y, Z = s.Z, age = S.clock - s.at } end
    local actors = {}
    if ev then for _, r in ipairs(ev.actors) do actors[#actors + 1] = r.role .. ":" .. r.phase .. (r.dead and "(morto)" or "") end end
    return {
        enabled = S.enabled, active = ev ~= nil, variant = ev and ev.variant or nil,
        phase = ev and ev.m.state or nil, t = ev and (S.clock - ev.startAt) or nil,
        gap = S.clock - S.lastEventAt, threat = S.threat.level, lastSites = sites,
        history = { table.unpack(S.history) }, leftovers = #S.leftovers, prompt = S.prompt,
        selfDefense = selfDefenseActive(), actors = actors, clock = S.clock,
        assets = { done = S.assets.done, classes = S.assets.classes, montages = S.assets.montages },
    }
end

--- Marcadores de mapa do evento ativo (local do evento ou destino). Vazio sem evento.
local function shops()
    local ev = S.ev
    if not (ev and ev.mapLoc) then return {} end
    return { {
        id = "mafiaevents_" .. ev.variant,
        name = ev.mapName or variantTitle(ev.variant),
        desc = ev.mapDesc or "",
        loc = { X = ev.mapLoc.X, Y = ev.mapLoc.Y, Z = ev.mapLoc.Z },
    } }
end

local function onKey(name)
    if name ~= "e" or not S.enabled or not S.ev or not S.prompt then return false end
    if menuOpen() or confirmOpen() or looting() then return false end
    -- E troca de aba no menu de pausa do jogo: não consumir o prompt com o jogo pausado.
    if gamePaused() then return false end
    local ev, k = S.ev, S.prompt
    if k == "listen" then ev.accepted = true
    elseif k == "pickup" then ev.picked = true
    elseif k == "return" then ev.returned = true
    elseif k == "breakup" then ev.breakup = true
    else return false end
    hidePrompt()
    return true
end

registerMenu = function()
    local b = bus()
    if not (b and type(b.registerModule) == "function") then return false end
    local options = {}
    local function boolOpt(id, name, key)
        options[#options + 1] = { id = id, name = name, kind = "bool",
            get = function() return CONFIG[key] == true end,
            set = function(v) CONFIG[key] = v == true end }
    end
    boolOpt("enable_ambush", T("Emboscadas", "Ambushes"), "EnableAmbush")
    boolOpt("enable_robbery", T("Roubos em andamento", "Robberies in progress"), "EnableRobbery")
    boolOpt("enable_fight", T("Brigas de rua", "Street brawls"), "EnableFight")
    boolOpt("enable_help", T("Pedidos de ajuda", "Pleas for help"), "EnableHelp")
    boolOpt("voices", T("Vozes dos eventos", "Event voices"), "Voices")
    boolOpt("victim_shouts", T("Gritos das vítimas", "Victim cries"), "VictimShouts")
    options[#options + 1] = { id = "debug_log", name = T("Log do diretor de eventos", "Event director log"), kind = "bool",
        get = function() return (tonumber(CONFIG.Debug) or 0) >= 1 end,
        set = function(v) CONFIG.Debug = (v == true) and 1 or 0 end }
    local labels = {
        ambush_foot = T("Disparar: emboscada a pé", "Trigger: ambush on foot"),
        ambush_car = T("Disparar: emboscada de carro", "Trigger: car ambush"),
        rob_street = T("Disparar: roubo na rua", "Trigger: street robbery"),
        rob_shop = T("Disparar: assalto à loja", "Trigger: shop holdup"),
        fight = T("Disparar: briga de rua", "Trigger: street brawl"),
        help_shop = T("Disparar: capangas na loja", "Trigger: thugs at the shop"),
        help_escort = T("Disparar: escolta", "Trigger: escort"),
        help_trap = T("Disparar: armadilha", "Trigger: setup"),
    }
    for _, v in ipairs(VARIANTS) do
        -- Ação: o menu só tem bool/choice; ligar dispara e o valor volta a "não".
        options[#options + 1] = { id = "force_" .. v, name = labels[v], kind = "bool",
            get = function() return false end,
            set = function(on)
                if on ~= true then return end
                -- O F12 pausa o jogo: o tick dispara assim que o menu fechar.
                S.pendingForce = v
                toast(T("Evento começa ao fechar o menu.", "The event starts when you close the menu."), "info")
            end }
    end
    options[#options + 1] = { id = "end_event", name = T("Encerrar evento", "End event"), kind = "bool",
        get = function() return false end,
        set = function(on)
            if on ~= true then return end
            if S.ev then endEvent("aborted:menu") else toast(T("Nenhum evento ativo.", "No active event."), "info") end
        end }
    local ok = pcall(b.registerModule, {
        id = CONFIG.ModuleId,
        name = T("Eventos de rua", "Street events"),
        isEnabled = function() return S.enabled end,
        setEnabled = function(v) setEnabled(v) end,
        options = options,
    })
    S.menuRegistered = ok
    if ok then log("registrado no menu F12 (events)") end
    return ok
end

-- debug_log do menu (bool) ou debug do ini (número)
if setting(CONFIG.ModuleId, "debug_log", false) == true then CONFIG.Debug = 1 end

_G.MafiaEvents = {
    CONFIG = CONFIG,
    Config = CONFIG,
    State = S,
    Logic = Logic,
    Tick = tick,
    OnKey = onKey,
    --- Dispara a variante agora (pula ritmo/antirrepetição; mantém segurança).
    Force = force,
    --- Estado: {active, variant, phase, t, gap, threat, lastSites, ...}.
    Status = status,
    --- Encerra o evento ativo (limpeza normal: atores somem fora da vista).
    End = function(reason) if S.ev then endEvent("aborted:" .. tostring(reason or "API")); return true end return false end,
    --- Limpeza total (destrói os atores do mod no mundo atual).
    Cleanup = function(reason) cleanupAll(reason or "API") end,
    --- true enquanto um hostil do evento está engajado (ou ladrão fugindo) e até 10 s depois:
    --- a polícia não deve contar tiros do jogador como crime.
    SelfDefenseActive = selfDefenseActive,
    --- true se o ator tem a tag MFR_Event (criado por este mod).
    IsEventActor = function(actor) return hasTag(actor, ROOT_TAG) end,
    --- Marcadores para o MafiaMapMarkers: {id, name, desc, loc={X,Y,Z}}; vazio sem evento.
    Shops = shops,
    --- true quando um prompt E do evento está na tela (os outros mods devem ceder o E).
    ClaimsInteract = function() return S.enabled and S.prompt ~= nil end,
    SetEnabled = setEnabled,
    IsEnabled = function() return S.enabled end,
    Variants = VARIANTS,
}

-- Ouvintes: só copiam números e endereços; o tick revalida tudo por tag.
do
    local b = bus()
    if b and type(b.on) == "function" then
        b.on("shots_fired", OWNER, function(data)
            if type(data) ~= "table" or type(data.location) ~= "table" then return end
            local l = data.location
            if type(l.X) ~= "number" then return end
            local byPlayer = data.byPlayer == true
            S.shots[#S.shots + 1] = { X = l.X, Y = l.Y, Z = l.Z or 0, at = S.clock, byPlayer = byPlayer }
            while #S.shots > 40 do table.remove(S.shots, 1) end
            if byPlayer then S.lastCombatAt = S.clock end
        end)
        b.on("civilian_killed", OWNER, function(data)
            if type(data) ~= "table" then return end
            local a = addrOf(data.victim)
            if a then S.deadCivs[a] = true end
            if data.byPlayer == true then S.lastCombatAt = S.clock end
        end)
        b.on("civilian_threatened", OWNER, function(data)
            if type(data) ~= "table" then return end
            local a = addrOf(data.victim)
            if a then S.threatened[a] = S.clock end
        end)
        b.on("vehicle_sold", OWNER, function() S.ambushBiasUntil = S.clock + CONFIG.AmbushBiasSec end)
        b.on("job_completed", OWNER, function(data)
            if type(data) == "table" and (tonumber(data.pay) or 0) > 0 then S.ambushBiasUntil = S.clock + CONFIG.AmbushBiasSec end
        end)
    end
end

-- E: registrado uma vez por estado Lua; o despacho passa pela API atual (recarga segura).
if not TEST_MODE and not rawget(_G, "MAFIAEVENTS_KEYS_E") then
    _G.MAFIAEVENTS_KEYS_E = true
    RegisterKeyBind(Key.E, function()
        ExecuteInGameThread(function()
            local api = rawget(_G, "MafiaEvents")
            if type(api) == "table" and type(api.OnKey) == "function" then
                local ok, err = pcall(api.OnKey, "e")
                if not ok then print("[MafiaEvents] ERRO na tecla E: " .. tostring(err) .. "\n") end
            end
        end)
    end)
end

registerMenu()

-- Pré-carregamento: loop próprio que só espera haver mundo para fixar as classes.
if not TEST_MODE then
    local pgen = {}
    _G.MAFIAEVENTS_preloadGen = pgen
    local ph
    ph = LoopInGameThreadWithDelay(3000, function()
        if _G.MAFIAEVENTS_preloadGen ~= pgen or S.assets.done then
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
    _G.MAFIAEVENTS_loopGen = gen
    local handle
    handle = LoopInGameThreadWithDelay(CONFIG.TickMs, function()
        if _G.MAFIAEVENTS_loopGen ~= gen then
            if handle then pcall(CancelDelayedAction, handle) end
            return true
        end
        local ok, err = pcall(tick)
        if not ok then log("ERRO no tick: " .. tostring(err)) end
        return false
    end)
    _G.MAFIAEVENTS_loop = handle
end

log(string.format("carregado: %d variantes, intervalo %d-%d s%s", #VARIANTS, CONFIG.MinGapSec, CONFIG.MaxGapSec,
    TEST_MODE and " [modo de teste]" or ""))
