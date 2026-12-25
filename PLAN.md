# План: Near-Native ARM64 Linux на iOS (Swift + Metal)

> Цель: запустить Linux ARM64 (начиная с Alpine) на iOS почти нативно, без эмуляции CPU.
> CPU один и тот же (ARM64), поэтому переводим только syscall'ы Linux -> Darwin и рисуем через свой Metal-движок.
> Распространение: sideload (AltStore / SideStore), JIT по желанию для ускорения.

---

## 1. Графический стек Linux: что используют Ubuntu / Debian / Alpine

У Ubuntu/Debian/Alpine нет одной библиотеки — это стек:

```
Приложение (GTK / Qt / SDL / игра)
    |
Тулкит: GTK3/GTK4, Qt5/Qt6, SDL2/SDL3, Electron
    |
Протокол дисплея: Wayland (современное) или X11 (классика)
    |
Mesa: libEGL, libGLESv2, libGL, libvulkan, libgbm
    |
Драйвер GPU: DRM/KMS (/dev/dri), GBM
```

### Что это значит для нас

- **Ubuntu 22.04+ / Debian 12+**: по умолчанию GNOME на Wayland (Mutter), но X11 всё ещё жив (XWayland для старых приложений). Под капотом всё равно Mesa.
- **Alpine**: сам по себе без графики, но с пакетами `mesa`, `weston`, `xfce`, `gtk+3.0`, `qt6`, `sdl` — тот же стек.
- **Почти любое GUI-приложение** в итоге вызывает EGL + OpenGL ES / OpenGL / Vulkan.

### Что нужно поддержать, чтобы работало "почти всё"

Приоритет 1 (обязательно):
- **EGL + OpenGL ES 2.0/3.0** — через них идут GTK, Qt, SDL, большинство игр и Electron. Это наш главный путь.
- **Wayland-композитор** — `wl_compositor`, `wl_surface`, `wl_buffer` (shm + dmabuf), `xdg_shell`. Современные приложения.
- **X11-сервер (минимум)** — `CreateWindow`, `MapWindow`, `PutImage`, `CopyArea`, Pixmap. Для старых X11-приложений + XWayland.

Приоритет 2 (потом):
- **Desktop OpenGL** — транслируем через GLES3 или Vulkan.
- **Vulkan** — через MoltenVK (Vulkan -> Metal). Для KDE, современных игр.
- **GBM / DRM фейк** — для приложений, которые лезут напрямую в `/dev/dri`. В контейнере почти не нужно.

Вывод: если сделаем EGL/GLES на Metal + Wayland + X11, покроем 95% Linux GUI.

---

## 2. Архитектура приложения

```
SwiftUI Shell
  - Терминал (SwiftTerm), файловый менеджер, настройки, пакеты
  - Metal View для Linux-окон (CAMetalLayer, ProMotion, HDR P3)
        |
C Core (ObjC/C, не Swift — нужны mmap, сигналы, ассемблер-стабы)
  - ELF Loader
  - Syscall Translator (Linux ARM64 -> Darwin ARM64)
  - AOT Cache (пред-переведённые бинарники)
  - Virtual FS (/ -> ~/LinuxRoot/)
  - Network (epoll -> kqueue)
  - Threads/Signals (clone -> pthread, futex)
        |
Наши .so-обёртки в rootfs
  - libEGL.so, libGLESv2.so (Metal)
  - libvulkan.so (позже, MoltenVK)
```

### Почему это экономит батарею

- CPU нативный, без эмуляции инструкций. JIT только по требованию.
- GPU нативный Metal, без Mesa llvmpipe (софтвер на CPU).
- AOT-кэш: перевод один раз при установке, не на каждый запуск.
- Damage tracking в Wayland: перерисовываем только изменённые регионы.
- Пауза `CADisplayLink`, когда нет кадров. ProMotion адаптивно.
- Zero-copy импорт буферов через IOSurface / CVPixelBuffer.

---

## 3. Мелкие детали, которые могут всё сломать (чеклист)

