#include <IOKit/IOKitLib.h>
#include <stdio.h>
#include <stdlib.h>
#include <string.h>
#include <stdint.h>
#include <unistd.h>

typedef struct {
    uint32_t key;
    struct { uint8_t major, minor, build, reserved; uint16_t release; } vers;
    struct { uint16_t version, length; uint32_t cpuPLimit, gpuPLimit, memPLimit; } pLimitData;
    struct { uint32_t dataSize, dataType; uint8_t dataAttributes; } keyInfo;
    uint8_t result, status, data8;
    uint32_t data32;
    uint8_t bytes[32];
} SMCKeyData_t;

static uint32_t str2key(const char *s) {
    return ((uint32_t)(unsigned char)s[0] << 24) |
           ((uint32_t)(unsigned char)s[1] << 16) |
           ((uint32_t)(unsigned char)s[2] << 8)  |
           ((uint32_t)(unsigned char)s[3]);
}

static int smc_read_info(io_connect_t conn, const char *key, SMCKeyData_t *out) {
    SMCKeyData_t in = {0};
    in.key = str2key(key);
    in.data8 = 9;
    size_t outSize = sizeof(SMCKeyData_t);
    if (IOConnectCallStructMethod(conn, 2, &in, sizeof(in), out, &outSize) != KERN_SUCCESS) return -1;
    return out->result == 0 ? 0 : -2;
}

static int smc_read(io_connect_t conn, const char *key, SMCKeyData_t *out) {
    SMCKeyData_t info = {0};
    if (smc_read_info(conn, key, &info) != 0) return -1;
    SMCKeyData_t in = {0};
    in.key = str2key(key);
    in.keyInfo.dataSize = info.keyInfo.dataSize;
    in.data8 = 5;
    size_t outSize = sizeof(SMCKeyData_t);
    if (IOConnectCallStructMethod(conn, 2, &in, sizeof(in), out, &outSize) != KERN_SUCCESS) return -1;
    out->keyInfo.dataSize = info.keyInfo.dataSize;
    out->keyInfo.dataType = info.keyInfo.dataType;
    return out->result == 0 ? 0 : -3;
}

static int smc_write_float_or_fpe2(io_connect_t conn, const char *key, double val) {
    SMCKeyData_t info = {0};
    if (smc_read_info(conn, key, &info) != 0) return -1;

    SMCKeyData_t in = {0}, out = {0};
    in.key = str2key(key);
    in.data8 = 6; // write bytes
    in.keyInfo.dataSize = info.keyInfo.dataSize;
    in.keyInfo.dataType = info.keyInfo.dataType;

    if (info.keyInfo.dataType == str2key("flt ") && info.keyInfo.dataSize == 4) {
        float f = (float)val;
        memcpy(in.bytes, &f, 4);
    } else if (info.keyInfo.dataType == str2key("fpe2") && info.keyInfo.dataSize == 2) {
        uint16_t enc = (uint16_t)(val * 4.0);
        in.bytes[0] = (enc >> 8) & 0xFF;
        in.bytes[1] = enc & 0xFF;
    } else if (info.keyInfo.dataSize == 1) {
        in.bytes[0] = (uint8_t)val;
    } else {
        return -4;
    }

    size_t outSize = sizeof(SMCKeyData_t);
    if (IOConnectCallStructMethod(conn, 2, &in, sizeof(in), &out, &outSize) != KERN_SUCCESS) return -1;
    return out.result == 0 ? 0 : -5;
}

static double decode_val(const SMCKeyData_t *d) {
    uint32_t dt = d->keyInfo.dataType;
    if (dt == str2key("flt ") && d->keyInfo.dataSize == 4) {
        float f = 0; memcpy(&f, d->bytes, 4); return (double)f;
    }
    if (dt == str2key("fpe2") && d->keyInfo.dataSize == 2) {
        return (double)((d->bytes[0] << 8) | d->bytes[1]) / 4.0;
    }
    if (dt == str2key("sp78") && d->keyInfo.dataSize == 2) {
        int16_t v = (int16_t)((d->bytes[0] << 8) | d->bytes[1]);
        return (double)v / 256.0;
    }
    if (dt == str2key("ui8 ") && d->keyInfo.dataSize == 1) {
        return (double)d->bytes[0];
    }
    return -1.0;
}

