# Bodyshop / customização de veículos (MafiaBodyshop)

Status: **protótipo externo**, módulo criado em `mods/lua/MafiaBodyshop/Scripts/main.lua`
(+ `enabled.txt`). Ainda **não instalado** no MafiaFreeRide — o coordenador integra
(`'bodyshop' = 'MafiaBodyshop'` no `scripts/build-freeride.ps1`). Nada em save/missão foi tocado.

## Resumo

- O jogo **não tem** uma tela nativa de customização com motor/rodas/interior. A UI nativa é
  **Noesis/XAML** (não UMG): `NeroUI/Xaml/GarageWindow.uasset`, `UGaragePresenter`,
  `UGarageViewModel`, `UNeroUIVehicleDataModel.LiveryList`. A "customização" nativa é a **lista de
  liveries** na garagem/loja (e o botão de capota), não abas de peças.
- **Estender a tela nativa por Lua não é viável**: não há widgets UMG para inserir; o XAML e os
  data models são bindings fixos de C++/Noesis. Sem editar assets de UI do jogo/C++, não dá para
  acrescentar categorias (motor, rodas, interior).
- Caminho escolhido: **bodyshop por fora, visual e com cara de menu do jogo**, usando o próprio
  carro como preview ao vivo (o jogador está ao lado dele; nenhuma câmera/posição é alterada).
- O carro aceita de verdade, em runtime (verificado): cor externa, cor interna, livery, sujeira/
  lama/ferrugem/queimado/umidade, placa, capota, carga (`SetVehicleCargoByName`) e **motor via
  propriedades de `UH13VehicleDriveWheeledICE`** (`PowerMax`, `TorqueMax`, ...).
- Rodas: o caminho nativo é a livery (`FH13VehicleLiveryTableItem.WheelMesh1/2`, soft pointers).
  Há também `WheelVisualType` (int) no eixo e `SetVehicleWheelVisuals(TSoftObjectPtr, TSoftObjectPtr)`.
  Os quatro `WheelMeshFL/FR/BL/BR` são `StaticMeshComponent` (dá para `SetStaticMesh` com um
  `UStaticMesh` carregado). Nada disso foi exercitado ao vivo ainda; a aba RODAS está **desligada**
  por `CONFIG.WHEELS_ENABLED = false`.

## Sistema nativo (assets + SDK + ao vivo)

### Assets

| Asset | Papel |
|---|---|
| `/Game/Nero/Vehicles/BP_Garage` | ator da garagem física (palco + câmeras + listas) |
| `/Game/Nero/Vehicles/BP_GarageCameraLayout` | layout: `CameraPos_A/B/C`, `CineCamera_A/B/C_Large/Small`, `SM_VehicleVisualization` |
| `/Game/Nero/Vehicles/BP_GarageCamera` | cine-câmera simples (CameraActor) |
| `/Game/Nero/Vehicles/BPFL_Garage` | Blueprint function library; só expõe `GarageEnableSeatFilter`/`GarageDisableSeatFilter` |
| `/Game/Nero/Vehicles/DT_Garage` | custos/desbloqueios por veículo (`FNeroGarageData`: UnlockCP, BonusTag, PurchaseTag, Cost) |
| `/Game/Nero/Vehicles/DT_GarageLiveries` | catálogo de liveries da garagem/loja |
| `/Game/Nero/NeroUI/Xaml/GarageWindow` | tela da garagem em **Noesis/XAML** |
| `/Game/Nero/NeroUI/Presenters/SharedUI/BP_GaragePresenter` | presenter BP da tela (sem UFunctions próprias) |
| `NeroUI.hpp` | `UGaragePresenter : UNeroUICategoriesScreenPresenter`, `UGarageViewModel` (peso, potência, top speed, marchas, aceleração, freios, grip, botões Drive/SwitchCamera/ToggleRoof), `FNeroUIOpenGarageMessageData`, `FNeroUIGarageVehicleData.LiveryList`, `FNeroUIVehiclesShopVehicleData` (LiveryList + Price + bIsOwned) |

### Ao vivo (canal a, 26/11 ~22:5x, Free Ride)

- Existe **um** `BP_Garage_C` no mundo, em **(270, -55569, 15432)** — a ~42 m da praça inicial de
  San Celeste. Estava **dormente**: `CurrentVehicleID=0`, `Vehicle List`/`Shop Vehicle List` vazias,
  `GeneratedCameras`/`ActiveCameras` = 0. `VehicleTable` = `DT_Vehicles`, `GarageTable` = `DT_Garage`.
- `BP_GarageCameraLayout_C` existe na cena com as três posições/câmeras (large/small).
- Funções do `BP_Garage`: `GenerateCameras`, `RestorePlayerCamera`, `OnInteractionStarted`,
  `ForceOpen`, `CycleCamera`, `ExecuteUbergraph_BP_Garage`.
  Propriedades: `StagePos`, `CameraLayout`, `GeneratedCameras`, `CurrentCamera`, `IsCarcyclopedia`,
  `VehicleTableRow`, `Vehicle List`, `CurrentVehicleRowName/ID`, `CurrentVehicleLiveryID`,
  `GarageTable`, `Shop Vehicle List`, `PreviousVehicleID`.
- `UGaragePresenter` nativo não tem UFUNCTIONs no dump; `BP_GaragePresenter_C` também não.
- **Conclusão**: `ForceOpen` provavelmente abre a cena/tela nativa (não testado — muda view target e
  exige o jogador na garagem), mas não há caminho de Lua para **adicionar abas/opções** ao XAML.
  O máximo seria abrir a tela nativa e sobrepor um painel UMG nosso; a cena/câmeras nativas
  (`CameraPos_A/B/C`) podem ser reutilizadas como palco no futuro.

### O que o veículo expõe (verificado / parcial)

| Item | API | Situação |
|---|---|---|
| Cor externa | `SetVehicleExteriorColorByName(FName)` / `GetExteriorColorName` | **verificado** ao vivo (DarkRed, Default) |
| Cor interna | `SetVehicleInteriorColorByName` / `GetInteriorColorName` | **verificado** (LightBeige, Red) |
| Livery | `SetVehicleLiveryByName` / `GetLiveryName` | **verificado** (Livery_B); livery sobrescreve cores, então aplicar livery antes das cores |
| Opções por modelo | `VehicleExteriorColorsTable`, `VehicleInteriorColorsTable`, `VehicleLiveryTable` via `DataTableFunctionLibrary:GetDataTableRowNames` | **verificado** (Dufort 30: 13/12/12; Bolt: 13/11/12) |
| Motor | `H13VehicleDriveWheeledICE.PowerMax/TorqueMax/TorqueMin/...` (propriedades float) | **escrita verificada** (PowerMax 33,0 → 34,5 → 33,0); leitura de TorqueMax 250, TorqueMin 190, RpmRedline 2000, RpmPower 1400, TorqueBrake 80, MotorInertia 1,0, FinalGear 2,8 |
| `SetUpgradeState(FH13VehicleUpgradeState)` | struct só de floats (22 campos: massa, torque, suspensão, grip, freio, dano) | existe; **não usado** — preferi propriedades diretas, mais fáceis de ler de volta |
| Rodas | `AxleFront/AxleRear.WheelVisualType` (int, 0 nos dois no Dufort) | leitura verificada; **escrita não testada** — aba desligada |
| Rodas (mesh) | `WheelMeshFL/FR/BL/BR` são `StaticMeshComponent`; `WheelMesh1/2` da livery são `TSoftObjectPtr` | identificado; não exercitado |
| `SetVehicleWheelVisuals` | pede dois soft pointers | ler `PendingLiveryItem.WheelMesh1/2` devolve `TSoftObjectPtrUserdata` (não é UObject; `valid()` dá false, esperado). Não tentei passar; só um valor lido do jogo seria aceitável |
| Placa | `Get/SetVehicleLicencePlateState` | já verificado pelo agente da garagem (struct simples, 1-2-3-4) |
| Capota | `SetVehicleRoofState(bool, instant)` | leitura verificada; escrita não testada |
| Carga | `SetVehicleCargoByName(FName)` + `VehicleCargoTable` | existe; tabela pode ser nula (Dufort não tem) |
| Sujeira/lama/ferrugem/queimado/umidade | `SetVehicleDirt/Mud/Rust/Burn/Wetness` | verificado pelo agente da garagem |
| Variante | `SwitchVariantByIndex(int32)` | existe; sem getter do índice atual |

