# Referência de UI: telas nativas x painéis do mod (2026-11-28, 21:25–21:37)

Capturas para o designer aproximar os painéis do mod da UI nativa. Todas em
`production/qa/evidence/`, 1920×1080, `rt/shot.py` (DPI por monitor). Teclas físicas por
`SendInput` com scancode (script `ui/keys.py` no scratchpad); navegação do bodyshop pela API
`MafiaBodyshop.Key()` na ponte (canal x). Nenhum fonte editado. Saldo 5388 D antes e depois.

O jogo já estava aberto (Free Ride às 21:24, por outra sessão que usava o canal z para efeitos e
clima). Por isso **não foi fechado** ao fim; `bridge/player.lock` apagado.

## Nativo

| Arquivo | O que mostra | Navegação |
|---|---|---|
| `ui-ref-native-garage-cars-list.png` | Garagem do Enzo, aba CARROS: lista 7/14 à esquerda (selecionado em amarelo e sublinhado; preço com ícone de diamante nos não comprados), carro no centro, logo da marca e ficha (peso, potência, velocidade, câmbio) + barras de aceleração, frenagem e aderência à direita | Abre com **E segurado** (~1,5 s) na porta. Barra de dicas embaixo à direita: `C SWITCH CAMERA`, `R ROOF DOWN` (só conversível), `V FULL VIEW`, `F DRIVE`, `Esc EXIT`. Abas: `A` / `D` (ícones entre as teclas) |
| `ui-ref-native-garage-cars-selected-other.png` | Outro carro selecionado (Carozella Tesoro): ficha e barras mudam | Setas cima/baixo; um toque de seta andou 2 linhas em algumas vezes |
| `ui-ref-native-garage-list-scrolled.png` | Lista rolada até o fim (barra de rolagem fina à direita da lista, itens cortados em degradê) + cartão `F PURCHASE 2500` | idem |
| `ui-ref-native-garage-purchase-card.png` | Carro não comprado (Dufort 30): cartão de compra com borda dourada | `F` compra (não apertado) |
| `ui-ref-native-garage-styles-tab.png` | Aba ESTILOS 12/12: lista de pinturas, a equipada com ícone de losango | `D`; rodapé troca `F DRIVE` por `E EQUIP` |
| `ui-ref-native-garage-full-view.png` | `V`: some a UI, só o carro, rodapé `C SWITCH CAMERA` / `V BACK` | `V` alterna |
| `ui-ref-native-garage-switch-camera.png` | `C`: câmera mais próxima do carro | `C` alterna |
| `ui-ref-native-pause-map.png` | Menu de pausa, aba MAPA: abas no topo entre `Q` e `E`, rodapé com contadores e dicas | `Esc` abre; `Q`/`E` trocam aba |
| `ui-ref-native-pause-journal.png` | Aba DIÁRIO: sub-abas por ícone entre `A`/`D`, lista de capítulos com losangos, painel de texto com título em serifa | `A`/`D`, setas |
| `ui-ref-native-pause-options.png` | Aba OPÇÕES: lista simples, item focado amarelo e sublinhado, rodapé `↵ SELECT`, `Esc CLOSE` | setas, Enter |

Mouse não testado. Nenhuma dica de gamepad aparece (teclado ativo). O jogador tem 7 de 14 carros.

## Mod

| Arquivo | O que mostra | Navegação |
|---|---|---|
| `ui-ref-mod-garage-panel-enzo-native-secondary.png` | Painel MafiaGarage "Enzo's Garage (1/40)" aberto pelo **toque** em E na porta (ação secundária nativa) | Cabeçalho: `Enter: store or retrieve`, `Esc: close`; rodapé: `Up/Down: choose`, `Enter: select`, `Left/Right: page`, `Esc/F12: close` |
| `ui-ref-mod-garage-panel-g.png` | O mesmo painel aberto por **G** a pé na garagem | idem |
| `ui-ref-mod-bodyshop-paint.png` | Bodyshop (oficina móvel) num DufortCamionette, aba PAINT: título, saldo, `modelo · aba · 1-12 of 27`, barra de abas com `›`, amostras de cor | Rodapé: `Up/down select · left/right tab · Enter apply · Esc close` |
| `ui-ref-mod-bodyshop-interior.png`, `-rims`, `-tires`, `-parts`, `-engine`, `-performance`, `-plate`, `-garage-saved-cars` | Uma aba cada, mesmo carro (Camionette não tem CAPOTA) | esquerda/direita troca aba |
| `ui-ref-mod-bodyshop-roof.png` | Aba ROOF num Bolt Model 1 (barra com `‹` e `›`) | idem |
| `ui-ref-mod-bodyshop-confirm-dialog.png` | `MafiaUI.Confirm` "CONFIRM PURCHASE" (Stage I 400 D), YES/NO, véu escuro | Cancelado pela API, nada cobrado |
| `ui-ref-mod-bodyshop-first-frame-empty.png` | **Defeito**: na primeira abertura o painel saiu sem título e sem linhas (só as abas) até a primeira tecla | — |

## Diferenças e defeitos vistos

1. O aviso `G  ENZO'S GARAGE` do MafiaGarage continua por cima da tela nativa da garagem (todas as
   capturas nativas da garagem).
2. E na porta do Enzo: o toque abre o painel do mod; segurar abre o painel e, ao completar, a tela
   nativa (o painel fecha como "Esc" no log).
3. Esc fecha o painel do mod e também abre o menu de pausa do jogo (o UE4SS não consome a tecla).
4. Painel da garagem: falta espaço em `bonus #2engine 100%`.
5. Bodyshop: largura e posição do painel mudam a cada aba; primeira abertura em branco (item acima);
   a confirmação já abre com YES em foco.
6. Nativo: fundo preto chapado, texto branco, foco amarelo-ouro sublinhado, títulos de seção em caixa
   alta pequena, dicas de tecla como caixinha branca + rótulo em caixa alta no rodapé à direita. Mod:
   caixa cinza translúcida sobre o mundo, foco em faixa amarela, dicas em texto corrido.
7. G físico ao lado do Camionette: um toque registrou "nenhum carro a até 6 m" (o jogador tinha
   escorregado para 11 m); o seguinte não abriu nem registrou nada. O painel foi aberto por
   `MafiaBodyshop.Key("g")`.

## Restauração

`MafiaPolice.ClearAll()` + `SetEnabled(false)` às 21:25 (havia "WANTED I" ativo) e `SetEnabled(true)`
às 21:37. Prévias do bodyshop revertidas ao fechar. A arma na mão do jogador mudou (pistola, depois faca)
durante os testes; provável causa: setas enviadas fora de menu. Não foi desfeito.
