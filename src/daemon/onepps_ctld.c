/*
 * onepps_ctld.c - Tiny static zero-dependency ARM64 control daemon for PJX110-PPS-KSU.
 *
 * Enables rootless linkage between the PJX110-PPS-KSU KernelSU/Magisk module and the
 * native Android APK (io.github.qimaoww.onepps) over an abstract Unix domain socket
 * ("\0onepps_ctl") with zero INTERNET permission and zero APK Root needed.
 *
 * Security model:
 *  1. Peer credentials verified via kernel SO_PEERCRED: only uid 0 or the exact
 *     appId of "io.github.qimaoww.onepps" from /data/system/packages.list is accepted.
 *  2. Strict 18-action allowlist (dynamic PPS + UFCS + battery unlock + read-only diag + KSU-linked DTBO + reboot)
 *     with strict parameter validation.
 *  3. Direct execve("/system/bin/sh", argv, envp) - zero shell string interpolation.
 *  4. Immediately refuses requests if module disable/remove marker exists.
 */

typedef signed char        int8_t;
typedef unsigned char      uint8_t;
typedef signed short       int16_t;
typedef unsigned short     uint16_t;
typedef signed int         int32_t;
typedef unsigned int       uint32_t;
typedef signed long        int64_t;
typedef unsigned long      uint64_t;
typedef unsigned long      size_t;
typedef signed long        ssize_t;

#define NULL ((void *)0)

/* Linux aarch64 asm-generic syscall numbers */
#define SYS_dup3         24
#define SYS_faccessat    48
#define SYS_openat       56
#define SYS_close        57
#define SYS_pipe2        59
#define SYS_read         63
#define SYS_write        64
#define SYS_ppoll        73
#define SYS_exit_group   94
#define SYS_kill         129
#define SYS_rt_sigaction 134
#define SYS_setsid       157
#define SYS_socket       198
#define SYS_bind         200
#define SYS_listen       201
#define SYS_setsockopt   208
#define SYS_getsockopt   209
#define SYS_clone        220
#define SYS_execve       221
#define SYS_accept4      242
#define SYS_wait4        260

#define AT_FDCWD         (-100)
#define O_RDONLY         0
#define O_CLOEXEC        02000000

#define AF_UNIX          1
#define SOCK_STREAM      1
#define SOCK_CLOEXEC     02000000

#define SOL_SOCKET       1
#define SO_PEERCRED      17
#define SO_RCVTIMEO      20
#define SO_SNDTIMEO      21

#define SIGKILL          9
#define SIGPIPE          13
#define SIGCHLD          17
#define SIG_IGN          ((void *)1)

#define EINTR            4
#define EADDRINUSE       98

#define POLLIN           0x0001
#define POLLERR          0x0008
#define POLLHUP          0x0010
#define POLLNVAL         0x0020

#define OUT_BUF_MAX      262144
#define ERR_BUF_MAX      8192

#define SOCK_NAME        "onepps_ctl"
#define SOCK_NAME_LEN    10
#define PKG_PREFIX       "io.github.qimaoww.onepps "
#define PKG_PREFIX_LEN   25
#define DEFAULT_CTL_PATH "/data/adb/modules/PJX110_PPS_KSU/bin/onepps_bridge.sh"
#define MOD_DISABLE_PATH "/data/adb/modules/PJX110_PPS_KSU/disable"
#define MOD_REMOVE_PATH  "/data/adb/modules/PJX110_PPS_KSU/remove"

struct sockaddr_un {
    uint16_t sun_family;
    char     sun_path[108];
};

struct ucred {
    int32_t  pid;
    uint32_t uid;
    uint32_t gid;
};

struct timeval {
    int64_t tv_sec;
    int64_t tv_usec;
};

struct timespec {
    int64_t tv_sec;
    int64_t tv_nsec;
};

struct pollfd {
    int32_t fd;
    int16_t events;
    int16_t revents;
};

struct k_sigaction {
    void    *handler;
    uint64_t flags;
    void    *restorer;
    uint64_t mask;
};