## Protótipo MafiaBodyshop

Abre com **G** a pé, a até 6 m de um carro comum (não carro de missão, não carcaça/em chamas, não
dentro do carro). Perto do carro, o jogador vê a pintura mudar ao vivo enquanto navega. Sem
MafiaMenu aberto, sem pausa, sem cinemática.

UI UMG montada em código (mesmo padrão do MafiaMenu, mas visual):
- painel à direita, fundo escuro, título dourado "CARROÇARIA", saldo à direita;
- abas **PINTURA / RODAS / INTERIOR / MOTOR** (Esq/Dir troca);
- linhas com **amostra de cor** (SizeBox+Border), nome e preço; a linha selecionada acende;
- prévia ao vivo: a seleção aplica no carro sem cobrar ("prévia" em verde);
- **Enter** aplica e cobra (com MafiaEconomy) e transforma a prévia em estado pago ("atual");
- **Esc/G** fecha e desfaz o que não foi pago;
- rodapé com controles; status em dourado/vermelho; lista rola com 12 linhas visíveis.

Preços (`CONFIG.PRICES`, x1): pintura 150, livery 300, interior 100, rodas 250; motor 400/900/1600
para Estágio I/II/III (multiplicadores 1,12 / 1,25 / 1,40 sobre `PowerMax`, `TorqueMax`, `TorqueMin`).

Integrações (resolvidas na hora, todas opcionais):
- `_G.MafiaEconomy.GetMoney/TrySpend/AddMoney` — sem ele, tudo é grátis e o saldo mostra "SEM ECONOMIA";
- `_G.MafiaVehicleDamage.Rebaseline(v)` e `_G.MafiaGarage.UpdateRecord(v)` após cada compra;
- `_G.MFR.emit("vehicle_customized", {vehicle, item, value, price, source="bodyshop"})`;
- `_G.MFR.registerModule` (id `bodyshop`, nome "Oficina de carroceria (bodyshop)", opção `missions`
  desligada por padrão): a tecla G não abre durante job/missão, a menos que ligado no F12;
- `_G.MafiaMenu.IsOpen()` — não abre por cima do menu/painel; se o menu abrir, fecha o bodyshop.

Segurança/recarga:
- nenhuma varredura em loop; `GetAllActorsOfClass` só no G; classes `/Script` com cache permanente;
- estado em `_G.MAFIABODYSHOP_S`; widget antigo desmontado e prévia pendente restaurada no `dofile`;
- teclas registradas uma vez (`_G.MAFIABODYSHOP_keysRegistered`), loop cancelado/recriado;
- `SetIgnoreMoveInput(true/false)` só com o painel aberto e balanceado por endereço de PC;
- modo de teste: `_G.MAFIABODYSHOP_TEST_MODE = true` desliga o G; use
  `_G.MafiaBodyshop.OpenFor(carro)`; a API expõe `State`, `Key(name)`, `Rows()`, `Close()`, `IsOpen()`.

## Verificado ao vivo (canal a, 26/11 ~23:12, estado MafiaDevTools)

Carro de teste: `BP_Dufort30_C` gerado pelo spawner do jogo perto da praça e marcado com a tag
`MafiaBodyshopTest` (o primeiro carro de teste, na vaga da concessionária, foi removido pelo próprio
jogo junto com o spawner depois de alguns minutos — não sei qual sistema o limpou).

| Teste | Resultado |
|---|---|
| `dofile` do módulo | carrega sem erro; API em `_G.MafiaBodyshop`; log `[MafiaBodyshop] carregado` |
| `OpenFor(carro)` | UI construída (widget válido), 4 abas; PINTURA com 25 linhas (13 cores + 12 liveries) |
| Troca de aba (`Key('right')` 2x) | INTERIOR, widget continua válido (o painel não some) |
| Prévia de interior (LightBeige) | lido de volta no carro: `LightBeige`; `pending.interior` preenchido |
| Enter | status "Aplicado: LightBeige"; pending limpo; `original.interior = LightBeige`; sem economia = grátis |
| Prévia de pintura (DarkRed) + `Close` | carro volta a `Default` (prévia cancelada) |
| MafiaTraffic | logou `suspenso: input bloqueado` enquanto o painel estava aberto (comportamento esperado) |

Depois que o jogo fechou, a revisão final (mensagem de status sem economia, checagem de "já está
assim" por `rowPendingDiffers` e limpeza do código) foi validada só com parser Lua (`luaparser`:
sintaxe ok) — não foi re-executada ao vivo.

**Não verificado** (o jogo foi fechado/derrubado por fora logo depois; o próximo comando nem foi
lido, e não reabri):
- commit de pintura persistindo após fechar; ordem livery→cor no commit;
- MOTOR: aplicar/ler Estágio I/II (a escrita de `PowerMax` foi verificada em comando separado, mas
  o fluxo da aba não);
- RODAS (desligado): `WheelVisualType` e `SetVehicleWheelVisuals`;
- cobrança real com `_G.MafiaEconomy` (no DevTools ele não existe; tudo grátis);
- tecla G física, fechamento por distância/pausa, integração F12/MFR, recarga com painel aberto;
- desempenho/estabilidade do widget em uso prolongado.

O último comando executado foi `[MafiaBodyshop] fechado (teste cancelar)` às 23:12:30 (sucesso no
log). O jogo sumiu do `tasklist` depois disso; não houve erro do nosso módulo no `UE4SS.log`.
Não reabri o jogo; o carro/spawner de teste morreram com o processo (nada a limpar no mundo).

## Como testar manualmente

1. Integrar o módulo no build (`'bodyshop' = 'MafiaBodyshop'`) e entrar no Free Ride.
2. F12: "Oficina de carroceria (bodyshop)" ligado; "Permitir em missões/jobs" desligado.
3. A pé, ao lado de um carro comum, aperte **G**: o painel aparece à direita; o carro fica à vista.
4. PINTURA: desça até uma cor; o carro muda na hora; Enter cobra e fixa. Teste uma livery e depois
   uma cor (a livery é aplicada antes da cor). Esc/G desfaz o que não foi pago.
5. INTERIOR: idem. MOTOR: escolha Estágio I/II/III e confirme; feche e abra de novo para ver o
   estágio lembrado. (Motor não é salvo no save do jogo; ver limitações.)
6. RODAS: hoje só mostra "desativado" (`CONFIG.WHEELS_ENABLED=false`) até o teste ao vivo.

## Limitações e riscos

- **Nada é persistido no save do jogo**: cor/interior/livery/placa/capota são estado do ator (o
  MafiaGarage salva a aparência no registro dele; motor e rodas não têm registro). Recarregar o
  mundo volta ao estado nativo. Não usei `H13SaveGame` nem assets de estado salvo.
