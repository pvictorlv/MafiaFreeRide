-- autofreeride: ao abrir o jogo, passa sozinho pela introdução e pelo menu e entra no Free Ride.
-- Uso de desenvolvimento (reiniciar o jogo muitas vezes para testar mods).
--
-- Liga/desliga: só age se existir o arquivo CONFIG.FLAG_FILE no carregamento do módulo.
-- Uma vez por processo: depois de entrar no mundo (ou de estourar o tempo limite) não age mais.
-- Carregado pelo MafiaDevTools: pcall(require, "autofreeride") depois de require("bridge").
--
-- Como funciona (detalhes e verificação em E:\MafiaTOC-Modding\notes\auto-freeride.md):
--   * NotifyOnNewObject guarda as viewmodels de UI quando são criadas (boot flow, menu principal,
--     diálogo de confirmação). Nada de FindAllOf/FindFirstOf/StaticFindObject no loop.
--   * Um LoopInGameThreadWithDelay (1 s) olha o mundo atual e a UI guardada e faz o que o jogador
--     faria: SplashScreenViewModel:OnFadeOutEnded() na tela "aperte qualquer tecla" (IntroScreen),
--     UMainMenuLevelSelectModel:OnButtonClicked() no item DataKey "FreeRide" do menu (FrontEnd),
--     e espera NeroWorld com jogador válido e sem tela de carregamento. Outras telas de boot
--     (fotossensibilidade etc.) recebem UNeroUIButtonModel:OnButtonAction() no botão de aceitar.
--   * Engine, GameplayStatics e os subsistemas do GameInstance são buscados uma vez e guardados
--     (vivem o processo inteiro).
--   * Não grava, não apaga e não sobrescreve saves: só segue o fluxo do próprio menu.

local CONFIG = {
    FLAG_FILE = "E:/MafiaTOC-Modding/bridge/autofreeride.on",
    LOG_FILE = "E:/MafiaTOC-Modding/bridge/autofreeride.log", -- cópia do log (além do console UE4SS)
    INTERVAL_MS = 1000,           -- intervalo do loop (>= 1 s)
    TIMEOUT_S = 420,              -- desiste depois disso (cache de PSO no primeiro boot pode demorar)
    ACTION_COOLDOWN_S = 3,        -- espera mínima entre dois "cliques"
    MENU_SETTLE_S = 2,            -- espera o menu principal ficar pronto antes de clicar
    MAX_MENU_CLICKS = 4,          -- cliques no item Free Ride antes de desistir
    WORLD_MAP = "NeroWorld",      -- mapa do mundo aberto
    BOOT_SETTLE_S = 3,            -- tempo que uma tela de boot fica visível antes de ser pulada
    MAX_SPLASH_SKIPS = 3,         -- tentativas de pular a tela "aperte qualquer tecla"
    MAX_BOOT_PRESSES = 2,         -- cliques por tela de boot com botão (aceitar/continuar/pular)
    -- Item do menu principal: DataKey exato (verificado ao vivo: "FreeRide", texto "FREE RIDE").
    FREE_RIDE_DATAKEY = "FreeRide",
    -- Plano B, se o DataKey mudar: texto do item, sem diferenciar maiúsculas.
    FREE_RIDE_TEXTS = { "free ride" },
    -- Diálogos de confirmação aceitos automaticamente (DialogName/cabeçalho, sem maiúsculas).
    -- Vazio = nenhum diálogo é aceito sozinho; o log mostra o nome para incluir aqui.
    AUTO_ACCEPT_DIALOGS = {},
}

local LOG_PREFIX = "[AutoFreeRide] "

local function log(msg)
    local line = LOG_PREFIX .. tostring(msg)
    print(line .. "\n")
    local f = io.open(CONFIG.LOG_FILE, "a")
    if f then
        f:write(os.date("%Y-%m-%d %H:%M:%S "), line, "\n")
        f:close()
    end
end

