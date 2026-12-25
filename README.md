# LinuxARM — этап 1: интерфейс и загрузка Alpine

Near-native ARM64 Linux на iOS (SwiftUI + свой оконный менеджер в стиле macOS,
но в среднем — не огромном — масштабе между телефонным и десктопным интерфейсом).

## Что уже есть

- **Рабочий стол**: строка меню сверху (File / View / Window / Help + шестерёнка),
  иконки на рабочем столе, плавающий Dock снизу, перетаскиваемые окна
  с кнопками закрыть/свернуть (светофоры macOS), фокус по тапу.
- **Главное меню / Настройки** (Settings): обои, размер Dock, масштаб окон,
  версия Alpine, кэш и хранилище, будущий оверлей (виртуальный курсор,
  плавающие кнопки, клавиатура), JIT/AOT/FPS/батарея. Всё сохраняется
  через `AppStorage`.
- **Загрузка Alpine с настоящей полосой прогресса**:
  `alpine-minirootfs-3.20.3-aarch64.tar.gz` с официального CDN,
  скорость / ETA / скачано-из-Всего, пауза и докачка по HTTP Range.
- **Кэширование**: файл лежит в `Documents/Alpine/cache/`, RootFS —
  в `Documents/Alpine/rootfs/`. Повторный запуск не качает заново,
  виден занятый объём, кэш можно очистить в Alpine-окне и в настройках.
- **Терминал и файлы** (каркасы): терминал с командами `help/alpine/ls/echo/uname/clear`,
  файловый браузер RootFS/кэша.

## Сборка через GitHub Actions

Workflow [`.github/workflows/build.yml`](.github/workflows/build.yml)
на macOS-раннере: ставит XcodeGen, генерирует проект из `project.yml`,
собирает **unsigned** Release под `iphoneos` и публикует артефакт
`LinuxARM-unsigned.ipa`.

Unsigned IPA нужно переподписать своим сертификатом при установке через
AltStore / SideStore / любой другой сайдлоадер — это обычная схема для
sideload.

Локально (на Маке с Xcode):

```sh
brew install xcodegen
xcodegen generate
open LinuxARM.xcodeproj
```

## Следующие этапы

ELF-загрузчик и трансляция syscall'ов Linux→Darwin без эмуляции CPU,
динамический линкер, сеть, свой Metal/GLES-враппер, Wayland/X11-композитор,
оверлей ввода. Детали — в [`PLAN.md`](PLAN.md).