static char g_out_buf[OUT_BUF_MAX];
static char g_err_buf[ERR_BUF_MAX];

__attribute__((used))
void *memcpy(void *dst, const void *src, size_t n) {
    uint8_t *d = (uint8_t *)dst;
    const uint8_t *s = (const uint8_t *)src;
    while (n--) *d++ = *s++;
    return dst;
}

__attribute__((used))
void *memset(void *dst, int c, size_t n) {
    uint8_t *d = (uint8_t *)dst;
    uint8_t v = (uint8_t)c;
    while (n--) *d++ = v;
    return dst;
}

__attribute__((used))
void *memmove(void *dst, const void *src, size_t n) {
    uint8_t *d = (uint8_t *)dst;
    const uint8_t *s = (const uint8_t *)src;
    if (d < s) {
        while (n--) *d++ = *s++;
    } else if (d > s) {
        d += n;
        s += n;
        while (n--) *--d = *--s;
    }
    return dst;
}

static size_t c_strlen(const char *s) {
    size_t n = 0;
    while (s[n]) n++;
    return n;
}

static int c_streq(const char *a, const char *b) {
    while (*a && *b) {
        if (*a != *b) return 0;
        a++;
        b++;
    }
    return *a == *b;
}

static inline int64_t syscall6(int64_t num, int64_t a0, int64_t a1, int64_t a2,
                               int64_t a3, int64_t a4, int64_t a5) {
    register int64_t x8 __asm__("x8") = num;
    register int64_t x0 __asm__("x0") = a0;
    register int64_t x1 __asm__("x1") = a1;
    register int64_t x2 __asm__("x2") = a2;
    register int64_t x3 __asm__("x3") = a3;
    register int64_t x4 __asm__("x4") = a4;
    register int64_t x5 __asm__("x5") = a5;
    __asm__ volatile(
        "svc #0"
        : "+r"(x0)
        : "r"(x8), "r"(x1), "r"(x2), "r"(x3), "r"(x4), "r"(x5)
        : "memory", "cc"
    );
    return x0;
}

static inline int64_t sys_openat(int dirfd, const char *path, int flags, int mode) {
    return syscall6(SYS_openat, dirfd, (int64_t)path, flags, mode, 0, 0);
}
static inline int64_t sys_close(int fd) {
    return syscall6(SYS_close, fd, 0, 0, 0, 0, 0);
}
static inline int64_t sys_read(int fd, void *buf, size_t n) {
    return syscall6(SYS_read, fd, (int64_t)buf, (int64_t)n, 0, 0, 0);
}
static inline int64_t sys_write(int fd, const void *buf, size_t n) {
    return syscall6(SYS_write, fd, (int64_t)buf, (int64_t)n, 0, 0, 0);
}
static inline int64_t sys_pipe2(int fds[2], int flags) {
    return syscall6(SYS_pipe2, (int64_t)fds, flags, 0, 0, 0, 0);
}
static inline int64_t sys_dup3(int oldfd, int newfd, int flags) {
    return syscall6(SYS_dup3, oldfd, newfd, flags, 0, 0, 0);
}
static inline int64_t sys_faccessat(int dirfd, const char *path, int mode, int flags) {
    return syscall6(SYS_faccessat, dirfd, (int64_t)path, mode, flags, 0, 0);
}
static inline int64_t sys_ppoll(struct pollfd *fds, size_t nfds, const struct timespec *ts) {
    return syscall6(SYS_ppoll, (int64_t)fds, (int64_t)nfds, (int64_t)ts, 0, 8, 0);
}
static inline int64_t sys_socket(int domain, int type, int proto) {
    return syscall6(SYS_socket, domain, type, proto, 0, 0, 0);
}
static inline int64_t sys_bind(int fd, const void *addr, uint32_t len) {
    return syscall6(SYS_bind, fd, (int64_t)addr, len, 0, 0, 0);
}
static inline int64_t sys_listen(int fd, int backlog) {
    return syscall6(SYS_listen, fd, backlog, 0, 0, 0, 0);
}
static inline int64_t sys_accept4(int fd, void *addr, uint32_t *len, int flags) {
    return syscall6(SYS_accept4, fd, (int64_t)addr, (int64_t)len, flags, 0, 0);
}
static inline int64_t sys_setsockopt(int fd, int lvl, int opt, const void *val, uint32_t len) {
    return syscall6(SYS_setsockopt, fd, lvl, opt, (int64_t)val, len, 0);
}
static inline int64_t sys_getsockopt(int fd, int lvl, int opt, void *val, uint32_t *len) {
    return syscall6(SYS_getsockopt, fd, lvl, opt, (int64_t)val, (int64_t)len, 0);
}
static inline int64_t sys_fork_simple(void) {
    return syscall6(SYS_clone, SIGCHLD, 0, 0, 0, 0, 0);
}
static inline int64_t sys_execve(const char *path, char *const argv[], char *const envp[]) {
    return syscall6(SYS_execve, (int64_t)path, (int64_t)argv, (int64_t)envp, 0, 0, 0);
}
static inline int64_t sys_wait4(int pid, int *status, int options) {
    return syscall6(SYS_wait4, pid, (int64_t)status, options, 0, 0, 0);
}
static inline int64_t sys_kill(int pid, int sig) {
    return syscall6(SYS_kill, pid, sig, 0, 0, 0, 0);
}
static inline int64_t sys_setsid(void) {
    return syscall6(SYS_setsid, 0, 0, 0, 0, 0, 0);
}
static inline int64_t sys_rt_sigaction(int sig, const struct k_sigaction *act) {
    return syscall6(SYS_rt_sigaction, sig, (int64_t)act, 0, 8, 0, 0);
}
static inline void __attribute__((noreturn)) sys_exit_group(int code) {
    syscall6(SYS_exit_group, code, 0, 0, 0, 0, 0);
    for (;;) {}
}

