#define _XOPEN_SOURCE 700
#include "BridgingHeader.h"

#include <string.h>
#include <stdio.h>
#include <signal.h>
#include <setjmp.h>
#include <stdlib.h>
#include <sys/mman.h>
#include <unistd.h>
#include <errno.h>
#include <ucontext.h>
#include <pthread.h>
#include <fcntl.h>
#include <libkern/OSCacheControl.h>

#ifndef MAP_JIT
#define MAP_JIT 0x800
#endif

// trap-ловушки, после которых диспетчер вызывается чаще 10 млн раз без прогресса, —
// считаем бесконечным циклом (watchdog по heartbeat их не видит: heartbeat бьётся).
#define GUEST_TRAP_LIMIT 10000000ULL

// ============ Состояние на гостевой поток (TLS) ============
static _Thread_local guest_syscall_fn_t g_fn = NULL;
static _Thread_local void *g_ctx = NULL;
static _Thread_local guest_exec_resolve_fn_t g_exec_resolve = NULL;
static _Thread_local sigjmp_buf g_jmp;
static _Thread_local volatile sig_atomic_t g_active = 0;
static _Thread_local volatile sig_atomic_t g_abort = 0;
static _Thread_local volatile sig_atomic_t g_in_handler = 0;
static _Thread_local int32_t g_exit_code = 0;
static _Thread_local uint64_t g_fault_addr = 0;
static _Thread_local uint64_t g_fault_pc = 0;
static _Thread_local uint64_t g_fault_insn = 0;
static _Thread_local volatile uint64_t g_heartbeat = 0;
static _Thread_local uint64_t g_trap_count = 0;
static _Thread_local int g_fault_kind = 0;
// 0 — не было, 1 — SIGSEGV, 2 — SIGILL, 3 — abort, 4 — SIGABRT гостя,
// 5 — SIGBUS/SIGFPE, 6 — watchdog, 7 — execve
static _Thread_local uint64_t g_clone_regs[21];
static _Thread_local uint64_t g_clone_sp = 0;
static _Thread_local uint64_t g_tid_ptr = 0;    // аргумент set_tid_address этого потока
static _Thread_local uint64_t g_clear_tid_ptr = 0;
static _Thread_local int64_t g_guest_tid = 0;
static _Thread_local uint64_t g_host_tpidr = 0; // хостовый TPIDR_EL0 этого потока (для Swift/libc)

static inline uint64_t tpidr_read(void) {
    uint64_t v = 0;
    __asm__ volatile("mrs %0, tpidr_el0" : "=r"(v));
    return v;
}
static inline void tpidr_write(uint64_t v) {
    __asm__ volatile("msr tpidr_el0, %0" :: "r"(v));
}

// ============ Процесс-глобальное ============
static struct sigaction g_old_trap;
static struct sigaction g_old_segv;
static struct sigaction g_old_ill;
static struct sigaction g_old_abrt;
static struct sigaction g_old_bus;
static struct sigaction g_old_fpe;
static int g_last_errno = 0;
static void *g_altstack = NULL; // alt-стек главного гостевого потока
static stack_t g_old_altstack;
static volatile sig_atomic_t g_all_abort = 0;
static volatile sig_atomic_t *g_main_abort = NULL;
static volatile int32_t g_exit_code_any = 0;
static volatile int32_t g_live_threads = 0;

// Прыжок в гостевой код: переключаем SP на гостевой стек, зануляем FP/LR/x18, ветвимся на entry.
// Гость никогда сюда не «возвращается»: выход — через exit/exec и longjmp.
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

// Продолжение потока-ребёнка после clone: x0=pc, x1=sp, x2=regs[21]
// (0..8=x0..x8, 9..18=x19..x28, 19=x29, 20=x30). Ребёнок стартует с x0=0.
extern void guest_jump_clone(uint64_t pc, uint64_t sp, const uint64_t *regs) __attribute__((noreturn));

