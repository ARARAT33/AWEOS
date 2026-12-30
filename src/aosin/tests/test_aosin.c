#include "aosin_spec.h"
#include "../core/logging.h"
#include <stdio.h>
#include <assert.h>
#include <string.h>

int main(void) {
    LOGI("Running AOSIN Package System Tests...");

    const char *asp_file = "build/test_app.asp";
    const char *asa_file = "build/test_app.asa";
    const char *aosin_file = "build/test_app.aosin";
    const char *root = "build/rootfs_test";

    // Test 1: Package Creation (.asp, .asa, .aosin)
    assert(aosin_pkg_create(asp_file, PKG_TYPE_ASP, "calculator", "1.0.0", NULL) == AWEOS_OK);
    assert(aosin_pkg_create(asa_file, PKG_TYPE_ASA, "text-editor", "2.1.0", NULL) == AWEOS_OK);
    assert(aosin_pkg_create(aosin_file, PKG_TYPE_AOSIN, "media-suite", "3.0.0", NULL) == AWEOS_OK);

    // Test 2: Package Inspection
    aosin_pkg_info_t info;
    assert(aosin_pkg_inspect(asp_file, &info) == AWEOS_OK);
    assert(strcmp(info.header.name, "calculator") == 0);
    assert(info.header.pkg_type == PKG_TYPE_ASP);

    // Test 3: Package Verification
    assert(aosin_pkg_verify(asa_file) == AWEOS_OK);

    // Test 4: Empty registry discovery
    size_t count = 1;
    assert(aosin_registry_count(root, &count) == AWEOS_OK);
    assert(count == 0);
    size_t written = 1;
    assert(aosin_registry_list(root, &info, 8, &written) == AWEOS_OK);
    assert(written == 0);

    // Test 5: Package Installation & Removal
    assert(aosin_pkg_install(asp_file, root) == AWEOS_OK);
    assert(aosin_pkg_install(asa_file, root) == AWEOS_OK);

    // Test 6: Registry discovery after installation
    assert(aosin_registry_count(root, &count) == AWEOS_OK);
    assert(count == 2);

    aosin_pkg_info_t installed[8];
    assert(aosin_registry_list(root, installed, 8, &written) == AWEOS_OK);
    assert(written == 2);
    for (size_t i = 0; i < written; i++) {
        assert(installed[i].is_installed);
        assert(installed[i].header.name[0] != 0);
    }
    int found_calc = 0, found_editor = 0;
    for (size_t i = 0; i < written; i++) {
        if (strcmp(installed[i].header.name, "calculator") == 0) {
            found_calc = 1;
            assert(strcmp(installed[i].header.version, "1.0.0") == 0);
            assert(installed[i].header.pkg_type == PKG_TYPE_ASP);
        } else if (strcmp(installed[i].header.name, "text-editor") == 0) {
            found_editor = 1;
            assert(installed[i].header.pkg_type == PKG_TYPE_ASA);
        }
    }
    assert(found_calc && found_editor);

    // Test 7: Removal clears the registry entry
    assert(aosin_pkg_remove("calculator", root) == AWEOS_OK);
    assert(aosin_registry_count(root, &count) == AWEOS_OK);
    assert(count == 1);

    assert(aosin_pkg_remove("text-editor", root) == AWEOS_OK);
    assert(aosin_pkg_remove("text-editor", root) == AWEOS_ERR_NOT_FOUND);

    LOGI("All AOSIN Package System Tests PASSED successfully!");
    return 0;
}