static int write_all(int fd, const char *buf, size_t len) {
    size_t off = 0;
    while (off < len) {
        int64_t n = sys_write(fd, buf + off, len - off);
        if (n < 0) {
            if (n == -EINTR) continue;
            return -1;
        }
        if (n == 0) return -1;
        off += (size_t)n;
    }
    return 0;
}

static size_t append_str(char *dst, size_t pos, const char *s) {
    while (*s) dst[pos++] = *s++;
    return pos;
}

static size_t append_int(char *dst, size_t pos, int64_t v) {
    char tmp[24];
    int n = 0;
    uint64_t uv;
    if (v < 0) {
        dst[pos++] = '-';
        uv = (uint64_t)(-v);
    } else {
        uv = (uint64_t)v;
    }
    if (uv == 0) {
        dst[pos++] = '0';
        return pos;
    }
    while (uv > 0) {
        tmp[n++] = (char)('0' + (uv % 10));
        uv /= 10;
    }
    while (n > 0) {
        dst[pos++] = tmp[--n];
    }
    return pos;
}

static void send_framed(int cfd, int rc, const char *out, size_t out_len,
                        const char *err, size_t err_len) {
    char hdr[64];
    size_t p = 0;
    p = append_str(hdr, p, "RC:");
    p = append_int(hdr, p, rc);
    p = append_str(hdr, p, "\nOUT:");
    p = append_int(hdr, p, (int64_t)out_len);
    hdr[p++] = '\n';
    if (write_all(cfd, hdr, p) < 0) return;
    if (out_len > 0 && write_all(cfd, out, out_len) < 0) return;

    p = 0;
    p = append_str(hdr, p, "ERR:");
    p = append_int(hdr, p, (int64_t)err_len);
    hdr[p++] = '\n';
    if (write_all(cfd, hdr, p) < 0) return;
    if (err_len > 0) write_all(cfd, err, err_len);
}

