# MafiaEvents — eventos aleatórios de rua

Código: `mods/lua/MafiaEvents/Scripts/main.lua` (bundle: `MafiaFreeRide/Scripts/events.lua`, gerado
por `scripts/build-freeride.ps1`). Testes: `tests/events_logic_test.lua` (lógica pura),
`tests/events_load_test.lua` (carga com stubs). Config: `[events]` do `config.ini`.

**Estado: primeira rodada ao vivo em 2026-11-29** (`production/qa/evidence/events-2026-11-29/results.md`,
capturas 01–15). Correções da rodada e pendências abaixo, em "Verificado ao vivo".
A verificação real é a lista do fim deste arquivo.

## Desenho

- **Diretor** (a cada 5 s): portões de segurança (Free Ride, sem missão/trabalho do jogo ou do
  MafiaJobs, sem cinemática, pausa, menu F12/Confirm, interior*, procurado, combate nos últimos
  30 s, evento ativo, >= 120 s depois da carga do mundo). Depois do intervalo mínimo (240 s):
  `p = 0,05 + 0,04 × (t − 240)/60`; forçado aos 420 s. Eventos ignorados contam para o ritmo.
- **Pesos**: emboscada 20 (×1,5 à noite 20h–5h pela hora do `MafiaWorld.State.hour`; ×2 por 60 s
  depois de `vehicle_sold`/`job_completed` com pagamento; ×0,5 depois de evento falho/ignorado),
  roubo 30 (a pé ou carro < 30 km/h), briga 25 (8h–23h), ajuda 25 (a pé ou carro parado).
- **Antirrepetição**: nunca o mesmo tipo duas vezes; variante fora das últimas 3; nenhum evento
  a menos de 200 m dos últimos 3 locais por 10 min. Armadilha: 15% dos pedidos de ajuda,
  cooldown de 20 min, nunca duas seguidas.
- **Spawn**: anel de 40–80 m (por variante), até 6 tentativas em leque de 30° a partir de trás da
  câmera, projetado no navmesh (`K2_ProjectPointToNavigation`), fora da vista
  (`dot(câmera, direção) < 0,25`), desnível < 6 m. Sem ponto: o evento é pulado (log com debug).
- **Ameaça 0–3**: +1 a cada 3 eventos resolvidos com mortes; −1 a cada 20 min. Grupo a pé
  2/3/3/4; ameaça ≥ 1 põe um Longgunner, ≥ 2 o líder vira Shotgunner. Máx. 4 hostis.
- **Abortos**: procurado (fora da janela de legítima defesa), missão/trabalho, cinemática,
  morte (troca de pawn), troca de mundo (esquece sem tocar em nada), jogador > 120 m da âncora
  do evento por 15 s.
- **Limpeza**: prompt e objetivo somem na hora; spawners pendentes são cancelados; vivos são
  soltos (hostis pausados e andando para longe, civis andando) e destruídos fora da vista
  depois de 30 s (forçado depois de 120 s a > 60 m, ou 240 s a > 30 m). Corpos ficam com o jogo.
  Carro com o jogador dentro nunca é destruído (`MafiaTraffic.ProtectVehicle`) e perde as tags
  do evento (vira `MFR_EventReleased`), para a varredura de órfãos de uma recarga não apagá-lo.
  Spawner que estoura o tempo é cancelado e destruído na hora (sem NPC tardio solto). Nenhum
  spawner carregado na sessão = mod inerte (diretor e Force recusam, aviso no log). Órfãos (tag
  `MFR_Event`) são destruídos no primeiro tick de cada mundo.

## Variantes e fases (tabelas em `Logic.MACHINES`; `abort`/`fail` -> `done` em toda fase)