### ELF и загрузчик
- [ ] PIE (Position Independent) vs non-PIE, `ET_EXEC` vs `ET_DYN`
- [ ] `PT_LOAD`, `PT_INTERP`, `PT_GNU_RELRO`, `PT_GNU_STACK`
- [ ] Динамический линкер: `ld-musl-aarch64.so.1` (Alpine) vs `ld-linux-aarch64.so.1` (Debian/Ubuntu glibc) — поддержать оба
- [ ] `DT_NEEDED`, `RPATH`, `RUNPATH`, рекурсивная загрузка `.so`
- [ ] Стек: `argv`, `envp`, `auxv` (AT_PHDR, AT_PAGESZ, AT_RANDOM, AT_HWCAP...)
- [ ] `mmap` с `PROT_EXEC` в песочнице iOS — проверить, что sideload + JIT это разрешает

### Syscall-транслятор
- [ ] Номера syscall'ов Linux ARM64 != Darwin ARM64. Таблица соответствия.
- [ ] Структуры: `stat`, `statfs`, `dirent`, `timespec`, `timeval`, `sockaddr`, `pollfd`, `epoll_event` — layout разный!
- [ ] Пути: Linux `/bin`, `/etc`, `/proc` -> `~/LinuxRoot/bin` и т.д.
- [ ] `openat`, `read`, `write`, `mmap`, `brk`, `mprotect`, `munmap`
- [ ] `clone` (Linux) -> `pthread_create` (Darwin), флаги `CLONE_VM`, `CLONE_THREAD`, `CLONE_FS`...
- [ ] `futex` — критично для потоков, Python, Node
- [ ] TLS: `TPIDR_EL0`, `set_thread_area` — проверить, что Darwin даёт тот же регистр
- [ ] `execve` — внутри гостя не должен вызывать Darwin exec, а грузить новый ELF через наш лоадер

### Сигналы и потоки
- [ ] Номера сигналов Linux != Darwin (SIGSEGV, SIGBUS, SIGCHLD...)
- [ ] `sigaction`, `sigprocmask`, `rt_sigreturn`
- [ ] `waitpid`, `fork` — iOS песочница режет fork, нужен свой fork через pthread + clone-эмуляция
- [ ] `ptrace` внутри гостя — эмулировать фейк или запретить на MVP

### Файловая система
- [ ] `/proc/self`, `/proc/cpuinfo`, `/proc/meminfo`, `/proc/net/*` — фейковые файлы
- [ ] `/dev/null`, `/dev/zero`, `/dev/fd/*`, `/dev/pts/*` — фейк
- [ ] `/sys`, `/dev/dri` — фейк для Mesa/EGL, чтобы не падали
- [ ] Симлинки, права, `+x` бит (APFS на iOS его не хранит как Linux — не полагаемся)
- [ ] Case sensitivity, длинные имена

### Сеть
- [ ] `socket`, `connect`, `bind`, `listen`, `accept`, `sendto`, `recvfrom`
- [ ] `epoll` -> `kqueue` (важно для батареи)
- [ ] `setsockopt` / `getsockopt` — опции разные
- [ ] DNS: `/etc/resolv.conf`, `/etc/hosts` фейк + системный резолвер iOS
- [ ] IPv4 + IPv6, non-blocking, `SO_REUSEADDR` и т.д.
- [ ] Raw sockets — не поддерживаем (iOS не даст), для MVP не нужны

### Графика (OpenGL ES обёртка)
- [ ] EGL: `eglGetDisplay`, `eglInitialize`, `eglChooseConfig`, `eglCreateContext`, `eglMakeCurrent`, `eglSwapBuffers`
- [ ] GLES: контекст, framebuffer, текстуры, шейдеры, `glViewport`, `glClear`, `glDraw*`
- [ ] `eglSwapBuffers` -> `CAMetalLayer.nextDrawable`, vsync
- [ ] Расширения: `EGL_EXT_platform_wayland`, `GL_EXT_*` — что отдаём приложению
- [ ] ANGLE vs свой транслятор: начать с ANGLE для совместимости, потом оптимизировать
- [ ] Защита наших `.so` от перезаписи при `apk upgrade` / `apt upgrade` (положить в `/usr/local/lib` с приоритетом или `LD_PRELOAD`)

