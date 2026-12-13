/*
 * vane_smc_helper.c - Clean-room privileged AppleSMC fan write daemon for Vane.
 *
 * Security & Reliability:
 *  - Runs as root LaunchDaemon; exposes UNIX stream socket with strict peer UID check.
 *  - Verifies peer UID via getpeereid(2) on every connection (requires --allow-uid).
 *  - Non-blocking client I/O with a hard 250ms per-connection deadline so slow clients
 *    cannot starve the dead-man watchdog.
 *  - Strictly validates fan indices, numeric arguments, and hardware [F*Mn, F*Mx] bounds.
 *  - Records pending-restore obligation BEFORE attempting manual mode, strictly checks
 *    mode == 1 for manual and mode != 1 for auto (with short readback retries), tracks
 *    pending Ftst=0 cleanup across unowned/failed clears without Ftst unlock writes,
 *    reconciles on startup, and restores automatic mode on watchdog or SIGTERM/SIGINT.
 */
#include <CoreFoundation/CoreFoundation.h>
#include <IOKit/IOKitLib.h>
#include <assert.h>
#include <ctype.h>
#include <errno.h>
#include <fcntl.h>
#include <math.h>
#include <poll.h>
#include <signal.h>
#include <stdbool.h>
#include <stdint.h>
#include <stdio.h>
#include <stdlib.h>
#include <string.h>
#include <sys/socket.h>
#include <sys/stat.h>
#include <sys/un.h>
#include <time.h>
#include <unistd.h>

#define MAX_FANS 8
#define MAX_ALLOW_UIDS 16
#define CLIENT_DEADLINE_SEC 0.250
#define HELPER_PROTO_VERSION 2
#define HELPER_BUILD_TAG "r4"

#define KERNEL_INDEX_SMC 2
#define SMC_CMD_READ_BYTES 5
#define SMC_CMD_WRITE_BYTES 6
#define SMC_CMD_READ_KEYINFO 9

typedef struct {
    char major, minor, build, reserved[1];
    uint16_t release;
} SMCKeyData_vers_t;

typedef struct {
    uint16_t version, length;
    uint32_t cpuPLimit, gpuPLimit, memPLimit;
} SMCKeyData_pLimitData_t;

typedef struct {
    uint32_t dataSize, dataType;
    char dataAttributes;
} SMCKeyData_keyInfo_t;

typedef struct {
    uint32_t key;
    SMCKeyData_vers_t vers;
    SMCKeyData_pLimitData_t pLimitData;
    SMCKeyData_keyInfo_t keyInfo;
    char result, status, data8;
    uint32_t data32;
    char bytes[32];
} SMCKeyData_t;

typedef enum {
    MODE_STYLE_NONE = 0,
    MODE_STYLE_LOWER_MD, /* F{i}md ui8 */
    MODE_STYLE_UPPER_MD, /* F{i}Md ui8 */
    MODE_STYLE_FS_MASK   /* FS! ui16 bitmask */
} ModeStyle;

typedef struct {
    int index;
    bool valid;
    bool has_min;
    bool has_max;
    uint32_t key_min, key_max, key_ac, key_tg, key_md;
    SMCKeyData_keyInfo_t info_min, info_max, info_ac, info_tg, info_md;
    ModeStyle mode_style;
    float min_rpm;
    float max_rpm;
} FanMeta;

typedef int (*smc_read_hook_t)(uint32_t key, const SMCKeyData_keyInfo_t *info, void *buf);
typedef int (*smc_write_hook_t)(uint32_t key, const SMCKeyData_keyInfo_t *info, const void *buf);

static volatile sig_atomic_t g_running = 1;
static int g_sig_pipe[2] = { -1, -1 };

static io_connect_t g_smc_conn = IO_OBJECT_NULL;
static int g_fan_count = 0;
static FanMeta g_fans[MAX_FANS];
static uint32_t g_key_fs = 0;
static SMCKeyData_keyInfo_t g_info_fs;
static bool g_has_fs = false;
static uint32_t g_key_ftst = 0;
static SMCKeyData_keyInfo_t g_info_ftst;
static bool g_has_ftst = false;
static bool g_ftst_owned_by_vane = false;
static bool g_ftst_clear_pending = false;

static uint32_t g_manual_mask = 0;
static uint32_t g_pending_restore_mask = 0;
static double g_last_heartbeat = 0.0;
static double g_watchdog_sec = 30.0;

static char g_socket_path[256] = "/var/run/com.lilongsky.vane.helper.sock";
static uid_t g_allow_uids[MAX_ALLOW_UIDS];
static int g_allow_uid_count = 0;

static smc_read_hook_t g_test_read_hook = NULL;
static smc_write_hook_t g_test_write_hook = NULL;

static uint32_t str2key(const char *s) {
    return ((uint32_t)(unsigned char)s[0] << 24) |
           ((uint32_t)(unsigned char)s[1] << 16) |
           ((uint32_t)(unsigned char)s[2] << 8) |
           ((uint32_t)(unsigned char)s[3]);
}

static void key2str(uint32_t k, char out[5]) {
    out[0] = (char)((k >> 24) & 0xFF);
    out[1] = (char)((k >> 16) & 0xFF);
    out[2] = (char)((k >> 8) & 0xFF);
    out[3] = (char)(k & 0xFF);
    out[4] = '\0';
}

static double monotonic_sec(void) {
    struct timespec ts;
    clock_gettime(CLOCK_MONOTONIC, &ts);
    return (double)ts.tv_sec + (double)ts.tv_nsec * 1e-9;
}

static void set_nonblocking_cloexec(int fd) {
    int flags = fcntl(fd, F_GETFL, 0);
    if (flags >= 0) {
        (void)fcntl(fd, F_SETFL, flags | O_NONBLOCK);
    }
    int fdflags = fcntl(fd, F_GETFD, 0);
    if (fdflags >= 0) {
        (void)fcntl(fd, F_SETFD, fdflags | FD_CLOEXEC);
    }
}

static kern_return_t smc_call(SMCKeyData_t *in, SMCKeyData_t *out) {
    size_t sz = sizeof(SMCKeyData_t);
    return IOConnectCallStructMethod(g_smc_conn, KERNEL_INDEX_SMC, in, sz, out, &sz);
}