| Variante | Fases |
|---|---|
| ambush_foot | spawning → approach (pausados, MoveTo até o jogador) → warn (aviso, objetivo, carência 4 s; tiro perto/bandido morto/< 9 m encurta) → hostile (facção 5 + ciente) → cleared (carteira 40–90 D) / escaped (> 120 m por 10 s: "Você os despistou.") |
| ambush_car | spawning (spawner Solitaire numa migalha do rastro do jogador 60–140 m atrás, fora da vista) → boarding (3 bandidos, `GetSeat(i):EnterSeat`) → driving (`FollowSplinePath` no rastro, refeito a cada 3 s; para a 18 m, 45 s ou provocado) → dismount (freio; `NeroVehicleDismountAsyncAction`; `EjectAllCharacters` só com < 2 km/h após 4 s) → warn → hostile. Sem motorista/spline/carro: descem do carro parado e vira emboscada a pé |
| rob_street / rob_shop | spawning (vítima de mãos para cima + ladrão pausado; loja: comerciante + vigia armado) → robbing → alert (a 60 m: "Socorro!", objetivo, marcador) → fleeing (70%) / fighting; vigia sempre briga → loot ("E Pegar o dinheiro" no corpo) → carrying ("E Devolver" 30–60 D, ou > 40 m / 180 s = fica com 60–140 D e a vítima xinga). Fuga > 100 m ou 60 s = falha. 45 s sem ninguém = ladrão vai embora |
| fight | spawning (2 civis homens a 1,5 m + 2–4 curiosos num círculo de 5 m virados para o centro) → brawling (golpe a cada 1,2–2 s, reação 0,35 s depois, HP 100, dano 8–18, 40–70 s) → aftermath (perdedor cai, vencedor sai; 6 s) → done. "E Apartar" a 3 m: "Chega! Vão pra casa.", gorjeta 10–25 D, todos vão embora. Tiro perto / arma apontada para alguém da roda / alguém morto: todos fogem (`MCC_API.fleeFrom` depois de trocar `MFR_Scripted` por `MFR_EventReleased`) |
| help_shop | spawning → approach (civil vem até o jogador) → asking ("Senhor, por favor..." + montagem; "E Ouvir", 20 s) → goto (lojista de mãos para cima + 2 capangas a 50–70 m, objetivo com distância, marcador) → clearing (a 15 m ou provocado: cada capanga foge 70% ou briga) → done (nenhum engajado vivo e nenhum parado a < 80 m; quem fugiu não conta: 60–120 D do lojista; capangas que não nasceram = falha) |
| help_escort | ... asking → escort (cliente segue o jogador por MoveTo a cada 1 s; destino 150–250 m no navmesh, marcador + distância) → pursued (na metade: 2 bandidos atrás, 3 s de carência) → arrived (50–100 D). Cliente morto = falha |
| help_trap | igual à escolta até o destino → sprung (cliente foge, 3 bandidos a 25–35 m, "Era uma armadilha.", 3 s) → hostile → trap_cleared (carteira 40–90 D) |

Carteira das emboscadas/armadilha só com pelo menos um bandido morto (`Logic.combatReward`);
ladrão que some sem morrer conta como fuga, não como morto. Pagamento: sempre `MafiaEconomy.AddMoney` (sem ele, nada é pago e o log diz). Eventos emitidos:
`event_started {variant}`, `event_finished {variant, outcome, pay}`.

## Contrato com os outros mods (feito pelo agente de integração)

- `SelfDefenseActive()` — true com hostil engajado, ladrão em fuga, ou até 10 s depois: a polícia
  ignora `shots_fired` nesse intervalo.
- Tags: `MFR_Event` (MafiaAI ignora), `MFR_EventHostile` (MCC ignora), `MFR_EventVictim` +
  `MFR_Scripted` (MCC não aplica pânico/fuga; ainda emite `civilian_killed`, que o evento usa
  para saber que o civil morreu).
- `Shops()` — `{id = "mafiaevents_<variant>", name, desc, loc}` do local/destino ativo.
- `ClaimsInteract()` — true com prompt E do evento na tela; Economy/Jobs/Bodyshop/CarTheft/loot
  do MCC cedem o E. O próprio E do evento cede para menu, Confirm e saque do MCC.

