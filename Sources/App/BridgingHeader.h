#pragma once
#include <stdint.h>
#include <stddef.h>

// Колбэк из Swift: получает номер syscall'а и аргументы x0..x5 из ucontext.
// Возвращает значение для x0; INT64_MIN означает «гость сделал exit» — мост выходит из гостя.
typedef int64_t (*guest_syscall_fn_t)(int64_t num, int64_t a0, int64_t a1, int64_t a2,
                                      int64_t a3, int64_t a4, int64_t a5, void *ctx);

// Запускает гостевой код: ставит обработчики SIGTRAP/SIGSEGV/SIGILL,
// прыгает на entry с гостевым стеком sp и выполняет код до exit/краша/abort'а.
// Возвращает: 0 — гость вышел сам (код в *exit_code), 1 — SIGSEGV, 2 — SIGILL,
// 3 — abort (Stop/таймаут), 4 — SIGABRT (abort() гостя), 5 — SIGBUS/SIGFPE, 6 — watchdog (гость завис).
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
