# Mafia: The Old Country — workspace de modding

Workspace fora da pasta do jogo, para sobreviver a updates e reinstalações da Steam.

## Estrutura

| Pasta | Conteúdo |
|---|---|
| `mods/lua/<Mod>/Scripts/main.lua` | Mods Lua do UE4SS (lógica, gameplay) |
| `mods/bp/` | Projetos e paks de mods Blueprint (conteúdo novo) |
| `dumps/` | Saídas do UE4SS e do MafiaDevTools (não versionado) |
| `extracted/` | Assets extraídos (não versionado) |
| `notes/` | Descobertas: classes, propriedades, funções úteis |
| `tools/` | retoc, repak, FModel, AESDumpster (não versionado) |

## Jogo

- Steam app 1941540, Unreal Engine 5, protegido com Denuvo.
- Paks em IoStore (`.utoc`/`.ucas`) e **criptografados com AES**. Chave ainda desconhecida;
  o AESDumpster não achou no executável.
- UE4SS v4.0.0 (build DEV) em `Binaries\Win64\` (`dwmapi.dll` + `ue4ss\`).
  Remover: `Binaries\Win64\ue4ss_UNINSTALL.bat`. Rodar o jogo sem UE4SS: opção de
  inicialização `--disable-ue4ss` na Steam.
- Settings alterados: `EnableHotReloadSystem = 1`, `EnableAutoReloadingLuaMods = 1`.

## Fluxo

1. Criar o mod em `mods/lua/<Mod>/Scripts/main.lua`.
2. `.\link-mod.ps1 <Mod>`: cria junction na pasta de mods do UE4SS e o `enabled.txt`.
3. Editar e salvar: o UE4SS recarrega sozinho (ou Ctrl+R no jogo).
4. Log: `Binaries\Win64\ue4ss\UE4SS.log` e a janela de console do UE4SS.

## MafiaDevTools (atalhos no jogo)

| Atalho | Ação |
|---|---|
| Ctrl+F5 | Info do jogador: pawn, controller, posição, hierarquia de classes |
| Ctrl+F6 | Dump de AnimMontage/AnimSequence carregadas em `dumps/anims_*.txt` |
| Ctrl+F7 | Dump de classes de atores com contagem em `dumps/actors_*.txt` |
| Ctrl+F8 | Pawns e veículos num raio de 20 m, com hierarquia |

Dumpers nativos do UE4SS ficam na GUI (aba Dumpers): objetos, `.usmap`, `.jmap`, SDK C++, tipos Lua.
