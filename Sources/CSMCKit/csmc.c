#include "csmc.h"

#include <CoreFoundation/CoreFoundation.h>
#include <IOKit/IOKitLib.h>
#include <IOKit/hidsystem/IOHIDEventSystemClient.h>
#include <IOKit/hidsystem/IOHIDServiceClient.h>
#include <IOKit/ps/IOPSKeys.h>
#include <IOKit/ps/IOPowerSources.h>
#include <ctype.h>
#include <mach/mach.h>
#include <mach/task_info.h>
#include <math.h>
#include <stdbool.h>
#include <stdint.h>
#include <stdio.h>
#include <stdlib.h>
#include <string.h>
#include <sys/sysctl.h>

#define KERNEL_INDEX_SMC 2
#define SMC_CMD_READ_BYTES 5
#define SMC_CMD_READ_INDEX 8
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

/* Private IOKit HID Event System declarations for thermal fallback when SMC is absent */
typedef void *VaneIOHIDEventRef;

extern IOHIDEventSystemClientRef IOHIDEventSystemClientCreate(CFAllocatorRef allocator);
extern int IOHIDEventSystemClientSetMatching(IOHIDEventSystemClientRef client, CFDictionaryRef match);
extern VaneIOHIDEventRef IOHIDServiceClientCopyEvent(IOHIDServiceClientRef service, int64_t type, int32_t options, int64_t timeout);
extern double IOHIDEventGetFloatValue(VaneIOHIDEventRef event, int32_t field);

#define VANE_HID_EVENT_TYPE_TEMPERATURE 15
#define VANE_HID_EVENT_FIELD_TEMP_LEVEL (VANE_HID_EVENT_TYPE_TEMPERATURE << 16)

typedef enum {
    MODE_STYLE_NONE = 0,
    MODE_STYLE_LOWER_MD,
    MODE_STYLE_UPPER_MD,
    MODE_STYLE_FS_MASK
} csmc_mode_style_t;

typedef struct {
    int32_t index;
    uint32_t key_min;
    uint32_t key_max;
    uint32_t key_ac;
    uint32_t key_tg;
    uint32_t key_md;
    SMCKeyData_keyInfo_t info_min;
    SMCKeyData_keyInfo_t info_max;
    SMCKeyData_keyInfo_t info_ac;
    SMCKeyData_keyInfo_t info_tg;
    SMCKeyData_keyInfo_t info_md;
    csmc_mode_style_t mode_style;
    bool has_min_rpm;
    bool has_max_rpm;
    double cached_min_rpm;
    double cached_max_rpm;
} csmc_cached_fan_t;

typedef struct {
    uint32_t key;
    char key_str[CSMC_MAX_KEY_LEN];
    SMCKeyData_keyInfo_t info;
} csmc_cached_sensor_t;

struct csmc_context {
    io_connect_t conn;
    bool smc_available;
    csmc_hardware_info_t hw_info;

    io_service_t power_source_svc;
    IOHIDEventSystemClientRef hid_client;
    CFArrayRef hid_services;

    int32_t fan_count;
    csmc_cached_fan_t fans[CSMC_MAX_FANS];
    bool has_fs;
    uint32_t key_fs;
    SMCKeyData_keyInfo_t info_fs;

    int32_t sensor_count;
    csmc_cached_sensor_t sensors[CSMC_MAX_SENSORS];
};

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

static kern_return_t smc_call(io_connect_t conn, SMCKeyData_t *in, SMCKeyData_t *out) {
    size_t sz = sizeof(SMCKeyData_t);
    return IOConnectCallStructMethod(conn, KERNEL_INDEX_SMC, in, sz, out, &sz);
}

static int smc_get_keyinfo(io_connect_t conn, uint32_t key, SMCKeyData_keyInfo_t *info) {
    SMCKeyData_t in;
    SMCKeyData_t out;
    memset(&in, 0, sizeof(in));
    memset(&out, 0, sizeof(out));
    in.key = key;
    in.data8 = SMC_CMD_READ_KEYINFO;
    if (smc_call(conn, &in, &out) != kIOReturnSuccess || out.result != 0) {
        return -1;
    }
    *info = out.keyInfo;
    return 0;
}

