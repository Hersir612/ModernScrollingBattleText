# ModernScrollingBattleText

Бегущий боевой текст (scrolling combat text) для **Allods Online** — порт
[Mik's Scrolling Battle Text](https://github.com/Placidina/MikScrollingBattleText)
(WoW) на движок Allods. Часть семейства `Modern*` (ModernUI, ModernBossMod).

> **Статус: выпущен, проверен в игре.** [Релизы](https://github.com/Hersir612/ModernScrollingBattleText/releases/latest) · [Руководство](docs/usage.md) · [English guide](docs/usage.en.md) · [История версий](CHANGELOG.md)

## Что работает сейчас

**Ядро (Фаза 1):**
- **Два движка анимации.** По умолчанию — *RollList*: дискретные слоты, движение
  и затухание отдаются движку игры (`PlayMoveEffect`/`PlayFadeEffect`,
  утилизация по `EVENT_EFFECT_FINISHED` + посекундная страховка), без
  покадрового Lua-цикла. Глубина стопки берётся из высоты зоны, `Animation
  speed` масштабирует все длительности. Опцией `General → Классический движок
  анимации` включается второй, покадровый — дословный порт оригинального MSBT
  (непрерывный скролл, разведение по вертикали, стили Straight/Static +
  sticky Pow).
- Профили на differential-каскаде (как в MSBT) + персист через `userMods`.
- Урон/лечение/баффы; криты (`_CRIT`, sticky); пороги; токены
  `%a/%n/%e/%s/%t/%p`.
- **Свой вход.** Урон, лечение, здоровье и баффы — персональные события Allods:
  клиент шлёт их только для объектов, на которые аддон подписался фильтром с id.
  `Subscriptions.lua` подписывает аватара и его питомцев и переносит подписки при
  смене персонажа или питомца — MSBT работает без соседних аддонов.
- **Суммирование** как в MSBT: удары одной способности за 0,3 с — одна строка,
  в том числе по разным целям («Несколько»), криты входят в ту же строку
  (`[ударов: 3, критов: 1]`). Тики DoT/HoT и прирост ресурса копятся окнами
  (throttle, по 3 с; `throttleList` — по имени способности).
- **Питомец**: его урон и лечение — отдельные ключи `PET_*`.
- **Названия и иконки** урона, лечения и промахов можно отключать независимо в общих настройках и по зонам прокрутки. Шаблоны сохраняются, названия эффектов в уведомлениях остаются.
- **Иконки + чистые имена** способностей/баффов: имя из `spellLib.GetDescription`/
  `object.GetBuffInfo().name` (а не декорированной `<a href>`-WString); иконка —
  дочерний `ScrollIcon` (`SetBackgroundTexture` из `spellLib.GetIcon`/
  `GetBuffInfo().texture`), едет со строкой. Гасится `skillIconsDisabled` —
  у отдельной зоны или у профиля целиком.

**Продюсеры (Фаза 2):**
- BUFF/DEBUFF-различение; промах/уклонение/парирование/сопротивление/
  поглощение/блок; DoT (`damageSource`) и HoT (лечение баффом); cast.
- **Triggers**: DSL-движок (условия/исключения), aura + low-health (<35%) триггеры.
- **Cooldowns**: уведомление о готовности способности (порог).
- **Loot**: получение предмета (`EVENT_AVATAR_ITEM_TAKEN`; деньги и валюта не
  портированы — отдельная механика).
- **Ресурсы**: rage/mana → power-уведомления (по умолчанию выключены).

**Добор + GUI (Фаза 3):**
- Норм-стили Straight/Static и sticky Pow — у покадрового движка; RollList
  стилей не различает (в редакторе они гасятся, пока покадровый выключен).
  Кривые Parabola/Horizontal/Angled алиасятся на Straight.
- target-HP `%` для исходящего урона.

**Полный редактор настроек (Фаза 4):**
- `/msbt` открывает **декларативный options-GUI** на вендоренном
  [`LibAce-Allods`](src/ModernScrollingBattleText/Scripts/Libs/Ace) (`AceConfig:RegisterOptionsTable` →
  `AceConfigDialog-Allods` → `AceGUI-Allods`), привязанный к `MikSBT.Profiles`.
  Вкладки: **General / Scroll Areas / Fonts / Colors / Events / Triggers /
  Profiles** (верхние табы; зоны/триггеры — select-навигация, события — дерево).
  Нативные виджеты: тумблеры, слайдеры, dropdown, color-picker, edit-box.
  Шрифт — три семейства клиента (AllodsFantasy/System/Console) и обводка,
  отдельно для обычных строк и критов.
- Старая плоская clone-форма осталась как fallback на `/msbt classic`.
- Настройки пишутся отложенно (дебаунс), чтобы протяжка слайдера не
  сериализовала весь конфиг на каждый шаг.

`/msbt` — полный редактор; `/msbt classic` — старая форма; `/msbt move` — режим
расстановки зон с сеткой, прилипанием и стрелками точной подстройки.
«Готово» и Esc закрывают панель. «Сброс» возвращает штатные зоны к позициям из мастер-профиля.
Команда `/msbt test` запускает демо. Закрыть редактор можно через `/msbt close`.
Также доступны `/msbt ver`, `/msbt enable` и `/msbt disable`.

![Зоны боевого текста в эмуляторе](docs/screenshot.png)

## Установка (ручная)

Основной ZIP и PAK используют Windows-1251 для русской локали. Для UTF-8 выберите ZIP с суффиксом `-utf8`. Установите только один вариант.

Распакуйте ZIP в `Mods/Addons`. Для установки из исходников скопируйте содержимое `src/ModernScrollingBattleText` в
`<game>\data\Mods\Addons\ModernScrollingBattleText\`. В Allods нет `/reload` —
перезагрузка через кнопку в меню «Дополнения».

## Разработка

```sh
scripts/check.sh   # LuaJIT 2.1 parse всего src/
scripts/lint.sh    # гейт Allods-Lua: luacheck + lua-language-server, ноль находок
scripts/test.sh    # headless-тесты: мок движка + все наборы из tests/
```

Гейт вендорен из `allods-lua-guidelines` в `tools/allods-lua/` (правила —
`tools/allods-lua/docs/core.md` и `tools/allods-lua/docs/conventions.md`, исключения —
`docs/lua-exceptions.md`).

Наборы (`tests/*.lua`, общий мок движка — `tests/bootstrap.lua`, сам он не
набор): `harness.lua` — боевой пайплайн и регрессии, `input.lua` — подписка на
свои юниты (мок моделирует фильтры и персональные события движка), `merge.lua` —
суммирование и throttle, `media.lua` — звук и шрифты, `options.lua` — обход всей
таблицы редактора `/msbt` с round-trip каждого контрола, `ui.lua` — слэши,
плоская форма, мувер, локали. Каждый набор гоняется отдельным процессом
`luajit`, добавление файла в `tests/` подхватывается само.

Те же три шага гоняет CI на каждый push. Требуются `luajit`, `luacheck`,
`lua-language-server` и `jq` (LuaJIT 2.1 / Lua 5.1).

## Решения порта

- **Ядро — self-contained** (как ModernBossMod): боевой пайплайн/анимации не
  зависят от Ace. Конфиг-GUI (Фаза 4) — на вендоренном `AceConfig`/`AceGUI-Allods`
  из LibAce-Allods v2.2.2 с AceEvent и AceSerializer из ревизии `f9c3460`. Описание синхронизации кода и шаблонов находится
  в `src/ModernScrollingBattleText/Scripts/Libs/Ace/VENDOR.txt`. Для перемещения областей используется
  LibMovers ревизии 5 (`ab8831a`). Тест `tests/acegui.lua` открывает все семь вкладок
  редактора с настоящим AceConfigDialog и имитацией виджетов клиента.
- **Объём v1 — полный паритет фич** (в пределах возможностей платформы Allods).

## Лицензия

Проект распространяется под лицензией **GNU General Public License v3.0 or later** — см. файл [`LICENSE`](LICENSE).

[Подготовка выпуска](docs/release.md)