__asm__(
    ".text\n"
    ".align 2\n"
    ".globl _guest_jump_clone\n"
    "_guest_jump_clone:\n"
    "    mov x16, x0\n"
    "    mov x17, x2\n"
    "    mov sp, x1\n"
    "    ldr x1, [x17, #8]\n"
    "    ldr x2, [x17, #16]\n"
    "    ldr x3, [x17, #24]\n"
    "    ldr x4, [x17, #32]\n"
    "    ldr x5, [x17, #40]\n"
    "    ldr x6, [x17, #48]\n"
    "    ldr x7, [x17, #56]\n"
    "    ldr x8, [x17, #64]\n"
    "    ldp x19, x20, [x17, #72]\n"
    "    ldp x21, x22, [x17, #88]\n"
    "    ldp x23, x24, [x17, #104]\n"
    "    ldp x25, x26, [x17, #120]\n"
    "    ldp x27, x28, [x17, #136]\n"
    "    ldp x29, x30, [x17, #152]\n"
    "    mov x0, #0\n"
    "    mov x18, #0\n"
    "    br x16\n"
);

static struct __darwin_arm_thread_state64 *guest_regs(void *uctx_) {
    ucontext_t *uc = (ucontext_t *)uctx_;
    return &uc->uc_mcontext->__ss;
}

// Запись краша приложения в файл: ставится один раз на старте приложения.
// guest_run перекрывает эти обработчики своими и восстанавливает наши как «старые»,
// поэтому срабатываем только на крашах хоста вне гостевого запуска.
static volatile int g_crash_fd = -1;

static void crash_recorder(int sig, siginfo_t *info, void *uctx_) {
    (void)info;
    if (g_crash_fd >= 0) {
        char buf[160];
        uint64_t pc = 0;
        if (uctx_) {
            struct __darwin_arm_thread_state64 *ss = guest_regs(uctx_);
            pc = ss->__pc;
        }
        int n = snprintf(buf, sizeof(buf), "CRASH signal=%d pc=0x%llx\n", sig, (unsigned long long)pc);
        if (n > 0) {
            ssize_t wr = write(g_crash_fd, buf, (size_t)n);
            (void)wr;
        }
    }
    signal(sig, SIG_DFL);
    raise(sig);
    _exit(128 + sig);
}