- A garagem nativa continua sendo o lugar "oficial"; o bodyshop é complementar e não abre a tela
  nativa. Estender o XAML exigiria editar assets do jogo (fora do escopo e arriscado).
- Motor: escrevo direto em `PowerMax/TorqueMax/TorqueMin` do drive ICE. Só `PowerMax` teve escrita
  confirmada; os outros usam o mesmo caminho. Carros sem motor ICE caem na linha "sem motor".
  Não há garantia de que reparo/sono/variante ressetem os valores; a base é revalidada ao abrir.
- Rodas: `WheelVisualType` não foi escrito (pode ser índice de mesh e não há garantia de faixa
  válida); só leitura (0). `SetVehicleWheelVisuals` exige soft pointer — a única fonte segura seria
  `PendingLiveryItem.WheelMesh1/2` lido do jogo, que devolve userdata `TSoftObjectPtr` (não é
  UObject). Os componentes de roda são `StaticMeshComponent` (futuro: `SetStaticMesh`), mas só
  existe um mesh de roda do Dufort nos assets.
- Carga (`SetVehicleCargoByName`) e placa/capota existem e são candidatos a abas futuras; não
  entraram nas 4 abas deste protótipo.
- O módulo bloqueia o movimento a pé (`SetIgnoreMoveInput`) enquanto aberto; outras IAs que leem
  "input bloqueado" (ex.: MafiaTraffic) se suspendem — igual ao menu F12.
- Teclas: G é nova; setas/Enter/Esc são compartilhadas com o MafiaMenu (cada um ignora quando não
  está aberto). O jogo também recebe as teclas (UE4SS não consome input).
- Crash anterior desta pesquisa (não deste módulo): `LoadAsset` só com o caminho do **pacote** +
  `funcs()` no objeto errado derrubou o jogo. Sempre usar `.../BP_X.BP_X_C` completo e validar o
  tipo antes de `funcs/props/path`.

## 2026-11-28 — CARROS SALVOS virou a aba GARAGEM (MafiaGarage)

> Substitui o registro local descrito abaixo. A aba agora lista os registros da MafiaGarage
> (`notes/garage.md`): registrar/atualizar o carro aberto, aplicar visual (mesmo modelo),
> retirar um guardado e apagar. O bodyshop fornece `CaptureLook(v)` / `ApplyLook(v, look,
> spawned?)` (visual completo, inclusive peças/desempenho/motor) e `LegacySaved()` (importação
> única). O `bodyshop_saved.json` só é lido (cópia de segurança); `SaveCurrent`, `SpawnSavedCar`
> e `DeleteSaved` saíram da API; `StoreInNativeGarage(v)` delega para `MafiaGarage.Store`. G da
> oficina móvel não abre quando `MafiaGarage.OwnsKey("G")` (aviso da garagem na tela).
> Câmera: os dois `ExecuteWithDelay` do `tryDestroy` viraram `ExecuteInGameThreadWithDelay`
> (crash de heap Lua das 18:22, `notes/crash-2026-11-28-1822.md`).

## 2026-11-27 — registro local, CARROS SALVOS, PLACA/CAPOTA, RODAS atrás de TestWheels

Decisões do usuário aplicadas neste dia. **Nada foi testado ao vivo nesta rodada** (por ordem:
não abrir o jogo, não usar a ponte, não rodar build). Só `luaparser 4.2.0` (sintaxe ok, 2.995
linhas). O `MafiaFreeRide/Scripts/bodyshop.lua` gerado **não** foi regenerado; o jogo continua
rodando a versão anterior até o coordenador rodar `scripts/build-freeride.ps1`.

### Higiene / UI nativa

- `CONFIG.POSITION.X` passou de **-42 para -70**: a safezone nativa é 50 px
  (`ConstantResources`), e -42 invadia a margem.