/* Stream-parse /data/system/packages.list to locate appId of io.github.qimaoww.onepps */
static uint32_t lookup_pkg_app_id(void) {
    int fd = (int)sys_openat(AT_FDCWD, "/data/system/packages.list", O_RDONLY | O_CLOEXEC, 0);
    if (fd < 0) return 0;

    char buf[4096];
    const char *prefix = PKG_PREFIX;
    int state = 0; /* 0=match_prefix, 1=read_uid, 2=skip_line */
    size_t mpos = 0;
    uint32_t uid = 0;
    int digits = 0;

    for (;;) {
        int64_t n = sys_read(fd, buf, sizeof(buf));
        if (n < 0) {
            if (n == -EINTR) continue;
            break;
        }
        if (n == 0) break;

        for (int64_t i = 0; i < n; i++) {
            char c = buf[i];
            if (state == 0) {
                if (c == prefix[mpos]) {
                    mpos++;
                    if (mpos == PKG_PREFIX_LEN) {
                        state = 1;
                        uid = 0;
                        digits = 0;
                    }
                } else {
                    state = (c == '\n') ? 0 : 2;
                    mpos = 0;
                }
            } else if (state == 1) {
                if (c >= '0' && c <= '9') {
                    if (digits < 7) {
                        uid = uid * 10U + (uint32_t)(c - '0');
                        digits++;
                    } else {
                        state = 2;
                    }
                } else if (c == ' ' || c == '\t' || c == '\n' || c == '\r') {
                    if (digits >= 4 && uid >= 10000U && uid < 100000U) {
                        sys_close(fd);
                        return uid;
                    }
                    state = (c == '\n') ? 0 : 2;
                    mpos = 0;
                } else {
                    state = 2;
                }
            } else {
                if (c == '\n') {
                    state = 0;
                    mpos = 0;
                }
            }
        }
    }

    sys_close(fd);
    if (state == 1 && digits >= 4 && uid >= 10000U && uid < 100000U) {
        return uid;
    }
    return 0;
}

static int check_peer_authorized(int cfd) {
    struct ucred cred;
    uint32_t len = sizeof(cred);
    if (sys_getsockopt(cfd, SOL_SOCKET, SO_PEERCRED, &cred, &len) < 0) {
        return 0;
    }
    if (cred.uid == 0) {
        return 1;
    }
    uint32_t app_id = lookup_pkg_app_id();
    if (app_id >= 10000U && (cred.uid % 100000U) == app_id) {
        return 1;
    }
    return 0;
}

static int is_digits_max(const char *s, size_t max_len) {
    if (s == NULL || *s == '\0') return 0;
    size_t n = 0;
    while (s[n]) {
        if (s[n] < '0' || s[n] > '9') return 0;
        if (++n > max_len) return 0;
    }
    return 1;
}

static int is_batt_batch_csv(const char *s) {
    if (s == NULL || *s == '\0') return 0;
    int field = 0;
    size_t d = 0;
    for (size_t i = 0; s[i]; i++) {
        char c = s[i];
        if (c == ',') {
            if (d == 0 || field >= 4) return 0;
            field++;
            d = 0;
        } else if (c >= '0' && c <= '9') {
            size_t cap = (field == 4) ? 3 : 4;
            if (++d > cap) return 0;
        } else {
            return 0;
        }
    }
    return field == 4 && d > 0;
}