static int smc_get_keyinfo(uint32_t key, SMCKeyData_keyInfo_t *info) {
    SMCKeyData_t in = {0}, out = {0};
    in.key = key;
    in.data8 = SMC_CMD_READ_KEYINFO;
    if (smc_call(&in, &out) != kIOReturnSuccess || out.result != 0) return -1;
    *info = out.keyInfo;
    return 0;
}

static int smc_read_cached(uint32_t key, const SMCKeyData_keyInfo_t *info, void *buf) {
    if (g_test_read_hook) {
        return g_test_read_hook(key, info, buf);
    }
    if (!info || info->dataSize == 0 || info->dataSize > 32) return -1;
    SMCKeyData_t in = {0}, out = {0};
    in.key = key;
    in.keyInfo.dataSize = info->dataSize;
    in.data8 = SMC_CMD_READ_BYTES;
    if (smc_call(&in, &out) != kIOReturnSuccess || out.result != 0) return -1;
    memcpy(buf, out.bytes, info->dataSize);
    return 0;
}

static int smc_write_cached(uint32_t key, const SMCKeyData_keyInfo_t *info, const void *buf) {
    if (g_test_write_hook) {
        return g_test_write_hook(key, info, buf);
    }
    if (!info || info->dataSize == 0 || info->dataSize > 32) return -1;
    SMCKeyData_t in = {0}, out = {0};
    in.key = key;
    in.keyInfo.dataSize = info->dataSize;
    in.data8 = SMC_CMD_WRITE_BYTES;
    memcpy(in.bytes, buf, info->dataSize);
    if (smc_call(&in, &out) != kIOReturnSuccess || out.result != 0) return -1;
    return 0;
}

static bool decode_numeric(const uint8_t *b, const SMCKeyData_keyInfo_t *info, float *out_val) {
    uint32_t k_flt = str2key("flt ");
    uint32_t k_fpe2 = str2key("fpe2");
    uint32_t k_sp78 = str2key("sp78");
    uint32_t k_ui8 = str2key("ui8 ");
    uint32_t k_ui16 = str2key("ui16");

    if (info->dataType == k_flt && info->dataSize == 4) {
        float f = 0.0f;
        memcpy(&f, b, 4);
        if (!isfinite(f)) return false;
        *out_val = f;
        return true;
    }
    if (info->dataType == k_fpe2 && info->dataSize == 2) {
        uint16_t v = ((uint16_t)b[0] << 8) | b[1];
        *out_val = (float)v / 4.0f;
        return true;
    }
    if (info->dataType == k_sp78 && info->dataSize == 2) {
        int16_t v = (int16_t)(((uint16_t)b[0] << 8) | b[1]);
        *out_val = (float)v / 256.0f;
        return true;
    }
    if (info->dataType == k_ui8 && info->dataSize == 1) {
        *out_val = (float)b[0];
        return true;
    }
    if (info->dataType == k_ui16 && info->dataSize == 2) {
        uint16_t v = ((uint16_t)b[0] << 8) | b[1];
        *out_val = (float)v;
        return true;
    }
    return false;
}

static bool encode_rpm(float rpm, const SMCKeyData_keyInfo_t *info, uint8_t out_bytes[32]) {
    memset(out_bytes, 0, 32);
    uint32_t k_flt = str2key("flt ");
    uint32_t k_fpe2 = str2key("fpe2");
    uint32_t k_ui16 = str2key("ui16");

    if (info->dataType == k_flt && info->dataSize == 4) {
        memcpy(out_bytes, &rpm, 4);
        return true;
    }
    if (info->dataType == k_fpe2 && info->dataSize == 2) {
        long scaled = lrintf(rpm * 4.0f);
        if (scaled < 0) scaled = 0;
        if (scaled > 65535) scaled = 65535;
        uint16_t v = (uint16_t)scaled;
        out_bytes[0] = (uint8_t)((v >> 8) & 0xFF);
        out_bytes[1] = (uint8_t)(v & 0xFF);
        return true;
    }
    if (info->dataType == k_ui16 && info->dataSize == 2) {
        long r = lrintf(rpm);
        if (r < 0) r = 0;
        if (r > 65535) r = 65535;
        uint16_t v = (uint16_t)r;
        out_bytes[0] = (uint8_t)((v >> 8) & 0xFF);
        out_bytes[1] = (uint8_t)(v & 0xFF);
        return true;
    }
    return false;
}

static int read_fan_float(uint32_t key, const SMCKeyData_keyInfo_t *info, float *val) {
    uint8_t buf[32] = {0};
    if (smc_read_cached(key, info, buf) != 0) return -1;
    return decode_numeric(buf, info, val) ? 0 : -1;
}

static int read_fan_mode_raw(const FanMeta *f, int *mode_out) {
    uint8_t buf[32] = {0};
    if (f->mode_style == MODE_STYLE_LOWER_MD || f->mode_style == MODE_STYLE_UPPER_MD) {
        if (smc_read_cached(f->key_md, &f->info_md, buf) != 0) return -1;
        *mode_out = (int)buf[0];
        return 0;
    }
    if (f->mode_style == MODE_STYLE_FS_MASK && g_has_fs) {
        if (smc_read_cached(g_key_fs, &g_info_fs, buf) != 0) return -1;
        uint16_t mask = (g_info_fs.dataSize >= 2) ? (((uint16_t)buf[0] << 8) | buf[1]) : buf[0];
        *mode_out = (mask & (1u << f->index)) ? 1 : 0;
        return 0;
    }
    return -1;
}

static int write_fan_mode_raw(const FanMeta *f, bool manual) {
    uint8_t buf[32] = {0};
    if (f->mode_style == MODE_STYLE_LOWER_MD || f->mode_style == MODE_STYLE_UPPER_MD) {
        buf[0] = manual ? 1 : 0;
        return smc_write_cached(f->key_md, &f->info_md, buf);
    }
    if (f->mode_style == MODE_STYLE_FS_MASK && g_has_fs) {
        if (smc_read_cached(g_key_fs, &g_info_fs, buf) != 0) return -1;
        uint16_t mask = (g_info_fs.dataSize >= 2) ? (((uint16_t)buf[0] << 8) | buf[1]) : buf[0];
        if (manual) mask |= (uint16_t)(1u << f->index);
        else mask &= (uint16_t)~(1u << f->index);
        if (g_info_fs.dataSize >= 2) {
            buf[0] = (uint8_t)((mask >> 8) & 0xFF);
            buf[1] = (uint8_t)(mask & 0xFF);
        } else {
            buf[0] = (uint8_t)(mask & 0xFF);
        }
        return smc_write_cached(g_key_fs, &g_info_fs, buf);
    }
    return -1;
}