- Removidos os textos de protótipo/debug: "Prévia ao vivo…", "Aba X.", "Rodas: desativado na
  CONFIG.", "SEM ECONOMIA (grátis)", "  (grátis: sem MafiaEconomy)" e nomes crus de tecla no
  rodapé. O rodapé agora é curto ("Cima/baixo escolher · esq./dir. aba · Enter aplicar · Esc
  fechar") e não cita G.
- Saldo do cabeçalho só aparece quando `_G.MafiaEconomy.GetMoney` existe (formato `5.123 D`, mesmo
  separador do `fmtMoney` do MafiaEconomy; a economia não exporta o formatador, então ele foi
  replicado). Sem economia, o cabeçalho fica vazio e a cobrança é ignorada (ambiente de teste) —
  sem anunciar isso como texto de debug.
- Erros técnicos de economia/prévia não aparecem crus: a UI mostra "Dinheiro insuficiente.",
  "Não foi possível concluir a compra." ou "O carro recusou esta opção."; o motivo real vai para o
  log `[MafiaBodyshop]`.
- **Integração morta removida**: não há mais `rawget(_G,"MafiaGarage")` + `UpdateRecord(v)` no
  fluxo de compra. MafiaGarage/MafiaJobs estão fora do build.

### Registro local (`bodyshop_saved.json`)

- Arquivo: `<MafiaFreeRide>/bodyshop_saved.json` (diretório do `config.ini`, via
  `_G.MFR.configPath`). Fora do build/estado de teste: `_G.MAFIABODYSHOP_SAVE_PATH` sobrepõe
  (caminho completo do arquivo); sem MFR, cai ao lado de `Scripts/` (fonte). Em
  `MAFIABODYSHOP_TEST_MODE` a gravação é recusada se não houver override — evita sujar o repo.
- O UE4SS não traz lib JSON; o módulo carrega um encoder/decoder mínimo local (tabelas, arrays,
  strings, números, booleanos), documentado no código. `io`/`os.rename` já eram usados e
  verificados no workspace (MafiaGarage/MafiaFreeRide config).
- Estrutura: `{ schema=1, nextId=n, cars=[...] }`; cada carro:
  `id` (numérico), `name`, `model` (chave curta, ex. `Dufort30`), `modelClass` (caminho completo
  da classe), `exterior`, `interior`, `livery`, `plate={l1..l4,color={R,G,B,A}}`,
  `engineStage`, `roof`, `dirt/mud/rust/burn/wetness`, `spawner`, `savedAt`. **Nunca** usa
  endereço de ator como chave.
- Carregado no `dofile`; gravação atômica `.tmp` → `.bak` → arquivo, com `pcall` e log. Arquivo
  ilegível/inválido é renomeado para `.corrupt-<data>` e o registro recomeça vazio, sem crash.
- Salvar registra o **estado pago** (`S.original`): uma prévia não paga não é salva. O estágio do
  motor vem de `S.original.engineStage` (o motor só é conhecido por esta sessão; ver limitações).

### Aba CARROS SALVOS

- Linhas: `Salvar carro atual` (vira `Sobrescrever: <nome>` depois de aplicar/salvar um registro),
  `Aplicar: <nome>`, `Trazer: <nome>` e `Apagar: <nome>` por registro. Sem painel de debug.
- Nome automático no estilo `Dufort 30 #1` (a MafiaUI não tem campo de texto). Sobrescrever:
  salvar de novo num carro com `savedId` atualiza o mesmo registro; `SaveCurrent(name)` com nome
  existente também sobrescreve. Apagar pede confirmação em linha.
- `Aplicar` só age se o modelo bater (`modelClass` igual ou chave curta igual); se não, informa
  "Este carro é de outro modelo." e não altera nada. Aplicar é grátis (o estado já foi pago);
  ordem: **livery antes das cores**, depois placa, sujeira, motor, capota.
- `Trazer` recria o carro salvo perto do jogador (8 m à frente, +60 cm de Z):
  1. spawner completo `…/BP_Spawner_Vehicle_<Model>.BP_Spawner_Vehicle_<Model>_C`, `LoadAsset` +
     fixação no RootSet, `World:SpawnActor`, `ActorSpawner:SpawnAsynchronous()`, espera
     `SpawnedActorInstances` (500 ms × 12), `RemoveSpawnedActorInstance`, destrói o spawner;
  2. se o spawner não carregar/instanciar, `World:SpawnActor` da `modelClass` salva (caminho
     verificado do MafiaGarage).
  Depois aplica o registro com `BlockAllPlayerInteractions(false)` e `bStartEngineOnEntry = true` e
  emite `vehicle_state_applied` no `_G.MFR`. Se o spawn falhar, o registro local **permanece** (o
  usuário aceitou que o carro salvo possa "sumir"; o registro é a fonte da verdade).
- API: `SaveCurrent(name?, overwriteId?)`, `ListSaved()`, `ApplySavedCar(id|rec, veículo?)`,
  `SpawnSavedCar(id|rec)` (devolve ticket), `DeleteSaved(id)`, `SavedPath()`.

### Garagem nativa — stub, sem fingir sucesso

- Pesquisa read-only de 2026-11-27: **não** há UFunction que acrescente um veículo à `Vehicle List`
  do `BP_Garage`; a tela recebe `FNeroUIOpenGarageMessageData` pronta, `Vehicle List` é variável BP
  sem tipo no dump, e append em TArray de struct/row handle é proibido. `Unlock`/economia de
  compra mexe em save/economia permanente e não foi testado.
- `_G.MafiaBodyshop.StoreInNativeGarage(v)` devolve **false + "garagem nativa sem API de guardar
  carro"**. Se um dia existir `_G.MafiaGarage.Store(v)`, ele delega; hoje não chama nada. Não usa
  H13SaveGame/H13MissionSystem/entitlements. O fallback aprovado é o registro local acima.

### Aba PLACA

- `Get/SetVehicleLicencePlateState` (struct `FH13VehicleLicencePlateState`: `LetterId1..4` +
  `LettersColor`). Leitura antes/depois em todas as aplicações.
- A faixa de `LetterId` não está confirmada — só a placa lida do jogo (`1-2-3-4`, branca) é
  evidência. Por isso só há o preset **"Placa 1-2-3-4"**; a cor é um `FLinearColor` livre e usa
  4 tokens da paleta nativa (branca/amarela/vermelha/preta). Nada de edição livre de letras.
- O preset mantém a cor efetiva; a cor mantém as letras efetivas (inclusive prévias).

### Aba CAPOTA

- Só existe se `v.RoofComponentName ~= "None"`. Linhas "Capota levantada" (`false`) e "Capota
  recolhida" (`true`) via `SetVehicleRoofState(bool, true)`, com re-leitura por
  `GetVehicleRoofState()`. A leitura era verificada; a **escrita** ainda não — validar ao vivo.

### Aba RODAS — oculta até prova

> **REMOVIDA em 2026-11-28.** TestWheels/WheelsProven e a aba RODAS saíram do módulo (o caminho B
> passava TSoftObjectPtr: risco de crash). Substituídas por ARO/PNEU; ver a seção do fim.

- A aba **não aparece** por padrão. Não há placeholder de CONFIG. `_G.MafiaBodyshop.TestWheels(opts)`
  devolve uma tabela de resultado (`ok`, `components`, `names`, `wheelVisualType`, `a`, `b`,
  `changed`, `restored`, `proven`, `reason`). **Ordem de segurança (2026-11-27): A primeiro; B só
  com `opts.pathB=true` ou se A não mudou nada** — o B faz marshalling de `TSoftObjectPtr` e pode
  derrubar o jogo, então não é o primeiro contato.
  - **A)** descobre componentes por nome (`WheelMeshFL/FR/BL/BR`, `Wheel_FL_MB`…, observados em
    `BP_CelesteMark2_b`/`BP_BaseCar`), valida `IsA(StaticMeshComponent)`, lê o `StaticMesh` atual e
    aplica `SetStaticMesh`. Usa `opts.meshPath`; sem ele, tenta
    `CONFIG.WHEEL_TEST_MESH_PATH` (`/Game/Nero/Vehicles/_Universal/Parts/Wheels/SM_Disc_01.SM_Disc_01`,
    candidato do coordenador, **não verificado**, validado por `LoadAsset` + `IsA`); se o asset não
    carregar, troca entre os meshes **distintos** que o próprio carro já usa (se houver 2+). O
    caminho do mesh é sempre completo e fixado no RootSet.
  - **B)** lê `v.PendingLiveryItem.WheelMesh1/2` (TSoftObjectPtr **do jogo**, nunca fabricado) e
    chama `SetVehicleWheelVisuals(s1, s2)`; compara o mesh dos componentes antes/depois.
  - `WheelVisualType` é **só diagnóstico (leitura)**; nunca é escrito.
- No fim, restaura os meshes originais (best-effort) e informa `restored`. `S.wheelsProven` só vira
  true se algum caminho **mudou o mesh** de fato. A confirmação visual é humana: o teste prova a
  troca de objeto; o usuário olha o carro. Com a prova, a aba RODAS passa a existir naquela sessão
  com "Rodas de série" (restaurar) e a linha do caminho provado (A ou B). Recarregar o estado Lua
  preserva a prova em memória; reiniciar o jogo reseta (conservador).
- Exemplo de teste: `_G.MafiaBodyshop.TestWheels()` (carro aberto ou o mais próximo) e, se não
  houver 2 meshes distintos, `_G.MafiaBodyshop.TestWheels({meshPath="<caminho completo>"})`.
  `_G.MafiaBodyshop.WheelsProven()` devolve estado + prova.

### Confirmação e preços data-driven

- Compra acima de **300 D** (`CONFIG.CONFIRM_ABOVE`, ajustável) chama `_G.MafiaUI.Confirm`.
  **Acoplamento real descoberto**: `MafiaUI.Confirm` recusa abrir com `MafiaBodyshop.IsOpen()`
  true (`uiModalOpen()` consulta o bodyshop). Durante a confirmação, `IsOpen()` responde **false**
  (só a MafiaUI consulta essa API); o painel continua visível por baixo. Se a MafiaUI não estiver
  carregada/recusar, cai na confirmação em linha do próprio painel (Enter sim / Esc não), na mesma
  linguagem visual. Insuficiência e cancelamento não debitam.
- Preços: `[bodyshop]` do `config.ini` via `_G.MFR.getSetting`, com defaults no `CONFIG` e opções
  `choice` no F12 (`price_exterior`, `price_livery`, `price_interior`, `price_plate`,
  `price_roof`, `price_wheels`, `engine_price_mult`, `confirm_above`). `MFR.setSetting` grava pelo
  menu. Valores negativos caem no default; multiplicador de motor ≤ 0 cai em 1.

### API pública (novas entradas)

`SaveCurrent(name?, overwriteId?)`, `ListSaved()`,
`ApplySavedCar(id|rec, veículo?)`, `SpawnSavedCar(id|rec)`, `DeleteSaved(id)`, `SavedPath()`,
`StoreInNativeGarage(v)`. Continuam `Config`, `State`, `IsOpen`, `OpenFor`, `OpenNearby`, `Close`,
`Key`, `Rows`.

### Não verificado / suposições (marcar ao vivo)

1. **PLACA**: só `1-2-3-4` foi lido; nenhuma outra faixa de `LetterId` foi exercitada. As cores de
   letra (branca/amarela/vermelha/preta) são hipótese visual a partir da paleta nativa.