static int parse_and_validate_cmd(char *line, char **out_action, char **out_arg1, char **out_arg2) {
    size_t len = c_strlen(line);
    while (len > 0 && (line[len - 1] == '\n' || line[len - 1] == '\r' || line[len - 1] == ' ')) {
        line[--len] = '\0';
    }
    if (len == 0 || len > 64) return 0;

    char *action = line;
    char *arg1 = NULL;
    char *arg2 = NULL;
    for (size_t i = 0; i < len; i++) {
        char c = line[i];
        if (c == ' ') {
            line[i] = '\0';
            if (arg1 == NULL) {
                arg1 = &line[i + 1];
                if (*arg1 == '\0' || *arg1 == ' ') return 0;
            } else if (arg2 == NULL) {
                arg2 = &line[i + 1];
                if (*arg2 == '\0' || *arg2 == ' ') return 0;
            } else {
                return 0; /* Reject > 2 spaces */
            }
        } else if (!((c >= 'a' && c <= 'z') || (c >= '0' && c <= '9') || c == '_' || c == ',')) {
            return 0;
        }
    }

    if (c_streq(action, "status") || c_streq(action, "disable") ||
        c_streq(action, "clear_fuse") || c_streq(action, "logs") ||
        c_streq(action, "diag") || c_streq(action, "dtbo_status") ||
        c_streq(action, "batt_unlock_status") || c_streq(action, "reboot")) {
        if (arg1 != NULL || arg2 != NULL) return 0;
    } else if (c_streq(action, "apply")) {
        if (arg1 == NULL || arg2 != NULL) return 0;
        if (!(c_streq(arg1, "0") || c_streq(arg1, "33") || c_streq(arg1, "55"))) return 0;
    } else if (c_streq(action, "set_boost")) {
        if (arg1 == NULL || arg2 != NULL) return 0;
        if (!(c_streq(arg1, "0") || c_streq(arg1, "1") || c_streq(arg1, "2"))) return 0;
    } else if (c_streq(action, "set_pps_first") || c_streq(action, "set_autoboot")) {
        if (arg1 == NULL || arg2 != NULL) return 0;
        if (!(c_streq(arg1, "0") || c_streq(arg1, "1"))) return 0;
    } else if (c_streq(action, "set_ufcs")) {
        if (arg1 == NULL) return 0;
        if (!(c_streq(arg1, "0") || c_streq(arg1, "1"))) return 0;
        if (arg2 != NULL && !(c_streq(arg2, "0") || c_streq(arg2, "1"))) return 0;
    } else if (c_streq(action, "dtbo_mode")) {
        if (arg1 == NULL || arg2 != NULL) return 0;
        if (!(c_streq(arg1, "enable") || c_streq(arg1, "recheck") ||
              c_streq(arg1, "promote") || c_streq(arg1, "select_static"))) return 0;
    } else if (c_streq(action, "dtbo_apply")) {
        if (arg1 == NULL || arg2 != NULL) return 0;
        if (!(c_streq(arg1, "stock") || c_streq(arg1, "pps33") || c_streq(arg1, "pps55"))) return 0;
    } else if (c_streq(action, "batt_unlock_preset")) {
        if (arg1 == NULL || arg2 != NULL) return 0;
        if (!(c_streq(arg1, "stock") || c_streq(arg1, "standard"))) return 0;
    } else if (c_streq(action, "batt_unlock_param")) {
        if (arg1 == NULL || arg2 == NULL) return 0;
        if (!(c_streq(arg1, "term") || c_streq(arg1, "shut") ||
              c_streq(arg1, "fv_max") || c_streq(arg1, "fv_min") ||
              c_streq(arg1, "fv_both") || c_streq(arg1, "dec_delta") ||
              c_streq(arg1, "reserve_soc") || c_streq(arg1, "boot") ||
              c_streq(arg1, "clear_deep") || c_streq(arg1, "clear_fuse"))) return 0;
        if (!is_digits_max(arg2, 4)) return 0;
    } else if (c_streq(action, "batt_unlock_batch")) {
        if (arg1 == NULL || arg2 != NULL) return 0;
        if (!is_batt_batch_csv(arg1)) return 0;
    } else {
        return 0;
    }

    *out_action = action;
    *out_arg1 = arg1;
    *out_arg2 = arg2;
    return 1;
}