static bool other_fans_still_owned(int except_idx) {
    uint32_t others = (g_manual_mask | g_pending_restore_mask) & ~(1u << except_idx);
    return others != 0;
}

static bool clear_ftst_if_needed(bool force_clear) {
    if (!g_has_ftst) {
        g_ftst_owned_by_vane = false;
        g_ftst_clear_pending = false;
        return true;
    }
    if (!force_clear && !g_ftst_owned_by_vane && !g_ftst_clear_pending) {
        return true;
    }
    uint8_t zero[32] = {0};
    if (smc_write_cached(g_key_ftst, &g_info_ftst, zero) != 0) {
        g_ftst_clear_pending = true;
        return false;
    }
    for (int attempt = 0; attempt < 3; attempt++) {
        uint8_t rb[32] = {0};
        if (smc_read_cached(g_key_ftst, &g_info_ftst, rb) == 0 && rb[0] == 0) {
            g_ftst_owned_by_vane = false;
            g_ftst_clear_pending = false;
            return true;
        }
        if (attempt < 2) {
            usleep(15000);
        }
    }
    g_ftst_clear_pending = true;
    return false;
}

static int set_fan_mode(const FanMeta *f, bool manual) {
    /* Beta (r3): experimental Ftst unlock writes during SET are disabled;
     * Ftst is read/clear-only during AUTO/startup/shutdown recovery. */
    if (write_fan_mode_raw(f, manual) != 0) {
        return -1;
    }

    bool mode_verified = false;
    for (int attempt = 0; attempt < 3; attempt++) {
        int actual = -1;
        if (read_fan_mode_raw(f, &actual) == 0) {
            if (manual ? (actual == 1) : (actual != 1)) {
                mode_verified = true;
                break;
            }
        }
        if (attempt < 2) {
            usleep(15000);
        }
    }

    if (!mode_verified) {
        return -1;
    }

    if (!manual && !other_fans_still_owned(f->index)) {
        if (!clear_ftst_if_needed(false)) {
            return -1;
        }
    }
    return 0;
}

static int restore_fan_auto(int idx) {
    if (idx < 0 || idx >= g_fan_count) return -1;
    g_pending_restore_mask |= (1u << idx);
    int rc = set_fan_mode(&g_fans[idx], false);
    if (rc == 0) {
        g_manual_mask &= ~(1u << idx);
        g_pending_restore_mask &= ~(1u << idx);
    }
    return rc;
}

static void restore_all_auto(bool force_clear_ftst) {
    if (force_clear_ftst && g_has_ftst) {
        g_ftst_clear_pending = true;
    }
    for (int i = 0; i < g_fan_count; i++) {
        (void)restore_fan_auto(i);
    }
    if (g_manual_mask == 0 && g_pending_restore_mask == 0) {
        (void)clear_ftst_if_needed(force_clear_ftst);
    }
}

static void retry_pending_restores(void) {
    if (g_pending_restore_mask == 0 && !g_ftst_owned_by_vane && !g_ftst_clear_pending) return;
    for (int i = 0; i < g_fan_count; i++) {
        if (g_pending_restore_mask & (1u << i)) {
            (void)restore_fan_auto(i);
        }
    }
    if (g_manual_mask == 0 && g_pending_restore_mask == 0 && (g_ftst_owned_by_vane || g_ftst_clear_pending)) {
        (void)clear_ftst_if_needed(true);
    }
}

static void enforce_watchdog(void) {
    if ((g_manual_mask != 0 || g_pending_restore_mask != 0) &&
        (monotonic_sec() - g_last_heartbeat) > g_watchdog_sec) {
        restore_all_auto(false);
    }
    retry_pending_restores();
}

static bool init_smc_and_fans(void) {
    io_service_t svc = IOServiceGetMatchingService(kIOMainPortDefault, IOServiceMatching("AppleSMC"));
    if (!svc) return false;
    kern_return_t kr = IOServiceOpen(svc, mach_task_self(), 0, &g_smc_conn);
    IOObjectRelease(svc);
    if (kr != kIOReturnSuccess || g_smc_conn == IO_OBJECT_NULL) return false;

    g_key_fs = str2key("FS! ");
    g_has_fs = (smc_get_keyinfo(g_key_fs, &g_info_fs) == 0 &&
                g_info_fs.dataType == str2key("ui16") &&
                g_info_fs.dataSize == 2);

    g_key_ftst = str2key("Ftst");
    g_has_ftst = (smc_get_keyinfo(g_key_ftst, &g_info_ftst) == 0 &&
                  g_info_ftst.dataType == str2key("ui8 ") &&
                  g_info_ftst.dataSize == 1);

    SMCKeyData_keyInfo_t fnum_info = {0};
    uint32_t k_fnum = str2key("FNum");
    g_fan_count = 0;
    if (smc_get_keyinfo(k_fnum, &fnum_info) == 0) {
        float fnum_val = 0.0f;
        if (read_fan_float(k_fnum, &fnum_info, &fnum_val) == 0) {
            int n = (int)lrintf(fnum_val);
            if (n < 0) n = 0;
            if (n > MAX_FANS) n = MAX_FANS;
            g_fan_count = n;
        }
    }

    for (int i = 0; i < g_fan_count; i++) {
        FanMeta *f = &g_fans[i];
        memset(f, 0, sizeof(*f));
        f->index = i;
        char ks[5];
        snprintf(ks, sizeof(ks), "F%dMn", i); f->key_min = str2key(ks);
        snprintf(ks, sizeof(ks), "F%dMx", i); f->key_max = str2key(ks);
        snprintf(ks, sizeof(ks), "F%dAc", i); f->key_ac  = str2key(ks);
        snprintf(ks, sizeof(ks), "F%dTg", i); f->key_tg  = str2key(ks);

        (void)smc_get_keyinfo(f->key_min, &f->info_min);
        (void)smc_get_keyinfo(f->key_max, &f->info_max);
        (void)smc_get_keyinfo(f->key_ac, &f->info_ac);
        (void)smc_get_keyinfo(f->key_tg, &f->info_tg);

        float v_min = 0.0f, v_max = 0.0f;
        if (read_fan_float(f->key_min, &f->info_min, &v_min) == 0 && v_min >= 0.0f && v_min <= 4500.0f) {
            f->min_rpm = v_min;
            f->has_min = true;
        }
        if (read_fan_float(f->key_max, &f->info_max, &v_max) == 0 &&
            v_max >= 100.0f && v_max <= 15000.0f &&
            (!f->has_min || v_max >= f->min_rpm + 100.0f)) {
            f->max_rpm = v_max;
            f->has_max = true;
        }

        snprintf(ks, sizeof(ks), "F%dmd", i);
        uint32_t k_lmd = str2key(ks);
        snprintf(ks, sizeof(ks), "F%dMd", i);
        uint32_t k_umd = str2key(ks);

        if (smc_get_keyinfo(k_lmd, &f->info_md) == 0 &&
            f->info_md.dataType == str2key("ui8 ") &&
            f->info_md.dataSize == 1) {
            f->key_md = k_lmd;
            f->mode_style = MODE_STYLE_LOWER_MD;
        } else if (smc_get_keyinfo(k_umd, &f->info_md) == 0 &&
                   f->info_md.dataType == str2key("ui8 ") &&
                   f->info_md.dataSize == 1) {
            f->key_md = k_umd;
            f->mode_style = MODE_STYLE_UPPER_MD;
        } else if (g_has_fs) {
            f->mode_style = MODE_STYLE_FS_MASK;
        } else {
            f->mode_style = MODE_STYLE_NONE;
        }

        f->valid = f->has_min && f->has_max && f->info_tg.dataSize > 0 && f->mode_style != MODE_STYLE_NONE;
    }

    /* Startup reconciliation: restore Apple automatic mode & clear Ftst if needed */
    restore_all_auto(true);
    return true;
}