static int smc_read_cached(io_connect_t conn, uint32_t key, const SMCKeyData_keyInfo_t *info, uint8_t buf[32]) {
    if (!info || info->dataSize == 0 || info->dataSize > 32) {
        return -1;
    }
    SMCKeyData_t in;
    SMCKeyData_t out;
    memset(&in, 0, sizeof(in));
    memset(&out, 0, sizeof(out));
    in.key = key;
    in.keyInfo.dataSize = info->dataSize;
    in.data8 = SMC_CMD_READ_BYTES;
    if (smc_call(conn, &in, &out) != kIOReturnSuccess || out.result != 0) {
        return -1;
    }
    memcpy(buf, out.bytes, info->dataSize);
    return 0;
}

static bool is_supported_numeric_info(const SMCKeyData_keyInfo_t *info) {
    if (!info) return false;
    uint32_t dt = info->dataType;
    uint32_t sz = info->dataSize;
    if (dt == str2key("flt ") && sz == 4) return true;
    if (dt == str2key("sp78") && sz == 2) return true;
    if (dt == str2key("fpe2") && sz == 2) return true;
    if (dt == str2key("ui8 ") && sz == 1) return true;
    if (dt == str2key("ui16") && sz == 2) return true;
    return false;
}

static bool decode_numeric(const uint8_t *b, const SMCKeyData_keyInfo_t *info, double *out_val) {
    if (!b || !info || !out_val) return false;
    uint32_t dt = info->dataType;
    uint32_t sz = info->dataSize;

    if (dt == str2key("flt ") && sz == 4) {
        float f = 0.0f;
        memcpy(&f, b, sizeof(float));
        if (!isfinite(f)) return false;
        *out_val = (double)f;
        return true;
    }
    if (dt == str2key("sp78") && sz == 2) {
        int16_t v = (int16_t)(((uint16_t)b[0] << 8) | b[1]);
        *out_val = (double)v / 256.0;
        return true;
    }
    if (dt == str2key("fpe2") && sz == 2) {
        uint16_t v = ((uint16_t)b[0] << 8) | b[1];
        *out_val = (double)v / 4.0;
        return true;
    }
    if (dt == str2key("ui8 ") && sz == 1) {
        *out_val = (double)b[0];
        return true;
    }
    if (dt == str2key("ui16") && sz == 2) {
        uint16_t v = ((uint16_t)b[0] << 8) | b[1];
        *out_val = (double)v;
        return true;
    }
    return false;
}

static int read_numeric_cached(io_connect_t conn, uint32_t key, const SMCKeyData_keyInfo_t *info, double *out_val) {
    uint8_t buf[32] = {0};
    if (smc_read_cached(conn, key, info, buf) != 0) {
        return -1;
    }
    return decode_numeric(buf, info, out_val) ? 0 : -1;
}

static void read_sysctl_str(const char *name, char *dst, size_t dst_size) {
    if (!dst || dst_size == 0) return;
    dst[0] = '\0';
    size_t len = dst_size;
    if (sysctlbyname(name, dst, &len, NULL, 0) != 0) {
        dst[0] = '\0';
    } else {
        dst[dst_size - 1] = '\0';
    }
}

static int32_t read_sysctl_i32(const char *name, int32_t fallback) {
    int32_t val = fallback;
    size_t len = sizeof(val);
    if (sysctlbyname(name, &val, &len, NULL, 0) != 0) {
        return fallback;
    }
    return val;
}

static void read_ioreg_product_name(char *dst, size_t dst_size) {
    if (!dst || dst_size == 0) return;
    dst[0] = '\0';
    io_service_t pe = IOServiceGetMatchingService(kIOMainPortDefault, IOServiceMatching("IOPlatformExpertDevice"));
    if (!pe) return;
    CFTypeRef prop = IORegistryEntryCreateCFProperty(pe, CFSTR("product-name"), kCFAllocatorDefault, 0);
    if (prop) {
        if (CFGetTypeID(prop) == CFDataGetTypeID()) {
            CFDataRef data = (CFDataRef)prop;
            CFIndex len = CFDataGetLength(data);
            if (len > 0) {
                size_t copy_len = (size_t)len < (dst_size - 1) ? (size_t)len : (dst_size - 1);
                memcpy(dst, CFDataGetBytePtr(data), copy_len);
                dst[copy_len] = '\0';
            }
        } else if (CFGetTypeID(prop) == CFStringGetTypeID()) {
            CFStringGetCString((CFStringRef)prop, dst, (CFIndex)dst_size, kCFStringEncodingUTF8);
        }
        CFRelease(prop);
    }
    IOObjectRelease(pe);
}