2. **CAPOTA**: escrita (`SetVehicleRoofState(bool,true)`) e re-leitura não foram exercitadas.
3. **RODAS**: caminho A (SetStaticMesh), caminho B (SetVehicleWheelVisuals com soft pointer) e a
   restauração não foram exercitados ao vivo. O mesh universal
   `/Game/Nero/Vehicles/_Universal/Parts/Wheels/SM_Disc_01.SM_Disc_01` foi informado pelo
   coordenador mas **não** foi validado neste workspace; se não existir, o teste cai na troca entre
   meshes distintos. Se `SetVehicleWheelVisuals` alterar estado além do mesh, a restauração por
   `SetStaticMesh` pode ser parcial. `WheelVisualType` segue sem escrita.
4. **Registro**: `ApplySavedCar`/`SpawnSavedCar`/`SaveCurrent`/`DeleteSaved` não rodaram ao vivo;
   spawner assíncrono é o mesmo caminho do MafiaGarage, mas a instância pode não aparecer em 6 s.
5. **Sujeira**: os setters (`SetVehicleDirt(f,true)`, `SetVehicleMud(f,true)`, `SetVehicleRust(f)`,
   `SetVehicleBurn(f)`, `SetVehicleWetness(f,true)`) foram usados por assinatura do SDK/notas, mas
   não verificados nesta rodada; falhas só logam.
6. **Motor**: o estágio salvo depende de a sessão conhecer a base (`engineEntry` no open). Se o
   ator do carro for recriado (novo endereço) e o jogo já estiver com o motor tunado, a base volta
   a ser o valor tunado e o estágio é lido como 0; o registro antigo continua com o estágio. A tela
   do motor avisa que o ajuste vale na sessão e que o registro guarda o estágio.
7. **MafiaUI.Confirm**: o truque de `IsOpen()=false` durante a confirmação não foi exercitado ao
   vivo; se a MafiaUI mudar a checagem, cai no fallback em linha.
8. **Arquivo**: em DevTools (sem MFR) o caminho cai em `mods/lua/MafiaBodyshop/bodyshop_saved.json`;
   no build real é `<ue4ss>/Mods/MafiaFreeRide/bodyshop_saved.json`. Não foi gravado neste repo.

### Plano de teste ao vivo

1. Rodar `scripts/build-freeride.ps1` e recarregar o estado (sem Ctrl+R; `dofile` do módulo).
   Conferir no log `registro lido…`/`sem registro salvo…` e o caminho via
   `_G.MafiaBodyshop.SavedPath()`.
2. G perto de um carro: painel a **-70 px** da borda (fora da safezone), sem textos de debug;
   título/saldo em Clarika. Comprar uma pintura de 150 (sem confirmação) e um motor Estágio II
   (preço 900, com `MafiaUI.Confirm`); conferir débito e cancelamento sem débito.
3. **CARROS SALVOS**: `Salvar carro atual` → `ListSaved()` com 1 registro; mudar cor/placa/capota,
   `Aplicar: <nome>` → estado volta; `Sobrescrever` atualiza; `Trazer: <nome>` → carro aparece à
   frente com livery antes das cores, placa e estágio; `Apagar` remove. Reiniciar o jogo e conferir
   que o registro continua em `bodyshop_saved.json` (JSON legível).
4. **PLACA**: aplicar `1-2-3-4` e as 4 cores; ler de volta no log (`GetVehicleLicencePlateState`).
5. **CAPOTA**: em carro com `RoofComponentName` != None, levantar/recolher e reler; em carro sem
   capota a aba não aparece.
6. **RODAS**: `_G.MafiaBodyshop.TestWheels()` com o carro aberto. Olhar o carro durante o teste (a
   troca é restaurada no fim). O caminho A roda primeiro e tenta o mesh universal; se esse asset não
   existir, troca entre os meshes distintos do modelo. Esperado: `components>0`, `names` com os
   componentes; `a.changed=true` se algum `SetStaticMesh` pegou. O B só roda sozinho quando A não
   mudou nada; para forçá-lo depois de A, `TestWheels({pathB=true})` (cuidado: soft pointer pode
   derrubar o jogo). Só se `changed=true` a aba RODAS aparece (`WheelsProven()`). Testar `Rodas de
   série` (restaura) e a linha provada (cobra `PRICES.wheels`). Se nada mudar, a aba continua
   oculta — não é bug.
7. **Garagem nativa**: `_G.MafiaBodyshop.StoreInNativeGarage(carro)` deve devolver
   `false, "garagem nativa sem API de guardar carro"` e não pode tocar em save/missão.

## 2026-11-27 — Oficina física (implementada; posições pendentes de sonda)

Decisão do usuário: o bodyshop deixa de ser "G em qualquer lugar" e passa a ser uma oficina
**física**, com o carro entrando na vaga (estilo GTA V / Mafia II) e câmera cinematográfica.
Três vagas aprovadas: **garagem do Enzo** (San Celeste), **garagem da vinícola** e **pátio do
Pasquali** — todas dependem de verificação ao vivo (o carro cabe? o portão abre?).

### Como funciona agora

- `CONFIG.SHOPS` (dados). Cada entrada:
  `{ id, name, loc = { X=cm, Y=cm, Z=cm }, radius = m (jogador), bayRadius = m (carro),
     spawn = { X, Y, Z, yaw } (opcional), markerTitle, markerDesc, title, camAngle (opcional) }`.
  `loc` é o ponto da vaga e serve para o jogador, para o carro e para o marcador. Lista vazia =
  modo antigo (G).
- O jogador a pé dentro da área, com um carro **elegível** parado na vaga, vê `E — OFICINA`
  (`MafiaUI.Prompt`) e abre o painel com E. O título do painel vira o nome da oficina.
- **Arbitragem do E, sem bloquear o carro.** O prompt da oficina só aparece quando a entrada
  nativa **não** está disponível. Campos lidos (os mesmos que o `MafiaCarTheft` usa em
  `readyEnterInteraction`): `Interactable_Enter.InteractableState` (3 = InRange, 4 = Best) +
  `PrimaryInteraction.CurrentInteractState` (2 = Available) + `IsPlayerEnteringBlocked()`.
  Na porta, o E é do jogo (entrar); a 2–6 m, o E é da oficina. Nada de
  `BlockAllPlayerInteractions` — o jogador nunca fica preso no carro.
- **Câmera.** `cameraStart` spawna `/Script/Engine.CameraActor` a `CAMERA_RADIUS_M` do carro,
  chama `SetViewTargetWithBlend(cam, 0.6, VTBlend_EaseInOut = 4, 0.5, false)` e orbita
  `CAMERA_ORBIT_DEG` por passo de 100 ms (`K2_SetActorLocation`/`K2_SetActorRotation`, o mesmo
  caminho do MafiaAmbient). Reafirma o view target se o jogo trocar. Ao fechar, volta ao pawn
  com blend e destrói a câmera. Qualquer falha cai na câmera normal (log). `CONFIG.CAMERA`
  desliga (F12).
- **G / oficina móvel.** `CONFIG.MOBILE` (F12 "Oficina móvel (G em qualquer lugar)") mantém o
  comportamento antigo. Default: ligado **enquanto `SHOPS` estiver vazio**; com oficinas,
  desligado. Com oficinas e móvel desligado, G não faz nada (log explica).
- **Mapa.** `MafiaBodyshop.Shops()` devolve as oficinas no formato das lojas da economia;
  `MafiaMapMarkers.shopList()` agora soma `MafiaEconomy.Shops` + `MafiaBodyshop.Shops()`.
