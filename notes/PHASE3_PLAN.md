# Fase 3: atividades que dão vida ao mapa (plano de trabalho, 2026-11-26)

Pedido do usuário: trabalhos de motorista, transporte de cargas, eventos aleatórios e vida civil;
além disso, melhorar os NPCs: alguns podem ser gangsters armados que reagem a tiro atirando de volta.
Regras gerais do `AGENT_BRIEF.md` valem para todos os módulos (missão/save intocados, sem
`FindAllOf` em loop, recarga segura, menu F12, barramento `_G.MFR`).

## Interfaces que já existem e devem ser reutilizadas

- Dinheiro: `BPFL_Economy.AddDinari/RemoveDinari/GetDinari` (ver `economy.md`).
- Eventos: `_G.MFR` (`shots_fired`, `civilian_killed`, `car_stolen`, `vehicle_sold`,
  `vehicle_bought`, `civilian_threatened`, `player_hit_by_vehicle`, `vehicle_exploded`).
- Polícia: `_G.MafiaPolice.GetLevel/ReportCrime`; spawn de NPC armado e hostil em `police.md`
  (`SetFactionOfAgent`, `SetAgentToFullyAwareForTarget`, `BP_Spawner_Char_Guarda_*`).
- Tráfego: `_G.MafiaTraffic.State.samples` (pontos de rua), `ReleaseVehicle`, `FleeVehicle`.
- Carros: spawners `BP_Spawner_Vehicle_<Modelo>_C`, assentos `UH13SeatComponent:EnterSeat`,
  `AH13Vehicle:FollowSplinePath`, `SetAISpeedLimit`, `SetPathTargetOffset` (ver `traffic.md`).
- Marcadores: HUD do MafiaEconomy (widget em código) e o módulo novo `MafiaMapMarkers` (mapa nativo).
- Notas de animações: `animations.md` (entrar/sair do carro, pânico, morte, takedowns).

## 1. Trabalhos de motorista

- **Táxi clandestino**: um NPC cliente (spawner civil) entra no banco de passageiro; destino em um
  PlayerStart/POI ou ponto de rua; pagamento ao chegar (distância/tempo/estado do carro); dica por
  rapidez e carro limpo; falha se o carro for destruído ou o cliente morrer. Sem sistema de missão.
- **Passageiro importante**: NPC com escolta (1-2 carros do tráfego ou carro próprio) e nível de
  procurado se o jogador for flagrado; pagamento maior.
- **Entregas**: pacote/carga no porta-malas (prop anexado ao carro), ponto de entrega, tempo limite.
- Detecção de chegada por distância + velocidade baixa; UI no HUD (objetivo e distância) e no mapa se
  o `MafiaMapMarkers` estiver disponível. Teclas: nenhuma nova além de E contextual.

## 2. Transporte de cargas

- Mercadorias lícitas (vinho, azeite, ferramentas) e ilícitas (armas, contrabando): props do jogo
  anexados ao veículo (procurar BPs de barris/caixas em `/Game/Nero/Props/...`).
- Rotas entre vilarejos: pontos de carga/descarga em PlayerStarts (`Plotline...`) ou amostras de rua
  do tráfego; pagamento por entrega; carga pode ser danificada em batida.
- Contrabando: ao ser visto pela polícia (`_G.MafiaPolice`), calor/procurado; escolta/emboscada.

## 3. Eventos aleatórios

- **Emboscada**: 2-4 gangsters armados spawnam fora da vista, hostis, reagem a tiro; recompensa e
  loot. Usar facção e awareness como a polícia (ver `police.md`).
- **Assalto em andamento**: NPC armado roubando um civil/carro; jogador pode intervir; testemunhas e
  polícia reagem.
- **Briga de rua**: dois civis em luta sincronizada (animações de `Struggles`/`Takedowns`); jogador
  pode apartar ou apostar.
- **Pedido de ajuda**: civil ferido/perseguido; levar a um ponto seguro ou médico; pagamento.
- Cooldowns, distância mínima do jogador, salvaguardas de missão/cinemática, nada de spawn em cima
  do jogador, limpeza ao desligar.

## 4. Vida civil

- Mercados, bares, igrejas e tavernas: pontos conhecidos no mapa com NPCs ambientes (vendedores,
  bêbados, fiéis) e pequenas interações (comprar bebida/comida, ouvir conversa, doar).
- Usar WISO (`WorldInteractionsLibrary`) do jogo quando possível; não duplicar o que o jogo já tem.
- Eventos pequenos: procissão, músico de rua, discussão, criança correndo; sem quebrar missões.

## 5. Gangsters armados (melhoria de NPC)

- Identificar spawners/classes de bandidos/facções (procurar `BP_Spawner_Char_*Bandit*`,
  `*Torrisi*`, `*Mafioso*`, `*GenericEnemy*` em `extracted/filelists/ALL_assets.txt`).
- Spawn em áreas de risco (ruas secundárias, ruas do porto, campos), patrulhando ou parados em
  pontos; armados com pistola/rifle.
- Reação a tiro: ouvir `_G.MFR` `shots_fired` (e dano recebido) e ficar hostil, virar para a ameaça,
  atirar de volta; usar a mesma mecânica da polícia (`SetAgentToFullyAwareForTarget`, facção hostil,
  `UNeroFactionSubsystem:GetAttitudeTowards`).
- Loot ao morrer (dinheiro/arma) e resposta policial opcional; não afetar NPCs de missão.
- Balanceamento: grupos pequenos, cooldown, limite de gangsters vivos, despawn fora da vista.

## 6. Roubo de carro com ocupantes (ajuste pedido pelo usuário, 2026-11-26)

- Sem animação de "puxar o motorista" no jogo. Nova interação: o jogador **aponta a arma** para o
  ocupante (motorista/passageiro) e ele **sai do carro pela animação nativa de saída** (dismount do
  jogo, `UNeroVehicleDismountAsyncAction` / `ExitSeatAndTeleportOut` só como último recurso) e foge
  (`MCC_API.fleeFrom`); o carro fica livre para o E/entrada normal. Passageiros idem.
- Se a saída nativa demorar, o mod acompanha `SeatedCharacter` e a animação; nada de `EjectAllCharacters`
  seco na frente do jogador (era o "estranho").
- Ameaça com arma já existe em `civilian-combat.md` (Rodada 4); o trabalho é torná-la confiável,
  sem cooldown alto, com o carro parando (motorista freia) e o ocupante saindo antes de correr.
- Animações externas (Unity) não entram num jogo UE cookado em runtime; usar as nativas. Se faltar
  alguma pose, avaliar asset modding depois, não no mod Lua.

## Ordem sugerida de entrega

1. Infra comum: "NPC armado hostil que reage a tiro" (reutilizável por eventos e gangsters).
2. Eventos aleatórios (usa a infra acima).
3. Trabalhos de motorista + entregas (usa carros/assentos/economia).
4. Transporte de cargas (usa a infra de entregas).
5. Vida civil (mais incremental, sem urgência).