static bool detect_battery_hardware_present(io_service_t cached_pmp) {
    io_service_t pmp = cached_pmp;
    bool release_pmp = false;
    if (pmp == IO_OBJECT_NULL) {
        pmp = IOServiceGetMatchingService(kIOMainPortDefault, IOServiceMatching("IOPMPowerSource"));
        release_pmp = true;
    }
    if (pmp != IO_OBJECT_NULL) {
        bool installed = false;
        CFTypeRef prop = IORegistryEntryCreateCFProperty(pmp, CFSTR("BatteryInstalled"), kCFAllocatorDefault, 0);
        if (prop) {
            if (CFGetTypeID(prop) == CFBooleanGetTypeID()) {
                installed = CFBooleanGetValue((CFBooleanRef)prop);
            }
            CFRelease(prop);
        }
        if (release_pmp) IOObjectRelease(pmp);
        return installed;
    }
    return false;
}

static bool model_starts_with(const char *model, const char *prefix) {
    return strncmp(model, prefix, strlen(prefix)) == 0;
}

static bool detect_is_laptop(const char *model, bool has_battery) {
    if (has_battery) return true;
    if (model_starts_with(model, "MacBook")) return true;
    return false;
}

static bool matches_thermal_key(const char *k) {
    if (!k || strlen(k) != 4 || k[0] != 'T') return false;

    /* Apple Silicon P-core / E-core / GPU / PMU / SSD / Battery / Skin */
    if (k[1] == 'p') return true; /* Tp* */
    if (k[1] == 'e') return true; /* Te* */
    if (k[1] == 'g') return true; /* Tg* */
    if (k[1] == 'P' && k[2] == 'D') return true; /* TPD*, TPDX */
    if (k[1] == 'P' && (k[2] == 'M' || k[2] == 'S')) return true; /* TPMP, TPSD, TPSP */
    if (k[1] == 'H' && k[2] == '0') return true; /* TH0* */
    if (k[1] == 'B' && k[3] == 'T') return true; /* TB*T */
    if (k[1] == 's' && k[3] == 'P') return true; /* Ts*P */

    /* Virtual / SoC / Skin / Ambient / Wi-Fi */
    if (strcmp(k, "TVDC") == 0 || strcmp(k, "TVDP") == 0 ||
        strcmp(k, "TVDG") == 0 || strcmp(k, "TVS0") == 0 ||
        strcmp(k, "TA0P") == 0 || strcmp(k, "TW0P") == 0) {
        return true;
    }

    /* Intel & legacy CPU/GPU/NAND/Memory */
    if (k[1] == 'c' || k[1] == 'C') return true; /* Tc*, TC* */
    if (k[1] == 'G') return true; /* TG* */
    if (k[1] == 'M' && (k[2] == '0' || k[2] == 'V')) return true; /* TM0P, TMVR */
    if (k[1] == 'N' && k[2] == '0') return true; /* TN0* */

    return false;
}