-- Estado persiste em _G para o módulo ser seguro para recarga (dofile pela ponte).
local S = rawget(_G, "AUTOFR")
if type(S) ~= "table" then
    S = { refs = { boot = {}, menu = {}, dialog = {} } }
    _G.AUTOFR = S
end
S.CONFIG = CONFIG

local function valid(obj)
    if obj == nil or type(obj) ~= "userdata" or not obj.IsValid then return false end
    local ok, v = pcall(function() return obj:IsValid() end)
    return ok and v == true
end

local function str(v)
    if v == nil then return "" end
    local ok, s = pcall(function() return v:ToString() end)
    if ok and type(s) == "string" then return s end
    return tostring(v)
end

local function shortName(obj)
    if not valid(obj) then return "<inválido>" end
    local ok, s = pcall(function() return obj:GetFName():ToString() end)
    return ok and s or "<?>"
end

local function className(obj)
    if not valid(obj) then return "<inválido>" end
    local ok, s = pcall(function() return obj:GetClass():GetFName():ToString() end)
    return ok and s or "<?>"
end

local function fileExists(p)
    local f = io.open(p, "rb")
    if f then f:close() return true end
    return false
end

local function now() return os.time() end -- relógio de parede, em segundos

-- Mundo e jogador sem FindAllOf: GameEngine.GameViewport.World + GameplayStatics (mesmo caminho
-- verificado no MafiaFreeRide). Engine e GameplayStatics CDO vivem o processo inteiro.
local function engine()
    if not valid(S.engine) then S.engine = FindFirstOf("GameEngine") end
    return S.engine
end

local function statics()
    if not valid(S.statics) then S.statics = StaticFindObject("/Script/Engine.Default__GameplayStatics") end
    return S.statics
end

local function currentWorld()
    local e = engine()
    if not valid(e) then return nil end
    local vp = e.GameViewport
    if not valid(vp) then return nil end
    local w = vp.World
    if valid(w) then return w end
    return nil
end

local function currentPlayer(world)
    local gs = statics()
    if not valid(gs) or not valid(world) then return nil end
    local pawn = gs:GetPlayerPawn(world, 0)
    if valid(pawn) then return pawn end
    return nil
end

local function progressionMode()
    -- Leitura só: UH13MissionPersistentSubsystem é GameInstanceSubsystem (vive o processo todo).
    if not valid(S.persist) then S.persist = FindFirstOf("H13MissionPersistentSubsystem") end
    if not valid(S.persist) then return "?" end
    local ok, tag = pcall(function() return S.persist:GetProgressionMode() end)
    if not ok or tag == nil then return "?" end
    local ok2, name = pcall(function() return tag.TagName:ToString() end)
    return ok2 and name or "?"
end

-- ULoadingScreenManager (GameInstanceSubsystem, vive o processo todo). Leitura só.
-- Se não der para ler, considera que não está visível (não trava a conclusão).
local function loadingScreenShown()
    if not valid(S.loadingMgr) then
        if S.loadingMgrTried then return false end
        S.loadingMgrTried = true -- uma busca só por execução
        S.loadingMgr = FindFirstOf("LoadingScreenManager")
    end
    if not valid(S.loadingMgr) then return false end
    local ok, shown = pcall(function() return S.loadingMgr:GetLoadingScreenDisplayStatus() end)
    return ok and shown == true
end

local function matchesAny(text, keys)
    local lower = (text or ""):lower()
    if lower == "" then return false end
    for _, k in ipairs(keys) do
        if lower:find(k, 1, true) then return true end
    end
    return false
end

