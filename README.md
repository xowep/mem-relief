# opencode-mem-relief

Плагин [OpenCode](https://opencode.ai) «освободить память» по кнопке/команде: аналог **Mem Reduct**, встроенный в OpenCode. Инструмент `free_memory` для агента + GUI-пилл с инфографикой кэшей и кнопками ручной очистки.

Зачем: когда локальным моделям (llama.cpp, sd.cpp, whisper) не хватает RAM — вместо убийства сервера-модели агент (или ты) одним вызовом чистит standby-кэш, modified-список, файл-кэш и т.д., освобождая гигабайты без перезагрузки всего остального.

## Что умеет

- **`safe` режим** — только кэш-операции нативными NT-вызовами (без побочных эффектов):
  empty standby list, empty modified list, purge system working set, purge standby file cache, registry cache reconciliation, page-combining.
- **`deep` режим** — плюс сжатие рабочих наборов чужих процессов (`EmptyWorkingSet`): приложения на секунду подтормаживают, ОС забирает у них неиспользуемые страницы.
- `dry_run=true` — показать, что будет затронуто, ничего не очищая.
- Локальные модели (llama-server, sd-server, whisper-server), сам OpenCode и системные процессы **никогда не трогаются**; можно добавить свои исключения (`exclude`).
- **GUI-пилл**: свободная RAM в реальном времени, разбивка standby / modified / zero / file cache, топ процессов по рабочим наборам, кнопки «Безопасно» / «Глубоко» с двойным подтверждением.

## Как это работает

```
OpenCode (плагин) ──► C:\Tools\mem-relief\relief.ps1   (вся логика: P/Invoke нативных NT-вызовов)
                          ▲
        запланированная задача OpenCodeMemRelief (HIGHEST / fallback SYSTEM)
```

Чистка standby/modified требует привилегию `SeProfileSingleProcessPrivilege` — она есть у администратора. Поэтому один раз ставится задача планировщика Windows с наивысшими правами, и дальше плагин запускает её **без единого UAC-запроса**. Если аккаунт не в администраторах — фолбэк на SYSTEM-задачу (часть кэш-операций будет пропущена, плагин сообщит).

## Требования

- Windows 10/11
- [OpenCode](https://opencode.ai) (десктоп) с поддержкой плагинов
- желателен аккаунт-администратор (иначе `safe` деградирует, `deep` работает)

## Установка (2 шага)

**1. Плагин** — скопировать каталог `plugin/` из этого репозитория в каталог плагинов OpenCode и дописать путь в `~/.config/opencode/opencode.json`:

```json
{ "plugin": ["./plugins/mem-relief"] }
```

Windows: `C:\Users\<you>\.config\opencode\plugins\mem-relief\`

**2. Привилегированная задача** — один раз, с UAC-подтверждением: двойной клик по **`scripts/install-launcher.cmd`** (он сам попросит права админа, скопирует скрипты в `C:\Tools\mem-relief` и зарегистрирует задачу `OpenCodeMemRelief`). Перезапуск OpenCode не нужен.

Готово. Скажи агенту «освободи память» или нажми на пилл.

> Пути по конвенции: скрипты живут в `C:\Tools\mem-relief\` (жёстко прописано в `plugin/index.js` и `relief.ps1`), задача — `OpenCodeMemRelief` (переопределяется опцией `task`).

## Опции плагина

```json
{ "plugin": [{ "path": "./plugins/mem-relief", "options": { "task": "OpenCodeMemRelief" } }] }
```

## Пример вывода free_memory

```
mem-relief [deep, повышенные права]: свободно 812 МБ → 5 743 МБ (освобождено 4 931 МБ).
  кэш: standby 3 980→12 МБ, modified 210→3, zero 41→1 908, file-cache 1 240→305 МБ.
  сжато рабочих наборов: 64 процесса на 1 820 МБ; топ: chrome(-412 МБ), ...
```

## Как удалить

```cmd
schtasks /Delete /TN OpenCodeMemRelief /F
rmdir /s C:\Tools\mem-relief
```
убрать строку из `opencode.json` и каталог `plugins/mem-relief`.

## Безопасность

- Скрипт делает только кэш-операции через нативные API Windows (`NtSetSystemInformation`, `SetSystemFileCacheSize`, `EmptyWorkingSet`, …) — никаких реестровых твиков, никакого «boost»-шарлатанства.
- Установщик (`scripts/install-task.ps1`) делает ровно две вещи: ACL на `C:\Tools\mem-relief` + регистрацию задачи планировщика. Текст скрипта открытый, читается целиком.
- После установки задача запускается только плагином по запросу, не по расписанию.

## Лицензия

MIT
