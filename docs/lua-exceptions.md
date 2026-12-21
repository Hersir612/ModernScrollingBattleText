# Отступления от правил Allods-Lua

Норма — [`tools/allods-lua/docs/core.md`](../tools/allods-lua/docs/core.md) (язык) и
[`tools/allods-lua/docs/conventions.md`](../tools/allods-lua/docs/conventions.md) (платформа).
Каждое отступление от неё записано здесь отдельным пунктом, а в коде ссылается на
свой пункт:

```lua
pcall(f) -- luacheck: read globals pcall (docs/lua-exceptions.md#1)
```

Для lua-language-server ссылка стоит строкой выше:

```lua
-- см. docs/lua-exceptions.md#2
---@diagnostic disable-next-line: need-check-nil
```

Гейт (`tools/allods-lua/lint.sh`) проверяет, что у каждой директивы есть номер,
пункт с этим номером существует, а сама директива ещё что-то подавляет.
**Номера стабильны: на них ссылается код — не перенумеровывать.** Снятый пункт
остаётся с пометкой «(снят)».

## 1. Вендоренный LibAce-Allods вне гейта

- **Где:** `src/ModernScrollingBattleText/Scripts/Libs/Ace/` (пин — `VENDOR.txt` там же).
- **Какое правило:** Lib.1.
- **Почему:** копия линтуется в LibAce-Allods; правка на месте разошлась бы с исходником (P.6).
- **Форма:** `exclude` в `.allods-lint`.
- **Как снять:** не снимается, пока библиотека вендорится.

## 2. LibDnD вне гейта

- **Где:** `src/ModernScrollingBattleText/Scripts/LibDnD.lua`.
- **Какое правило:** Lib.4.
- **Почему:** сторонняя библиотека (SLA/oldodin). В наших аддонах живут три её расходящихся
  форка, и привести любой к правилам — значит поменять поведение перетаскивания.
- **Форма:** `exclude` в `.allods-lint`.
- **Как снять:** вехой сведения форков LibDnD в одну копию с проверкой в игре.
