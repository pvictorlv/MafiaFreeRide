# MafiaAmbient — puppets de cenário (2026-11-27)

## Sintoma

NPCs do mercado de San Celeste parados, conversando ou encostados em uma cerca não tomam
dano nem correm. O jogador atira e nada acontece; o NPC continua a animação.

Censo ao vivo no mercado: **98 puppets** (`BP_PuppetMale_C` 62, `BP_PuppetFemale_C` 36)
presos a **87 WISOs**. Também existe `BP_AdvancedPuppetMale_C` (1 na área inspecionada),
o mesmo caso em versão de detalhe maior. Fora esses, o mundo só tinha:

- `BP_CivilianMale_C` / `BP_CivilianFemale_C` — cobertos pelo MCC (`NeroCivilianCharacter`);
- `BP_Carabinieri_*` / `BP_Bandit_*` — `NeroNPCCharacter`, com vida/reações nativas;
- `BP_CinematicMale_C` — cinemático, protegido.

### Causa

`BP_Puppet*_C > NeroPuppetCharacter > H13PuppetCharacterBase > H13CommonCharacterBase > Character`.
Essa cadeia **não tem** health component, ragdoll nem controller. Os puppets ficam presos a
WISOs (`BP_WISOPuppetsStandTalkingDuo_C`, `BP_WISOPuppetStandSmoke_C`, `BP_WISOPuppetSideLeanWall_C`,
`BP_WISOSitChairDrink_v1_NoChair_C`, ...). O MCC só varre `NeroCivilianCharacter`
(`MafiaCivilianCombat/Scripts/main.lua`), então nunca os via. Não é uma flag de
invulnerabilidade: o dano nativo simplesmente não tem onde aplicar.

## Solução — módulo novo `MafiaAmbient`

Arquivo: `mods/lua/MafiaAmbient/Scripts/main.lua` (id `ambient` no bundle `MafiaFreeRide`,
carregado depois de `civilian_combat`). Não altera o MCC.

### Promoção

O puppet é **escondido** (continua no WISO; colisão desligada) e um civil real
`BP_Spawner_Char_Civ_*` é spawnado no ponto do WISO. O spawn é projetado no navmesh e a Z é
corrigida pela meia-altura da cápsula; a instância é solta do spawner e o spawner é destruído.

- **Tiro do jogador**: o MCC emite `MFR.emit("shots_fired", {byPlayer=true, location})`.
  O listener do módulo **congela a câmera no instante do disparo**; no tick,
  `findAimedPuppet` escolhe o puppet por perpendicular <= 150 cm + LOS, e chama
  `_G.MCC_API.killCivilian` no civil real — ragdoll/corpo/loot nativos do MCC.
- **Arma apontada / pânico**: promove para `_G.MCC_API.fleeFrom`; se o MCC não aceitar perna,
  o driver próprio ordena `MoveToLocation` e, se o navmesh falhar, usa **direct move**
  (`SetActorLocation` em passos <= 150 cm, com rotação).
- **Walker ("andar às vezes")**: a cada 60–180 s, até 2 puppets fora de vista (12–60 m) viram
  civis reais que andam (pernas de 8 s); após 120–240 s o civil é destruído e o puppet
  reaparece no ponto do WISO.

### Proteções

- `_G.MCC.mode == "freeride"` (o MCC fica ativo em missões, então `active` sozinho não basta);
- WISO de missão/desafio/roteiro/cinemática (`challenge`, `mission`, `story`, `cine`, `quest`,
  `main`) recusado pelo path da **classe** do WISO;
- allowlist exata de classes: `BP_PuppetMale/Female_C` + `BP_AdvancedPuppetMale/Female_C`;
- orçamentos: `MaxActive=6`, `MaxWalkers=2`, cooldowns por puppet, throttle de pânico/mira;
- WISO liberado e animação parada **antes** de destruir o puppet terminal (`destroyPuppetClean`);
- `promoCiv` revalida caminho + endereço + `alive`; scan de civis falho não conta como sumiço;
- spawn/defesa com timeout de 6 s (primeiro spawn após reload/streaming pode demorar).