## Destino nativo (2026-11-29)

`syncDestination(ev)` chama `MafiaUI.SetDestination("MafiaEvents", ev.mapLoc, ev.mapName)` a cada
tick com evento ativo: o mesmo ponto do ícone de mapa (local do roubo/loja, destino da escolta,
vítima no "Devolver", briga notada). Sem `mapLoc`, e em toda saída (`clearObjective` em
`endEvent`/`forgetAll`/`cleanupAll`), `ClearDestination`. Mostra o marcador 3D nativo com
distância e a rota do GPS; detalhes e ressalvas em `notes/native-hud.md` ("Destino nativo").
`CONFIG.NativeDestination` (padrão true) desliga. Verificado ao vivo com `mapLoc` injetado numa
escolta forçada (captura `20-events-destination-wired.png`) e `End` limpando; a escolta completa
com o cliente seguindo não foi rodada depois da mudança.

## Montagens escolhidas (todas existem em `extracted/filelists/ALL_assets.txt`)

Carregadas uma vez por caminho completo, conferidas como `UAnimMontage`, fixadas no RootSet; a
primeira da lista que passar vale. Sem nenhuma, o recurso funciona sem animação.

| Papel | Ordem | Por quê |
|---|---|---|
| handsUp | GamblersThreatened `StandHandsUp_01_Scared`, `_01_Idle` | **verificadas ao vivo** (brief) |
| punch | `Hero/NW/AM_hero_nw_combat_melee_fist`, `Enemy/Knife/AM_melee_fist_perfectdodge_followup`, `Hero/NW/AM_hero_nw_alert_melee_attack` | únicos socos de punho; esqueleto do herói pode não casar com o do civil (não verificado) |
| hit | `Shared/Hitreacts/AM_shared_1h_alert_hit_light_f_head_01`, `_f_chest_01`, `HitReacts/..._hit_heavy_f_chest_01` | "Shared" = esqueleto masculino comum; a última é **verificada** (MafiaTraffic) |
| heavy | `HitReacts/AM_shared_1h_alert_hit_heavy_f_chest_01` | verificada |
| knockdown | `Civilians/Reactions/AM_Civ_Male_Calm_React_Knockdown_F`, `_B`, heavy hit | montagem de civil (esqueleto certo); queda não letal |
| callHelp | `Ch_15/FemCallHelp/AM_FemCallHelp` | existe; só mulher pede com gesto (o cliente é mulher em 60%) |

`Struggles/AM_nw_combat_struggle_male` foi descartada: é cena sincronizada a dois (herói+NPC).
O log da carga mostra a escolha: `pré-carregado: N spawners, montagens: callHelp=..., ...`.

## Vozes (Wwise)

Os avisos continuam como legenda; cada fala tem também uma voz nativa. Caminho do MafiaWorld e do
MafiaVoice (`notes/voice.md`): CDO `/Script/AkAudio.Default__AkGameplayStatics` (cache permanente)
+ `PostEventAtLocation(ev, local do NPC lido no tick, rot, world)`. Os 70 `AkAudioEvent` da tabela
`CONFIG.VoiceLines` são carregados uma vez no pré-carregamento, conferidos como `AkAudioEvent` e
fixados no RootSet. Falhou = aquela fala fica muda. Log: `falas carregadas: N/70`.

- Voz fixa por NPC no evento inteiro, pelo spawner: Pistolero/Longgunner `vo_genericenemy1|2`,
  Shotgunner `vo_genericbrute1`, civil homem `vo_town_male_1|3`, mulher `vo_town_female_1|2`,
  brigões `vo_genericbrute1` e `vo_rural_male_1`. (`vo_town_male_2` não tem greeting*: trocado.)