- **Carro salvo.** `spawnPoint()` usa `shop.spawn` quando existe; o yaw do spawner/direto vem
  de `shop.spawn.yaw`.
- **Recarga (dofile).** `cleanupPrevious` fecha, para a câmera e limpa o prompt. A tecla E tem
  flag de registro própria (`_G.MAFIABODYSHOP_eRegistered`), para valer numa sessão que já
  tinha carregado a versão sem E.

### API nova

`Shops()` (lista para o mapa). `OpenFor(carro, oficina?)` aceita uma oficina explícita — é o
único jeito de testar a câmera no modo de teste.

### Revisão independente (2026-11-27) — achados aplicados

- **E reavaliado no instante da tecla**: se a entrada nativa ficou disponível entre o prompt e o
  E, o painel não abre (`nativeEntryAvailable` + distância + carro na vaga, tudo de novo no E).
- **Câmera**: `cameraStop` só destrói o `CameraActor` depois que o view target sai dele; se o
  blend não terminar (pausa/morte), insiste 15× a cada 200 ms e força um blend de 0 s. Restaura
  o pawn mesmo se a câmera já estiver inválida (`viewBroken`).
- **Loop da câmera**: guarda o PlayerController no início (o `UEHelpers` padrão faz `FindAllOf`;
  no estado real é `GameplayStatics:GetPlayerController`), readquire no máximo 1×/s, cancela o
  próprio handle no auto-stop e não chama `getPC()` a cada 100 ms.
- `close()` usa `pcall(cameraStop, ...)` para que `destroyUi`/`blockMove(false)` sempre rodem.
- O prompt é reemitido a cada 2 s (o MafiaUI reconstrói o widget em troca de mundo) e só é
  marcado como mostrado quando `MafiaUI.Prompt` retorna true.
- `Shops()` devolve `{}` com o módulo desligado; `camAngle` da oficina é respeitado; entradas
  malformadas de `CONFIG.SHOPS` são ignoradas (sem travar o vigia).

### Verificado ao vivo (2026-11-27 23:57, jogo aberto)

- Com um `DufortCamionette` **parado** (velocidade 0,03 cm/s) e o jogador a 3,2 m, o prompt
  `E — OFICINA` apareceu (`oficina: prompt E na vaga`). O E abriu o painel:
  `aberto: DufortCamionette na Oficina (teste) (27 opções na aba PINTURA)`; a câmera orbitou
  (`câmera: orbitando o carro`).
- Esc fechou e a câmera voltou (`câmera: voltou ao jogador (Esc)`); o view target voltou ao pawn
  (`GetViewTarget() == pawn`). O prompt reapareceu em seguida.
- Ao chegar a **1,4 m do carro** (na porta), o prompt da oficina **sumiu**: a arbitragem pelo
  `Interactable_Enter` deixou o E nativo (entrar) assumir. Nenhum travamento, nenhum E duplo.
- A oficina de teste foi criada em runtime com `BS_PROBE.AddShop` no ponto do caminhão; o
  `dofile` do módulo limpou tudo (`SHOPS=0`).

### Medições de lugares (o que não serve)

- **Palco da garagem nativa (`BP_Garage_C`)**: o ator fica em (270,-55569,15432), mas o
  `StagePos` está em (431,-55137,**12993**) — 25 m **abaixo** do chão. É a cena usada pela tela
  da garagem (fora do mapa), não um lugar físico; o `BP_GarageCameraLayout_C` tem as câmeras
  nesse mesmo espaço. Não serve como oficina dirigível.
- **Garagem do apartamento (`BPP_PLA_CarusuAp_Garage_01_a_C`)**: o BP está em
  (870,-55097,15269) e os props internos em (876,-55092,15170), mas o ponto de origem **não tem
  piso** — o jogador cai no vazio ali. O pátio em volta é sólido e tem carro, mas o prédio não
  é dirigível no ponto medido.
- **Garagem da vinícola (`BPP_PLA_SideBuildings_Garage_01_C` em 92766,-96072,16221)**:
  carregada no Free Ride, mas **teletransportar para lá antes do streaming** derruba o jogador
  no vazio (chão sem colisão). Se for usada, o jogador precisa **dirigir** até lá.
- **Restart do jogo às 23:54:47, sem dump de crash** (último dump real é 18:30). O log é um
  boot novo; provável fechamento externo/pressão de RAM durante os teletransportes. Não repetir
  teleporte para célula não streamada.

### Pendente — sonda ao vivo (jogo fechado nesta rodada)

Sonda pronta em `production/qa/live/bodyshop_shops_probe.lua` (read-only):
`_G.BS_PROBE.Smoke()`, `Player()`, `Parked(raioM)`, `Doors(raioM, "Carusu")`, `ShopsCfg()` e
`CameraTest(segundos)` (abre o painel no carro mais próximo com uma oficina falsa e fecha
sozinho — é o teste da câmera sem depender de vaga cadastrada).

1. Medir `loc` (e `spawn`/`radius` se preciso) das três vagas. No Pasquali, o ponto precisa de
   **pelo menos 15 m do desmanche**: o E da economia vende o carro a até 9 m do ponto do fence
   e considera carro "no desmanche" a até 14 m.
2. Verificar se o carro cabe, cruza o portão e se o piso é plano em cada vaga.
3. Verificar a arbitragem do E: na porta deve valer a entrada nativa; a 2–6 m, a oficina. Se o
   `InteractableState` ficar InRange longe demais (a oficina nunca aparece), cair para a regra
   de distância dos pontos de entrada dos bancos.
4. Verificar a câmera (view target, órbita, volta) e captar screenshot em
   `production/qa/evidence/`. Se o jogo recusar o view target por ~3 s, o módulo desiste e
   volta à câmera do jogador (log).
5. Só então preencher `CONFIG.SHOPS`, rebuildar e desligar o móvel por default.


## 2026-11-28 — Peças estilo Benny's: sonda ao vivo

Sonda: `production/qa/live/bodyshop_parts_probe.lua` (`_G.BPP`, carregar com `bridge.py -f`; cada
comando seguinte começa com `BPP.out=print`). Carro de teste: `BP_Dufort30` spawnado pela sonda.

**Provado ao vivo:**
- **Aros e pneus**: o Dufort 30 usa `SM_Disc_01` + `SM_Tire_01` (universais). `SetStaticMesh` em
  `WheelMeshFL/FR/BL/BR` (aro) e `TireFL/FR/BL/BR` (pneu) troca o visual na hora; restaurar
  funciona. Testados `SM_disc_03`, `SM_disc_05`, `SM_Disc_07`, `SM_tire_offroad`. A nota antiga
  ("só existe um mesh de roda") estava errada: há 7 aros e 4 pneus em `_Universal`.
  Evidência: `production/qa/evidence/bodyshop-wheels-2026-11-28.png`.
- **Tirar peças**: `GetPartsComponent():GetExternalParts()` lista 13 peças no Dufort (lanternas,
  retrovisores, buzina, faróis, molduras do para-brisa, manivela, galão de óleo, escapamento), com
  `PartType` e `DataTableRowName`. `FindPartComponentByName(FName)` + `SetVisibility(false,true)`
  esconde (reversível). Evidência: `bodyshop-hide-parts-2026-11-28.png`.
- **Acessório de outro carro**: `AddComponentByClass(StaticMeshComponent, false, xf, false)` +
  `SetCollisionEnabled(0)` + `SetStaticMesh(SM_CelesteMark2_BackupWheel)` prende o estepe do
  Celeste na traseira do Dufort (rel. -240,0,80, yaw 90). Posição é por modelo (ajuste manual).
