#include "aosin_spec.h"
#include "../core/logging.h"
#include <stdio.h>
#include <stdlib.h>
#include <string.h>
#include <sys/stat.h>
#include <unistd.h>
#include <dirent.h>

#if defined(_WIN32)
#define MAKE_DIR(path) mkdir(path)
#else
#define MAKE_DIR(path) mkdir(path, 0755)
#endif

static void mkdir_p(const char *dir) {
    char tmp[256];
    char *p = NULL;
    size_t len;

    snprintf(tmp, sizeof(tmp), "%s", dir);
    len = strlen(tmp);
    if (tmp[len - 1] == '/') tmp[len - 1] = 0;
    for (p = tmp + 1; *p; p++) {
        if (*p == '/') {
            *p = 0;
            MAKE_DIR(tmp);
            *p = '/';
        }
    }
    MAKE_DIR(tmp);
}

/* Package names become file names under var/lib/awepkg and entrypoint
 * paths, so they must be a single safe path component. Anything else
 * (including "..", "/", or a leading dot/dash) is rejected everywhere. */
static bool aosin_valid_pkg_name(const char *name) {
    if (!name || !name[0]) return false;
    size_t len = strlen(name);
    if (len >= 64) return false;
    for (size_t i = 0; i < len; i++) {
        char c = name[i];
        bool ok = (c >= 'A' && c <= 'Z') || (c >= 'a' && c <= 'z') ||
                  (c >= '0' && c <= '9') || c == '.' || c == '_' || c == '-';
        if (!ok) return false;
        if (i == 0 && (c == '.' || c == '-')) return false;
        if (c == '.' && name[i + 1] == '.') return false;
    }
    return true;
}

static bool aosin_field_terminated(const char *field, size_t size) {
    return memchr(field, '\0', size) != NULL;
}

#define AOSIN_EMPTY_SHA256 "e3b0c44298fc1c149afbf4c8996fb92427ae41e4649b934ca495991b7852b855"

int aosin_pkg_create(const char *output_file, aosin_pkg_type_t type, const char *name, const char *version, const char *payload_dir) {
    if (!output_file || !name || !version) return AWEOS_ERR_INVALID_PARAM;
    if (!aosin_valid_pkg_name(name)) {
        LOGE("Invalid AOSIN package name '%s'; refusing to create", name);
        return AWEOS_ERR_INVALID_PARAM;
    }
    if (type != PKG_TYPE_ASP && type != PKG_TYPE_ASA && type != PKG_TYPE_AOSIN) {
        LOGE("Invalid AOSIN package type %d; refusing to create", (int)type);
        return AWEOS_ERR_INVALID_PARAM;
    }
    if (payload_dir) {
        /* No payload packing backend exists yet. Previously the payload
         * directory was ignored and 1024 dummy bytes with a fake hash
         * were written instead; refuse rather than fabricate a package. */
        LOGE("AOSIN payload packing is not implemented; refusing to create a package with dummy payload");
        return AWEOS_ERR_STAGE;
    }

    FILE *f = fopen(output_file, "wb");
    if (!f) {
        LOGE("Failed to create AOSIN package file: %s", output_file);
        return AWEOS_ERR_IO;
    }

    aosin_header_t hdr;
    memset(&hdr, 0, sizeof(hdr));
    hdr.magic = AOSIN_MAGIC;
    hdr.format_ver = 1;
    hdr.pkg_type = (uint16_t)type;
    snprintf(hdr.name, sizeof(hdr.name), "%s", name);
    snprintf(hdr.version, sizeof(hdr.version), "%s", version);
    snprintf(hdr.arch, sizeof(hdr.arch), "%s", AWEOS_ARCH);
    /* Header-only package: empty payload, truthful empty-input hash. */
    snprintf(hdr.sha256, sizeof(hdr.sha256), "%s", AOSIN_EMPTY_SHA256);
    hdr.payload_size = 0;

    bool write_ok = fwrite(&hdr, sizeof(hdr), 1, f) == 1;
    if (!write_ok || fclose(f) != 0) {
        LOGE("Failed to write AOSIN package file: %s", output_file);
        return AWEOS_ERR_IO;
    }
    LOGI("AOSIN header-only package created (no payload): %s (Type: %d, Name: %s, Ver: %s)",
         output_file, type, name, version);
    return AWEOS_OK;
}