static void init_fans(csmc_context_t *ctx) {
    ctx->fan_count = 0;
    ctx->key_fs = str2key("FS! ");
    ctx->has_fs = (smc_get_keyinfo(ctx->conn, ctx->key_fs, &ctx->info_fs) == 0 &&
                   ctx->info_fs.dataType == str2key("ui16") &&
                   ctx->info_fs.dataSize == 2);

    uint32_t k_fnum = str2key("FNum");
    SMCKeyData_keyInfo_t fnum_info;
    memset(&fnum_info, 0, sizeof(fnum_info));
    if (smc_get_keyinfo(ctx->conn, k_fnum, &fnum_info) == 0) {
        double val = 0.0;
        if (read_numeric_cached(ctx->conn, k_fnum, &fnum_info, &val) == 0) {
            int32_t n = (int32_t)llround(val);
            if (n < 0) n = 0;
            if (n > CSMC_MAX_FANS) n = CSMC_MAX_FANS;
            ctx->fan_count = n;
        }
    }

    for (int32_t i = 0; i < ctx->fan_count; i++) {
        csmc_cached_fan_t *f = &ctx->fans[i];
        memset(f, 0, sizeof(*f));
        f->index = i;

        char ks[5];
        snprintf(ks, sizeof(ks), "F%dMn", i); f->key_min = str2key(ks);
        snprintf(ks, sizeof(ks), "F%dMx", i); f->key_max = str2key(ks);
        snprintf(ks, sizeof(ks), "F%dAc", i); f->key_ac  = str2key(ks);
        snprintf(ks, sizeof(ks), "F%dTg", i); f->key_tg  = str2key(ks);

        (void)smc_get_keyinfo(ctx->conn, f->key_min, &f->info_min);
        (void)smc_get_keyinfo(ctx->conn, f->key_max, &f->info_max);
        (void)smc_get_keyinfo(ctx->conn, f->key_ac, &f->info_ac);
        (void)smc_get_keyinfo(ctx->conn, f->key_tg, &f->info_tg);

        double vmin = 0.0, vmax = 0.0;
        if (read_numeric_cached(ctx->conn, f->key_min, &f->info_min, &vmin) == 0 &&
            isfinite(vmin) && vmin >= 0.0 && vmin <= 4500.0) {
            f->cached_min_rpm = vmin;
            f->has_min_rpm = true;
        }
        if (read_numeric_cached(ctx->conn, f->key_max, &f->info_max, &vmax) == 0 &&
            isfinite(vmax) && vmax >= 100.0 && vmax <= 15000.0 &&
            (!f->has_min_rpm || vmax >= f->cached_min_rpm + 100.0)) {
            f->cached_max_rpm = vmax;
            f->has_max_rpm = true;
        } else {
            f->cached_max_rpm = 6000.0;
        }

        snprintf(ks, sizeof(ks), "F%dmd", i);
        uint32_t k_lmd = str2key(ks);
        snprintf(ks, sizeof(ks), "F%dMd", i);
        uint32_t k_umd = str2key(ks);

        if (smc_get_keyinfo(ctx->conn, k_lmd, &f->info_md) == 0 &&
            f->info_md.dataType == str2key("ui8 ") &&
            f->info_md.dataSize == 1) {
            f->key_md = k_lmd;
            f->mode_style = MODE_STYLE_LOWER_MD;
        } else if (smc_get_keyinfo(ctx->conn, k_umd, &f->info_md) == 0 &&
                   f->info_md.dataType == str2key("ui8 ") &&
                   f->info_md.dataSize == 1) {
            f->key_md = k_umd;
            f->mode_style = MODE_STYLE_UPPER_MD;
        } else if (ctx->has_fs) {
            f->mode_style = MODE_STYLE_FS_MASK;
        } else {
            f->mode_style = MODE_STYLE_NONE;
        }
    }
}

static void init_thermal_sensors(csmc_context_t *ctx) {
    ctx->sensor_count = 0;
    uint32_t k_num = str2key("#KEY");
    SMCKeyData_keyInfo_t num_info;
    memset(&num_info, 0, sizeof(num_info));
    if (smc_get_keyinfo(ctx->conn, k_num, &num_info) != 0) {
        return;
    }

    uint8_t buf[32] = {0};
    if (smc_read_cached(ctx->conn, k_num, &num_info, buf) != 0 || num_info.dataSize < 4) {
        return;
    }
    uint32_t total = ((uint32_t)buf[0] << 24) |
                     ((uint32_t)buf[1] << 16) |
                     ((uint32_t)buf[2] << 8) |
                     ((uint32_t)buf[3]);
    if (total > 8192) total = 8192;

    for (uint32_t i = 0; i < total && ctx->sensor_count < CSMC_MAX_SENSORS; i++) {
        SMCKeyData_t in;
        SMCKeyData_t out;
        memset(&in, 0, sizeof(in));
        memset(&out, 0, sizeof(out));
        in.data8 = SMC_CMD_READ_INDEX;
        in.data32 = i;
        if (smc_call(ctx->conn, &in, &out) != kIOReturnSuccess || out.result != 0) {
            continue;
        }

        char ks[5];
        key2str(out.key, ks);
        if (!matches_thermal_key(ks)) {
            continue;
        }

        SMCKeyData_keyInfo_t ki;
        memset(&ki, 0, sizeof(ki));
        if (smc_get_keyinfo(ctx->conn, out.key, &ki) != 0 || !is_supported_numeric_info(&ki)) {
            continue;
        }

        double initial_val = 0.0;
        if (read_numeric_cached(ctx->conn, out.key, &ki, &initial_val) != 0) {
            continue;
        }
        /* Filter out unpopulated placeholder channels (0.00 C) or invalid bounds */
        if (!isfinite(initial_val) || initial_val <= 0.5 || initial_val >= 145.0) {
            continue;
        }

        csmc_cached_sensor_t *slot = &ctx->sensors[ctx->sensor_count++];
        slot->key = out.key;
        memcpy(slot->key_str, ks, 5);
        slot->info = ki;
    }
}

