#define _XOPEN_SOURCE 700
#include "BridgingHeader.h"

#include <string.h>
#include <signal.h>
#include <setjmp.h>
#include <sys/mman.h>
#include <unistd.h>
#include <errno.h>
#include <ucontext.h>

#define GUEST_EXIT_MAGIC INT64_MIN

static guest_syscall_fn_t g_fn = NULL;
static void *g_ctx = NULL;
static volatile sig_atomic_t g_active = 0;
static volatile sig_atomic_t g_abort = 0;
static sigjmp_buf g_jmp;
static int32_t g_exit_code = 0;
static uint64_t g_fault_addr = 0;
static uint64_t g_fault_pc = 0;
// 0 — не было, 1 — SIGSEGV, 2 — SIGILL, 3 — abort
static int g_fault_kind = 0;
static struct sigaction g_old_trap;
static struct sigaction g_old_segv;
static struct sigaction g_old_ill;
static struct sigaction g_old_abrt;
static struct sigaction g_old_bus;
static struct sigaction g_old_fpe;
static int g_last_errno = 0;

// Прыжок в гостевой код: переключаем SP на гостевой стек, зануляем FP/LR/x18, ветвимся на entry.
// Гость никогда сюда не «возвращается»: выход — через exit-syscall и longjmp из обработчика.
extern void guest_jump(uint64_t entry, uint64_t sp) __attribute__((noreturn));

__asm__(
    ".text\n"
    ".align 2\n"
    ".globl _guest_jump\n"
    "_guest_jump:\n"
    "    mov sp, x1\n"
    "    mov x29, #0\n"
    "    mov x30, #0\n"
    "    mov x18, #0\n"
    "    br x0\n"
);

static struct __darwin_arm_thread_state64 *guest_regs(void *uctx_) {
    ucontext_t *uc = (ucontext_t *)uctx_;
    return &uc->uc_mcontext->__ss;
}

static struct sigaction *old_for(int sig) {
    switch (sig) {
        case SIGTRAP: return &g_old_trap;
        case SIGSEGV: return &g_old_segv;
        case SIGILL: return &g_old_ill;
        case SIGABRT: return &g_old_abrt;
        case SIGBUS: return &g_old_bus;
        default: return &g_old_fpe;
    }
}

static void guest_signal(int sig, siginfo_t *info, void *uctx_) {
    if (!g_active) {
        // Сигнал не от гостя: восстанавливаем старый обработчик и переподнимаем сигнал.
        struct sigaction *old = old_for(sig);
        if (old->sa_flags & SA_SIGINFO) {
            sigaction(sig, old, NULL);
            raise(sig);
        } else if (old->sa_handler == SIG_IGN) {
            return;
        } else if (old->sa_handler == SIG_DFL) {
            signal(sig, SIG_DFL);
            raise(sig);
        } else {
            sigaction(sig, old, NULL);
            raise(sig);
        }
        _exit(128 + sig);
    }

    struct __darwin_arm_thread_state64 *ss = guest_regs(uctx_);
    uint64_t pc = ss->__pc;

    if (sig == SIGTRAP) {
        // Сюда попадают только наши brk (svc в гостевом образе запатчен в brk #0).
        if (g_abort) {
            g_fault_kind = 3;
            g_fault_pc = pc;
            siglongjmp(g_jmp, 1);
        }
        int64_t num = (int64_t)ss->__x[8];
        int64_t ret = g_fn(num,
                           (int64_t)ss->__x[0], (int64_t)ss->__x[1], (int64_t)ss->__x[2],
                           (int64_t)ss->__x[3], (int64_t)ss->__x[4], (int64_t)ss->__x[5],
                           g_ctx);
        if (ret == GUEST_EXIT_MAGIC) {
            g_exit_code = (int32_t)ss->__x[0];
            siglongjmp(g_jmp, 1);
        }
        ss->__x[0] = (uint64_t)ret;
        ss->__pc = pc + 4;
        return;
    }

    // Прочие сигналы от гостя — авария, выходим из процесса с диагностикой.
    // (SIGABRT сюда попадает, когда гость/ld.so вызывает abort().)
    if (sig == SIGSEGV) g_fault_kind = 1;
    else if (sig == SIGILL) g_fault_kind = 2;
    else if (sig == SIGABRT) g_fault_kind = 4;
    else g_fault_kind = 5;
    g_fault_addr = info ? (uint64_t)(uintptr_t)info->si_addr : 0;
    g_fault_pc = pc;
    siglongjmp(g_jmp, 1);
}