- **Desempenho**: `SetUpgradeState` é **multiplicador** sobre a base: tudo 1.0 = sem mudança;
  `VehicleMass=1.3` -> massa 1306 -> 1691 kg; voltar a 1.0 -> 1308 kg. Torque/mola não aparecem
  nas propriedades legíveis (aplicados internamente): efeito na direção ainda **não medido**.
- `Variants` do Dufort 30 = 0.

**Lições:** guardar UClass de `LoadAsset` sem fixar derrubou o jogo (14:08:36,
`BeginDeferredActorSpawnFromClass`) — a sonda agora carrega a cada uso. Teleportar o jogador armado
para a rua atraiu tiro de carabiniere (morte 2x); a sonda spawna o carro remoto e usa câmera própria.

**Modo fantasma de teste** (`BPP.Ghost(true)`): esvazia
`SightTargetComponent.DetectionPointSocketNames` (5 sockets) e `bCanBeDamaged=false`, reaplicado a
cada 2 s. Ligado em 28/11 ~14:3x a pedido do usuário; eficácia contra IA já engajada não medida.

## 2026-11-28 — Benny's implementado no módulo (só estático; teste ao vivo pendente)

Abas, nesta ordem, cada uma só se o carro suportar: PINTURA, INTERIOR, **ARO**, **PNEU**,
**PEÇAS**, **KIT**, **ACESSÓRIOS**, MOTOR, **DESEMPENHO**, PLACA, CAPOTA, CARROS SALVOS. A barra
mostra até `CONFIG.MAX_VISIBLE_TABS` (6) abas em volta da atual, com ‹ › quando há mais.

| Aba | Aparece se | Linhas (`kind`) | Chamada provada |
|-----|-----------|-----------------|-----------------|
| ARO | carro tem `WheelMeshFL/FR/BL/BR` | `rim`: "De série" + `CONFIG.RIMS` (7) | `SetStaticMesh` |
| PNEU | carro tem `TireFL/FR/BL/BR` | `tire`: "De série" + `CONFIG.TIRES` (3; `SM_tire_02` só se carregar, `verify=true`) | `SetStaticMesh` |
| PEÇAS | alguma peça externa casa `PART_ALLOW` e não `PART_DENY` | `part`: "Remover: X" / "Recolocar: X" | `FindPartComponentByName(FName)` + `SetVisibility` |
| KIT | `CONFIG.KITS[modelo]` existe (só CelesteMark2, "Kit Corrida") | `kit`: "De série" + kits | `SetStaticMesh` nas peças |
| ACESSÓRIOS | algum item de `CONFIG.ACCESSORIES` tem `fits[modelo]` (só Dufort30, "Estepe traseiro") | `acc`: "Instalar: X" / "Remover: X" | `AddComponentByClass` + `K2_DestroyComponent` |
| DESEMPENHO | sempre (todo `AH13Vehicle` tem `SetUpgradeState`) | `perf`: "Freios — Série/Nível I/II/III" etc. | `SetUpgradeState` (struct inteira) |

**Dados em CONFIG:** `RIM_COMPONENTS`, `TIRE_COMPONENTS`, `RIMS`, `TIRES`, `PART_ALLOW`,
`PART_DENY`, `PART_LABELS`, `KITS`, `ACCESSORIES` (+ `ACCESSORY_TAG_PREFIX`), `PERF_FIELDS` (22),
`PERF_ADDITIVE` (`SuspSwayBarAdd`), `PERF_LEVEL_NAMES`, `PERF_CATEGORIES`, `PERF_PRICES`
(300/700/1200), `PERF_PRICE_MULT`. `PRICES` ganhou `rim` 200, `tire` 120, `part` 50, `kit` 600,
`accessory` 180 (perdeu `wheels`). F12/`[bodyshop]`: `price_rim`, `price_tire`, `price_part`,
`price_kit`, `price_accessory`, `perf_price_mult` (saiu `price_wheels`). "De série" e remover
acessório são grátis; tirar e recolocar peça cobram `part`.

**Estado por carro na sessão:** `S.modsByCar[addr:nome]` (mesma chave do motor) = `{ stock =
{ wheels, kit } (caminhos dos meshes de série, fixados no RootSet na primeira leitura), rim, tire,
kit, hidden, acc, accComps (refs dos componentes criados), perf }`. `S.original.mods` aponta para
a mesma tabela; a compra grava nela e a prévia fica em `S.pending.rim/tire/kit/part/acc/perf`
(peça/acessório/desempenho: uma prévia por vez). Fechar ou aplicar registro chama
`revertAllPending`, que devolve cada aspecto ao estado pago. Os acessórios levam a tag
`FName("MafiaBodyshopAcc:<id>")`; ao criar o registro do carro (só ao abrir), uma varredura
`K2_GetComponentsByClass(StaticMeshComponent)` acha os nossos que sobreviveram a um Ctrl+R.

**Registro (`bodyshop_saved.json`):** campos opcionais `rim`, `tire`, `kit` ("stock" ou id),
`hiddenParts` [comp], `accessories` [id], `perf` {cat=nível}. Registro antigo sem eles carrega e
aplica como antes, sem tocar nas peças do carro de destino.

**Removido:** aba RODAS, `TestWheels`, `WheelsProven`, `WHEEL_COMPONENT_NAMES`,
`WHEEL_TEST_MESH_PATH` (o caminho B passava TSoftObjectPtr).

**Limite de 200 locais:** o chunk principal já tinha 193 locais; as funções novas ficam na tabela
`PX` (o arquivo não carregava com elas como locais: "too many local variables").

**Verificação estática:** `luaparser 4.2.0` OK (fonte e bundle); carga real em Lua 5.4 (lupa, com
stubs do UE4SS) OK; teste puro `mods/lua/MafiaBodyshop/tests/bodyshop_logic.lua` 180 ok / 0
falhas (composição da struct, preço por nível, registro antigo/novo, filtro e rótulos de peças);
um mutante (aditivo como multiplicador + sem `PART_DENY`) dá 2 falhas.

**Não verificado ao vivo (testar):**
- O painel com 12 abas e a janela ‹ ›; rótulos de PEÇAS no Dufort e no Celeste.
- `ComponentTags` escrito por Lua e lido de volta; `K2_GetComponentsByClass` (retorno TArray) —
  nunca chamado ao vivo neste workspace.
- `SM_tire_02` (pasta `parts` minúscula) carregar e caber no aro.
- Desempenho: efeito real de freio/suspensão/aderência/câmbio/blindagem ao dirigir (só a massa foi
  medida). `ImpactDamage`/`ImpactDeform` com o MafiaVehicleDamage ligado.
- Aplicar registro com peças num carro trazido (spawner) logo depois do spawn.
- Depois de um Ctrl+R o "de série" vira o que o carro tinha na hora (aro/pneu/desempenho não têm
  leitura de volta); peças escondidas por nós antes do Ctrl+R somem da lista (o jogo as vê
  escondidas e o módulo só lista peças visíveis ou escondidas por ele).

### Verificado ao vivo (2026-11-28 ~14:50–15:00, módulo real no canal z)

- `dofile` do bundle carregou sem erro; teste puro **no jogo** (Lua 5.4 real):
  `bodyshop_logic: 180 ok, 0 falhas`.
- **Bug antigo corrigido**: `classPathOf` só tirava o prefixo `Class `; carros BP vêm como
  `BlueprintGeneratedClass /Game/...`, então `modelKey`/`modelClass` eram nil para todo carro
  (sem ACESSÓRIOS/KIT; registro gravava `modelClass=""`). Agora aceita qualquer prefixo.