static int read_fan_mode_cached(const csmc_context_t *ctx, const csmc_cached_fan_t *f) {
    uint8_t buf[32] = {0};
    if (f->mode_style == MODE_STYLE_LOWER_MD || f->mode_style == MODE_STYLE_UPPER_MD) {
        if (smc_read_cached(ctx->conn, f->key_md, &f->info_md, buf) != 0) {
            return 0;
        }
        return (buf[0] == 1) ? 1 : 0;
    }
    if (f->mode_style == MODE_STYLE_FS_MASK && ctx->has_fs) {
        if (smc_read_cached(ctx->conn, ctx->key_fs, &ctx->info_fs, buf) != 0) {
            return 0;
        }
        uint16_t mask = (ctx->info_fs.dataSize >= 2) ? (((uint16_t)buf[0] << 8) | buf[1]) : buf[0];
        return (mask & (1u << f->index)) ? 1 : 0;
    }
    return 0;
}

static void ensure_hid_client_cached(csmc_context_t *ctx) {
    if (!ctx || ctx->hid_client != NULL) return;

    IOHIDEventSystemClientRef client = IOHIDEventSystemClientCreate(kCFAllocatorDefault);
    if (!client) return;

    int page = 0xff00;
    int usage = 5;
    CFNumberRef p_num = CFNumberCreate(kCFAllocatorDefault, kCFNumberIntType, &page);
    CFNumberRef u_num = CFNumberCreate(kCFAllocatorDefault, kCFNumberIntType, &usage);
    if (!p_num || !u_num) {
        if (p_num) CFRelease(p_num);
        if (u_num) CFRelease(u_num);
        CFRelease(client);
        return;
    }

    const void *keys[2] = { CFSTR("PrimaryUsagePage"), CFSTR("PrimaryUsage") };
    const void *vals[2] = { p_num, u_num };
    CFDictionaryRef match = CFDictionaryCreate(
        kCFAllocatorDefault,
        keys,
        vals,
        2,
        &kCFTypeDictionaryKeyCallBacks,
        &kCFTypeDictionaryValueCallBacks
    );

    if (match) {
        IOHIDEventSystemClientSetMatching(client, match);
        ctx->hid_services = IOHIDEventSystemClientCopyServices(client);
        CFRelease(match);
    }

    CFRelease(p_num);
    CFRelease(u_num);
    ctx->hid_client = client;
}

static void sample_hid_fallback(csmc_context_t *ctx, csmc_sample_t *out_sample) {
    CFArrayRef svcs = NULL;
    IOHIDEventSystemClientRef temp_client = NULL;

    if (ctx) {
        ensure_hid_client_cached(ctx);
        svcs = ctx->hid_services;
    } else {
        temp_client = IOHIDEventSystemClientCreate(kCFAllocatorDefault);
        if (temp_client) {
            int page = 0xff00;
            int usage = 5;
            CFNumberRef p_num = CFNumberCreate(kCFAllocatorDefault, kCFNumberIntType, &page);
            CFNumberRef u_num = CFNumberCreate(kCFAllocatorDefault, kCFNumberIntType, &usage);
            if (p_num && u_num) {
                const void *keys[2] = { CFSTR("PrimaryUsagePage"), CFSTR("PrimaryUsage") };
                const void *vals[2] = { p_num, u_num };
                CFDictionaryRef match = CFDictionaryCreate(
                    kCFAllocatorDefault,
                    keys,
                    vals,
                    2,
                    &kCFTypeDictionaryKeyCallBacks,
                    &kCFTypeDictionaryValueCallBacks
                );
                if (match) {
                    IOHIDEventSystemClientSetMatching(temp_client, match);
                    svcs = IOHIDEventSystemClientCopyServices(temp_client);
                    CFRelease(match);
                }
            }
            if (p_num) CFRelease(p_num);
            if (u_num) CFRelease(u_num);
        }
    }

    if (svcs) {
        CFIndex count = CFArrayGetCount(svcs);
        for (CFIndex i = 0; i < count && out_sample->sensor_count < CSMC_MAX_SENSORS; i++) {
            IOHIDServiceClientRef svc = (IOHIDServiceClientRef)CFArrayGetValueAtIndex(svcs, i);
            if (!svc) continue;
            VaneIOHIDEventRef ev = IOHIDServiceClientCopyEvent(svc, VANE_HID_EVENT_TYPE_TEMPERATURE, 0, 0);
            if (!ev) continue;

            double val = IOHIDEventGetFloatValue(ev, VANE_HID_EVENT_FIELD_TEMP_LEVEL);
            CFRelease(ev);

            if (!isfinite(val) || val <= 0.5 || val >= 145.0) {
                continue;
            }

            csmc_sensor_sample_t *s = &out_sample->sensors[out_sample->sensor_count++];
            snprintf(s->key, CSMC_MAX_KEY_LEN, "HID%02ld", (long)out_sample->sensor_count);

            CFTypeRef prod = IOHIDServiceClientCopyProperty(svc, CFSTR("Product"));
            if (prod) {
                if (CFGetTypeID(prod) == CFStringGetTypeID()) {
                    if (!CFStringGetCString((CFStringRef)prod, s->label, CSMC_MAX_LABEL_LEN, kCFStringEncodingUTF8)) {
                        snprintf(s->label, CSMC_MAX_LABEL_LEN, "HID Sensor %d", out_sample->sensor_count);
                    }
                } else {
                    snprintf(s->label, CSMC_MAX_LABEL_LEN, "HID Sensor %d", out_sample->sensor_count);
                }
                CFRelease(prod);
            } else {
                snprintf(s->label, CSMC_MAX_LABEL_LEN, "HID Sensor %d", out_sample->sensor_count);
            }

            s->celsius = val;
            s->source = CSMC_SOURCE_HID;
            s->valid = true;
        }
    }

    if (!ctx) {
        if (svcs) CFRelease(svcs);
        if (temp_client) CFRelease(temp_client);
    }
}

