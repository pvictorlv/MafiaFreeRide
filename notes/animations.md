# Animações relevantes (build 24975580)

Raiz: `/Game/Nero/Anims/` (`MafiaTheOldCountry/Content/Nero/Anims/`). Prefixos: `AM_` montage, `AS_` sequence.

## O que existe

| Pasta | Qtd | Uso para os mods |
|---|---|---|
| `Game/Male/Shared/Vehicle/` | 190 | Entrar/sair (motorista, passageiros, com e sem porta, variantes `shubert`/`sport`), `car_bailout` (pular do carro), `car_exit_crawl_out`, mortes dentro do carro, mirar/atirar de dentro do carro |
| `Game/Male/Shared/Takedowns/` | 165 | Takedowns sincronizados hero + vítima (`*_male` é o par da vítima) |
| `Game/Male/Shared/Struggles/` | 132 | Lutas corpo a corpo sincronizadas |
| `Game/Male/Shared/GrabAttack/` | 2 | `AM_*_cqc_Synced_GrabAttack`: agarrão sincronizado |
| `Civilians/Reactions/` | 88 | Inclui `Car_Dive_Away_*`: civil pula para fugir de carro |
| `Civilians/Panic/`, `Civilians/Calm/` | 44 / 37 | Pânico e idle de civis |
| `Game/Male/Shared/death`, `Hitreacts` | 146 / 128 | Morte e reação a tiro |

## O que não existe

Nenhuma animação de roubar carro: puxar o motorista, NPC sendo arrancado do carro ou
motorista fugindo a pé. Confirma que o jogo não tem esse sistema.

## Ideia para o roubo de carro, só com assets do jogo

1. Jogador abre a porta: começo de `AM_hero_nw_calm_car_enter`.
2. Motorista sai: `AM_hero_nw_alert_car_exit_driver`, tocado no NPC (mesmo esqueleto Male).
3. Empurrão ou agarrão: trecho de `AM_*_cqc_Synced_GrabAttack` ou de um takedown desarmado (`AM_hero_nw_tkd_nw_v3` + `_male`).
4. NPC foge: animações de `Civilians/Panic/`.
5. Jogador entra: resto de `AM_hero_nw_calm_car_enter`.