void guest_install_crash_recorder(const char *path) {
    if (!path || g_crash_fd >= 0) return;
    int fd = open(path, O_WRONLY | O_CREAT | O_TRUNC, 0644);
    if (fd < 0) return;
    g_crash_fd = fd;
    struct sigaction sa;
    memset(&sa, 0, sizeof(sa));
    sa.sa_sigaction = crash_recorder;
    sa.sa_flags = SA_SIGINFO;
    sigemptyset(&sa.sa_mask);
    sigaction(SIGSEGV, &sa, NULL);
    sigaction(SIGABRT, &sa, NULL);
    sigaction(SIGBUS, &sa, NULL);
    sigaction(SIGILL, &sa, NULL);
    sigaction(SIGFPE, &sa, NULL);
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

static void snapshot_from_ss(struct __darwin_arm_thread_state64 *ss) {
    for (int i = 0; i < 9; i++) g_clone_regs[i] = ss->__x[i];
    for (int i = 0; i < 10; i++) g_clone_regs[9 + i] = ss->__x[19 + i];
    g_clone_regs[19] = ss->__fp;
    g_clone_regs[20] = ss->__lr;
    g_clone_sp = ss->__sp;
}

// Watchdog главного гостевого потока: 10 секунд без единого syscall'а — гость завис
// в вычислениях. Ставим abort и будим поток; обработчик/direct-вход выйдет по longjmp.
typedef struct {
    uint64_t *hb;
    volatile sig_atomic_t *active;
    volatile sig_atomic_t *abortp;
    int *kind;
    pthread_t th;
    volatile sig_atomic_t *stop;
} guest_watch_arg_t;

static void *guest_watchdog(void *arg_) {
    guest_watch_arg_t *wa = (guest_watch_arg_t *)arg_;
    uint64_t last = *wa->hb;
    int stale = 0;
    while (!*wa->stop) {
        usleep(100000);
        if (*wa->stop || !*wa->active) break;
        uint64_t hb = *wa->hb;
        if (hb == last) {
            stale += 1;
            if (stale >= 100) {
                *wa->kind = 6;
                *wa->abortp = 1;
                pthread_kill(wa->th, SIGTRAP);
                break;
            }
        } else {
            stale = 0;
            last = hb;
        }
    }
    return NULL;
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
    if (g_in_handler) {
        // Вложенный сигнал внутри обработчика: второй раз в Swift не идём.
        g_fault_kind = (sig == SIGSEGV) ? 1 : (sig == SIGILL) ? 2 : (sig == SIGABRT) ? 4 : 5;
        g_fault_pc = pc;
        siglongjmp(g_jmp, 1);
    }
    g_in_handler = 1;

    if (sig == SIGTRAP) {
        g_heartbeat += 1;
        g_trap_count += 1;
        if (g_trap_count > GUEST_TRAP_LIMIT) {
            // Гость крутит brk по кругу без прогресса.
            g_fault_kind = 6;
            g_fault_pc = pc;
            siglongjmp(g_jmp, 1);
        }
        if (g_abort || g_all_abort) {
            if (g_fault_kind == 0) g_fault_kind = 3; // watchdog мог заранее поставить 6
            g_fault_pc = pc;
            siglongjmp(g_jmp, 1);
        }
        // Чужой brk (не наш патч svc->brk #0) — не «съедаем» его как syscall.
        uint32_t insn = *(volatile uint32_t *)(uintptr_t)pc;
        if (insn != 0xD4200000u) {
            g_fault_kind = 2;
            g_fault_pc = pc;
            g_fault_insn = insn;
            siglongjmp(g_jmp, 1);
        }
        int64_t num = (int64_t)ss->__x[8];
        if (num == 220 || num == 435) snapshot_from_ss(ss); // clone/clone3
        // Swift и libc требуют хостовый TLS: на время диспетча подменяем TPIDR_EL0.
        uint64_t savedGuestTpidr = tpidr_read();
        if (g_host_tpidr) tpidr_write(g_host_tpidr);
        int64_t ret = g_fn(num,
                           (int64_t)ss->__x[0], (int64_t)ss->__x[1], (int64_t)ss->__x[2],
                           (int64_t)ss->__x[3], (int64_t)ss->__x[4], (int64_t)ss->__x[5],
                           pc + 4, g_ctx);
        tpidr_write(savedGuestTpidr);
        if (ret == GUEST_EXEC_SENTINEL) {
            g_fault_kind = 7;
            g_fault_pc = pc;
            siglongjmp(g_jmp, 1);
        }
        if (ret == GUEST_EXIT_SENTINEL) {
            siglongjmp(g_jmp, 1);
        }
        ss->__x[0] = (uint64_t)ret;
        ss->__pc = pc + 4;
        g_in_handler = 0;
        return;
    }

    // Прочие сигналы от гостя — авария, выходим с диагностикой.
    if (sig == SIGSEGV) g_fault_kind = 1;
    else if (sig == SIGILL) g_fault_kind = 2;
    else if (sig == SIGABRT) g_fault_kind = 4;
    else g_fault_kind = 5;
    g_fault_addr = info ? (uint64_t)(uintptr_t)info->si_addr : 0;
    g_fault_pc = pc;
    g_fault_insn = *(volatile uint32_t *)(uintptr_t)pc;
    siglongjmp(g_jmp, 1);
}

// ============ Прямой вход для AOT-стабов ============
// Стаб сохраняет на гостевом стеке x0..x18,x19..x28,x29,x30 (блок на входе),
// раскладывает аргументы по AAPCS и вызывает эту функцию обычным blr.
// Возврат — в x0; выход/exec гостя — longjmp на точку восстановления потока.
int64_t guest_syscall_direct(int64_t num, int64_t a0, int64_t a1, int64_t a2,
                             int64_t a3, int64_t a4, int64_t a5, const uint64_t *saved) {
    // Гость держит TPIDR_EL0 своим (musl TLS) — Swift/libc внутри диспетча упадут
    // на чужом TLS. Подменяем на хостовый до вызова g_fn, возвращаем после.
    // Пути с longjmp (exit/exec/abort) восстановление пропускают: посадочные
    // площадки всё равно форсят хостовый TPIDR.
    uint64_t guest_tpidr = tpidr_read();
    if (g_host_tpidr) tpidr_write(g_host_tpidr);
    g_heartbeat += 1;
    g_trap_count += 1;
    if (g_trap_count > GUEST_TRAP_LIMIT) {
        g_fault_kind = 6;
        siglongjmp(g_jmp, 1);
    }
    if (g_abort || g_all_abort) {
        if (g_fault_kind == 0) g_fault_kind = 3;
        siglongjmp(g_jmp, 1);
    }
    uint64_t after_pc = saved ? saved[31] : 0;
    if ((num == 220 || num == 435) && saved) {
        for (int i = 0; i < 9; i++) g_clone_regs[i] = saved[i];
        g_clone_regs[9] = saved[18];
        g_clone_regs[10] = saved[17];
        g_clone_regs[11] = saved[16];
        g_clone_regs[12] = saved[15];
        g_clone_regs[13] = saved[14];
        g_clone_regs[14] = saved[13];
        g_clone_regs[15] = saved[12];
        g_clone_regs[16] = saved[11];
        g_clone_regs[17] = saved[10];
        g_clone_regs[18] = saved[9];
        g_clone_regs[19] = saved[29];
        g_clone_regs[20] = saved[30];
        g_clone_sp = (uint64_t)(uintptr_t)saved + 256;
    }
    int64_t ret = g_fn(num, a0, a1, a2, a3, a4, a5, after_pc, g_ctx);
    if (ret == GUEST_EXEC_SENTINEL) {
        g_fault_kind = 7;
        siglongjmp(g_jmp, 1);
    }
    if (ret == GUEST_EXIT_SENTINEL) {
        siglongjmp(g_jmp, 1);
    }
    tpidr_write(guest_tpidr);
    return ret;
}

// ============ Патчер прямых вызовов: svc/brk -> b стаб ============
#define SLOT_BYTES 336 // 84 слова: код стаба + пул литералов в конце слота

static uint32_t enc_str_pre(uint32_t rt) { return 0xF81F0FE0u | rt; }          // str rt, [sp, #-16]!
static uint32_t enc_ldr_post(uint32_t rt) { return 0xF84107E0u | rt; }         // ldr rt, [sp], #16
static uint32_t enc_mov(uint32_t rd, uint32_t rn) { return 0xAA0003E0u | (rn << 16) | rd; } // mov rd, rn
static uint32_t enc_add0(uint32_t rd, uint32_t rn) { return 0x91000000u | (rn << 5) | rd; } // add rd, rn, #0 (mov со SP)
static uint32_t enc_add16(uint32_t rd, uint32_t rn) { return 0x91000000u | (16u << 10) | (rn << 5) | rd; }
static uint32_t enc_ldr_lit(uint32_t rt, int32_t byteoff) {
    return 0x58000000u | ((((uint32_t)(byteoff / 4)) & 0x7FFFFu) << 5) | rt;
}
static uint32_t enc_blr(uint32_t rn) { return 0xD63F0000u | (rn << 5); }
static uint32_t enc_br(uint32_t rn) { return 0xD61F0000u | (rn << 5); }
static uint32_t enc_b(int64_t byteoff) { return 0x14000000u | ((uint32_t)((byteoff / 4) & 0x3FFFFFF)); }

// Стаб на одну точку вызова. Блок сохранённых регистров на стеке гостя (от базы):
// [0..8]=x0..x8, [9]=x28..[18]=x19, [19]=x18..[28]=x9, [29]=x29, [30]=x30, [31]=after_pc.
static void build_slot(uint32_t *w, uint64_t after_pc, uint64_t entry_addr) {
    int n = 0;
    int ldr_after1 = n; w[n++] = 0;                    // ldr x16, #after (заполним ниже)
    w[n++] = enc_str_pre(16);                          // push after_pc
    w[n++] = enc_str_pre(30);
    w[n++] = enc_str_pre(29);
    for (uint32_t r = 9; r <= 18; r++) w[n++] = enc_str_pre(r);
    for (uint32_t r = 19; r <= 28; r++) w[n++] = enc_str_pre(r);
    for (int32_t r = 8; r >= 0; r--) w[n++] = enc_str_pre((uint32_t)r);
    w[n++] = enc_add0(7, 31);                          // x7 = sp (блок сохранённого)
    w[n++] = enc_mov(6, 5);
    w[n++] = enc_mov(5, 4);
    w[n++] = enc_mov(4, 3);
    w[n++] = enc_mov(3, 2);
    w[n++] = enc_mov(2, 1);
    w[n++] = enc_mov(1, 0);
    w[n++] = enc_mov(0, 8);                            // x0 = num
    int ldr_entry = n; w[n++] = 0;                     // ldr x16, #entry
    w[n++] = enc_blr(16);
    for (uint32_t r = 0; r <= 8; r++) w[n++] = enc_ldr_post(r);
    for (int32_t r = 28; r >= 19; r--) w[n++] = enc_ldr_post((uint32_t)r);
    for (int32_t r = 18; r >= 9; r--) w[n++] = enc_ldr_post((uint32_t)r);
    w[n++] = enc_ldr_post(29);
    w[n++] = enc_ldr_post(30);
    w[n++] = enc_add16(31, 31);                        // снять after_pc со стека
    int ldr_after2 = n; w[n++] = 0;                    // ldr x16, #after
    w[n++] = enc_br(16);
    int pool_after = n;
    w[n++] = (uint32_t)(after_pc & 0xFFFFFFFFULL);
    w[n++] = (uint32_t)(after_pc >> 32);
    int pool_entry = n;
    w[n++] = (uint32_t)(entry_addr & 0xFFFFFFFFULL);
    w[n++] = (uint32_t)(entry_addr >> 32);
    w[ldr_after1] = enc_ldr_lit(16, (pool_after - ldr_after1) * 4);
    w[ldr_entry] = enc_ldr_lit(16, (pool_entry - ldr_entry) * 4);
    w[ldr_after2] = enc_ldr_lit(16, (pool_after - ldr_after2) * 4);
}

// Страницы [addr, addr+len) с выравниванием; 1 при успехе.
static int mprotect_range(void *addr, size_t len, int prot) {
    uintptr_t start = (uintptr_t)addr & ~(uintptr_t)0xFFF;
    uintptr_t end = ((uintptr_t)addr + len + 0xFFF) & ~(uintptr_t)0xFFF;
    return mprotect((void *)start, end - start, prot) == 0;
}

static int patch_sites_to_brk(const uint64_t *sites, size_t cnt) {
    if (cnt == 0) return 1;
    uintptr_t lo = (uintptr_t)sites[0], hi = (uintptr_t)sites[cnt - 1];
    if (!mprotect_range((void *)lo, hi - lo + 4, PROT_READ | PROT_WRITE)) return 0;
    for (size_t i = 0; i < cnt; i++) *(uint32_t *)(uintptr_t)sites[i] = 0xD4200000u;
    mprotect_range((void *)lo, hi - lo + 4, PROT_READ | PROT_EXEC);
    sys_icache_invalidate((void *)lo, hi - lo + 4);
    return 1;
}

int guest_patch_direct(void *base, size_t len, int mode) {
    if (!base || len < 4) return 0;
    size_t nwords = len / 4;
    size_t cap = 256, cnt = 0;
    uint64_t *sites = (uint64_t *)malloc(cap * sizeof(uint64_t));
    if (!sites) return 0;
    const uint32_t *words = (const uint32_t *)base;
    for (size_t i = 0; i < nwords; i++) {
        uint32_t w = words[i];
        int hit = (mode == 0) ? ((w & 0xFFE0001Fu) == 0xD4000001u) : (w == 0xD4200000u);
        if (hit) {
            if (cnt == cap) {
                cap *= 2;
                uint64_t *grown = (uint64_t *)realloc(sites, cap * sizeof(uint64_t));
                if (!grown) { free(sites); return 0; }
                sites = grown;
            }
            sites[cnt++] = (uint64_t)(uintptr_t)&words[i];
        }
    }
    if (cnt == 0) { free(sites); return 0; }

    size_t need = ((cnt * SLOT_BYTES + 0xFFF) / 4096) * 4096;
    uintptr_t baseAddr = (uintptr_t)base;
    uintptr_t hints[3];
    hints[0] = baseAddr;
    hints[1] = baseAddr + ((len + 0xFFF) & ~(uintptr_t)0xFFF) + 8192;
    hints[2] = baseAddr > need + 0x20000 ? baseAddr - need - 4096 : 0;

    void *region = NULL;
    for (int h = 0; h < 3 && !region; h++) {
        void *hint = hints[h] ? (void *)hints[h] : NULL;
        void *p = mmap(hint, need, PROT_READ | PROT_WRITE,
                       MAP_PRIVATE | MAP_ANONYMOUS | MAP_JIT, -1, 0);
        if (p == MAP_FAILED) {
            p = mmap(hint, need, PROT_READ | PROT_WRITE,
                     MAP_PRIVATE | MAP_ANONYMOUS, -1, 0);
        }
        if (p == MAP_FAILED) continue;
        int ok = 1;
        for (size_t i = 0; i < cnt; i++) {
            int64_t off = (int64_t)((uint64_t)(uintptr_t)p + i * SLOT_BYTES) - (int64_t)sites[i];
            if (off <= -0x8000000 || off >= 0x8000000) { ok = 0; break; }
        }
        if (!ok) { munmap(p, need); continue; }
        region = p;
    }
    if (!region) {
        if (mode == 0) patch_sites_to_brk(sites, cnt); // хотя бы brk-перехват
        free(sites);
        return 0;
    }

    uint64_t entry_addr = (uint64_t)(uintptr_t)&guest_syscall_direct;
    for (size_t i = 0; i < cnt; i++) {
        build_slot((uint32_t *)region + i * (SLOT_BYTES / 4), sites[i] + 4, entry_addr);
    }
    if (mprotect(region, need, PROT_READ | PROT_EXEC) != 0) {
        munmap(region, need);
        if (mode == 0) patch_sites_to_brk(sites, cnt);
        free(sites);
        return 0;
    }
    sys_icache_invalidate(region, need);

    uintptr_t lo = (uintptr_t)sites[0], hi = (uintptr_t)sites[cnt - 1];
    if (!mprotect_range((void *)lo, hi - lo + 4, PROT_READ | PROT_WRITE)) {
        munmap(region, need);
        if (mode == 0) patch_sites_to_brk(sites, cnt);
        free(sites);
        return 0;
    }
    for (size_t i = 0; i < cnt; i++) {
        uint64_t tramp = (uint64_t)(uintptr_t)region + i * SLOT_BYTES;
        *(uint32_t *)(uintptr_t)sites[i] = enc_b((int64_t)tramp - (int64_t)sites[i]);
    }
    mprotect_range((void *)lo, hi - lo + 4, PROT_READ | PROT_EXEC);
    sys_icache_invalidate((void *)lo, hi - lo + 4);
    free(sites);
    return 1;
}

// ============ Гостевые потоки ============
typedef struct {
    pthread_t th;
    uint64_t pc, sp, tls;
    int has_tls;
    uint64_t child_tid_ptr, clear_tid_ptr;
    uint64_t regs[21];
    int64_t tid;
    guest_syscall_fn_t fn;
    guest_exec_resolve_fn_t ex;
    void *ctx;
    volatile int done;
    int32_t exit_code;
} guest_thread_state_t;

static void *guest_thread_main(void *arg_) {
    guest_thread_state_t *st = (guest_thread_state_t *)arg_;
    g_host_tpidr = tpidr_read(); // ещё хостовый: поток только стартовал
    g_fn = st->fn;
    g_ctx = st->ctx;
    g_exec_resolve = st->ex;
    g_guest_tid = st->tid;
    g_clear_tid_ptr = st->clear_tid_ptr;
    g_tid_ptr = 0;
    g_abort = 0;
    g_fault_kind = 0;
    g_in_handler = 0;
    g_heartbeat = 0;
    g_trap_count = 0;
    g_active = 1;
    (void)__sync_add_and_fetch(&g_live_threads, 1);

    // Свой alt-стек на поток (sigaltstack — per-thread на Darwin).
    void *alt = mmap(NULL, 1024 * 1024, PROT_READ | PROT_WRITE,
                     MAP_PRIVATE | MAP_ANONYMOUS, -1, 0);
    stack_t oldAlt;
    int haveAlt = 0;
    if (alt != MAP_FAILED) {
        stack_t altstack;
        altstack.ss_sp = alt;
        altstack.ss_size = 1024 * 1024;
        altstack.ss_flags = 0;
        if (sigaltstack(&altstack, &oldAlt) == 0) haveAlt = 1;
    }

    if (st->child_tid_ptr) {
        *(volatile uint32_t *)(uintptr_t)st->child_tid_ptr = (uint32_t)st->tid;
    }
    if (st->has_tls) {
        __asm__ volatile("msr tpidr_el0, %0" :: "r"(st->tls));
    }

    uint64_t entry = st->pc;
    uint64_t sp = st->sp;
    int first = 1;
    for (;;) {
        if (sigsetjmp(g_jmp, 1) == 0) {
            if (first) {
                guest_jump_clone(entry, sp, st->regs);
            } else {
                guest_jump(entry, sp);
            }
        }
        tpidr_write(g_host_tpidr); // посадочная площадка всегда на хостовом TLS
        if (g_fault_kind == 7 && g_exec_resolve) {
            uint64_t newEntry = 0, newSp = 0;
            int64_t rc = g_exec_resolve(g_ctx, &newEntry, &newSp);
            if (rc == 0) {
                g_fault_kind = 0;
                g_heartbeat = 0;
                g_trap_count = 0;
                g_tid_ptr = 0;
                entry = newEntry;
                sp = newSp;
                first = 0;
                continue;
            }
            g_exit_code = 127;
            break;
        }
        break;
    }

    g_active = 0;
    if (g_tid_ptr) *(volatile uint32_t *)(uintptr_t)g_tid_ptr = 0;
    if (g_clear_tid_ptr) *(volatile uint32_t *)(uintptr_t)g_clear_tid_ptr = 0;
    st->exit_code = g_exit_code;
    __sync_synchronize();
    st->done = 1;
    (void)__sync_add_and_fetch(&g_live_threads, -1);

    if (haveAlt) {
        sigaltstack(&oldAlt, NULL);
        munmap(alt, 1024 * 1024);
    }
    return NULL;
}

void *guest_spawn_thread(uint64_t pc, uint64_t sp, uint64_t tls, int has_tls,
                         uint64_t child_tid_ptr, uint64_t clear_tid_ptr,
                         const uint64_t *regs, int64_t tid,
                         guest_syscall_fn_t fn, guest_exec_resolve_fn_t ex, void *ctx) {
    guest_thread_state_t *st = (guest_thread_state_t *)calloc(1, sizeof(guest_thread_state_t));
    if (!st) return NULL;
    st->pc = pc;
    st->sp = sp;
    st->tls = tls;
    st->has_tls = has_tls;
    st->child_tid_ptr = child_tid_ptr;
    st->clear_tid_ptr = clear_tid_ptr;
    if (regs) memcpy(st->regs, regs, sizeof(st->regs));
    st->tid = tid;
    st->fn = fn;
    st->ex = ex;
    st->ctx = ctx;
    if (pthread_create(&st->th, NULL, guest_thread_main, st) != 0) {
        free(st);
        return NULL;
    }
    return st;
}

int guest_thread_finished(void *handle) {
    if (!handle) return 1;
    return ((guest_thread_state_t *)handle)->done;
}

int32_t guest_thread_exit_code(void *handle) {
    if (!handle) return 0;
    return ((guest_thread_state_t *)handle)->exit_code;
}

void guest_thread_join(void *handle) {
    if (!handle) return;
    guest_thread_state_t *st = (guest_thread_state_t *)handle;
    pthread_join(st->th, NULL);
    free(st);
}

int guest_live_thread_count(void) {
    return g_live_threads;
}

void guest_clone_snapshot(uint64_t *regs21, uint64_t *sp_out) {
    if (regs21) memcpy(regs21, g_clone_regs, sizeof(g_clone_regs));
    if (sp_out) *sp_out = g_clone_sp;
}

// ============ TLS-helpers для диспетчера ============
int64_t guest_current_tid(void) { return g_guest_tid; }

void guest_set_tid_address(uint64_t ptr) { g_tid_ptr = ptr; }

void guest_set_exit_code(int32_t code) {
    g_exit_code = code;
    g_exit_code_any = code;
}

void guest_heartbeat_bump(void) { g_heartbeat += 1; }

int guest_aborted(void) { return (g_abort || g_all_abort) ? 1 : 0; }

// ============ guest_run (главный поток гостя) ============
int guest_run(uint64_t entry, uint64_t sp, guest_syscall_fn_t fn, void *ctx,
              int32_t *exit_code, uint64_t *fault_addr, uint64_t *fault_pc, uint64_t *fault_insn) {
    g_fn = fn;
    g_ctx = ctx;
    g_exec_resolve = NULL;
    g_abort = 0;
    g_fault_kind = 0;
    g_fault_addr = 0;
    g_fault_pc = 0;
    g_exit_code = 0;
    g_exit_code_any = 0;
    g_in_handler = 0;
    g_heartbeat = 0;
    g_trap_count = 0;
    g_fault_insn = 0;
    g_tid_ptr = 0;
    g_clear_tid_ptr = 0;
    g_guest_tid = (int64_t)getpid();
    g_main_abort = &g_abort;
    g_all_abort = 0;

    // Отдельный стек обработчиков: битого SP гостя не боимся (SA_ONSTACK ниже).
    if (!g_altstack) {
        g_altstack = mmap(NULL, 4 * 1024 * 1024, PROT_READ | PROT_WRITE,
                          MAP_PRIVATE | MAP_ANONYMOUS, -1, 0);
        if (g_altstack == MAP_FAILED) g_altstack = NULL;
    }
    if (g_altstack) {
        stack_t alt;
        alt.ss_sp = g_altstack;
        alt.ss_size = 4 * 1024 * 1024;
        alt.ss_flags = 0;
        sigaltstack(&alt, &g_old_altstack);
    }

    struct sigaction sa;
    memset(&sa, 0, sizeof(sa));
    sa.sa_sigaction = guest_signal;
    sa.sa_flags = SA_SIGINFO | SA_ONSTACK;
    sigemptyset(&sa.sa_mask);
    sigaction(SIGTRAP, &sa, &g_old_trap);
    sigaction(SIGSEGV, &sa, &g_old_segv);
    sigaction(SIGILL, &sa, &g_old_ill);
    sigaction(SIGABRT, &sa, &g_old_abrt);
    sigaction(SIGBUS, &sa, &g_old_bus);
    sigaction(SIGFPE, &sa, &g_old_fpe);

    // musl ставит свой TLS и пишет TPIDR_EL0 — хостовое значение возвращаем.
    uint64_t saved_tpidr = tpidr_read();
    g_host_tpidr = saved_tpidr;

    guest_watch_arg_t *wa = (guest_watch_arg_t *)calloc(1, sizeof(guest_watch_arg_t));
    pthread_t watchThread;
    int watchSpawned = 0;
    volatile sig_atomic_t watchStop = 0;
    if (wa) {
        wa->hb = &g_heartbeat;
        wa->active = &g_active;
        wa->abortp = &g_abort;
        wa->kind = &g_fault_kind;
        wa->th = pthread_self();
        wa->stop = &watchStop;
        watchSpawned = (pthread_create(&watchThread, NULL, guest_watchdog, wa) == 0);
    }
    g_active = 1;
    if (sigsetjmp(g_jmp, 1) == 0) {
        guest_jump(entry, sp);
    }
    tpidr_write(saved_tpidr); // дальше libc/Swift: только хостовый TLS
    g_active = 0;
    watchStop = 1;
    if (watchSpawned) {
        pthread_join(watchThread, NULL);
    }
    free(wa);
    // Все оставшиеся потоки гостя останавливаем на следующем syscall'е.
    g_all_abort = 1;

    __asm__ volatile("msr tpidr_el0, %0" :: "r"(saved_tpidr));

    sigaction(SIGTRAP, &g_old_trap, NULL);
    sigaction(SIGSEGV, &g_old_segv, NULL);
    sigaction(SIGILL, &g_old_ill, NULL);
    sigaction(SIGABRT, &g_old_abrt, NULL);
    sigaction(SIGBUS, &g_old_bus, NULL);
    sigaction(SIGFPE, &g_old_fpe, NULL);
    if (g_altstack) {
        sigaltstack(&g_old_altstack, NULL);
    }

    if (exit_code) *exit_code = g_exit_code_any;
    if (fault_addr) *fault_addr = g_fault_addr;
    if (fault_pc) *fault_pc = g_fault_pc;
    if (fault_insn) *fault_insn = g_fault_insn;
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
    g_all_abort = 1;
    if (g_main_abort) *g_main_abort = 1;
}

int guest_last_errno(void) {
    return g_last_errno;
}
