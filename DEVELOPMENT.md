# Desenvolvimento

Workspace fora da pasta do jogo, para sobreviver a updates e reinstalações da Steam. Para instalar
como jogador, veja o [README](README.md).

## Estrutura

| Pasta | Conteúdo |
|---|---|
| `mods/lua/<Mod>/Scripts/main.lua` | Mods Lua do UE4SS (lógica, gameplay) |
| `mods/lua/MafiaFreeRide/` | Bundle gerado com todos os módulos num só estado Lua (é o que vai no release) |
| `notes/` | Descobertas: classes, propriedades, funções úteis, uma nota por sistema |
| `ue4ss-config/` | Assinaturas e layout do UE4SS para a build atual |
| `scripts/` | Build do bundle, empacotamento do release, ferramentas de engenharia reversa |
| `dumps/`, `extracted/`, `tools/`, `bridge/` | Locais, não versionados (saídas do UE4SS, assets extraídos, retoc/repak/FModel, ponte) |

## Jogo

- Steam app 1941540, Unreal Engine **5.4** (detectado pelo UE4SS), Denuvo. Build Steam 24975580
  (2026-11-26).
- Paks em IoStore (`.utoc`/`.ucas`), criptografados. A chave AES sai de
  `python -I scripts\find_aes_key.py` com o jogo aberto (rodar de novo se um update trocar a chave).
  Usar no FModel (Directory > AES), retoc e repak (`-a <chave>`). A chave não fica no repositório.
- **UE4SS funciona com assinaturas próprias**: o jogo é compilado com Clang e os AOBs padrão não
  batem. Fonte em `ue4ss-config/` (copiar para `Binaries\Win64\ue4ss\`). Detalhes, endereços e como
  refazer após update: `notes/ue4ss-signatures.md`.
- UE4SS v4.0.0 (build DEV) em `Binaries\Win64\` (`dwmapi.dll` + `ue4ss\`). Remover:
  `Binaries\Win64\ue4ss_UNINSTALL.bat`. Rodar o jogo sem UE4SS: `--disable-ue4ss` na Steam.
- Settings de desenvolvimento: `EnableHotReloadSystem = 1`, `EnableAutoReloadingLuaMods = 1`.
- Console da Unreal liberado pelo UE4SS: `~` ou `F10`.

## Fluxo

1. Criar o mod em `mods/lua/<Mod>/Scripts/main.lua`.
2. `.\link-mod.ps1 <Mod>`: cria junction na pasta de mods do UE4SS e o `enabled.txt`. O caminho do
   jogo está fixo no script; ajuste `$gameMods` se a sua biblioteca Steam for outra.
3. Editar e salvar: o UE4SS recarrega sozinho (ou Ctrl+R no jogo).
4. Log: `Binaries\Win64\ue4ss\UE4SS.log` e a janela de console do UE4SS.

## Mods de gameplay (instalados como um só: MafiaFreeRide)

`scripts/build-freeride.ps1` copia `mods/lua/<Mod>/Scripts/main.lua` de cada módulo para
`mods/lua/MafiaFreeRide/Scripts/<modulo>.lua` (mesmo estado Lua; barramento de eventos `_G.MFR`).
**Não edite os arquivos do bundle**: edite o mod de origem e rode o script. O CI falha se o bundle
commitado não bater com as fontes.

Opções de cada módulo no menu **F12**, gravadas em `MafiaFreeRide/config.ini` (não versionado).
Teclas: E (roubar carro olhando para ele / saquear corpo / vender no Pasquali), B (subornar a
polícia), G (oficina de carroceria).

## Ponte de desenvolvimento

O MafiaFreeRide carrega `mods/lua/MafiaDevTools/Scripts/bridge.lua` quando existe
`bridge/devtools.on` no workspace, e o menu anuncia a pausa em `bridge/menu_paused` para o keepalive
do MafiaDevTools. A raiz do workspace vem da variável de ambiente `MAFIA_MODDING_ROOT`; sem ela, vale
`E:/MafiaTOC-Modding`. Num PC de jogador nada disso existe e a ponte fica desligada.

**Entrada automática no Free Ride**: com `bridge/autofreeride.on` presente, o MafiaDevTools passa a
introdução e clica em "FREE RIDE" no menu sozinho (~90 s do boot ao jogador). Apague o arquivo para
desligar. Log em `bridge/autofreeride.log`. Detalhes: `notes/auto-freeride.md`.

## MafiaDevTools (atalhos no jogo)

| Atalho | Ação |
|---|---|
| Ctrl+F5 | Info do jogador: pawn, controller, posição, hierarquia de classes |
| Ctrl+F6 | Dump de AnimMontage/AnimSequence carregadas em `dumps/anims_*.txt` |
| Ctrl+F7 | Dump de classes de atores com contagem em `dumps/actors_*.txt` |
| Ctrl+F8 | Pawns e veículos num raio de 20 m, com hierarquia |

Dumpers nativos do UE4SS ficam na GUI (aba Dumpers): objetos, `.usmap`, `.jmap`, SDK C++, tipos Lua.

## Release

1. `.\scriptsuild-freeride.ps1` e commit do bundle.
2. Testar no jogo (o teste de verdade; o CI só checa sintaxe e bundle).
3. `git tag v0.1.0 && git push origin v0.1.0`. O workflow `Release` roda o CI, monta os dois zips e
   publica o release com as instruções de `.github/release-notes.md`. Tag com sufixo
   (`v0.2.0-beta.1`) sai como pre-release.
   - `MafiaFreeRide-<v>-full.zip`: UE4SS v4.0.0 + assinaturas + mod. O jogador só extrai na pasta.
   - `MafiaFreeRide-<v>-mod-only.zip`: assinaturas + mod, para quem já tem UE4SS.

O UE4SS do zip full é baixado do release oficial e conferido por SHA-256 (`scripts/package-release.ps1`).
É o mesmo `UE4SS.dll` do build DEV usado nos testes, com uma diferença de settings aplicada no
empacotamento: `bUseUObjectArrayCache = true`, que é o valor testado (o zip normal vem com `false`).
Para trocar a versão do UE4SS: testar no jogo e atualizar a URL e o hash no script.

Para gerar os zips localmente: `.\scripts\package-release.ps1 -Version 0.1.0` (saída em `dist/`).