static bool is_uid_allowed(uid_t uid) {
    if (uid == 0) return true;
    for (int i = 0; i < g_allow_uid_count; i++) {
        if (g_allow_uids[i] == uid) return true;
    }
    return false;
}

static bool write_reply(int fd, const char *msg, double deadline) {
    size_t len = strlen(msg);
    size_t sent = 0;
    while (sent < len) {
        ssize_t n = send(fd, msg + sent, len - sent, 0);
        if (n > 0) {
            sent += (size_t)n;
            continue;
        }
        if (n < 0 && errno == EINTR) continue;
        if (n < 0 && (errno == EAGAIN || errno == EWOULDBLOCK)) {
            int rem_ms = (int)((deadline - monotonic_sec()) * 1000.0);
            if (rem_ms <= 0) return false;
            struct pollfd pfd = { .fd = fd, .events = POLLOUT };
            int pr = poll(&pfd, 1, rem_ms);
            if (pr <= 0) return false;
            continue;
        }
        return false;
    }
    return true;
}

static bool parse_strict_int(const char *s, int *out_val, const char **rest) {
    if (!s || !*s) return false;
    while (*s == ' ' || *s == '\t') s++;
    if (!isdigit((unsigned char)*s) && *s != '+' && *s != '-') return false;
    errno = 0;
    char *endp = NULL;
    long val = strtol(s, &endp, 10);
    if (errno == ERANGE || endp == s) return false;
    if (val < INT32_MIN || val > INT32_MAX) return false;
    *out_val = (int)val;
    if (rest) *rest = endp;
    return true;
}

static bool parse_strict_double(const char *s, double *out_val) {
    if (!s || !*s) return false;
    while (*s == ' ' || *s == '\t') s++;
    if (*s == '\0') return false;
    errno = 0;
    char *endp = NULL;
    double val = strtod(s, &endp);
    if (errno == ERANGE || endp == s || !isfinite(val)) return false;
    while (*endp == ' ' || *endp == '\t') endp++;
    if (*endp != '\0') return false;
    *out_val = val;
    return true;
}