csmc_context_t *csmc_open(void) {
    csmc_context_t *ctx = (csmc_context_t *)calloc(1, sizeof(csmc_context_t));
    if (!ctx) return NULL;

    ctx->power_source_svc = IOServiceGetMatchingService(kIOMainPortDefault, IOServiceMatching("IOPMPowerSource"));

    read_sysctl_str("hw.model", ctx->hw_info.model_identifier, sizeof(ctx->hw_info.model_identifier));
    read_sysctl_str("hw.machine", ctx->hw_info.machine_name, sizeof(ctx->hw_info.machine_name));
    read_sysctl_str("machdep.cpu.brand_string", ctx->hw_info.chip_name, sizeof(ctx->hw_info.chip_name));
    if (ctx->hw_info.chip_name[0] == '\0') {
        read_ioreg_product_name(ctx->hw_info.chip_name, sizeof(ctx->hw_info.chip_name));
    }

    if (strcmp(ctx->hw_info.machine_name, "arm64") == 0) {
        ctx->hw_info.architecture = CSMC_ARCH_APPLE_SILICON;
    } else if (strcmp(ctx->hw_info.machine_name, "x86_64") == 0) {
        ctx->hw_info.architecture = CSMC_ARCH_INTEL;
    } else {
        ctx->hw_info.architecture = CSMC_ARCH_UNKNOWN;
    }

    int32_t cores = read_sysctl_i32("hw.physicalcpu", 0);
    if (cores <= 0) cores = read_sysctl_i32("hw.ncpu", 1);
    ctx->hw_info.core_count = cores;

    ctx->hw_info.has_battery = detect_battery_hardware_present(ctx->power_source_svc);
    ctx->hw_info.is_laptop = detect_is_laptop(ctx->hw_info.model_identifier, ctx->hw_info.has_battery);

    io_service_t svc = IOServiceGetMatchingService(kIOMainPortDefault, IOServiceMatching("AppleSMC"));
    if (svc != IO_OBJECT_NULL) {
        kern_return_t kr = IOServiceOpen(svc, mach_task_self(), 0, &ctx->conn);
        IOObjectRelease(svc);
        if (kr == kIOReturnSuccess && ctx->conn != IO_OBJECT_NULL) {
            ctx->smc_available = true;
            init_fans(ctx);
            init_thermal_sensors(ctx);
        } else {
            ctx->conn = IO_OBJECT_NULL;
            ctx->smc_available = false;
        }
    }

    ctx->hw_info.smc_available = ctx->smc_available;
    ctx->hw_info.fan_count = ctx->fan_count;
    return ctx;
}