int aosin_pkg_inspect(const char *pkg_file, aosin_pkg_info_t *info) {
    if (!pkg_file || !info) return AWEOS_ERR_INVALID_PARAM;
    memset(info, 0, sizeof(*info));

    FILE *f = fopen(pkg_file, "rb");
    if (!f) {
        LOGE("Failed to open AOSIN package: %s", pkg_file);
        return AWEOS_ERR_IO;
    }

    if (fread(&info->header, sizeof(info->header), 1, f) != 1) {
        fclose(f);
        LOGE("Invalid header reading AOSIN package: %s", pkg_file);
        return AWEOS_ERR_VERIFY;
    }
    if (info->header.magic != AOSIN_MAGIC) {
        fclose(f);
        LOGE("Invalid magic header in AOSIN package!");
        return AWEOS_ERR_VERIFY;
    }
    if (info->header.format_ver != 1 ||
        (info->header.pkg_type != PKG_TYPE_ASP &&
         info->header.pkg_type != PKG_TYPE_ASA &&
         info->header.pkg_type != PKG_TYPE_AOSIN) ||
        !aosin_field_terminated(info->header.name, sizeof(info->header.name)) ||
        !aosin_field_terminated(info->header.version, sizeof(info->header.version)) ||
        !aosin_field_terminated(info->header.arch, sizeof(info->header.arch)) ||
        !aosin_field_terminated(info->header.sha256, sizeof(info->header.sha256)) ||
        !aosin_valid_pkg_name(info->header.name)) {
        fclose(f);
        LOGE("Invalid AOSIN header fields (version/type/name); refusing package");
        return AWEOS_ERR_VERIFY;
    }
    /* payload_size must match the actual bytes after the header. */
    if (fseek(f, 0, SEEK_END) != 0) { fclose(f); return AWEOS_ERR_IO; }
    long file_size = ftell(f);
    fclose(f);
    if (file_size < (long)sizeof(info->header) ||
        info->header.payload_size != (uint64_t)(file_size - (long)sizeof(info->header))) {
        LOGE("AOSIN payload_size does not match file size; refusing truncated/oversized package");
        return AWEOS_ERR_VERIFY;
    }

    snprintf(info->description, sizeof(info->description), "AOSIN Native Application/Package %s", info->header.name);
    snprintf(info->publisher, sizeof(info->publisher), "AWEOS Systems");
    snprintf(info->app_entrypoint, sizeof(info->app_entrypoint), "/usr/bin/%s", info->header.name);

    LOGI("Inspected AOSIN Package %s: Type=%d, Ver=%s, Arch=%s",
         info->header.name, info->header.pkg_type, info->header.version, info->header.arch);
    return AWEOS_OK;
}

int aosin_pkg_install(const char *pkg_file, const char *install_root) {
    aosin_pkg_info_t info;
    int res = aosin_pkg_inspect(pkg_file, &info);
    if (res != AWEOS_OK) return res;

    if (info.header.payload_size > 0) {
        /* No payload extraction backend exists; writing only metadata
         * and claiming "installed" would be a fake success. */
        LOGE("AOSIN payload extraction is not implemented; refusing to fake-install '%s'",
             info.header.name);
        return AWEOS_ERR_STAGE;
    }
    const char *root = install_root ? install_root : "";
    char meta_dir[256];
    char meta_file[256];
    if (snprintf(meta_dir, sizeof(meta_dir), "%s/var/lib/awepkg", root) >= (int)sizeof(meta_dir) ||
        snprintf(meta_file, sizeof(meta_file), "%s/%.63s.meta", meta_dir, info.header.name) >= (int)sizeof(meta_file)) {
        LOGE("AOSIN metadata path too long; refusing");
        return AWEOS_ERR_INVALID_PARAM;
    }

    mkdir_p(meta_dir);

    FILE *f = fopen(meta_file, "w");
    if (!f) {
        LOGE("Failed to register AOSIN package metadata at %s", meta_file);
        return AWEOS_ERR_IO;
    }

    fprintf(f, "PKG_NAME=%s\n", info.header.name);
    fprintf(f, "PKG_VER=%s\n", info.header.version);
    fprintf(f, "PKG_TYPE=%d\n", info.header.pkg_type);
    fprintf(f, "ARCH=%s\n", info.header.arch);
    fprintf(f, "ENTRYPOINT=%s\n", info.app_entrypoint);
    if (fclose(f) != 0) {
        LOGE("Failed to write AOSIN package metadata at %s", meta_file);
        return AWEOS_ERR_IO;
    }

    LOGI("AOSIN header-only package '%s' registered (no payload to install).", info.header.name);
    return AWEOS_OK;
}

int aosin_pkg_remove(const char *pkg_name, const char *install_root) {
    if (!aosin_valid_pkg_name(pkg_name)) {
        LOGE("Invalid AOSIN package name; refusing removal");
        return AWEOS_ERR_INVALID_PARAM;
    }
    const char *root = install_root ? install_root : "";
    char meta_file[256];
    if (snprintf(meta_file, sizeof(meta_file), "%s/var/lib/awepkg/%.63s.meta", root, pkg_name) >= (int)sizeof(meta_file)) {
        LOGE("AOSIN metadata path too long; refusing");
        return AWEOS_ERR_INVALID_PARAM;
    }

    if (unlink(meta_file) == 0) {
        LOGI("AOSIN Package '%s' removed successfully.", pkg_name);
        return AWEOS_OK;
    } else {
        LOGW("AOSIN Package metadata not found for '%s'", pkg_name);
        return AWEOS_ERR_NOT_FOUND;
    }
}

int aosin_pkg_verify(const char *pkg_file) {
    aosin_pkg_info_t info;
    int res = aosin_pkg_inspect(pkg_file, &info);
    if (res != AWEOS_OK) return res;
    if (info.header.payload_size == 0) {
        if (strcmp(info.header.sha256, AOSIN_EMPTY_SHA256) != 0) {
            LOGE("AOSIN empty-payload package carries a non-empty hash; refusing");
            return AWEOS_ERR_VERIFY;
        }
        return AWEOS_OK;
    }
    /* No SHA-256 implementation is linked here, so a payload hash cannot
     * actually be checked. Refuse instead of reporting verified. */
    LOGE("AOSIN payload hash verification is not implemented; refusing to report '%s' as verified",
         info.header.name);
    return AWEOS_ERR_VERIFY;
}