Menu F12: **"Puppets ambientes"** — ativo, reagir a tiros/ameaça, sair para andar, logs.
API de diagnóstico: `_G.MafiaAmbient = { CONFIG, State, census(), promoteNearest(kind),
restoreAll(), stats, promotionCiv(path), findAimedPuppetForView(cam, fwd) }`.

## Evidência ao vivo (2026-11-27, canal z)

- Mercado: censo 98 puppets / 87 WISOs; nenhuma outra classe ambiente imortal.
- Walker: **518 cm** em 4,5 s na primeira versão; **335 cm** em 4,5 s na versão final.
- Fuga: **426 cm** em 4 s com `isFleeing=true`; **556,7 cm** no trecho 1,5–4 s usando
  `direct move` (`legs=1`) quando o navmesh falhou; fuga natural de 5,8 m, velocidade ~484 cm/s.
- Morte promovida: `killed=2`, depois `killed=3`, `fallback=0` nos testes nominais; corpo real
  deixado para o MCC; puppet destruído após a morte.
- Câmera do tiro: `findAimedPuppetForView` com view sintética apontada a um puppet visível
  retornou `perp=40`, `los=true`; a câmera atual sem alvo retornou "nenhum puppet no raio".
- Incidente transitório às 14:33 em área com streaming lento: timeout de spawn de 2 s fez a
  morte cair no fallback e o walker falhar. Com 6 s (runtime), a morte adotou em 0,36 s e o
  walker em 0,21 s; o default do fonte subiu para 6000.
- Sem erro no `UE4SS.log`; 0 promoções órfãs após `restoreAll()`.

## Rodada de 27/11/2026 (tarde) — cobertura de TODOS os NPCs do mapa

Pedido do usuário: "o problema é fora do mercado também; tem NPC pelo mapa que não leva
dano. Ajuste TODOS." Decisão: a multidão toda reage ao tiro.

### Causa

A admissão era uma allowlist exata de 4 classes. O dump ao vivo (`GetSuperStruct`) provou que
`BP_PuppetChild_C` (via `BP_PuppetBase_C`) e `BP_CrowdCharacter_C` (via `H13CrowdCharacterBase`)
estão na **mesma** cadeia `H13PuppetCharacterBase` e ficavam inertes no mapa todo. No mercado,
o pânico matava no máximo 2 por tiro e a seleção do alvo só olhava torso/cabeça com 150 cm fixos.

### Correção

- **Admissão genérica pela cadeia `H13PuppetCharacterBase`**; saíram a allowlist e o
  `puppetClassAllowed`. Excluídos por regra: `NeroCivilianCharacter` (MCC),
  `NeroNPCCharacter` (vida/IA nativa), cinemática, controller (missão/roteiro), def protegida,
  WISO `challenge/mission/story/cine/quest/main`. Classes novas são logadas uma vez
  ("puppet ambiente admitido: <classe>").
- **Multidão em fila**: 2 promoções imediatas + até 30 por evento (`PanicMaxPerShot`);
  fila de 32 (`PanicQueueMax`), drenada a 2 por tick (`PanicPerTick`), `MaxActive=14`, 1 vaga
  reservada ao alvo mirado (`PanicReserveSlots`). Raio 35 m; o centro é o **alvo/impacto**,
  não o cano.
- **Susto** (`puppetScareFlee`): fila cheia/TTL expirado e criança sem spawner escondem o
  puppet por 5 s e o devolvem no mesmo WISO — não destrói, não spawna, não despovoa.
- **Criança** (`ChildFallback`): foge pelo susto e morre pelo fallback de morte; nunca vira
  adulto no lugar (não existe spawner civil infantil).
- **Tiro mirado**: cone de 4° com teto de 400 cm (`ShotConeDeg`, `ShotPerpFarMax`), LOS em
  torso/cabeça/centro da cápsula, alcance 100 m e mira 25 m. Falha permanente no alvo cai no
  fallback de morte na hora; `max_active` enfileira a morte com prioridade.
- **Arma na mão sem mirar**: o jogo só põe `Character.Aiming` quando a mira está ativa. O
  `tryThreatReaction` passou a aceitar `Character.WeaponUnholstered` sozinho
  (`WeaponOutReact`, raio 7 m, cone 25°), então puppet em WISO reage com o jogador armado a
  2 m mesmo sem o botão de mira.