### musl (Alpine) vs glibc (Debian/Ubuntu)
- [ ] Alpine: musl, маленький, быстрый старт. Первый таргет.
- [ ] Debian/Ubuntu: glibc, больше, сложнее линкер. Второй таргет после Alpine.
- [ ] Проверить, что syscall-транслятор не зависит от libc, только от ядра.

### Обновления и хранение
- [ ] Rootfs отдельно от app bundle: `~/Documents/LinuxRoot/` — обновление приложения не трёт Linux
- [ ] `apk` (Alpine) уже делает дельту — используем его
- [ ] Для наших файлов: `manifest.json` с хэшами, качаем только недостающее
- [ ] AOT-кэш инвалидация по хэшу бинарника + версии транслятора
- [ ] Хранилище: лимиты iOS, очистка кэша, резервная копия

### Sideload / JIT / iOS-специфика
- [ ] Entitlements: `get-task-allow`, JIT (SideStore + JitStreamer)
- [ ] `mmap(PROT_EXEC)`, `mprotect` — проверить на целевой iOS
- [ ] Background modes: сеть, обновления в фоне
- [ ] Code signing: все наши `.so` должны быть подписаны или грузиться через наш лоадер, не через dyld
- [ ] iOS обновления могут подрезать ptrace/mmap — держать fallback без JIT

---

## 4. Roadmap

**Этап 0 — Проверка деталей (сейчас)**
- Собрать таблицу syscall'ов Linux ARM64 vs Darwin ARM64
- Проверить `mmap(PROT_EXEC)`, сигналы, TLS на sideload-сборке
- Выбрать Alpine minirootfs aarch64 как базу

**Этап 1 — CPU MVP**
- ELF Loader (статика) + Syscall Translator (патч `svc #0` -> `bl stub`)
- AOT-кэш: патчим при установке, сохраняем, грузим напрямую
- Запуск `busybox` static, `hello world`
- Virtual FS + `/proc` фейк

**Этап 2 — Динамика и сеть**
- Динамический линкер (musl), загрузка `.so`
- Потоки (`clone`/`futex`), сигналы
- Сеть (`socket`/`epoll->kqueue`), `apk update` изнутри
- Alpine rootfs + `apk` дельта-обновления

**Этап 3 — Графика**
- EGL/GLES обёртка на Metal (ANGLE сначала)
- Wayland shm композитор: одно окно, перетаскивание, блюр
- X11 минимум для XWayland
- Тест: Alpine + `weston` / `gtk3-demo` / `sdl` демо

**Этап 4 — Debian/Ubuntu**
- glibc линкер, `apt` поддержка
- Проверка, что наши `.so` не затираются при `apt upgrade`
- Тест: Debian + Xfce / GNOME (XWayland)

**Этап 5 — Полировка**
- FileProvider интеграция с Files app
- Клавиатура/мышь/трекпад, clipboard, drag & drop
- ProMotion, HDR, анимации окон
- Манифест-обновления, rollback

---

## 5. Риски

- Apple может усилить песочницу в новых iOS — mitigation: fallback без JIT, только AOT + syscall-патч.
- Самомодифицирующийся код (Python JIT) — mitigation: guard pages + перепатч при записи в код.
- Mesa/EGL ожидают `/dev/dri` — mitigation: фейковые файлы + наши `.so`.
- `apk`/`apt` могут перезаписать наши библиотеки — mitigation: приоритетный путь + защита.

---

## 6. Почему Alpine первым

- ~5 МБ minirootfs, ~150 МБ с GUI — качается за секунды, легко тестировать.
- musl проще glibc, меньше зависимостей.
- `apk` уже умеет дельта-обновления.
- После Alpine легко добавить Debian/Ubuntu, потому что syscall-слой тот же, меняется только линкер и пакеты.