static int run_ctl(const char *ctl_path, char *action, char *arg1, char *arg2,
                   size_t *out_len_p, size_t *err_len_p) {
    int out_p[2] = {-1, -1};
    int err_p[2] = {-1, -1};
    *out_len_p = 0;
    *err_len_p = 0;

    if (sys_pipe2(out_p, O_CLOEXEC) < 0) return -1;
    if (sys_pipe2(err_p, O_CLOEXEC) < 0) {
        sys_close(out_p[0]);
        sys_close(out_p[1]);
        return -1;
    }

    int64_t pid = sys_fork_simple();
    if (pid < 0) {
        sys_close(out_p[0]); sys_close(out_p[1]);
        sys_close(err_p[0]); sys_close(err_p[1]);
        return -1;
    }

    if (pid == 0) {
        int nullfd = (int)sys_openat(AT_FDCWD, "/dev/null", O_RDONLY, 0);
        if (nullfd >= 0) {
            sys_dup3(nullfd, 0, 0);
            if (nullfd > 2) sys_close(nullfd);
        }
        sys_dup3(out_p[1], 1, 0);
        sys_dup3(err_p[1], 2, 0);
        sys_close(out_p[0]); sys_close(out_p[1]);
        sys_close(err_p[0]); sys_close(err_p[1]);

        char *argv[6];
        int argc = 0;
        argv[argc++] = "/system/bin/sh";
        argv[argc++] = (char *)ctl_path;
        argv[argc++] = action;
        if (arg1 != NULL) argv[argc++] = arg1;
        if (arg2 != NULL) argv[argc++] = arg2;
        argv[argc] = NULL;

        char *envp[2];
        envp[0] = "PATH=/product/bin:/apex/com.android.runtime/bin:/apex/com.android.art/bin:/system_ext/bin:/system/bin:/system/xbin:/odm/bin:/vendor/bin:/vendor/xbin";
        envp[1] = NULL;

        sys_execve("/system/bin/sh", argv, envp);
        sys_exit_group(127);
    }

    sys_close(out_p[1]);
    sys_close(err_p[1]);

    size_t out_len = 0;
    size_t err_len = 0;
    int open_cnt = 2;
    struct pollfd pfds[2];
    pfds[0].fd = out_p[0];
    pfds[0].events = POLLIN;
    pfds[1].fd = err_p[0];
    pfds[1].events = POLLIN;

    int timed_out = 0;
    int is_dtbo = (c_streq(action, "dtbo_status") || c_streq(action, "dtbo_mode") ||
                   c_streq(action, "dtbo_apply"));
    int is_diag = c_streq(action, "diag");
    int timeout_ticks = is_dtbo ? 180 : (is_diag ? 70 : 50); /* 90s DTBO, 35s diag, 25s normal */
    char drain[512];

    while (open_cnt > 0) {
        struct timespec ts;
        ts.tv_sec = 0;
        ts.tv_nsec = 500000000L;
        int64_t r = sys_ppoll(pfds, 2, &ts);
        if (r < 0) {
            if (r == -EINTR) continue;
            break;
        }
        if (r == 0) {
            if (--timeout_ticks <= 0) {
                timed_out = 1;
                sys_kill((int)pid, SIGKILL);
                break;
            }
            continue;
        }

        for (int i = 0; i < 2; i++) {
            if (pfds[i].fd < 0) continue;
            if (pfds[i].revents & (POLLIN | POLLHUP | POLLERR | POLLNVAL)) {
                int64_t n;
                if (i == 0) {
                    if (out_len < OUT_BUF_MAX) {
                        n = sys_read(pfds[i].fd, g_out_buf + out_len, OUT_BUF_MAX - out_len);
                        if (n > 0) out_len += (size_t)n;
                    } else {
                        n = sys_read(pfds[i].fd, drain, sizeof(drain));
                    }
                } else {
                    if (err_len < ERR_BUF_MAX) {
                        n = sys_read(pfds[i].fd, g_err_buf + err_len, ERR_BUF_MAX - err_len);
                        if (n > 0) err_len += (size_t)n;
                    } else {
                        n = sys_read(pfds[i].fd, drain, sizeof(drain));
                    }
                }
                if (n <= 0 && n != -EINTR) {
                    sys_close(pfds[i].fd);
                    pfds[i].fd = -1;
                    open_cnt--;
                }
            }
        }
    }

    if (pfds[0].fd >= 0) sys_close(pfds[0].fd);
    if (pfds[1].fd >= 0) sys_close(pfds[1].fd);

    int wstatus = 0;
    while (sys_wait4((int)pid, &wstatus, 0) == -EINTR) {}

    *out_len_p = out_len;
    *err_len_p = err_len;

    if (timed_out) return 124;
    if ((wstatus & 0x7f) == 0) {
        return (wstatus >> 8) & 0xff;
    }
    return 128 + (wstatus & 0x7f);
}