- Ritmo: 2,5 s entre falas do mesmo NPC (sem sobrepor) e no máximo uma fala do mod a cada 0,8 s.
  Na briga, cada golpe tem uma voz só: esforço de quem bate ou dor de quem apanha (sorteio), mais
  uma provocação a cada ~6 s nas pausas.
- `[events] voices = true` e opção F12 "Vozes dos eventos". Sem volume: a API usada não tem
  volume por evento (não inventado).

| Beat | Categoria (DIALOG_SYSTEMIC) | Takes | Onde |
|---|---|---|---|
| hostile_warn | greeting | 010, 020 | aviso da emboscada; armadilha |
| hostile_attack / hostile_rally | taunting / rallyingallies | 010, 020 | fim da carência; ladrão que reage; capangas da loja |
| hostile_spot | canseetarget | 010, 020 | perseguidores da escolta |
| fight_taunt | duelsnpctauntshort | 010–030 | pausas da briga |
| fight_exert(_heavy) | duelsnpclight/heavyattackexert | 010, 020 | soco (com a montagem) |
| fight_hit(_heavy) | duelsnpclight/heavyhitreact | 010, 020 | reação (com a montagem); queda |
| civ_panic | paniccower | 010, 020 | grito da vítima; pedido de ajuda; roda que foge |
| civ_curse | greetinghostile | 010, 020 | vítima quando você fica com o dinheiro |
| civ_thanks | greetingfriendly | 010, 020 | dinheiro devolvido; lojista; escolta concluída |

`CallForHelp/` só tem vozes de inimigo (`vo_genericbrute2`, `vo_genericenemy7`): não serve para
civil; o pedido de ajuda usa paniccower. **Existência conferida na lista de assets (70/70);
reprodução não verificada ao vivo** (o conteúdo de cada take, ex. se um "greeting" de inimigo
soa ameaçador, só se sabe ouvindo).

## Verificado ao vivo (2026-11-29, build 24975580)

- Pré-carga: 7/7 spawners, 70/70 falas, montagens escolhidas como na tabela acima.
- **Funcionou de ponta a ponta:** briga (assistida e apartada, +22 D), escolta (perseguidores na
  metade, +59 D), abortos (procurado, troca de mundo, `End`), `Cleanup` (0 atores com tag).
- **Parcial:** rob_street/rob_shop (aviso, fuga, briga, ignorado; ramo matar/pegar/devolver não
  rodado), ambush_foot (aproximação com cérebro pausado andando = risco 1 confirmado; aviso,
  carência, hostil, fuga), help_trap (armadilha, hostil, fuga), help_shop (até `clearing`).
  ambush_car rodou só o reserva a pé (sem rastro). Legítima defesa: polícia em 0 nos tiroteios.
- Vozes: 27 `PostEventAtLocation` com playing id não zero, 0 falhas. **Ninguém ouviu.**
- Corrigido pelo testador: contagem de spawns no mesmo tick (todo evento dava `spawn_failed`),
  NPCs congelados pelo LOD de significância (`keepAwake` desliga as regras Freeze/Movement do
  ator), câmera com posição absurda (vista medida do jogador), E com o jogo pausado, leque de 12
  tentativas.