---

## 7. Своя графическая обёртка (Metal) + Оверлей

### Своя обёртка, а не Mesa/ANGLE

- Свои `libEGL.so` / `libGLESv2.so` на Metal: тонкий транслятор, только нужные вызовы, без лишнего.
- ANGLE используем только как временный fallback для совместимости, потом заменяем на свой для экономии памяти/батареи.
- Композитор окон свой: Wayland + X11 -> Metal слои, без Weston/Mutter внутри.

### Мало памяти и батареи

- Damage tracking: рисуем только изменённые регионы.
- Zero-copy: IOSurface / CVPixelBuffer -> MTLTexture без копий.
- Precompiled Metal shaders + pipeline cache, ASTC-текстуры.
- Адаптивный ProMotion, пауза CADisplayLink когда idle, не рендерим перекрытые окна.
- Нет софтверного рендера (llvmpipe) — всё на GPU.

### Красивый ПК-интерфейс, но покрупнее

- Масштаб 1.5x-2x для тача, крупные кнопки закрытия/сворачивания, удобные resize-хэндлы.
- Скругления, тени, блюр за окном, пружинные анимации, тёмная/светлая тема.
- Снап окон, виртуальные рабочие столы, док/панель как на macOS, но под палец.

### Оверлей как в Minecraft-лаунчерах (Pojav / Winlator)

Слои:
```
Metal View (Linux-окна)
  + SwiftUI Overlay (прозрачный, поверх)
    - Виртуальный курсор
    - Плавающие кнопки (мышь, Esc, Tab, Ctrl, Alt, F1-F12, джойстик)
    - Кнопка открытия клавиатуры
    - Панель профилей
```

- **Курсор:** виртуальная мышь. Режимы: Touch (тап = клик), Trackpad (палец двигает курсор), Pointer Lock (для игр, захват).
- **Кнопки:** перетаскиваемые, настраиваемые, сохраняются в профиль на каждое приложение. Как в Pojav: можно собрать свой набор под игру/приложение.
- **Клавиатура:** два режима:
  1. Системная iOS-клавиатура для ввода текста.
  2. Кастомная оверлей-клавиатура: Esc, Tab, Ctrl, Alt, Shift, F-клавиши, стрелки — для ПК-приложений и игр.
  Переключение одной кнопкой, трансляция в Linux keycode (X11/Wayland).
- **Input Manager:** решает, куда идёт тап — в Linux как мышь/клавиатура или в оверлей как UI. Жесты: щипок, два пальца, долгое нажатие.
- **Геймпад:** виртуальный джойстик + кнопки, поддержка физических контроллеров (GameController).

Профили: на каждое Linux-приложение свой оверлей, масштаб, кнопки. Экспорт/импорт профилей.


---

## 8. ANGLE / MoltenVK: вес и минусы

### Сколько весят (iOS arm64, release, stripped)

- **ANGLE (Metal backend only):** ~8-15 МБ бинарник (libEGL + libGLESv2), ~20-30 МБ как XCFramework с символами. Рантайм память 50-150 МБ на контекст + шейдерный кэш.
- **MoltenVK:** ~2-4 МБ dylib, рантайм 20-50 МБ. Намного легче ANGLE.

Если собирать ANGLE только под Metal (без D3D, без OpenGL, без SwiftShader) — вес падает в разы. Ленивая загрузка: грузим только когда запустили GUI-приложение, в терминале не тратим память.

### Alpine: консольный vs графический

Консольного достаточно. Linux модульный:
- База: `alpine-minirootfs-aarch64` ~3-5 МБ tar.gz, ~15-20 МБ в распаковке.
- Графика — это просто пакеты: `apk add gtk+3.0 qt6 sdl mesa weston xfce` — ставятся поверх консоли по требованию.
- Полный графический Alpine (~300-500 МБ) нам не нужен как образ, нужен как профиль: консоль + предустановленные GUI-пакеты для юзера.

