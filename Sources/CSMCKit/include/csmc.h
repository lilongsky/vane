#ifndef CSMC_H
#define CSMC_H

#include <stdbool.h>
#include <stdint.h>

#ifdef __cplusplus
extern "C" {
#endif

#define CSMC_MAX_FANS 8
#define CSMC_MAX_SENSORS 160
#define CSMC_MAX_KEY_LEN 8
#define CSMC_MAX_LABEL_LEN 48

typedef enum {
    CSMC_ARCH_UNKNOWN = 0,
    CSMC_ARCH_APPLE_SILICON = 1,
    CSMC_ARCH_INTEL = 2
} csmc_arch_t;

typedef enum {
    CSMC_POWER_UNKNOWN = 0,
    CSMC_POWER_AC = 1,
    CSMC_POWER_BATTERY = 2
} csmc_power_source_t;

typedef enum {
    CSMC_SOURCE_SMC = 0,
    CSMC_SOURCE_HID = 1
} csmc_sensor_source_t;

typedef struct {
    char model_identifier[64];
    char machine_name[32];
    char chip_name[128];
    csmc_arch_t architecture;
    bool has_battery;
    bool is_laptop;
    int32_t core_count;
    int32_t fan_count;
    bool smc_available;
} csmc_hardware_info_t;

typedef struct {
    csmc_power_source_t source;
    bool has_battery;
    bool external_connected;
    bool low_power_mode;
} csmc_power_state_t;

typedef struct {
    int32_t index;
    double min_rpm;
    double max_rpm;
    double actual_rpm;
    double target_rpm;
    int32_t mode; /* 0 = automatic, 1 = manual */
    bool has_min_max;
    bool valid;
} csmc_fan_sample_t;

typedef struct {
    char key[CSMC_MAX_KEY_LEN];
    char label[CSMC_MAX_LABEL_LEN];
    double celsius;
    csmc_sensor_source_t source;
    bool valid;
} csmc_sensor_sample_t;

typedef struct {
    bool smc_connected;
    csmc_power_state_t power;
    int32_t fan_count;
    csmc_fan_sample_t fans[CSMC_MAX_FANS];
    int32_t sensor_count;
    csmc_sensor_sample_t sensors[CSMC_MAX_SENSORS];
} csmc_sample_t;

typedef struct csmc_context csmc_context_t;

/* Opens AppleSMC once, caches discovered fan & thermal keys and keyInfo metadata. */
csmc_context_t *csmc_open(void);

/* Closes AppleSMC connection and frees context memory. */
void csmc_close(csmc_context_t *ctx);

/* Copies detected hardware metadata into out_info. */
bool csmc_get_hardware_info(const csmc_context_t *ctx, csmc_hardware_info_t *out_info);

/* Samples all cached SMC fans & sensors in-place with zero heap allocations on normal ticks.
 * Falls back to IOHIDEventSystemClient only if SMC has zero thermal sensors. */
bool csmc_sample(csmc_context_t *ctx, csmc_sample_t *out_sample);

/* Reads current AC/Battery power state & Low Power Mode state. */
bool csmc_read_power_state(csmc_power_state_t *out_power);

/* Reads current process RSS and physical memory footprint in KiB via Mach task_info. */
bool csmc_read_process_footprint(uint64_t *out_rss_kb, uint64_t *out_phys_footprint_kb);

/* Safe bounds-checked accessors for Swift interop. */
const csmc_fan_sample_t *csmc_sample_get_fan(const csmc_sample_t *sample, int32_t index);
const csmc_sensor_sample_t *csmc_sample_get_sensor(const csmc_sample_t *sample, int32_t index);

#ifdef __cplusplus
}
#endif

#endif /* CSMC_H */