- Corrigido depois da rodada (offline; falta rever ao vivo):
  1. Jogador dentro de casa: o diretor não começa se o jogador não projeta no navmesh (desnível >
     2 m) e exige caminho completo (`FindPathToLocationSynchronously`, não parcial) do ponto de
     spawn até o jogador. Durante o evento, NPC que não se aproxima 2 m em 15 s (a mais de 15 m)
     encerra calado como `unreachable`: emboscada na aproximação, cliente vindo pedir ajuda,
     cliente da escolta, capanga engajado da loja (antes ficava preso em `clearing`). `Force` não
     exige caminho (o testador força eventos de propósito).
  2. Briga acabava em ~20 s: dano escalado pela duração sorteada (`Logic.fightDamageScale`) e sem
     nocaute antes de `FightDurationMin` (HP com piso 5). Simulação: 40/55/70 s.
  3. Pedido de ajuda desistia a 30 m fixo: `HelpAskGiveUpDist` (padrão 50 m, mínimo 2× HelpAskDist).
  4. Emboscada avisava de 55 m no tempo esgotado: agora o aviso só sai a < `AmbushWarnDist` (ou
     provocado); sem chegar em `AmbushApproachMaxSec` (90 s) ou travada, termina calada.
  5. Civil morto por NPC no help_shop: o evento não manda bandido atacar civil (só
     `SetAgentToFullyAwareForTarget(jogador)`); a facção 5 do jogo pode atacar civis ou foi fogo
     cruzado com o jogador dentro da casa. `civilian_killed` veio com `byPlayer = false`: a polícia
     ignorou e o MafiaEvents não conta combate nem culpa. Causa exata não isolada.
- Pendente ao vivo: ramos com morte (carteira, pegar/devolver, trap_cleared, pagamento da loja),
  espanto da briga por tiro, emboscada de carro de verdade, vozes ouvidas.

## Verificado x não verificado

Verificado (por outros mods, ao vivo): spawners Bandit e Townsfolk Regular, `SpawnAsynchronous`
/ `GetSpawnedActorInstance` / `RemoveSpawnedActorInstance`, brain pause, `MoveToLocation`,
`SetFactionOfAgent(5)` + `SetAgentToFullyAwareForTarget`, `PlayAnimMontage`, mãos para cima,
`NeroHealthComponent:IsAlive`, viatura com equipe sentada + `FollowSplinePath` + dismount
(MafiaPolice), `K2_ProjectPointToNavigation`, `GetAllActorsWithTag`.

**Não verificado neste mod** (riscos para o teste ao vivo):
1. ~~Bandido pausado obedece `MoveToLocation`~~ confirmado ao vivo; não atirou antes da carência.
2. Spawner `Townsfolk_Merchant_Male` (usado pelo MafiaPedestrians; reserva: Regular_Male) e
   `BP_Spawner_Vehicle_EckhartSolitaire` (MafiaTraffic) com equipe Bandit sentada.
3. Saída animada com o cérebro pausado; se travar, a ejeção (carro parado) cobre.
4. Montagens de soco do herói em civil; `K2_SetActorRotation` para virar os brigões.
5. `TArray<FName>` escrito por índice (`replaceTag`) para tirar `MFR_Scripted` antes da fuga.
6. `StopAnimMontage(nil)` para tirar as mãos para cima.
7. Detecção de "mirar no ladrão": não há; vale distância (8 m), tiro do jogador perto e mortes.
   Soco do jogador num brigão só encerra a briga se o MCC emitir `civilian_killed`/
   `civilian_threatened` para ele.
8. Interior: não há API do MafiaInteriors; o portão consulta `MafiaInteriors.IsInside` /
   `PlayerInside` se um dia existir. Hoje o filtro é indireto (navmesh a 40–80 m, desnível < 6 m).
9. Objetivo: só pelo `MafiaUI.SetObjective`; sem ele, o título vira um aviso (sem HUD próprio).

Fora do escopo (decisão do brief): entrar no roubo, carro roubado, apostas na briga.

## Testes fora do jogo (lupa 2.8 / Lua 5.4, `python -I` com `lupa.lua54`)

- `tests/events_logic_test.lua`: 178/178. `tests/events_load_test.lua`: 41/41.
- `load()` do main.lua em Lua 5.4: OK; `parsecheck.py` (luaparser): OK; varredura de globais
  com escopo (luaparser): nenhuma global indefinida.
- `tests/i18n_pairs_check.py`: nenhum conflito do MafiaEvents.

## Teste no jogo (pela ponte, canal do bundle; Free Ride, procurado 0)