### Минусы ANGLE / MoltenVK и как фиксим

**ANGLE:**
- Тяжёлый, шейдерный компилятор жрёт CPU/батарею при первом запуске.
- Лишние копии, не оптимален под tile-based Apple GPU.
- Ждёт настоящий window system, нам нужен кастомный EGL под свой композитор.

Фикс: slim-сборка только Metal, offline шейдеры (.metallib), pipeline cache на диск, свой EGL поверх.

**MoltenVK:**
- Не все Vulkan-фичи есть в Metal (geometry/tessellation, multiview) — фолбэк медленный.
- Разная модель синхронизации Vulkan vs Metal — оверхед.
- Трансляция команд каждый кадр.

Фикс: для 2D-приложений (GTK/Qt/терминалы) используем свой тонкий GLES2, а не Vulkan. MoltenVK только для тяжёлых Vulkan-игр, грузим по требованию.

**Общий фикс:** свой тонкий GLES2 для 90% GUI (лёгкий, быстрый), ANGLE/MoltenVK как fallback для сложных случаев.


---

## 9. Этап 2 (сделано): Windows-интерфейс + ядро v0

- Интерфейс переписан в стиле Windows: кнопки окна справа (свернуть/развернуть/закрыть),
  панель задач с «Пуском» и треем, строка меню сверху. Ландшафт — основной режим;
  окна всегда клампятся в пределах экрана (открытие, drag, resize, поворот).
- Settings: две панели (сайдбар + детали), все настройки привязаны к реальному поведению.
- Linux-логика: настоящий gzip/tar экстрактор на чистом Swift (inflate RFC1951,
  pax/GNU, symlink/hardlink, права, CRC32, защита от traversal), VirtualFS,
  ELF64-парсер AArch64 (PT_INTERP, сегменты), проба RootFS (os-release, busybox, musl),
  таблица трансляции syscall'ов aarch64->Darwin, терминал и файлы поверх VirtualFS.
- Следующий этап ядра: ELF-загрузчик в память процесса + патчинг `svc #0` на стабы
  трансляции, динамический линкер musl, затем сеть (epoll->kqueue), AOT-кэш, графика.

---

## 10. Этап 3 (сделано): возврат интерфейса + транслятор ядра v1

- Интерфейс рабочего стола возвращён к этапу 1 (меню, Dock, иконки),
  но окна — по просьбе пользователя: заголовок с названием слева,
  кнопки Windows-стиля справа (свернуть/развернуть/закрыть), без светофоров.
  Окна по-прежнему клампятся в пределах ландшафтного экрана.
- Дрожание при перетаскивании исправлено архитектурно: drag/resize окон
  и виртуальный курсор используют локальные @State-оффсеты, менеджер окон
  обновляется один раз по завершении жеста (без публикаций на каждый кадр).
- Транслятор: ELFLoader грузит PT_LOAD в GuestMemory (load bias для PIE),
  находит svc #0 в исполняемых сегментах и патчит в brk.
  SyscallDispatcher выполняет перевод Linux aarch64 -> Darwin:
  openat (VFS-пути, перевод флагов), read/write/close/lseek, pipe2, dup/dup3,
  fcntl, fstat/newfstatat (сборка Linux struct stat), getdents64 (синтез dirent64),
  mmap/munmap/mprotect (перевод MAP_ANONYMOUS), brk (арена), uname,
  clock_gettime/nanosleep (timespec мимо типов), getpid/yield/kill/exit,
  сокеты AF_INET (перевод sockaddr_in Linux<->Darwin): socket/bind/connect/
  listen/accept4/sendto/recvfrom/setsockopt/getsockopt.
  clone/execve — пока ENOSYS (нужна модель процессов и JIT).
- Проверка без исполнения гостевого кода: терминал `load` и `demo`
  (openat/read/fstat/getdents через диспетчер), карточка ядра в Alpine-окне.