static bool handle_command(int fd, char *line, double deadline) {
    size_t len = strlen(line);
    while (len > 0 && (line[len - 1] == '\n' || line[len - 1] == '\r' || line[len - 1] == ' ' || line[len - 1] == '\t')) {
        line[--len] = '\0';
    }
    if (len == 0) return true;

    /* Check watchdog before processing any lease renewal command */
    enforce_watchdog();

    char reply[1024];
    if (strcmp(line, "PING") == 0) {
        snprintf(reply, sizeof(reply),
                 "OK VANE_HELPER %d build=%s fans=%d manual_mask=%u watchdog=%.0f\n",
                 HELPER_PROTO_VERSION, HELPER_BUILD_TAG, g_fan_count, g_manual_mask, g_watchdog_sec);
        return write_reply(fd, reply, deadline);
    }

    if (strcmp(line, "INFO") == 0) {
        int off = snprintf(reply, sizeof(reply), "OK INFO fans=%d", g_fan_count);
        for (int i = 0; i < g_fan_count && off < (int)sizeof(reply) - 80; i++) {
            FanMeta *f = &g_fans[i];
            float ac = 0.0f, tg = 0.0f;
            int raw_mode = -1;
            int reported_mode = -1;
            (void)read_fan_float(f->key_ac, &f->info_ac, &ac);
            (void)read_fan_float(f->key_tg, &f->info_tg, &tg);
            if (read_fan_mode_raw(f, &raw_mode) == 0) {
                reported_mode = (raw_mode == 1) ? 1 : 0;
            }
            char ts[5] = "none";
            if (f->info_tg.dataType != 0) key2str(f->info_tg.dataType, ts);
            for (int k = 0; k < 4; k++) if (ts[k] == ' ') ts[k] = '_';
            off += snprintf(reply + off, sizeof(reply) - (size_t)off,
                            " f%d=%.0f:%.0f:%.0f:%.0f:%d:%s",
                            i, f->min_rpm, f->max_rpm, ac, tg, reported_mode, ts);
        }
        snprintf(reply + off, sizeof(reply) - (size_t)off, "\n");
        return write_reply(fd, reply, deadline);
    }

    if (strncmp(line, "SET ", 4) == 0) {
        int idx = -1;
        const char *rest = NULL;
        double req_rpm_d = 0.0;
        if (!parse_strict_int(line + 4, &idx, &rest) ||
            !rest || (*rest != ' ' && *rest != '\t') ||
            !parse_strict_double(rest, &req_rpm_d) ||
            idx < 0 || idx >= g_fan_count) {
            return write_reply(fd, "ERR INVALID_ARGS\n", deadline);
        }
        FanMeta *f = &g_fans[idx];
        if (!f->valid) {
            return write_reply(fd, "ERR FAN_METADATA_INVALID\n", deadline);
        }

        float req_rpm = (float)req_rpm_d;
        float clamped = req_rpm;
        if (f->min_rpm <= 10.0f && req_rpm <= 10.0f) {
            clamped = 0.0f;
        } else {
            if (clamped < f->min_rpm) clamped = f->min_rpm;
            if (clamped > f->max_rpm) clamped = f->max_rpm;
        }
        uint8_t bytes[32];
        if (!encode_rpm(clamped, &f->info_tg, bytes)) {
            return write_reply(fd, "ERR UNSUPPORTED_TARGET_TYPE\n", deadline);
        }

        /* Record restore obligation BEFORE attempting manual mode so ambiguous/partial writes are recovered */
        g_pending_restore_mask |= (1u << idx);
        if (set_fan_mode(f, true) != 0) {
            (void)restore_fan_auto(idx);
            return write_reply(fd, "ERR MODE_WRITE_FAILED\n", deadline);
        }
        if (smc_write_cached(f->key_tg, &f->info_tg, bytes) != 0) {
            (void)restore_fan_auto(idx);
            return write_reply(fd, "ERR TARGET_WRITE_FAILED\n", deadline);
        }
        g_manual_mask |= (1u << idx);
        g_pending_restore_mask &= ~(1u << idx);
        g_last_heartbeat = monotonic_sec();
        snprintf(reply, sizeof(reply), "OK SET %d %.0f\n", idx, clamped);
        return write_reply(fd, reply, deadline);
    }

    if (strncmp(line, "AUTO ", 5) == 0) {
        const char *arg = line + 5;
        while (*arg == ' ' || *arg == '\t') arg++;
        if (strcmp(arg, "ALL") == 0) {
            restore_all_auto(true);
            if (g_pending_restore_mask != 0 || g_ftst_owned_by_vane || g_ftst_clear_pending) {
                return write_reply(fd, "ERR AUTO_WRITE_FAILED\n", deadline);
            }
            return write_reply(fd, "OK AUTO ALL\n", deadline);
        }
        int idx = -1;
        const char *rest = NULL;
        if (!parse_strict_int(arg, &idx, &rest) || (rest && *rest != '\0') || idx < 0 || idx >= g_fan_count) {
            return write_reply(fd, "ERR INVALID_FAN\n", deadline);
        }
        if (restore_fan_auto(idx) != 0) {
            return write_reply(fd, "ERR AUTO_WRITE_FAILED\n", deadline);
        }
        if (!other_fans_still_owned(idx) && (g_ftst_owned_by_vane || g_ftst_clear_pending)) {
            if (!clear_ftst_if_needed(true)) {
                return write_reply(fd, "ERR AUTO_WRITE_FAILED\n", deadline);
            }
        }
        snprintf(reply, sizeof(reply), "OK AUTO %d\n", idx);
        return write_reply(fd, reply, deadline);
    }

    if (strcmp(line, "HEARTBEAT") == 0) {
        g_last_heartbeat = monotonic_sec();
        return write_reply(fd, "OK HEARTBEAT\n", deadline);
    }

    if (strncmp(line, "WATCHDOG ", 9) == 0) {
        double sec = 0.0;
        if (!parse_strict_double(line + 9, &sec) || sec <= 0.0) {
            return write_reply(fd, "ERR INVALID_WATCHDOG\n", deadline);
        }
        if (sec < 10.0) sec = 10.0;
        if (sec > 120.0) sec = 120.0;
        g_watchdog_sec = sec;
        g_last_heartbeat = monotonic_sec();
        snprintf(reply, sizeof(reply), "OK WATCHDOG %.0f\n", g_watchdog_sec);
        return write_reply(fd, reply, deadline);
    }

    return write_reply(fd, "ERR UNKNOWN_CMD\n", deadline);
}

static void handle_client_with_auth_override(int cfd, bool skip_peer_auth) {
    set_nonblocking_cloexec(cfd);
    int one = 1;
    (void)setsockopt(cfd, SOL_SOCKET, SO_NOSIGPIPE, &one, sizeof(one));

    double deadline = monotonic_sec() + CLIENT_DEADLINE_SEC;

    if (!skip_peer_auth) {
        uid_t euid = (uid_t)-1;
        gid_t egid = (gid_t)-1;
        if (getpeereid(cfd, &euid, &egid) != 0 || !is_uid_allowed(euid)) {
            (void)write_reply(cfd, "ERR UNAUTHORIZED\n", deadline);
            close(cfd);
            return;
        }
    }

    char buf[512];
    size_t used = 0;
    struct pollfd pfd = { .fd = cfd, .events = POLLIN };
    for (;;) {
        int rem_ms = (int)((deadline - monotonic_sec()) * 1000.0);
        if (rem_ms <= 0) break;

        int pr = poll(&pfd, 1, rem_ms);
        if (pr < 0) {
            if (errno == EINTR) continue;
            break;
        }
        if (pr == 0) break;

        ssize_t n = recv(cfd, buf + used, sizeof(buf) - 1 - used, 0);
        if (n < 0) {
            if (errno == EINTR || errno == EAGAIN || errno == EWOULDBLOCK) continue;
            break;
        }
        if (n == 0) break;

        used += (size_t)n;
        buf[used] = '\0';

        char *nl = NULL;
        char *cur = buf;
        bool keep_going = true;
        while ((nl = strchr(cur, '\n')) != NULL) {
            *nl = '\0';
            if (!handle_command(cfd, cur, deadline)) {
                keep_going = false;
                break;
            }
            cur = nl + 1;
        }
        if (!keep_going) break;

        size_t rem = strlen(cur);
        if (rem > 0) memmove(buf, cur, rem);
        used = rem;
        if (used >= sizeof(buf) - 1) {
            (void)write_reply(cfd, "ERR LINE_TOO_LONG\n", deadline);
            break;
        }
    }
    close(cfd);
}

static void handle_client(int cfd) {
    handle_client_with_auth_override(cfd, false);
}

static void on_signal(int sig) {
    (void)sig;
    g_running = 0;
    if (g_sig_pipe[1] >= 0) {
        uint8_t byte = 1;
        ssize_t r = write(g_sig_pipe[1], &byte, 1);
        (void)r;
    }
}

/* MARK: - Self-Test Harness (--selftest) */

