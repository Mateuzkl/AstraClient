# Astra Web Mobile

Perfil do cliente web para celular e tablet. O motor é o mesmo do PC; mudam o perfil de build `mobile`
e as páginas em `browser/mobile/`.

| Parte | Como funciona |
| --- | --- |
| Sprites | baixados por páginas de 256 KiB conforme aparecem (`spr-pager.js`) |
| Artes grandes | baixadas quando a janela abre (`deferred-assets.js`, regras em `mobile-assets.json`) |
| Tela | `modules/client_mobile`; a rolagem com o dedo fica em `touch_scroll.lua` |
| Login, joystick, tela cheia | HTML em `browser/mobile/` |

## Gerar

```bash
node tools/browser_bundle.cjs compact-spr <Tibia.spr> <pasta>/Tibia.spr
emcmake cmake -S . -B build-mobile -G Ninja -DCMAKE_BUILD_TYPE=Release \
  -DASTRA_WASM_PROFILE=mobile -DASTRA_WASM_THINGS_DIR=<pasta com dat, spr e otfi>
cmake --build build-mobile
node tools/mobile_release.cjs build-mobile/dist <pasta vazia> 1.0.0
```

Publique a pasta gerada como `mobile/`, ao lado do `astraclient.html` do PC, e abra `mobile/mobile.html`.
Configure os endereços WebSocket em `mobile/config.js`, como no cliente web de PC. As respostas precisam
de COOP `same-origin` e COEP `require-corp`.

O servidor também precisa aceitar HTTP Range: sem isso os sprites não carregam. Antes de divulgar, confirme
que o arquivo de sprites responde `206 Partial Content`:

```bash
curl -s -o /dev/null -w '%{http_code}\n' -r 0-9 https://<endereço>/mobile/sprites-<hash>.bin
```

Ao publicar uma versão nova, mantenha os arquivos `sprites-*.bin` e `assets/` da anterior enquanto houver
jogadores conectados; abas abertas continuam pedindo os endereços antigos.

Para mandar celulares da página de PC para a mobile, coloque no `<head>` dela
`<script src="mobile/device-redirect.js"></script>`; `?mode=desktop` mantém a versão de PC.