void csmc_close(csmc_context_t *ctx) {
    if (!ctx) return;
    if (ctx->conn != IO_OBJECT_NULL) {
        IOServiceClose(ctx->conn);
        ctx->conn = IO_OBJECT_NULL;
    }
    if (ctx->power_source_svc != IO_OBJECT_NULL) {
        IOObjectRelease(ctx->power_source_svc);
        ctx->power_source_svc = IO_OBJECT_NULL;
    }
    if (ctx->hid_services != NULL) {
        CFRelease(ctx->hid_services);
        ctx->hid_services = NULL;
    }
    if (ctx->hid_client != NULL) {
        CFRelease(ctx->hid_client);
        ctx->hid_client = NULL;
    }
    free(ctx);
}

bool csmc_get_hardware_info(const csmc_context_t *ctx, csmc_hardware_info_t *out_info) {
    if (!ctx || !out_info) return false;
    *out_info = ctx->hw_info;
    return true;
}

static bool read_power_state_internal(io_service_t cached_pmp, csmc_power_state_t *out_power) {
    if (!out_power) return false;
    memset(out_power, 0, sizeof(*out_power));
    out_power->source = CSMC_POWER_UNKNOWN;

    bool ext_known = false;
    bool ext_connected = false;
    bool has_battery = false;

    io_service_t pmp = cached_pmp;
    bool release_pmp = false;
    if (pmp == IO_OBJECT_NULL) {
        pmp = IOServiceGetMatchingService(kIOMainPortDefault, IOServiceMatching("IOPMPowerSource"));
        release_pmp = true;
    }

    if (pmp != IO_OBJECT_NULL) {
        CFTypeRef ext = IORegistryEntryCreateCFProperty(pmp, CFSTR("ExternalConnected"), kCFAllocatorDefault, 0);
        if (ext) {
            if (CFGetTypeID(ext) == CFBooleanGetTypeID()) {
                ext_connected = CFBooleanGetValue((CFBooleanRef)ext);
                ext_known = true;
            }
            CFRelease(ext);
        }

        CFTypeRef bat = IORegistryEntryCreateCFProperty(pmp, CFSTR("BatteryInstalled"), kCFAllocatorDefault, 0);
        if (bat) {
            if (CFGetTypeID(bat) == CFBooleanGetTypeID()) {
                has_battery = CFBooleanGetValue((CFBooleanRef)bat);
            }
            CFRelease(bat);
        }

        CFTypeRef lpm = IORegistryEntryCreateCFProperty(pmp, CFSTR("LowPowerMode"), kCFAllocatorDefault, 0);
        if (lpm) {
            if (CFGetTypeID(lpm) == CFBooleanGetTypeID()) {
                out_power->low_power_mode = CFBooleanGetValue((CFBooleanRef)lpm);
            }
            CFRelease(lpm);
        }

        if (release_pmp) IOObjectRelease(pmp);
    }

    if (!ext_known) {
        CFTypeRef ps_info = IOPSCopyPowerSourcesInfo();
        if (ps_info) {
            CFStringRef ptype = IOPSGetProvidingPowerSourceType(ps_info);
            if (ptype) {
                if (CFStringCompare(ptype, CFSTR("AC Power"), 0) == kCFCompareEqualTo) {
                    ext_connected = true;
                    ext_known = true;
                } else if (CFStringCompare(ptype, CFSTR("Battery Power"), 0) == kCFCompareEqualTo) {
                    ext_connected = false;
                    ext_known = true;
                    has_battery = true;
                }
            }
            CFArrayRef ps_list = IOPSCopyPowerSourcesList(ps_info);
            if (ps_list) {
                if (CFArrayGetCount(ps_list) > 0) {
                    has_battery = true;
                }
                CFRelease(ps_list);
            }
            CFRelease(ps_info);
        }
    }

    out_power->has_battery = has_battery;
    out_power->external_connected = ext_connected;
    if (ext_known) {
        out_power->source = ext_connected ? CSMC_POWER_AC : CSMC_POWER_BATTERY;
    } else if (!has_battery) {
        out_power->source = CSMC_POWER_AC;
        out_power->external_connected = true;
    }
    return true;
}

bool csmc_read_power_state(csmc_power_state_t *out_power) {
    return read_power_state_internal(IO_OBJECT_NULL, out_power);
}

