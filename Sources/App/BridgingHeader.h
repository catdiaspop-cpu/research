#pragma once
#include <stdint.h>
#include <stddef.h>

// Сентинелы возврата диспетчера: INT64_MIN — гость сделал exit (код ставит
// guest_set_exit_code), INT64_MIN+1 — гость сделал execve (мост выходит с kind 7,
// Swift загружает новую программу; в потоке гостя это делает guest_exec_resolve_fn_t).
#define GUEST_EXIT_SENTINEL INT64_MIN
#define GUEST_EXEC_SENTINEL (INT64_MIN + 1)

// Колбэк из Swift: номер syscall'а, аргументы x0..x5, адрес инструкции после
// точки вызова в госте (нужен для clone: ребёнок продолжается именно оттуда).
typedef int64_t (*guest_syscall_fn_t)(int64_t num, int64_t a0, int64_t a1, int64_t a2,
                                      int64_t a3, int64_t a4, int64_t a5,
                                      uint64_t after_pc, void *ctx);

// Резолвер execve для гостевых потоков: Swift загружает новую программу по
// запросу из pendingExec бокса и возвращает entry/sp. 0 — успех.
typedef int64_t (*guest_exec_resolve_fn_t)(void *ctx, uint64_t *entry_out, uint64_t *sp_out);

// Запускает гостевой код главного потока: ставит обработчики сигналов, прыгает
// на entry с гостевым стеком sp и выполняет код до exit/краша/abort'а.
// Возвращает: 0 — exit гостя (код в *exit_code), 1 — SIGSEGV, 2 — SIGILL,
// 3 — abort (Stop/таймаут), 4 — SIGABRT гостя, 5 — SIGBUS/SIGFPE,
// 6 — watchdog (гость завис), 7 — execve (Swift загружает следующую программу).
int guest_run(uint64_t entry, uint64_t sp, guest_syscall_fn_t fn, void *ctx,
              int32_t *exit_code, uint64_t *fault_addr, uint64_t *fault_pc, uint64_t *fault_insn);

// mmap с MAP_FIXED по точному адресу (для ET_EXEC), NULL при неудаче.
void *guest_mmap_fixed(uint64_t addr, size_t length);
// mmap в любом месте (RWX; нужен JIT-entitlement у приложения), NULL при неудаче.
void *guest_mmap_any(size_t length);
int guest_mprotect(void *addr, size_t length, int prot);
void guest_munmap(void *addr, size_t length);
// Просит остановить текущий гостевой процесс на следующем syscall'е.
void guest_request_abort(void);
int guest_last_errno(void);

// --- Прямые вызовы (настоящий AOT): точка входа, куда прыгают сгенерированные
// стабы вместо svc/brk. saved — блок сохранённых регистров гостя на его стеке:
// [0..8]=x0..x8, [9]=x28..[18]=x19, [19]=x18..[28]=x9, [29]=x29, [30]=x30, [31]=after_pc.
int64_t guest_syscall_direct(int64_t num, int64_t a0, int64_t a1, int64_t a2,
                             int64_t a3, int64_t a4, int64_t a5, const uint64_t *saved);

// Патчит в исполняемом диапазоне все svc (mode 0) или все наши brk #0 (mode 1)
// в прямые ветвления на стабы вызовов диспетчера. Возвращает 1, если прямые
// вызовы установлены, 0 — если недоступны (вызывающий оставляет brk/fallback).
int guest_patch_direct(void *base, size_t len, int mode);

// --- Гостевые потоки (clone) ---
// Создаёт поток гостя: продолжение с pc, стек sp, регистры regs[21]
// (0..8 = x0..x8, 9..18 = x19..x28, 19 = x29, 20 = x30; x0 принудительно станет 0),
// TPIDR_EL0 = tls при has_tls. Возвращает handle или NULL.
void *guest_spawn_thread(uint64_t pc, uint64_t sp, uint64_t tls, int has_tls,
                         uint64_t child_tid_ptr, uint64_t clear_tid_ptr,
                         const uint64_t *regs, int64_t tid,
                         guest_syscall_fn_t fn, guest_exec_resolve_fn_t ex, void *ctx);
int guest_thread_finished(void *handle);
int32_t guest_thread_exit_code(void *handle);
void guest_thread_join(void *handle);
int guest_live_thread_count(void);

// Снимок регистров родителя на точке clone (заполняет мост в обработчике и в direct-входе).
void guest_clone_snapshot(uint64_t *regs21, uint64_t *sp_out);

// --- TLS-helpers для диспетчера ---
int64_t guest_current_tid(void);
void guest_set_tid_address(uint64_t ptr);
void guest_set_exit_code(int32_t code);
void guest_heartbeat_bump(void);
int guest_aborted(void);

// Ставит процессные обработчики краша хоста: пишут строку в файл и завершают процесс.
// Вызывать один раз на старте приложения с путём Documents/crash.log.
void guest_install_crash_recorder(const char *path);
