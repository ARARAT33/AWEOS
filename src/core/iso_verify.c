#include "iso_verify.h"
#include "logging.h"
#include <stdio.h>
#include <stdlib.h>
#include <string.h>
#include <unistd.h>

/*
 * Structural ISO9660 validation only.
 *
 * Previously any file of at least 1 MiB "passed" and the manifest was
 * filled with an invented version/arch/build-id and the SHA-256 of the
 * empty string. That was fake verification. Now the Primary Volume
 * Descriptor (sector 16, type 1, "CD001", version 1) must actually be
 * present, and fields we cannot know are reported as "unknown"/empty.
 * Cryptographic checksum verification is NOT implemented and is never
 * claimed: checksum_sha256 stays empty until a real hash is computed.
 */
int aweos_iso_validate(const char *iso_path, aweos_iso_manifest_t *manifest) {
    if (!iso_path || !manifest) return AWEOS_ERR_INVALID_PARAM;
    memset(manifest, 0, sizeof(*manifest));
    snprintf(manifest->version, sizeof(manifest->version), "unknown");
    snprintf(manifest->arch, sizeof(manifest->arch), "unknown");
    snprintf(manifest->build_id, sizeof(manifest->build_id), "unknown");
    manifest->checksum_sha256[0] = '\0';
    manifest->is_valid = false;

    FILE *f = fopen(iso_path, "rb");
    if (!f) {
        LOGE("Failed to open ISO file for validation: %s", iso_path);
        return AWEOS_ERR_IO;
    }

    if (fseek(f, 0, SEEK_END) != 0) {
        fclose(f);
        LOGE("Failed to seek in ISO file: %s", iso_path);
        return AWEOS_ERR_IO;
    }
    long size = ftell(f);
    if (size < 0) {
        fclose(f);
        LOGE("Failed to determine ISO file size: %s", iso_path);
        return AWEOS_ERR_IO;
    }
    manifest->size_bytes = (uint64_t)size;

    /* PVD lives at sector 16 (byte 32768): type(1) "CD001" version(1). */
    const long pvd_offset = 16L * 2048L;
    if (size < pvd_offset + 7) {
        fclose(f);
        LOGE("ISO file too small to contain a Primary Volume Descriptor: %s (%ld bytes)",
             iso_path, size);
        return AWEOS_ERR_VERIFY;
    }
    unsigned char pvd[7];
    if (fseek(f, pvd_offset, SEEK_SET) != 0 || fread(pvd, 1, sizeof(pvd), f) != sizeof(pvd)) {
        fclose(f);
        LOGE("Failed to read ISO Primary Volume Descriptor: %s", iso_path);
        return AWEOS_ERR_IO;
    }
    fclose(f);

    if (pvd[0] != 1 || memcmp(pvd + 1, "CD001", 5) != 0 || pvd[6] != 1) {
        LOGE("Not an ISO9660 image (no valid Primary Volume Descriptor): %s", iso_path);
        return AWEOS_ERR_VERIFY;
    }

    manifest->is_valid = true;
    LOGI("ISO structural validation passed (ISO9660 PVD present; checksum NOT verified): %s (%lu MB)",
         iso_path, (unsigned long)(manifest->size_bytes / 1024 / 1024));
    return AWEOS_OK;
}
