# MafiaVoice — vozes e gritos para NPCs (2026-11-27)

## Pedido

O usuário relatou que os NPCs do mercado estão mudos e pediu vozes/gritos para dar
realismo. Decisão aprovada: **reações + murmúrio**, em **todos os civis e puppets**.

## Assets (Wwise/AkAudio)

O jogo usa Wwise; as vozes são `AkAudioEvent`, não `SoundWave`. Caminho de execução
comprovado no `MafiaWorld` (`mods/lua/MafiaWorld/Scripts/main.lua:1042-1065`):

```lua
local lib = StaticFindObject("/Script/AkAudio.Default__AkGameplayStatics")
local ev = LoadAsset(pacote .. "." .. nome)
lib:PostEventAtLocation(ev, {X=x,Y=y,Z=z}, {Pitch=0,Yaw=0,Roll=0}, world)
-- fallback: lib:SpawnAkComponentAtLocation(world, ev, at, rot, true, "", true)
```

Prefixos usados (todos em `Content/Nero/WwiseAudio/Events/...`):

- **Morte** (`Lexicon/DIALOG_SYSTEMIC/death/`): `vo_town_male_1_death_010`,
  `vo_town_male_2_death_010`, `vo_town_female_1_death_010`,
  `vo_town_female_2_death_010`, `vo_rural_male_1_death_010`,
  `vo_rural_female_1_death_010` (pakchunk100).
- **Medo** (`paniccower/`): `vo_town_male_1_paniccower_010`,
  `vo_town_male_2_paniccower_010`, `vo_town_female_1_paniccower_010`,
  `vo_town_female_2_paniccower_010` (pakchunk0). `panicrun/` tem só 3 vozes e é
  tentado antes, com fallback para paniccower.
- **Dor/impacto** (`hit_by_horse/`): `vo_town_male_1_hit_by_horse_010`,
  `vo_town_female_1_hit_by_horse_010`, `vo_rural_male_2_hit_by_horse_010`,
  `vo_rural_female_1_hit_by_horse_010` (pakchunk0).
- **Murmúrio de mercado** (pakchunk400): `wi_market_trader/vo_rural_male_*`,
  `wi_market_trader_prices/vo_town_male_*`,
  `wi_street_meeting_females_pt1/vo_town_female_*`,
  `wi_market_haggle_pt1/vo_rural_female_elderly_1_*`.
- **Walla de fallback**: `Emitters_World/.../GroupConversation/EMT_Amb_ConversationGroup_Small_*_Start/Stop`
  (Mixed/Men/Women/Medium), usado só se as falas de mercado não carregarem.

## Módulo

`mods/lua/MafiaVoice/Scripts/main.lua` (id `voice`, 856 linhas) + `enabled.txt`, no
bundle `MafiaFreeRide` depois de `ambient` e antes de `menu`. O `MafiaAmbient` emite
eventos no barramento `_G.MFR`:

- `puppet_hit` — início da promoção de morte (impacto curto);
- `puppet_fled` — promoção para fuga/ameaça (medo);
- `puppet_downed` — fallback de morte sem civil real (morte).

O `MafiaVoice` escuta também `civilian_killed` e `civilian_threatened` do MCC, então
cobre **todos os `NeroCivilianCharacter`**, além dos puppets via os eventos acima.

- Reações a <= 40 m do jogador; cooldown por ator/kind 4 s e ~1 grito/s global.
- Murmúrio a cada 25–40 s, sem tiro/grito há 10 s, num civil/puppet a <= 25 m; uma
  fala de mercado por vez; se as falas falharem, ativa o loop walla e para ao sair
  de ~30 m, desligar ou murmur off.
- Gênero por classe/caminho (`Female`/`Fem`), fallback masculino; variantes sorteadas.
- Cache/pin dos eventos no RootSet (`_G.MAFIAVOICE_PIN`); sem `FindAllOf` em tick;
  sem `K2_GetComponentsByClass(nil)` (foi o que derrubou o jogo no probe anterior).
- F12: **"Vozes e gritos"** — enabled, reactions, murmur, logs.
- API: `_G.MafiaVoice = { CONFIG, State, stats, playTest(kind, gender) }`.

## Evidência ao vivo (2026-11-27 ~15:26, Free Ride)

Probe `production/qa/live/voice_test.lua` (canal z), `MafiaVoice` hot-loaded no bundle:

| Teste | Playing ID | Evento |
|---|---|---|
| hit/male | 7554 | `hit_by_horse/vo_rural_male_2_hit_by_horse_010` |
| hit/female | 7615 | `.../vo_rural_female_1_hit_by_horse_010` |
| death/male | 7677 | `death/vo_town_male_2_death_010` |
| death/female | 7737 | `death/vo_town_female_2_death_010` |
| panic/male | 7791 | `panicrun/vo_town_male_2_panicrun_010` |
| panic/female | 7842 | `panicrun/vo_town_female_1_panicrun_020` |
| market/male | 7883 | `wi_market_trader/vo_rural_male_2_wi_market_trader_020` |
| market/female | 7915 | `wi_street_meeting_females/vo_town_female_1_..._010` |
| loop_start | 7958 | `EMT_Amb_ConversationGroup_Small_Mixed_Start` |
| loop_stop | 8108 | `EMT_Amb_ConversationGroup_Small_Mixed_Stop` |

Todos com `ok=true`, `method=PostEventAtLocation` e `id > 0` (o campo `error` do probe
imprime o método, não uma falha). O murmúrio automático já tocou
`murmur/male id=7559` no log, com `marketFailed=false`.

## Limitações / pendências

- **Confirmação auditiva do usuário** (volume/atenuação/quantidade) ainda pendente; o
  probe prova que o Wwise aceitou os eventos.
- As falas de mercado são de um lado de conversa; não há lip-sync nos puppets/civis
  promovidos (o som é da voz, a boca não acompanha).
- O `pub` de eventos pode ser 2D/3D dependendo do asset; o gate de distância limita
  quando dispara, mas não ajusta o volume internamente. Se ficar alto, reduzir o
  intervalo/trocar variantes ou desligar no F12.
- O loop walla é fallback; não é iniciado quando as falas de mercado carregam.
- Nada commitado; o jogo aberto roda o módulo por `dofile`; o próximo restart carrega
  do bundle (16 módulos).

## Arquivos

- `mods/lua/MafiaVoice/Scripts/main.lua` + `enabled.txt`
- `mods/lua/MafiaAmbient/Scripts/main.lua` (emite `puppet_hit`/`puppet_fled`/`puppet_downed`)
- `mods/lua/MafiaFreeRide/Scripts/main.lua`, `scripts/build-freeride.ps1`, gerado
  `mods/lua/MafiaFreeRide/Scripts/voice.lua`
- `production/qa/live/voice_test.lua`