- Дальше: JIT-страницы (Mach VM) + перехват brk после патча svc, исполнение
  busybox, модель процессов (clone/execve/wait4), сигналы.

---

## 11. Этап 3.1: фикс дрожания и «busybox не найден»

- Дрожание: на время drag/resize окно рисуется сплошной подложкой без тени
  (материал-блюр каждый кадр — главный источник микрофризов), курсор переведён
  с .position на .offset, minimumDistance жестов 2, убран одиночный тап с заголовка.
  Плавающие кнопки по умолчанию выключены (меньше визуального шума поверх окон).
- BusyBox: строгая распаковка — создание/открытие файлов с ошибкой вместо тихого
  пропуска, проверка размера каждого записанного файла, симлинк-каталоги
  создаются через целевой путь. После распаковки RootFS проверяется на busybox
  (глубокий поиск + разрешение цепочек симлинков sh->busybox), иначе распаковка
  помечается ошибкой с листингом /bin. Терминал `load` и карточка ядра показывают
  содержимое /bin для диагностики.

---

## 12. Этап 3.2: настоящий запуск бинарников (run)

- `GuestBridge.c` + `BridgingHeader.h`: обработчики SIGTRAP/SIGSEGV/SIGILL (SA_SIGINFO,
  доступ к регистрам через ucontext), прыжок в гостевой код со сменой стека (asm-trampoline),
  сохранение/восстановление TPIDR_EL0 (musl пишет свой TLS), abort по флагу, mmap-хелперы.
  Гость патчится svc→brk; brk ловит мост, читает номер из x8 и аргументы x0..x5,
  зовёт Swift-колбэк `guestSyscallEntry`, пишет результат в x0 и сдвигает pc на 4.
  exit → longjmp из обработчика в host-цикл. Падение гостя → диагностика вместо краша приложения.
- `GuestProcessRunner`: маппинг образа в настоящую память (ET_EXEC — MAP_FIXED по vaddr,
  ET_DYN — куда даст ядро), гостевой стек 1 МБ с argc/argv/envpenv/auxv
  (AT_PHDR/PHNUM/ENTRY/BASE/RANDOM/EXECFN/UID...), при PT_INTERP грузится интерпретатор
  (musl ld.so из RootFS) и управление передаётся ему — библиотеки он ищет сам через openat.
- Диспетчер: directMode (гостевые указатели = хостовые, валидация по регионам),
  sink'и stdout/stderr в терминал, stdin = EOF, новые syscall'и: getcwd(17), readlinkat(78),
  poll/ppoll(72/73), futex(98), clock_nanosleep(115), sched_getaffinity(123), tkill/tgkill,
  rt_sigaction(134), getgroups(158), umask(166), gettimeofday(169), uid/gid-семейство,
  gettid(178), madvise(233), prlimit64(261), getrandom(278); clone/execve пока ENOSYS.
  Хостовые /dev/null|zero|urandom отдаются напрямую. kill(getpid) — no-op.
- Терминал: `run <путь> [аргументы]` (и `exec`), вывод гостя стримится в окно,
  кнопка Stop (красный octagon), таймаут 60 c, при краше печатается трейс последних syscall'ов.
- Тестовый бинарник: `busybox-static-1.36.1-r31.apk` с CDN Alpine (~640 КБ) — кнопка
  «Скачать статичный BusyBox» в карточке ядра; кладётся в /bin/busybox-static.
  Проверка: `run /bin/busybox-static ls /`, затем динамический `run /bin/busybox ls /`.

## 13. Этап 3.3: механика интерфейса и мышь

- Окна: шапка всегда сплошная (40 pt, фиксированный кадр) с читаемым названием
  и в фоне; кнопки Windows-стиля показывают иконки всегда — ховер меняет только фон,
  никакого текста по наведению. Ресайз за все кромки (16 pt) и углы (28 pt, ручка
  с иконкой в правом нижнем), живьём через локальный кадр, коммит в конце жеста.