- Dufort 30: 11 abas (PAINT, INTERIOR, RIMS 8, TIRES 4, PARTS 9, ACCESSORIES 1, ENGINE, PERFORMANCE
  20, PLATE, ROOF, SAVED CARS). `SM_tire_02` carregou.
- Compra pela API de teclas (Enter): aro Arame −200, pneu de terra −120, remover para-brisa −50,
  estepe −180, freios nível I −300; débito real no MafiaEconomy. Após Esc, tudo continuou no
  carro. Evidência: `production/qa/evidence/bodyshop-benny-buy-2026-11-28.png`.
- Registro: `bodyshop_saved.json` gravou `rim`, `tire`, `hiddenParts`, `accessories`,
  `perf{brakes=1}`, `modelClass` correto. `ApplySavedCar` num Dufort novo reproduziu aro, pneu e
  estepe (`bodyshop-benny-saved-apply-2026-11-28.png`).
- KIT Celeste (600 D, acima de 300): abriu `MafiaUI.Confirm`; cancelar não debitou; prévia aplicada
  e revertida ao fechar (`bodyshop-benny-kit-2026-11-28.png`). **Aceitar a confirmação não foi
  testado** (a API só fecha como "não").
- Estepe no Dufort recalibrado ao vivo: Z=80 flutuava; agora X=-220, Z=35.
- Rótulo `SM_Dufort30WindowFrame2` = "Para-brisa (peça 2)" (antes saía "Windshield 2").
- Limpeza: registro de teste apagado, 850 D de teste devolvidos, carro de teste removido.

**Ainda não verificado:** efeito ao dirigir de cada categoria de DESEMPENHO; blindagem x
MafiaVehicleDamage; barra de abas com ‹ › na tela (o HighResShot não captura UI); aceitar o Confirm;
`Trazer` (spawn assíncrono) com os campos novos; tecla G/E física.

**Build:** sem `pwsh` na máquina, `build-freeride.ps1` no PowerShell 5.1 corrompe o "Não" do
cabeçalho gerado de todos os bundles; reverter os que só mudaram no cabeçalho.

## 2026-11-28 — Garagem nativa: caminho B (UGarageSubsystem) investigado, só leitura

- `UGarageSubsystem` (H13Vehicles.hpp:796) tem uma garagem configurada, `Garage.Default`
  (`Default__GarageSubsystemSettings.GarageList`). Ao vivo: 21 slots, `CurrentSlotIdx=1`, sem
  `StageActor`. Cada `FGarageSlot` é **só** `TSoftClassPtr<AActor> StoredAsset`: nenhum estado de
  carro. Os 21 são um catálogo alfabético de classes (inclui `_Story`, `_Intermezzo`, WineCart,
  HorseCarriage, Extreme_RaceCar). Leitura do soft ptr: `TSoftObjectPtrUserdata` é opaco no UE4SS;
  `KismetSystemLibrary:Conv_SoftClassReferenceToString(slot.StoredAsset)` (valor lido do jogo)
  devolveu o caminho sem crash.
- A garagem do Enzo (`BP_Garage_C`) **não usa** esse subsistema: monta a lista de `DT_Vehicles` +
  `DT_Garage` + `DT_GarageLiveries`, chaveada por `VehicleId` (FName) e filtrada pelas tags de
  economia (`BPFL_Economy.IsEconomyItemAvailableGarage`). Campos: `Vehicle List`, `Shop Vehicle List`,
  `CurrentVehicleRowName`, `CurrentVehicleLiveryID`, `DebugUnlockAll`, `IsCarcyclopedia`.
- O save de perfil guarda por modelo só `VehicleLiveries`, `VehicleRoofs`, `VehicleDirt/Rust/Mud`
  (H13SaveGame.hpp:398-405). Nada guarda uma instância personalizada.
- **Conclusão:** não há como pôr um carro personalizado como item próprio na lista nativa sem
  injetar linhas de DataTable (alto risco). O viável é o caminho A: ao retirar o modelo na garagem
  do Enzo, aplicar o visual salvo no carro gerado (gancho no spawn; ainda não sondado).


## 2026-11-28 (noite): tela nativa (MafiaUI.CarSelector) com o carro real

- F12 → Oficina → **"Tela nativa / Native screen"** (`[bodyshop] native_screen`, padrão ligado). Sem
  o MafiaUI ou com a opção desligada, o painel antigo. Título `OFICINA / BODY SHOP`.
- Mesmo quadro da garagem: abas entre A/D (janela de 5 com ‹ ›, anda só quando a atual sai dela),
  lista "PINTURA 3/27" (posição/total), amostra de cor em pintura/interior/cor da placa, preço à
  direita com losango (vermelho se faltar saldo), losango vazado no item **pago** (estado sem a
  prévia; aro/pneu: só o primeiro de mesmo mesh). Coluna direita: marca, MODELO, ATUAL, NOVO, PREÇO,
  SALDO DEPOIS; MOTOR mostra POTÊNCIA (`ENGINE_MULTS`) e DESEMPENHO mostra EFEITO (multiplicador do
  primeiro campo da categoria) com barra antes/depois em 3 segmentos (ganho amarelo, perda vermelha).
  Nada estimado: só valores do CONFIG. Rodapé `F APLICAR/COMPRAR`, `C CÂMERA`, `V VISÃO`, `Esc SAIR`;
  a dica da aba (`TAB_HINTS`) ou o status aparecem à esquerda do rodapé.
- Foco = prévia ao vivo; abrir e trocar de aba não preveem (o foco inicial é o item pago). Fechar
  reverte. Confirmação de compra (`MafiaUI.Confirm(..., {defaultNo = true})`) abre com **NÃO** em
  foco; "Apagar da garagem" também vira diálogo na tela nativa.
- Câmera: a mesma órbita; C troca o enquadramento (`NATIVE_CAMERA`/`CAMERA_PRESETS`) e dá +90°.
  Sem colisão: em vielas e cactos a câmera entra na vegetação (visto ao vivo; C ajuda).
- Painel antigo: largura fixa `PANEL_WIDTH` 700 com recorte, sempre `MAX_VISIBLE_ROWS` linhas,
  dica/status em caixa de 2 linhas; render antes de mostrar (a primeira abertura saía vazia).
- G: falhas agora aparecem (toast): sem carro a até 6 m (com a distância do mais perto), oficina
  móvel desligada, missão, carro recusado. G da garagem (`OwnsKey`) fica no log.
- Crash 22:42 (`notes/crash-2026-11-28-2242.md`): a órbita guardava o PlayerController. Agora relê o
  PC, confere o mundo antes de tocar na câmera, e o vigia fecha sem tocar em nada se o mundo ou o PC
  mudarem (`close(reason, worldGone)`).
- Verificado ao vivo (canal y, 28/11 22:41–22:56, Bolt Model 1 e Dufort Camionette): primeira
  abertura completa, todas as abas, prévia de pintura, confirmação do Estágio I cancelada (saldo
  5388 antes e depois), C duas vezes, V, Esc sem pause (guarda fechou o pause em 150 ms), HUD/view
  target/jogador restaurados, painel antigo com a opção desligada, toast do G, garagem sem regressão.
  Capturas `production/qa/evidence/bodyshop-native-*.png`. Não verificado: ROOF/KIT/ACESSÓRIOS na
  tela nativa (os carros testados não têm), painel antigo com 700 px (medido com 560).
- Testes: `bodyshop_logic.lua` 191 ok / 0 (11 novos dos textos da coluna direita).