-- Lista viva de um tipo de ref, sem os objetos já destruídos.
local function liveRefs(kind)
    local list, alive = S.refs[kind], {}
    for _, o in ipairs(list) do
        if valid(o) then alive[#alive + 1] = o end
    end
    S.refs[kind] = alive
    return alive
end

local function remember(kind, obj)
    local list = S.refs[kind]
    for _, o in ipairs(list) do if o == obj then return end end
    list[#list + 1] = obj
    if #list > 32 then table.remove(list, 1) end
end

local function canAct()
    return now() - (S.lastActionAt or -1e9) >= CONFIG.ACTION_COOLDOWN_S
end

local function markAction(what)
    S.lastActionAt = now()
    S.actions = (S.actions or 0) + 1
    log("ação #" .. S.actions .. ": " .. what)
end

-- Aperta um UNeroUIButtonModel como o Noesis faria ao clicar.
local function pressButton(button, label)
    if not valid(button) then return false end
    local visible, enabled = button.bIsVisible, button.bIsEnabled
    if visible == false or enabled == false then
        log(label .. " ignorado (visível=" .. tostring(visible) .. ", habilitado=" .. tostring(enabled) .. ")")
        return false
    end
    local ok, err = pcall(function() button:OnButtonAction() end)
    if not ok then
        log("ERRO ao apertar " .. label .. ": " .. tostring(err))
        return false
    end
    markAction("apertou " .. label .. " (" .. str(button.Title) .. ")")
    return true
end

---------------------------------------------------------------------------------------------
-- Etapas
---------------------------------------------------------------------------------------------

local function handleDialog()
    for _, vm in ipairs(liveRefs("dialog")) do
        local header = str(vm.HeaderText)
        local key = shortName(vm) .. " | " .. header
        if S.lastDialogLogged ~= key then
            S.lastDialogLogged = key
            log("diálogo: " .. className(vm) .. " cabeçalho='" .. header .. "' texto='" .. str(vm.ContentText) .. "'")
        end
        if matchesAny(header, CONFIG.AUTO_ACCEPT_DIALOGS) and canAct() then
            pressButton(vm.PrimaryActionButton, "diálogo/primário")
            return true
        end
    end
    return false
end

local BOOT_BUTTONS = { "AcceptButton", "ContinueButton", "SkipButton" }

-- Tela "aperte qualquer tecla" (SplashScreenViewModel, no mapa IntroScreen). Não tem botão:
-- a tecla dispara a animação de saída, e o Noesis chama OnFadeOutEnded() no fim dela, que é o
-- que leva ao mapa FrontEnd (verificado ao vivo: chamar OnFadeOutEnded() abre o menu principal).
local function skipSplash(vm, cname)
    S.splashSkips = S.splashSkips or 0
    if S.splashSkips >= CONFIG.MAX_SPLASH_SKIPS then return false end
    local ok, err = pcall(function() vm:OnFadeOutEnded() end)
    S.splashSkips = S.splashSkips + 1
    if not ok then
        log("ERRO em " .. cname .. ":OnFadeOutEnded: " .. tostring(err))
        return false
    end
    markAction("pulou " .. cname .. " (OnFadeOutEnded)")
    return true
end

-- As viewmodels de boot são criadas todas de uma vez e continuam vivas depois que a tela fecha
-- (visto ao vivo). A tela visível é a do presenter (Outer da viewmodel) com bIsOpened = true.
-- Devolve true/false, ou nil se não der para ler.
local function presenterOpen(vm)
    local ok, opened = pcall(function()
        local presenter = vm:GetOuter()
        if not valid(presenter) then return nil end
        return presenter.bIsOpened
    end)
    if ok and type(opened) == "boolean" then return opened end
    return nil
end

local function handleBoot()
    S.bootSeenAt, S.bootOpen, S.bootPresses = S.bootSeenAt or {}, S.bootOpen or {}, S.bootPresses or {}
    local splash, others = nil, {}
    for _, vm in ipairs(liveRefs("boot")) do
        local cname, name = className(vm), shortName(vm)
        local open = presenterOpen(vm)
        if S.bootOpen[name] ~= tostring(open) then
            S.bootOpen[name] = tostring(open)
            S.bootSeenAt[name] = now() -- conta o tempo a partir de quando abriu
            log("tela de boot: " .. cname .. " aberta=" .. tostring(open))
        end
        if open ~= false and now() - S.bootSeenAt[name] >= CONFIG.BOOT_SETTLE_S then
            if cname:find("SplashScreen", 1, true) then splash = { vm, cname } else others[#others + 1] = { vm, cname, name } end
        end
    end
    if not canAct() then return false end
    if splash and skipSplash(splash[1], splash[2]) then return true end
    for _, entry in ipairs(others) do
        local vm, cname, name = entry[1], entry[2], entry[3]
        if (S.bootPresses[name] or 0) < CONFIG.MAX_BOOT_PRESSES then
            for _, field in ipairs(BOOT_BUTTONS) do
                local ok, b = pcall(function() return vm[field] end)
                if ok and valid(b) and pressButton(b, cname .. "." .. field) then
                    S.bootPresses[name] = (S.bootPresses[name] or 0) + 1
                    return true
                end
            end
        end
    end
    return false
end

local function forEachItem(arr, fn)
    if arr == nil then return end
    local ok, err = pcall(function()
        arr:ForEach(function(_, elem)
            local item = elem:get()
            if valid(item) then fn(item) end
        end)
    end)
    if not ok then log("ERRO lendo itens do menu: " .. tostring(err)) end
end

local function findFreeRideItem(vm)
    local found, byText, seen = nil, nil, {}
    for _, field in ipairs({ "MainMenuItems", "SubMenuItems", "SubSubMenuItems" }) do
        forEachItem(vm[field], function(item)
            local dk, txt = str(item.DataKey), str(item.ContentText)
            seen[#seen + 1] = field .. ":" .. dk .. "='" .. txt .. "' vis=" .. tostring(item.bIsVisible)
                .. " hab=" .. tostring(item.bIsEnabled)
            if dk == CONFIG.FREE_RIDE_DATAKEY then
                found = item
            elseif not byText and matchesAny(txt, CONFIG.FREE_RIDE_TEXTS) then
                byText = item
            end
        end)
    end
    return found or byText, seen
end

local function handleMenu()
    local menus = liveRefs("menu")
    local vm = menus[#menus]
    if not vm then return false end
    S.menuSeenAt = S.menuSeenAt or now()
    if now() - S.menuSeenAt < CONFIG.MENU_SETTLE_S or not canAct() then return true end

    local item, seen = findFreeRideItem(vm)
    if not S.menuLogged or (not item and #seen ~= S.menuLogged) then
        S.menuLogged = #seen
        log("menu principal " .. shortName(vm) .. ": " .. #seen .. " itens")
        for _, s in ipairs(seen) do log("  " .. s) end
    end
    if not item then return true end
    if item.bIsEnabled == false then
        log("item Free Ride desabilitado (" .. str(item.DataKey) .. "); aguardando")
        return true
    end
    if (S.menuClicks or 0) >= CONFIG.MAX_MENU_CLICKS then return true end

    local ok, err = pcall(function() item:OnButtonClicked() end)
    if not ok then
        log("ERRO em OnButtonClicked: " .. tostring(err))
        return true
    end
    S.menuClicks = (S.menuClicks or 0) + 1
    markAction("clicou no item Free Ride '" .. str(item.ContentText) .. "' (" .. str(item.DataKey) .. ")")
    return true
end

---------------------------------------------------------------------------------------------
-- Loop
---------------------------------------------------------------------------------------------

local function cancelLoop()
    if S.loopHandle then
        pcall(CancelDelayedAction, S.loopHandle)
        S.loopHandle = nil
    end
end

local function stop(reason)
    cancelLoop()
    S.active = false
    S.done = true
    S.notifyActive = false -- os callbacks de NotifyOnNewObject se desregistram na próxima chamada
    log("parado: " .. reason .. string.format(" (%.0f s, %d ações)", now() - (S.startedAt or now()), S.actions or 0))
end

local function tick()
    if not S.active then cancelLoop() return end
    if now() - S.startedAt > CONFIG.TIMEOUT_S then
        stop("tempo limite de " .. CONFIG.TIMEOUT_S .. " s")
        return
    end

    local world = currentWorld()
    local wname = valid(world) and shortName(world) or "<sem mundo>"
    if wname ~= S.lastWorld then
        S.lastWorld = wname
        S.menuSeenAt = nil
        log("mundo: " .. wname)
    end

    if wname == CONFIG.WORLD_MAP then
        -- O pawn aparece antes de a tela de carregamento sumir; espera as duas coisas.
        local player = currentPlayer(world)
        if valid(player) and not loadingScreenShown() then
            stop("no mundo com jogador " .. shortName(player) .. ", modo " .. progressionMode())
        end
        return -- carregando
    end

    if handleDialog() then return end
    if handleMenu() then return end
    handleBoot()
end

-- Despacho via _G para a recarga trocar a lógica sem registrar callbacks de novo.
S.tick = tick
S.onNew = function(kind, obj)
    if not S.active then return end
    remember(kind, obj) -- não toca no objeto aqui: ele acabou de ser construído
end

local NOTIFY_CLASSES = {
    { "boot", "/Script/NeroUI.BootFlowViewModel" },
    { "menu", "/Script/NeroUI.MainMenuViewModel" },
    { "dialog", "/Script/NeroUI.ConfirmDialogViewModel" },
}

local function registerNotify()
    if S.notifyActive then return end
    S.notifyActive = true
    S.notifyGen = (S.notifyGen or 0) + 1
    local gen = S.notifyGen
    for _, entry in ipairs(NOTIFY_CLASSES) do
        local kind, classPath = entry[1], entry[2]
        NotifyOnNewObject(classPath, function(obj)
            -- Desregistra depois de terminar, ou se um registro mais novo o substituiu.
            if not S.notifyActive or S.notifyGen ~= gen then return true end
            local fn = S.onNew
            if fn then pcall(fn, kind, obj) end
            return false
        end)
    end
end

-- Uma busca pontual no início (não no loop), para quando o módulo é carregado depois da UI existir.
local function scanOnce()
    for _, entry in ipairs(NOTIFY_CLASSES) do
        local shortClass = entry[2]:match("%.(.+)$")
        local ok, list = pcall(FindAllOf, shortClass)
        if ok and type(list) == "table" then
            for _, o in ipairs(list) do
                if valid(o) and not shortName(o):find("^Default__") then remember(entry[1], o) end
            end
        end
    end
end

function S.start(force)
    if S.active then log("já ativo") return end
    if S.done and not force then log("já rodou neste processo") return end
    S.done, S.active = false, true
    S.startedAt, S.lastActionAt, S.actions, S.menuClicks = now(), nil, 0, 0
    S.lastWorld, S.menuSeenAt, S.menuLogged, S.bootSeenAt, S.lastDialogLogged = nil, nil, nil, nil, nil
    S.bootOpen, S.bootPresses = nil, nil
    S.splashSkips, S.loadingMgrTried = 0, false
    S.refs = { boot = {}, menu = {}, dialog = {} }

    local world = currentWorld()
    if valid(world) and shortName(world) == CONFIG.WORLD_MAP and valid(currentPlayer(world)) then
        S.active, S.done = false, true
        log("já está no mundo; nada a fazer")
        return
    end

    registerNotify()
    pcall(scanOnce)
    log(string.format("iniciado (boot=%d menu=%d diálogo=%d)", #S.refs.boot, #S.refs.menu, #S.refs.dialog))
    cancelLoop()
    S.loopHandle = LoopInGameThreadWithDelay(CONFIG.INTERVAL_MS, function()
        local fn = S.tick -- despacho via _G: uma recarga do módulo troca a lógica deste loop
        if not fn then return end
        local ok, err = pcall(fn)
        if not ok then log("ERRO no loop: " .. tostring(err)) end
    end)
end

function S.stop() if S.active then stop("parado manualmente") end end

if not fileExists(CONFIG.FLAG_FILE) then
    log("desligado (crie " .. CONFIG.FLAG_FILE .. " para ligar)")
elseif S.done or S.active then
    log("módulo recarregado (ativo=" .. tostring(S.active) .. ", concluído=" .. tostring(S.done) .. ")")
else
    ExecuteInGameThread(function()
        local ok, err = pcall(S.start)
        if not ok then log("ERRO ao iniciar: " .. tostring(err)) end
    end)
end

return S