- Курсор без захвата стрелки: режимы в Settings → «Ввод и оверлей»:
  «Трэкпад (по столу)» — свайп по столу двигает курсор относительно, тап по столу — клик;
  «Трэкпад (весь экран)» — перехват поверх окон, клики курсором и кнопками (как Pojav);
  «Прямой палец» — курсор под пальцем, отпускание без движения = клик; «Выключен».
- Плавающие кнопки ЛКМ/ПКМ: каждая отключается отдельно, размер 44–80 pt,
  прозрачность, перетаскивание пальцем в любое место (позиция сохраняется).
  Клик исполняется hit-тестом: зарегистрированные кадры (кнопки окон win:…, Dock dock:…,
  иконки стола desk:…) → иначе фокус окна под курсором. Волна в точке клика.

---

## 14. Этап 3.2.1: фиксы по скриншоту с устройства

- Alpine .apk оказался многочленным gzip (control.tar.gz + data.tar.gz склеены):
  экстрактор теперь идёт по членам подряд (consumedBytes у inflate, CRC/ISIZE на каждый
  член), TarSink нуль-блоки между под-архивами пропускает сам. Загрузка busybox-static
  показывает HTTP-статус и человеческий текст TarError вместо голого error 0.
- Курсор больше не ограничен зоной рабочего стола: кламп по всему экрану
  (включая строку меню и Dock).
- Движение окон: драг работает за всю шапку (simultaneousGesture, старт на кнопках
  игнорируется по startLocation — там клик). Боковые ручки ресайза опущены ниже шапки,
  верхняя ручка утончена до 8 pt и не мешает драгу за заголовок, углы 24 pt.

---

## 15. Этап 3.2.2: AOT-кэш, динамические библиотеки, краш на apk

- AOT: переведённый образ (svc→brk в файле) кэшируется в Documents/Alpine/aot-cache/
  по SHA-256 исходника. Повторные запуски берут готовый образ без сканирования;
  в терминале видно «AOT-кэш: … взят закэшированный образ» / «AOT: … закэширована».
  Кэш чистится кнопкой в карточке ядра. Динамические бинарники идут через PT_INTERP
  (musl ld.so), а библиотеки, которые ld.so маппит сам, патчатся при mmap в диспетчере
  (приватные исполняемые файловые маппинги). Настоящий следующий шаг поверх этого —
  замена brk-ловушки прямыми вызовами-стабами; пока каждый syscall = trap в диспетчер.
- Краш на `run /sbin/apk`: вероятная причина — ld.so умирает через abort() (SIGABRT
  не перехватывался → падало приложение). Мост теперь ловит SIGABRT/SIGBUS/SIGFPE,
  терминал печатает SIGABRT + трейс. Гостевой стек увеличен до 8 МБ.
- Поиск busybox в apk: устойчивый экстрактор (resync по CRC, если consumedBytes ошибся),
  фишер ищет по имени, иначе берёт самый большой файл, симлинк разрешается в настоящий
  файл; при неудаче показывает листинг содержимого пакета.

## 16. Hardening после краша на /sbin/apk (822be27 не помог)

Диагностика краша целого приложения усложнена: сигнал мог приходить на битом стеке гостя,
повторный вход в обработчик умирал на NSLock в трейсе, чужой brk Swift'а мог трактоваться
как syscall, гость мог крутиться без syscalls. Применён комплекс (`8b058bd`):

- GuestBridge: alt-стек 4 МБ + SA_ONSTACK; гард вложенного сигнала (`g_in_handler` → longjmp с kind по сигналу);
  heartbeat на каждом SIGTRAP + watchdog-поток (10 c без syscall → kind 6, pthread_kill SIGTRAP);
  лимит 3 млн trap'ов → kind 6; проверка инструкции по pc == 0xD4200000, иначе kind 2 + `fault_insn` в исход;
  `guest_run` получил out-параметр fault_insn.