static double avg_temp(io_connect_t conn, const char **keys) {
    double sum = 0;
    int count = 0;
    for (int i = 0; keys[i]; i++) {
        SMCKeyData_t d = {0};
        if (smc_read(conn, keys[i], &d) == 0) {
            double v = decode_val(&d);
            if (v > 10.0 && v < 125.0) {
                sum += v;
                count++;
            }
        }
    }
    return count > 0 ? (sum / count) : 0.0;
}

static int cmd_read(io_connect_t conn) {
    const char *cpu_keys[] = {"Tp01","Tp05","Tp09","Tp0D","Tp0H","Tp0L","Tp0P","Tp0T","TC0P","TC0D", NULL};
    const char *gpu_keys[] = {"Tg05","Tg0D","Tg0L","Tg0T","Tg0f","Tg0j","TG0P", NULL};
    const char *storage_keys[] = {"TH0a","TH0b","TH0x","TH0c","TN0n", NULL};
    const char *airflow_keys[] = {"TaRF","TaLP","TaLC","TaRC", NULL};
    const char *wifi_keys[] = {"TW0P","Tw0P", NULL};

    double cpu_t = avg_temp(conn, cpu_keys);
    double gpu_t = avg_temp(conn, gpu_keys);
    double storage_t = avg_temp(conn, storage_keys);
    double airflow_t = avg_temp(conn, airflow_keys);
    double wifi_t = avg_temp(conn, wifi_keys);

    double sys_w = 0.0;
    SMCKeyData_t pstr = {0};
    if (smc_read(conn, "PSTR", &pstr) == 0) {
        double v = decode_val(&pstr);
        if (v > 0.0 && v < 300.0) sys_w = v;
    }

    double cpu_w = 0.0;
    const char *cpu_pwr_keys[] = {"PCPC","PHPC","PC0C", NULL};
    for (int i = 0; cpu_pwr_keys[i]; i++) {
        SMCKeyData_t d = {0};
        if (smc_read(conn, cpu_pwr_keys[i], &d) == 0) {
            double v = decode_val(&d);
            if (v > 0.01 && v < 200.0) { cpu_w = v; break; }
        }
    }

    int fan_count = 0;
    SMCKeyData_t fnum = {0};
    if (smc_read(conn, "FNum", &fnum) == 0) {
        fan_count = (int)decode_val(&fnum);
    }
    if (fan_count < 0) fan_count = 0;
    if (fan_count > 4) fan_count = 4;

    int ftst_val = 0;
    SMCKeyData_t ftst = {0};
    if (smc_read(conn, "Ftst", &ftst) == 0) {
        ftst_val = (int)decode_val(&ftst);
    }

    printf("{\"cpu_temp\":%.2f,\"gpu_temp\":%.2f,\"storage_temp\":%.2f,\"airflow_temp\":%.2f,\"wifi_temp\":%.2f,\"system_power\":%.2f,\"cpu_power\":%.2f,\"fan_count\":%d,\"ftst\":%d,\"fans\":[",
           cpu_t, gpu_t, storage_t, airflow_t, wifi_t, sys_w, cpu_w, fan_count, ftst_val);

    for (int i = 0; i < fan_count; i++) {
        char kAc[5], kMn[5], kMx[5], kTg[5], kMd[5];
        snprintf(kAc, sizeof(kAc), "F%dAc", i);
        snprintf(kMn, sizeof(kMn), "F%dMn", i);
        snprintf(kMx, sizeof(kMx), "F%dMx", i);
        snprintf(kTg, sizeof(kTg), "F%dTg", i);
        snprintf(kMd, sizeof(kMd), "F%dMd", i);

        SMCKeyData_t dAc={0}, dMn={0}, dMx={0}, dTg={0}, dMd={0};
        double rpm = smc_read(conn, kAc, &dAc) == 0 ? decode_val(&dAc) : 0;
        double mn  = smc_read(conn, kMn, &dMn) == 0 ? decode_val(&dMn) : 0;
        double mx  = smc_read(conn, kMx, &dMx) == 0 ? decode_val(&dMx) : 0;
        double tg  = smc_read(conn, kTg, &dTg) == 0 ? decode_val(&dTg) : 0;
        int    md  = smc_read(conn, kMd, &dMd) == 0 ? (int)decode_val(&dMd) : 0;
        if (i > 0) printf(",");
        printf("{\"index\":%d,\"rpm\":%.1f,\"min\":%.1f,\"max\":%.1f,\"target\":%.1f,\"mode\":%d}",
               i, rpm, mn, mx, tg, md);
    }
    printf("]}\n");
    return 0;
}

