# Compilação de jogador e compilação de ferramentas

O cliente entregue aos jogadores não inclui as funções que gravam o mapa em
arquivo. Elas ficam só na compilação da equipe.

| Função | Jogador | Ferramentas |
| --- | --- | --- |
| `g_map.saveOtbm`, `g_map.saveOtcm`, `g_map.saveImage` | não | sim |
| `g_minimap.saveImage`, `g_minimap.exportSatelliteBase` | não | sim |
| `g_creatures.saveSpawns` | não | sim |
| Minimapa explorado (`loadOtmm`, `saveOtmm`), marcas, caminho automático | sim | sim |
| Abrir mapas (`loadOtbm`, `loadOtcm`) | sim | sim |

## Compilar

CMake (o programa sai com o nome `AstraClient-Tools`):

```text
cmake -S . -B build-tools -G Ninja -DCMAKE_BUILD_TYPE=Release -DASTRA_MAP_TOOLS=ON -DCMAKE_TOOLCHAIN_FILE=%VCPKG_ROOT%/scripts/buildsystems/vcpkg.cmake
cmake --build build-tools
```

Visual Studio, a partir de um terminal de desenvolvimento:

```text
msbuild vc23/otclient.vcxproj /p:Configuration=OpenGL /p:Platform=x64 /p:AstraMapTools=true
```

O exportador do minimapa HD (`tools/minimap_hd/Export-Pack.ps1`) e o teste
`tests/minimap_hd` precisam da compilação de ferramentas.

## Conferir antes de distribuir

```text
python tools/check_public_package.py CAMINHO_DO_PACOTE
```

O comando falha se achar OTBM, OTCM, lista de casas ou spawns, gravação de
sessão, dump, log, imagem do mapa HD ou um executável com as funções de
exportação. Mapas, listas e gravações são reconhecidos também pelo conteúdo.
Imagens do mapa HD só são reconhecidas pelo nome `satellite-*.png`: confira à mão
as imagens com outro nome. Use `--allow-hd` quando o pacote HD for destinado aos
jogadores.

Arquivos ZIP são abertos. RAR e 7z precisam do comando `7z`; sem ele, ou se o
arquivo não abrir, a conferência falha.

## O que isso não impede

O cliente precisa receber o mapa ao redor do personagem para desenhar o jogo.
Quem usa um cliente modificado, ou grava a conexão, continua podendo guardar o
que recebeu durante uma partida normal. Essa separação só tira a exportação
pronta do cliente oficial. O que limita os dados é o servidor, que envia apenas
a área, os andares e a instância do personagem.