int guest_run(uint64_t entry, uint64_t sp, guest_syscall_fn_t fn, void *ctx,
              int32_t *exit_code, uint64_t *fault_addr, uint64_t *fault_pc) {
    g_fn = fn;
    g_ctx = ctx;
    g_abort = 0;
    g_fault_kind = 0;
    g_fault_addr = 0;
    g_fault_pc = 0;
    g_exit_code = 0;

    struct sigaction sa;
    memset(&sa, 0, sizeof(sa));
    sa.sa_sigaction = guest_signal;
    sa.sa_flags = SA_SIGINFO;
    sigemptyset(&sa.sa_mask);
    sigaction(SIGTRAP, &sa, &g_old_trap);
    sigaction(SIGSEGV, &sa, &g_old_segv);
    sigaction(SIGILL, &sa, &g_old_ill);
    sigaction(SIGABRT, &sa, &g_old_abrt);
    sigaction(SIGBUS, &sa, &g_old_bus);
    sigaction(SIGFPE, &sa, &g_old_fpe);

    // musl ставит свой TLS и пишет TPIDR_EL0 — хостовое значение обязательно возвращаем,
    // иначе умрёт TLS самого приложения (Swift runtime).
    uint64_t saved_tpidr = 0;
    __asm__ volatile("mrs %0, tpidr_el0" : "=r"(saved_tpidr));

    g_active = 1;
    if (sigsetjmp(g_jmp, 1) == 0) {
        guest_jump(entry, sp);
    }
    g_active = 0;

    __asm__ volatile("msr tpidr_el0, %0" :: "r"(saved_tpidr));

    sigaction(SIGTRAP, &g_old_trap, NULL);
    sigaction(SIGSEGV, &g_old_segv, NULL);
    sigaction(SIGILL, &g_old_ill, NULL);
    sigaction(SIGABRT, &g_old_abrt, NULL);
    sigaction(SIGBUS, &g_old_bus, NULL);
    sigaction(SIGFPE, &g_old_fpe, NULL);

    if (exit_code) *exit_code = g_exit_code;
    if (fault_addr) *fault_addr = g_fault_addr;
    if (fault_pc) *fault_pc = g_fault_pc;
    return g_fault_kind;
}

void *guest_mmap_fixed(uint64_t addr, size_t length) {
#ifdef MAP_FIXED_NOREPLACE
    int flags = MAP_PRIVATE | MAP_ANONYMOUS | MAP_FIXED_NOREPLACE;
#else
    int flags = MAP_PRIVATE | MAP_ANONYMOUS | MAP_FIXED;
#endif
    void *p = mmap((void *)(uintptr_t)addr, length, PROT_READ | PROT_WRITE | PROT_EXEC, flags, -1, 0);
    if (p == MAP_FAILED) {
        g_last_errno = errno;
        return NULL;
    }
    return p;
}

void *guest_mmap_any(size_t length) {
    void *p = mmap(NULL, length, PROT_READ | PROT_WRITE | PROT_EXEC,
                   MAP_PRIVATE | MAP_ANONYMOUS, -1, 0);
    if (p == MAP_FAILED) {
        g_last_errno = errno;
        return NULL;
    }
    return p;
}

int guest_mprotect(void *addr, size_t length, int prot) {
    int rc = mprotect(addr, length, prot);
    if (rc != 0) g_last_errno = errno;
    return rc;
}

void guest_munmap(void *addr, size_t length) {
    if (addr) munmap(addr, length);
}

void guest_request_abort(void) {
    g_abort = 1;
}

int guest_last_errno(void) {
    return g_last_errno;
}