static int cmd_set(io_connect_t conn, const char *preset) {
    int fan_count = 0;
    SMCKeyData_t fnum = {0};
    if (smc_read(conn, "FNum", &fnum) == 0) fan_count = (int)decode_val(&fnum);
    if (fan_count <= 0) {
        fprintf(stderr, "No fans detected\n");
        return 1;
    }
    if (fan_count > 4) fan_count = 4;

    if (strcmp(preset, "auto") == 0) {
        int ok_count = 0;
        int failed = 0;
        for (int i = 0; i < fan_count; i++) {
            char kMd[5];
            snprintf(kMd, sizeof(kMd), "F%dMd", i);
            if (smc_write_float_or_fpe2(conn, kMd, 0.0) == 0) {
                ok_count++;
            } else {
                failed++;
            }
        }
        int r_ftst = smc_write_float_or_fpe2(conn, "Ftst", 0.0);
        if (r_ftst != 0) {
            failed++;
        }
        if (failed > 0 || ok_count != fan_count) {
            fprintf(stderr, "Failed to restore auto fan control (ok=%d/%d, ftst=%d)\n", ok_count, fan_count, r_ftst);
            return 1;
        }
        return 0;
    }

    double ratio;
    if (strcmp(preset, "max") == 0) {
        ratio = 1.0;
    } else if (strcmp(preset, "cool") == 0) {
        ratio = 0.58;
    } else {
        fprintf(stderr, "Unknown preset: %s\n", preset);
        return 1;
    }

    // Apple Silicon requires Ftst=1 to unlock manual fan speed control
    int r_ftst = smc_write_float_or_fpe2(conn, "Ftst", 1.0);
    if (r_ftst != 0) {
        fprintf(stderr, "Failed to enable manual fan control (ftst=%d)\n", r_ftst);
        return 1;
    }
    usleep(120000);

    int ok_count = 0;
    int failed = 0;
    for (int i = 0; i < fan_count; i++) {
        char kMn[5], kMx[5], kTg[5], kMd[5];
        snprintf(kMn, sizeof(kMn), "F%dMn", i);
        snprintf(kMx, sizeof(kMx), "F%dMx", i);
        snprintf(kTg, sizeof(kTg), "F%dTg", i);
        snprintf(kMd, sizeof(kMd), "F%dMd", i);

        SMCKeyData_t dMn={0}, dMx={0};
        double mn = smc_read(conn, kMn, &dMn) == 0 ? decode_val(&dMn) : 2000.0;
        double mx = smc_read(conn, kMx, &dMx) == 0 ? decode_val(&dMx) : 6500.0;
        double target = mn + (mx - mn) * ratio;

        int r1 = smc_write_float_or_fpe2(conn, kMd, 1.0);
        int r2 = smc_write_float_or_fpe2(conn, kTg, target);
        if (r1 == 0 && r2 == 0) {
            ok_count++;
        } else {
            failed++;
            fprintf(stderr, "Failed to set fan %d (mode=%d, target=%d)\n", i, r1, r2);
        }
    }
    if (ok_count == 0) {
        (void)smc_write_float_or_fpe2(conn, "Ftst", 0.0);
    }
    return (failed == 0 && ok_count == fan_count) ? 0 : 1;
}

int main(int argc, char **argv) {
    io_service_t svc = IOServiceGetMatchingService(kIOMainPortDefault, IOServiceMatching("AppleSMC"));
    if (!svc) { fprintf(stderr, "AppleSMC not found\n"); return 1; }
    io_connect_t conn = 0;
    if (IOServiceOpen(svc, mach_task_self(), 0, &conn) != KERN_SUCCESS) {
        IOObjectRelease(svc);
        fprintf(stderr, "Failed to open AppleSMC\n");
        return 1;
    }

    int rc = 0;
    if (argc >= 3 && strcmp(argv[1], "set") == 0) {
        rc = cmd_set(conn, argv[2]);
    } else {
        rc = cmd_read(conn);
    }

    IOServiceClose(conn);
    IOObjectRelease(svc);
    return rc;
}