Recarregar: build e `dofile('.../Mods/MafiaFreeRide/Scripts/events.lua')`. Ligue o log:
`_G.MafiaEvents.CONFIG.Debug = 1`. Status a qualquer momento:
`local s=_G.MafiaEvents.Status() print(s.variant, s.phase, s.t, table.concat(s.actors, " "))`.

1. Carga: o log deve ter `pré-carregado: 7 spawners, montagens: ...` (anote quais).
2. `_G.MafiaEvents.Force("ambush_foot")` — 2 bandidos chegam andando sem atirar; a 25 m aviso
   + objetivo; 4 s depois atiram. Mate todos: carteira + `+N D`. Repita e fuja 120 m: "despistou".
   Polícia não deve subir o nível pelos seus tiros.
3. Dirija uns 200 m e `Force("ambush_car")` — o carro vem pelo seu rastro, para, descem, aviso,
   tiroteio. Confira que ninguém morre ao descer. Entre no carro deles depois: não pode sumir.
4. `Force("rob_street")` e `Force("rob_shop")` — mãos para cima em loop; a 60 m o grito; a 8 m o
   ladrão foge ou reage; mate-o, "E Pegar", "E Devolver" (30–60 D); de novo, fique com o dinheiro
   e afaste-se 40 m (60–140 D + xingamento). Deixe outro ir embora sem se aproximar (45 s).
5. `Force("fight")` — socos/reações alternados, roda virada para o centro; assista até a queda;
   de novo, aperte E a 3 m (gorjeta); de novo, dê um tiro para o alto (todos fogem).
6. `Force("help_shop")`, `Force("help_escort")`, `Force("help_trap")` — "E Ouvir"; marcador no
   mapa; seguidores na metade da escolta; armadilha no destino. Ignore um por 20 s.
7. Abortos: durante um evento, suba o procurado (atropele alguém), entre numa missão, morra,
   e `_G.MafiaEvents.End("teste")` — prompt/objetivo somem na hora, NPCs somem fora da vista.
8. Ritmo: sem Force, com debug, ~10 min de Free Ride: uma linha `diretor:` a cada 5 s, primeiro
   evento a partir de 120 s da carga, nunca dois do mesmo tipo seguidos.
9. Depois de tudo: `_G.MafiaEvents.Cleanup("fim")` e confira com `GetAllActorsWithTag(MFR_Event)`
   que só restam corpos.

Guarde capturas de cada variante em `production/qa/evidence/`.

## Gritos das vítimas (2026-11-30)

Pedido do usuário: vítima que fica gritando e pedindo ajuda, não uma fala só. O jogo não tem fala
genérica de civil dizendo "socorro" (as de ajuda são de missão ou de inimigo chamando reforço);
o que existe e foi usado: `paniccower` (gritos de pânico, 4 takes por voz; usamos 3 para caber na
pré-carga <= 80) e `wi_crying_m` / `wi_crying_f` (choro, 1 take por voz). Todos os 78 caminhos
conferidos em `extracted/filelists/ALL_assets.txt`.

- `shout(ev, rec, beat, {mín,máx}, ploc)`: grito repetido, só com o jogador a até
  `ShoutHearDist` (60 m); fala barrada pelo ritmo global tenta de novo em 0,5 s.
- `cry(ev, rec)`: choro no fim ruim; ignora o ritmo (o evento acaba no mesmo tick).
- Onde: vítima do roubo (`robbing`/`alert` e `fleeing`/`fighting`, a cada 3-5 s); choro quando o
  ladrão foge; quem pede ajuda (`approach`/`asking`, 6-9 s); perseguida na escolta (`pursued`, com
  inimigo vivo, 4-6 s); lojista do `help_shop` (ameaçado 3-5 s, no tiroteio 4-6 s).
- F12: "Gritos das vítimas" (`[events] victim_shouts`). Ligado por padrão.
- Testes: logic 185/185, load 44/44 (os 4 casos novos falham contra o código anterior).
  **Não verificado em jogo** (o jogo foi fechado antes do teste).