- **Só quem VÊ o jogador**: `puppetSeesPlayer` exige a frente do puppet apontando para o
  jogador dentro de `NpcFovDeg` (75°, 150° total). De costas/de lado não toma medo da arma; o
  grupo da mira só enfileira quem também vê. O **pânico de TIRO** continua sem filtro de
  direção (o NPC ouve o disparo).
- **Estado**: registro podre é limpo quando a varredura vazia e nenhum puppet está vivo
  (troca de região/streaming); fila e sustos são limpos em troca de mundo, desligar e
  `restoreAll`.
- API de teste nova: `MafiaAmbient.panicAround(loc, raio, maxN)` e `queueSize()`.

### Evidência ao vivo (mercado de San Celeste, canal z)

- **79 puppets** no censo; child/crowd admitidos (5 + 1 spawnados no teste).
- **Pânico**: 2 imediatas + 11 na fila → 13 promoções em 7 s, 11 drenadas, 0 falhas;
  fila 0. **Susto infantil**: 5/5 escondidos em 2 s, 5/5 de volta em 8 s, `scares=0`.
- **Tiro mirado**: alvo `perp=0.0`; `killed +1`, `deathStarted +1`; 13 promoções no total
  (o alvo morreu e a multidão em volta fugiu). `failed=0`.
- Seleção sintética a 4 m: **65 exatos / 79** (antes 51/70), 3 no vizinho, 11 por geometria.
- `luaparser` e Lua 5.4 do jogo OK na fonte e no bundle; sem erro no `UE4SS.log`.
- Evidência retida: `production/qa/evidence/ambient-mapwide-2026-11-27.md`.

### Limitações atuais

- 14 promoções ativas; o excedente reage pelo susto de 5 s (some e volta, não corre).
- Crowd usa o spawner masculino; a aparência do civil promovido pode diferir do puppet.
- Missão/roteiro/cinemática continuam protegidos por design.
- Confirmação final é o tiro real do usuário; o teste usou a view congelada e o mesmo
  caminho `pendingShot` do evento `shots_fired`.

## Limitações (versão original, mantidas)

- O civil promovido usa spawner genérico; a **aparência** pode diferir do puppet original.
- Latência de spawn/definição (0,2–2 s; teto de 6 s).
- O puppet destruído após a morte deixa o **slot do WISO vazio**.
- O direct move é um deslize por teleporte em passos; só entra quando o navmesh falha.
- Nada foi commitado; o jogo aberto roda o módulo por `dofile`, o próximo restart carrega o
  bundle.

## Arquivos

- `mods/lua/MafiaAmbient/Scripts/main.lua` (3151 linhas) + `enabled.txt`
- `scripts/build-freeride.ps1` e `mods/lua/MafiaFreeRide/Scripts/main.lua` (id `ambient`)
- gerado `mods/lua/MafiaFreeRide/Scripts/ambient.lua` (3152 linhas, header + fonte)
- probes `production/qa/live/ambient_test.lua` e `production/qa/live/ambient_flee_test.lua`
- evidência desta rodada `production/qa/evidence/ambient-mapwide-2026-11-27.md`


## 2026-11-29 — vendedores sumindo perto do jogador (walker endurecido)

Relato: no mercado, NPCs (inclusive vendedores) somem com o jogador perto e voltam depois.
Causa: o "sair para andar" escondia o puppet e punha um civil andando no lugar, escolhendo
puppets a partir de 12 m e "fora de vista" = fora de um cone de 35 graus da câmera, que é
menor que o campo de visão: um NPC ao lado da tela contava como escondido. O mesmo teste
decidia quando sumir com o civil e devolver o puppet. Log do dia: 98 passeios, 127 voltas.

Decisão do usuário: manter o passeio, só endurecer. `WalkerMinDist` 1200 -> 2500 e
`WalkerViewDeg` 35 -> 90 (só atrás do jogador, ou com a linha de visão bloqueada). Vale para
escolher, para a volta do puppet (`restoreSpotSafe`) e para o sumiço do civil.
Verificado: recarga do `ambient.lua` sem erro, valores lidos de volta (2500 / 90).
Não verificado: ausência de sumiços no mercado com o jogador andando (teste do usuário).