typedef struct {
    uint8_t md_val[MAX_FANS];
    uint8_t fs_bytes[2];
    uint8_t ftst_val;
    float tg_val[MAX_FANS];
    uint8_t tg_bytes[MAX_FANS][32];
    bool fail_md_write;
    bool fail_md_read;
    bool force_ambiguous_mode3;
    bool fail_ftst_clear;
} MockSMCState;

static MockSMCState g_mock_smc;

static int mock_smc_read(uint32_t key, const SMCKeyData_keyInfo_t *info, void *buf) {
    memset(buf, 0, 32);
    if (g_has_fs && key == g_key_fs) {
        if (g_mock_smc.fail_md_read) return -1;
        memcpy(buf, g_mock_smc.fs_bytes, 2);
        return 0;
    }
    for (int i = 0; i < g_fan_count; i++) {
        if (g_fans[i].key_md != 0 && key == g_fans[i].key_md) {
            if (g_mock_smc.fail_md_read) return -1;
            ((uint8_t *)buf)[0] = g_mock_smc.force_ambiguous_mode3 ? 3 : g_mock_smc.md_val[i];
            return 0;
        }
        if (key == g_fans[i].key_tg || key == g_fans[i].key_ac) {
            if (info && info->dataType == str2key("fpe2")) {
                memcpy(buf, g_mock_smc.tg_bytes[i], 2);
            } else {
                memcpy(buf, &g_mock_smc.tg_val[i], sizeof(float));
            }
            return 0;
        }
    }
    if (key == g_key_ftst) {
        ((uint8_t *)buf)[0] = g_mock_smc.ftst_val;
        return 0;
    }
    return -1;
}

static int mock_smc_write(uint32_t key, const SMCKeyData_keyInfo_t *info, const void *buf) {
    if (g_has_fs && key == g_key_fs) {
        if (g_mock_smc.fail_md_write) return -1;
        memcpy(g_mock_smc.fs_bytes, buf, 2);
        return 0;
    }
    for (int i = 0; i < g_fan_count; i++) {
        if (g_fans[i].key_md != 0 && key == g_fans[i].key_md) {
            if (g_mock_smc.fail_md_write) return -1;
            g_mock_smc.md_val[i] = ((const uint8_t *)buf)[0];
            return 0;
        }
        if (key == g_fans[i].key_tg) {
            if (info && info->dataType == str2key("fpe2")) {
                memcpy(g_mock_smc.tg_bytes[i], buf, 2);
            } else {
                memcpy(&g_mock_smc.tg_val[i], buf, sizeof(float));
            }
            return 0;
        }
    }
    if (key == g_key_ftst) {
        uint8_t val = ((const uint8_t *)buf)[0];
        if (val == 0 && g_mock_smc.fail_ftst_clear) return -1;
        g_mock_smc.ftst_val = val;
        return 0;
    }
    return -1;
}

static void run_cmd_on_pair(const char *cmd, char *out, size_t out_sz) {
    int sv[2];
    assert(socketpair(AF_UNIX, SOCK_STREAM, 0, sv) == 0);
    size_t len = strlen(cmd);
    assert(write(sv[0], cmd, len) == (ssize_t)len);
    shutdown(sv[0], SHUT_WR);
    handle_client_with_auth_override(sv[1], true);
    ssize_t n = read(sv[0], out, out_sz - 1);
    if (n < 0) n = 0;
    out[n] = '\0';
    close(sv[0]);
}

static void init_mock_fans(int count) {
    g_fan_count = count;
    for (int i = 0; i < count; i++) {
        char ks[5];
        memset(&g_fans[i], 0, sizeof(g_fans[i]));
        g_fans[i].index = i;
        g_fans[i].valid = true;
        g_fans[i].has_min = true;
        g_fans[i].has_max = true;
        g_fans[i].min_rpm = 1000.0f;
        g_fans[i].max_rpm = 4900.0f;
        snprintf(ks, sizeof(ks), "F%dmd", i); g_fans[i].key_md = str2key(ks);
        g_fans[i].info_md.dataType = str2key("ui8 ");
        g_fans[i].info_md.dataSize = 1;
        snprintf(ks, sizeof(ks), "F%dTg", i); g_fans[i].key_tg = str2key(ks);
        g_fans[i].info_tg.dataType = str2key("flt ");
        g_fans[i].info_tg.dataSize = 4;
        snprintf(ks, sizeof(ks), "F%dAc", i); g_fans[i].key_ac = str2key(ks);
        g_fans[i].info_ac = g_fans[i].info_tg;
        g_fans[i].mode_style = MODE_STYLE_LOWER_MD;
    }
}