- GuestProcess: `GuestOutputPump` (батчинг вывода ~12/с — потоковый гость больше не заваливает UI-поток);
  трейс без лока (имена syscall'ов + результат), лимит 600/хвост 25; guard-страница под стеком гостя.
- Terminal: kind 6 («watchdog: гость завис»), строка «Инструкция по pc …: 0x…».
- SyscallTable сверена с таблицей arm64 asm-generic (syscall.sh): номера в диспетчере верны;
  таблица дополнена недостающими именами (getcwd 17, ppoll 73, epoll_create1 20, prctl 167, statx 291 и др.).

Лесенка проверки на устройстве: `run /bin/busybox-static ls /` → `cat /etc/os-release` →
динамический `run /bin/busybox ls /` → `run /sbin/apk`. При любом падении терминал теперь
показывает instruction по pc + трейс с именами и результатами — прислать скриншот целиком.

## 17. Настоящий AOT без trap'ов + execve + clone (этап «делай полностью»)

Сняты главные блокеры реальных цепочек (sh -c, apk-подпроцессы, pthread'ы musl):

- **Прямые вызовы (AOT-стабы).** Патчер моста (`guest_patch_direct`) сканирует
  исполняемые диапазоны и заменяет svc (свежие маппинги библиотек) или brk #0
  (образы из AOT-кэша) на `b <стаб>`. Стаб на каждую точку вызова сохраняет
  x0..x18/x19..x28/x29/x30 на стеке гостя, вызывает C-вход `guest_syscall_direct`
  обычным blr и возвращается на следующую инструкцию с результатом в x0.
  Трамплины — mmap рядом с образом (MAP_JIT при наличии entitlement), пул
  литералов в конце слота. Если трамплины разместить негде — fallback в brk.
  AOT-кэш на диске по-прежнему хранит brk-образ; прямые вызовы ставятся при загрузке.
- **Мост стал per-thread (TLS):** состояние, jmp_buf, heartbeat, fault-* — на поток.
  Watchdog главного потока работает через указатели на его TLS-переменные.
  Общий abort (`g_all_abort`) останавливает все потоки на следующем syscall'е.
- **execve/execveat:** диспетчер читает path/argv/envp, проверяет существование
  и ELF-магию (при неудаче — честный ENOENT/ENOEXEC гостю), возвращает `.exec`.
  Главный поток: мост выходит с kind 7 → раннер снимает программу, грузит новую
  (fd/cwd диспетчера сохраняются, как настоящий exec). Гостевые потоки:
  trampoline ловит kind 7 и зовёт Swift-резолвер `guestExecResolve`.
- **clone/clone3:** ребёнок продолжается с инструкции после точки вызова,
  регистры родителя — снимок моста (trap: из ucontext; direct: из блока стаба).
  Потоки (CLONE_VM): новый хост-поток, TPIDR=Tls при CLONE_SETTLS, child/clear tid.
  Fork-стиль: общая память + собственный стек с копией 256 КБ кадров родителя
  (семантика «fork ради exec» — ребёнок, пишущий в общую кучу до execve, может
  задеть родителя; задокументированное ограничение).
- **wait4:** реестр fork-детей, WNOHANG, блокирующее ожидание с heartbeat.
- **futex:** опросная модель — WAIT ждёт смены значения слова (usleep 100 мкс,
  таймаут из timespec, EINTR по abort), WAKE/REQUEUE — no-op (значение меняет сам гость).
- **chdir/fchdir**, gettid/set_tid_address по-настоящему per-thread, exit_group
  останавливает все потоки, RLIMIT_STACK = 8 МБ.

Лесенка проверки: статичный busybox → динамический busybox (`ls /`, `sh -c 'ls /'`)
→ `run /sbin/apk info` (apk форкает /bin/sh и делает execve — теперь это работает;
полный `apk add` упрётся в следующие недостающие syscall'ы, трейс покажет какие).

Дальше по плану: компактный браузер как тест-цель — текстовый браузер на чистом
Linux (links2/w3m из Alpine) после того, как заработают цепочки apk; графический
стек (stage 3) — позже.