bool csmc_sample(csmc_context_t *ctx, csmc_sample_t *out_sample) {
    if (!out_sample) return false;
    memset(out_sample, 0, sizeof(*out_sample));
    (void)read_power_state_internal(ctx ? ctx->power_source_svc : IO_OBJECT_NULL, &out_sample->power);

    if (!ctx || !ctx->smc_available || ctx->conn == IO_OBJECT_NULL) {
        out_sample->smc_connected = false;
        sample_hid_fallback(ctx, out_sample);
        return out_sample->sensor_count > 0;
    }

    out_sample->smc_connected = true;
    out_sample->fan_count = ctx->fan_count;

    for (int32_t i = 0; i < ctx->fan_count; i++) {
        const csmc_cached_fan_t *cf = &ctx->fans[i];
        csmc_fan_sample_t *df = &out_sample->fans[i];
        df->index = cf->index;
        df->has_min_max = cf->has_min_rpm && cf->has_max_rpm;
        df->min_rpm = cf->has_min_rpm ? cf->cached_min_rpm : 0.0;
        df->max_rpm = cf->cached_max_rpm;

        double ac = 0.0;
        double tg = 0.0;
        bool ac_ok = (read_numeric_cached(ctx->conn, cf->key_ac, &cf->info_ac, &ac) == 0);
        bool tg_ok = (read_numeric_cached(ctx->conn, cf->key_tg, &cf->info_tg, &tg) == 0);

        df->actual_rpm = ac_ok && isfinite(ac) ? ac : 0.0;
        df->target_rpm = tg_ok && isfinite(tg) ? tg : df->actual_rpm;
        df->mode = read_fan_mode_cached(ctx, cf);
        df->valid = df->has_min_max && (ac_ok || tg_ok);
    }

    int32_t out_idx = 0;
    for (int32_t i = 0; i < ctx->sensor_count && out_idx < CSMC_MAX_SENSORS; i++) {
        const csmc_cached_sensor_t *cs = &ctx->sensors[i];
        double celsius = 0.0;
        if (read_numeric_cached(ctx->conn, cs->key, &cs->info, &celsius) != 0) {
            continue;
        }
        if (!isfinite(celsius) || celsius <= 0.5 || celsius >= 145.0) {
            continue;
        }
        csmc_sensor_sample_t *ds = &out_sample->sensors[out_idx++];
        memcpy(ds->key, cs->key_str, 5);
        memcpy(ds->label, cs->key_str, 5);
        ds->celsius = celsius;
        ds->source = CSMC_SOURCE_SMC;
        ds->valid = true;
    }
    out_sample->sensor_count = out_idx;

    if (out_sample->sensor_count == 0) {
        sample_hid_fallback(ctx, out_sample);
    }

    return true;
}

bool csmc_read_process_footprint(uint64_t *out_rss_kb, uint64_t *out_phys_footprint_kb) {
    if (out_rss_kb) *out_rss_kb = 0;
    if (out_phys_footprint_kb) *out_phys_footprint_kb = 0;

    task_vm_info_data_t vm_info;
    mach_msg_type_number_t vm_count = TASK_VM_INFO_COUNT;
    if (task_info(mach_task_self(), TASK_VM_INFO, (task_info_t)&vm_info, &vm_count) == KERN_SUCCESS) {
        if (out_phys_footprint_kb) {
            *out_phys_footprint_kb = (uint64_t)(vm_info.phys_footprint / 1024ULL);
        }
    }

    mach_task_basic_info_data_t basic_info;
    mach_msg_type_number_t basic_count = MACH_TASK_BASIC_INFO_COUNT;
    if (task_info(mach_task_self(), MACH_TASK_BASIC_INFO, (task_info_t)&basic_info, &basic_count) == KERN_SUCCESS) {
        if (out_rss_kb) {
            *out_rss_kb = (uint64_t)(basic_info.resident_size / 1024ULL);
        }
        return true;
    }
    return false;
}

const csmc_fan_sample_t *csmc_sample_get_fan(const csmc_sample_t *sample, int32_t index) {
    if (!sample || index < 0 || index >= sample->fan_count || index >= CSMC_MAX_FANS) {
        return NULL;
    }
    return &sample->fans[index];
}

const csmc_sensor_sample_t *csmc_sample_get_sensor(const csmc_sample_t *sample, int32_t index) {
    if (!sample || index < 0 || index >= sample->sensor_count || index >= CSMC_MAX_SENSORS) {
        return NULL;
    }
    return &sample->sensors[index];
}