static int run_selftest(void) {
    /* 1. Strict parser checks */
    int iv = -1;
    const char *rest = NULL;
    assert(parse_strict_int("0", &iv, &rest) && iv == 0 && *rest == '\0');
    assert(!parse_strict_int("99999999999999999999", &iv, &rest));
    assert(!parse_strict_int("abc", &iv, &rest));

    double dv = 0.0;
    assert(parse_strict_double(" 1450.5 ", &dv) && fabs(dv - 1450.5) < 1e-6);
    assert(!parse_strict_double("1450abc", &dv));
    assert(!parse_strict_double("NaN", &dv));
    assert(!parse_strict_double("Inf", &dv));

    /* 2. Numeric roundtrips (flt, fpe2, sp78, ui8, ui16) */
    uint8_t enc[32];
    SMCKeyData_keyInfo_t ki = {0};
    float out_f = 0.0f;
    ki.dataType = str2key("flt "); ki.dataSize = 4;
    assert(encode_rpm(1450.0f, &ki, enc) && decode_numeric(enc, &ki, &out_f) && fabsf(out_f - 1450.0f) < 1e-3f);
    ki.dataType = str2key("fpe2"); ki.dataSize = 2;
    assert(encode_rpm(1450.0f, &ki, enc) && decode_numeric(enc, &ki, &out_f) && fabsf(out_f - 1450.0f) < 0.5f);
    ki.dataType = str2key("ui16"); ki.dataSize = 2;
    assert(encode_rpm(2200.0f, &ki, enc) && decode_numeric(enc, &ki, &out_f) && fabsf(out_f - 2200.0f) < 1.0f);
    ki.dataType = str2key("sp78"); ki.dataSize = 2;
    uint8_t sp[2] = { 0x2d, 0x80 };
    assert(decode_numeric(sp, &ki, &out_f) && fabsf(out_f - 45.5f) < 1e-3f);
    ki.dataType = str2key("ui8 "); ki.dataSize = 1;
    uint8_t u8[1] = { 42 };
    assert(decode_numeric(u8, &ki, &out_f) && fabsf(out_f - 42.0f) < 1e-3f);

    /* 3. Mocked SMC state transitions */
    memset(&g_mock_smc, 0, sizeof(g_mock_smc));
    g_test_read_hook = mock_smc_read;
    g_test_write_hook = mock_smc_write;

    g_has_fs = false;
    g_has_ftst = true;
    g_key_ftst = str2key("Ftst");
    g_info_ftst.dataType = str2key("ui8 ");
    g_info_ftst.dataSize = 1;
    g_ftst_owned_by_vane = false;
    g_ftst_clear_pending = false;
    g_manual_mask = 0;
    g_pending_restore_mask = 0;
    g_watchdog_sec = 10.0;
    g_last_heartbeat = monotonic_sec();
    init_mock_fans(2);

    char reply[256];
    run_cmd_on_pair("PING\n", reply, sizeof(reply));
    assert(strncmp(reply, "OK VANE_HELPER 2 build=r4 fans=2", 32) == 0);

    /* INFO reports -1 on mode read failure instead of masking as automatic (0) */
    g_mock_smc.fail_md_read = true;
    run_cmd_on_pair("INFO\n", reply, sizeof(reply));
    assert(strstr(reply, "f0=1000:4900:0:0:-1:flt_") != NULL);
    g_mock_smc.fail_md_read = false;

    /* Reject malformed SET/WATCHDOG */
    run_cmd_on_pair("SET 0 1500abc\n", reply, sizeof(reply));
    assert(strcmp(reply, "ERR INVALID_ARGS\n") == 0);
    run_cmd_on_pair("WATCHDOG NaN\n", reply, sizeof(reply));
    assert(strcmp(reply, "ERR INVALID_WATCHDOG\n") == 0);

    /* fail_md_write: SET fails cleanly, retains pending restore, recovers when write succeeds */
    g_mock_smc.fail_md_write = true;
    run_cmd_on_pair("SET 0 1500\n", reply, sizeof(reply));
    assert(strcmp(reply, "ERR MODE_WRITE_FAILED\n") == 0);
    assert(g_manual_mask == 0 && (g_pending_restore_mask & 1u) != 0);
    g_mock_smc.fail_md_write = false;
    enforce_watchdog();
    assert(g_pending_restore_mask == 0 && g_mock_smc.md_val[0] == 0);

    /* Ambiguous mode 3 readback fails SET, while AUTO accepts mode 3 as non-manual */
    g_mock_smc.force_ambiguous_mode3 = true;
    run_cmd_on_pair("SET 0 1500\n", reply, sizeof(reply));
    assert(strcmp(reply, "ERR MODE_WRITE_FAILED\n") == 0);
    assert(g_manual_mask == 0);
    /* AUTO succeeds when mode readback is 3 (non-manual) */
    run_cmd_on_pair("AUTO 0\n", reply, sizeof(reply));
    assert(strcmp(reply, "OK AUTO 0\n") == 0);
    assert(g_pending_restore_mask == 0);
    g_mock_smc.force_ambiguous_mode3 = false;

    /* Unowned prior Ftst=1 + fail_ftst_clear: AUTO ALL returns ERR and sets g_ftst_clear_pending, then recovers */
    g_mock_smc.ftst_val = 1;
    g_mock_smc.fail_ftst_clear = true;
    g_ftst_owned_by_vane = false;
    run_cmd_on_pair("AUTO ALL\n", reply, sizeof(reply));
    assert(strcmp(reply, "ERR AUTO_WRITE_FAILED\n") == 0);
    assert(g_ftst_clear_pending == true);
    g_mock_smc.fail_ftst_clear = false;
    enforce_watchdog();
    assert(g_ftst_clear_pending == false && g_mock_smc.ftst_val == 0);

    /* Multi-fan: single-fan AUTO 0 must NOT clear Ftst while fan 1 is still manual */
    run_cmd_on_pair("SET 0 1800\n", reply, sizeof(reply));
    assert(strcmp(reply, "OK SET 0 1800\n") == 0);
    run_cmd_on_pair("SET 1 1900\n", reply, sizeof(reply));
    assert(strcmp(reply, "OK SET 1 1900\n") == 0);
    g_ftst_owned_by_vane = true;
    g_mock_smc.ftst_val = 1;
    run_cmd_on_pair("AUTO 0\n", reply, sizeof(reply));
    assert(strcmp(reply, "OK AUTO 0\n") == 0);
    assert(g_manual_mask == 2u && g_mock_smc.ftst_val == 1); /* preserved for fan 1 */
    run_cmd_on_pair("AUTO 1\n", reply, sizeof(reply));
    assert(strcmp(reply, "OK AUTO 1\n") == 0);
    assert(g_manual_mask == 0 && g_mock_smc.ftst_val == 0 && !g_ftst_owned_by_vane);

    /* Watchdog expiry runs BEFORE late HEARTBEAT */
    run_cmd_on_pair("SET 0 2000\n", reply, sizeof(reply));
    assert(g_manual_mask == 1);
    g_last_heartbeat = monotonic_sec() - 20.0;
    run_cmd_on_pair("HEARTBEAT\n", reply, sizeof(reply));
    assert(g_manual_mask == 0 && g_mock_smc.md_val[0] == 0);

    /* Forced Ftst clear armed even when earlier fan restore fails */
    g_mock_smc.ftst_val = 1;
    g_mock_smc.fail_md_write = true;
    g_ftst_owned_by_vane = false;
    g_ftst_clear_pending = false;
    restore_all_auto(true);
    assert(g_ftst_clear_pending == true);
    assert(g_pending_restore_mask == 3u);
    g_mock_smc.fail_md_write = false;
    enforce_watchdog();
    assert(g_pending_restore_mask == 0 && g_ftst_clear_pending == false && g_mock_smc.ftst_val == 0);

    /* Intel FS! ui16 bitmask + fpe2 target encoding/decoding selftest */
    memset(&g_mock_smc, 0, sizeof(g_mock_smc));
    g_has_fs = true;
    g_key_fs = str2key("FS! ");
    g_info_fs.dataType = str2key("ui16");
    g_info_fs.dataSize = 2;
    g_has_ftst = false;
    g_manual_mask = 0;
    g_pending_restore_mask = 0;
    for (int i = 0; i < 2; i++) {
        g_fans[i].key_md = 0;
        g_fans[i].mode_style = MODE_STYLE_FS_MASK;
        g_fans[i].info_tg.dataType = str2key("fpe2");
        g_fans[i].info_tg.dataSize = 2;
        g_fans[i].info_ac = g_fans[i].info_tg;
    }
    run_cmd_on_pair("SET 0 2200\n", reply, sizeof(reply));
    assert(strcmp(reply, "OK SET 0 2200\n") == 0);
    assert(g_mock_smc.fs_bytes[0] == 0x00 && g_mock_smc.fs_bytes[1] == 0x01);
    run_cmd_on_pair("SET 1 2400\n", reply, sizeof(reply));
    assert(strcmp(reply, "OK SET 1 2400\n") == 0);
    assert(g_mock_smc.fs_bytes[0] == 0x00 && g_mock_smc.fs_bytes[1] == 0x03);
    run_cmd_on_pair("INFO\n", reply, sizeof(reply));
    assert(strstr(reply, "f0=1000:4900:2200:2200:1:fpe2") != NULL);
    assert(strstr(reply, "f1=1000:4900:2400:2400:1:fpe2") != NULL);
    run_cmd_on_pair("AUTO 0\n", reply, sizeof(reply));
    assert(strcmp(reply, "OK AUTO 0\n") == 0);
    assert(g_mock_smc.fs_bytes[0] == 0x00 && g_mock_smc.fs_bytes[1] == 0x02);
    run_cmd_on_pair("AUTO 1\n", reply, sizeof(reply));
    assert(strcmp(reply, "OK AUTO 1\n") == 0);
    assert(g_mock_smc.fs_bytes[0] == 0x00 && g_mock_smc.fs_bytes[1] == 0x00);

    /* Non-blocking 250ms client deadline under stalled client */
    int sv[2];
    assert(socketpair(AF_UNIX, SOCK_STREAM, 0, sv) == 0);
    double t0 = monotonic_sec();
    handle_client_with_auth_override(sv[1], true); /* sv[0] sends nothing */
    double elapsed = monotonic_sec() - t0;
    close(sv[0]);
    assert(elapsed >= 0.20 && elapsed < 0.60);

    g_test_read_hook = NULL;
    g_test_write_hook = NULL;
    printf("VANE_HELPER_SELFTEST OK\n");
    return 0;
}

