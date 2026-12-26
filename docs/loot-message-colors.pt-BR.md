# Cores das mensagens de loot

As duas cores ficam no começo de `modules/gamelib/items.lua`:

```lua
ItemsDatabase.lootMessageColors = {
  prefix = '#FFFFFF', -- "Loot of a dragon:"
  empty = '#FFFFFF'   -- a linha inteira de "Loot of a rat: nothing."
}
```

- Para deixar só o loot vazio cinza, troque `empty` para `'#A0A0A0'` e reinicie o cliente.
- Use o formato `#RRGGBB`. Valor ausente ou inválido vira branco.
- Os itens continuam com as cores de raridade (`ItemsDatabase.rarityColors`).
- A regra vale para as mensagens do servidor nas abas e no texto da tela. Texto escrito por jogador não muda de cor.
- Loot com itens, mas sem marcação de cor, fica com o início em `prefix` e os itens na cor normal do canal.
