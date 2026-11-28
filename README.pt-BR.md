# MafiaFreeRide — mods de gameplay para *Mafia: The Old Country*

[Read in English](README.md)

Mods Lua para o [UE4SS](https://github.com/UE4SS-RE/RE-UE4SS) que deixam o Free Ride mais vivo e
mais perigoso: roubar carros, assaltar civis, fugir da polícia, vender carro roubado, repintar, e ver
a cidade reagir, com uma gangue do seu lado. Tudo liga e desliga num menu dentro do jogo (F12).
Os textos dos mods seguem o idioma do jogo: português com o jogo em português, inglês nos demais.

## O que tem

| Módulo | O que faz |
|---|---|
| Roubo de carros | Rouba carros parados ou andando: olhe para o carro e aperte **E** |
| Combate a civis | Civis levam dano, entram em pânico e fogem; saque corpos com **E**; ameaçar e atropelar |
| Polícia | Nível de procurado, resposta aos crimes, bloqueios, suborno com **B** |
| Gangue | Recrute mafiosos (**R**) que te seguem, lutam por você e entram no seu carro |
| Tráfego | Carros nas ruas do Free Ride, com densidade ajustável |
| Pedestres | Pessoas nas ruas que reagem ao crime |
| Ambiente | Personagens de cenário (feirantes, NPCs parados) viram civis reais que reagem |
| Vozes | Gritos de reação e murmúrio de multidão |
| IA | Inimigos te reencontram agachado, procuram onde te viram por último e ouvem tiros |
| Dano de veículos | Fumaça, fogo e explosões, inclusive em cadeia |
| Mundo | Ciclo de dia e noite e clima dinâmico |
| Economia | Venda carros roubados no desmanche do Pasquali (**E** perto) |
| Oficina | Personalização visual: pintura, interior, motor (**G** a pé) |
| Marcadores | Ícones das lojas no mapa do jogo |
| Interiores | Abre no Free Ride interiores que só existiam em missão |
| Interface | Avisos, nível de procurado e status da gangue no HUD de missão do próprio jogo |
| Menu de mods | Menu **F12** para ligar e desligar cada módulo e mudar as opções |

| | |
|---|---|
| ![Civis fogem da arma apontada enquanto o HUD nativo mostra o nível de procurado](media/screenshots/civilians-flee-wanted.jpg) | ![Aviso de despacho da polícia, com o nível de procurado no HUD nativo](media/screenshots/police-dispatch.jpg) |
| Civis fogem da arma apontada; procurado no HUD do próprio jogo | Polícia despachada depois de um crime |

> **Em desenvolvimento.** Feito e testado na build Steam **24975580** (UE 5.4). Um update do jogo
> pode impedir o UE4SS de iniciar até as assinaturas deste repositório serem refeitas.

## Instalação

1. Baixe **`MafiaFreeRide-<versão>-full.zip`** em [Releases](../../releases).
2. Na Steam: botão direito no jogo → **Gerenciar** → **Explorar arquivos locais**.
3. Extraia o zip nessa pasta, substituindo quando perguntar.
4. Entre no Free Ride e aperte **F12**.

O zip full já traz o [UE4SS](https://github.com/UE4SS-RE/RE-UE4SS) v4.0.0, na mesma build em que o mod
foi testado, e as assinaturas sem as quais ele não funciona neste jogo (compilado com Clang). Se você
já usa UE4SS e não quer perder o seu `UE4SS-settings.ini` e o `mods.txt`, use o **`-mod-only.zip`**.

As opções ficam em `ue4ss\Mods\MafiaFreeRide\config.ini`, que pode ser editado com o jogo fechado.

**Desinstalar:** apague `ue4ss\Mods\MafiaFreeRide\` (só o mod), ou `MafiaTheOldCountry\Binaries\Win64\dwmapi.dll`
e a pasta `ue4ss` ao lado (tudo).

## Teclas

| Tecla | Ação |
|---|---|
| **F12** | Abre e fecha o menu de mods (setas navegam, Enter ou esquerda/direita trocam, Esc fecha) |
| **E** | Olhando para um carro: rouba. Perto de um corpo: saqueia. No Pasquali: vende o carro |
| **B** | Suborna a polícia |
| **R** | Perto de um mafioso: recruta para a gangue |
| **H** | Traz de volta os membros da gangue que ficaram para trás |
| **X** | Mirando num membro da gangue: dispensa |
| **G** | Abre a oficina de carroceria (a pé, na loja) |

A lista completa de módulos, a estrutura do repositório e como gerar um release estão no
[README em inglês](README.md). O fluxo de desenvolvimento está em [DEVELOPMENT.md](DEVELOPMENT.md).

## Licença

[MIT](LICENSE). Projeto sem vínculo com os donos de *Mafia: The Old Country* e sem arquivos do jogo.