int main(int argc, char **argv) {
    for (int i = 1; i < argc; i++) {
        if (strcmp(argv[i], "--selftest") == 0) {
            return run_selftest();
        }
        if (strcmp(argv[i], "--socket") == 0 && i + 1 < argc) {
            snprintf(g_socket_path, sizeof(g_socket_path), "%s", argv[++i]);
        } else if (strcmp(argv[i], "--allow-uid") == 0 && i + 1 < argc) {
            int parsed_uid = -1;
            const char *rest = NULL;
            if (!parse_strict_int(argv[++i], &parsed_uid, &rest) || (rest && *rest != '\0') || parsed_uid < 0) {
                fprintf(stderr, "vane-smc-helper: invalid --allow-uid argument\n");
                return 1;
            }
            if (g_allow_uid_count < MAX_ALLOW_UIDS) {
                g_allow_uids[g_allow_uid_count++] = (uid_t)parsed_uid;
            }
        }
    }
    if (g_allow_uid_count == 0) {
        fprintf(stderr, "vane-smc-helper: at least one --allow-uid <uid> is required\n");
        return 1;
    }

    if (pipe(g_sig_pipe) == 0) {
        set_nonblocking_cloexec(g_sig_pipe[0]);
        set_nonblocking_cloexec(g_sig_pipe[1]);
    }

    signal(SIGPIPE, SIG_IGN);
    struct sigaction sa = {0};
    sa.sa_handler = on_signal;
    sigemptyset(&sa.sa_mask);
    sigaction(SIGTERM, &sa, NULL);
    sigaction(SIGINT, &sa, NULL);

    if (!init_smc_and_fans()) {
        fprintf(stderr, "vane-smc-helper: failed to open AppleSMC\n");
        return 1;
    }

    int srv = socket(AF_UNIX, SOCK_STREAM, 0);
    if (srv < 0) return 1;
    set_nonblocking_cloexec(srv);

    struct sockaddr_un addr = {0};
    addr.sun_family = AF_UNIX;
    if (strlen(g_socket_path) >= sizeof(addr.sun_path)) {
        close(srv);
        return 1;
    }
    snprintf(addr.sun_path, sizeof(addr.sun_path), "%s", g_socket_path);
    unlink(g_socket_path);

    if (bind(srv, (struct sockaddr *)&addr, sizeof(addr)) != 0) {
        close(srv);
        return 1;
    }
    if (listen(srv, 16) != 0) {
        unlink(g_socket_path);
        close(srv);
        return 1;
    }

    if (g_allow_uid_count == 1) {
        (void)chown(g_socket_path, g_allow_uids[0], 0);
        (void)chmod(g_socket_path, 0600);
    } else {
        (void)chown(g_socket_path, 0, 0);
        (void)chmod(g_socket_path, 0666);
    }
    g_last_heartbeat = monotonic_sec();

    while (g_running) {
        enforce_watchdog();

        struct pollfd pfds[2];
        nfds_t nfds = 1;
        pfds[0].fd = srv;
        pfds[0].events = POLLIN;
        pfds[0].revents = 0;
        if (g_sig_pipe[0] >= 0) {
            pfds[1].fd = g_sig_pipe[0];
            pfds[1].events = POLLIN;
            pfds[1].revents = 0;
            nfds = 2;
        }

        int pr = poll(pfds, nfds, 1000);
        enforce_watchdog();

        if (!g_running) break;
        if (pr > 0 && (pfds[0].revents & POLLIN)) {
            for (;;) {
                int cfd = accept(srv, NULL, NULL);
                if (cfd < 0) {
                    if (errno == EINTR) continue;
                    break;
                }
                enforce_watchdog();
                handle_client(cfd);
            }
        }
    }

    restore_all_auto(true);
    close(srv);
    unlink(g_socket_path);
    if (g_sig_pipe[0] >= 0) close(g_sig_pipe[0]);
    if (g_sig_pipe[1] >= 0) close(g_sig_pipe[1]);
    if (g_smc_conn != IO_OBJECT_NULL) {
        IOServiceClose(g_smc_conn);
    }
    return 0;
}