static void handle_client(int cfd, const char *ctl_path) {
    struct timeval tv;
    tv.tv_sec = 3;
    tv.tv_usec = 0;
    sys_setsockopt(cfd, SOL_SOCKET, SO_RCVTIMEO, &tv, sizeof(tv));
    tv.tv_sec = 10;
    sys_setsockopt(cfd, SOL_SOCKET, SO_SNDTIMEO, &tv, sizeof(tv));

    if (!check_peer_authorized(cfd)) {
        const char *msg = "UNAUTHORIZED";
        send_framed(cfd, 13, "", 0, msg, c_strlen(msg));
        return;
    }

    if (sys_faccessat(AT_FDCWD, MOD_DISABLE_PATH, 0, 0) == 0 ||
        sys_faccessat(AT_FDCWD, MOD_REMOVE_PATH, 0, 0) == 0) {
        const char *msg = "MODULE_DISABLED";
        send_framed(cfd, 126, "", 0, msg, c_strlen(msg));
        return;
    }

    char req[80];
    size_t pos = 0;
    while (pos < sizeof(req) - 1) {
        char ch = 0;
        int64_t n = sys_read(cfd, &ch, 1);
        if (n < 0) {
            if (n == -EINTR) continue;
            return;
        }
        if (n == 0) break;
        if (ch == '\n') break;
        req[pos++] = ch;
    }
    req[pos] = '\0';

    char *action = NULL;
    char *arg1 = NULL;
    char *arg2 = NULL;
    if (!parse_and_validate_cmd(req, &action, &arg1, &arg2)) {
        const char *msg = "INVALID_CMD";
        send_framed(cfd, 22, "", 0, msg, c_strlen(msg));
        return;
    }

    size_t out_len = 0, err_len = 0;
    int rc = run_ctl(ctl_path, action, arg1, arg2, &out_len, &err_len);
    send_framed(cfd, rc, g_out_buf, out_len, g_err_buf, err_len);
}

int c_main(int argc, char **argv) {
    const char *ctl_path = DEFAULT_CTL_PATH;
    if (argc >= 2 && argv[1] && argv[1][0] == '/') {
        ctl_path = argv[1];
    }

    sys_setsid();

    struct k_sigaction sa;
    memset(&sa, 0, sizeof(sa));
    sa.handler = SIG_IGN;
    sys_rt_sigaction(SIGPIPE, &sa);

    int lfd = (int)sys_socket(AF_UNIX, SOCK_STREAM | SOCK_CLOEXEC, 0);
    if (lfd < 0) return 1;

    struct sockaddr_un addr;
    memset(&addr, 0, sizeof(addr));
    addr.sun_family = AF_UNIX;
    addr.sun_path[0] = '\0';
    memcpy(addr.sun_path + 1, SOCK_NAME, SOCK_NAME_LEN);
    uint32_t addr_len = (uint32_t)(2 + 1 + SOCK_NAME_LEN);

    int64_t brc = sys_bind(lfd, &addr, addr_len);
    if (brc < 0) {
        sys_close(lfd);
        if (brc == -EADDRINUSE) return 0;
        return 2;
    }

    if (sys_listen(lfd, 8) < 0) {
        sys_close(lfd);
        return 3;
    }

    for (;;) {
        int cfd = (int)sys_accept4(lfd, NULL, NULL, SOCK_CLOEXEC);
        if (cfd < 0) {
            if (cfd == -EINTR) continue;
            break;
        }
        handle_client(cfd, ctl_path);
        sys_close(cfd);
    }

    sys_close(lfd);
    return 0;
}

__attribute__((naked, noreturn))
void _start(void) {
    __asm__ volatile(
        "ldr x0, [sp]\n"
        "add x1, sp, #8\n"
        "bl c_main\n"
        "mov x8, #94\n"
        "svc #0\n"
    );
}
