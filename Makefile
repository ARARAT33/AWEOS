# AWEOS Build System
# Canonical interface for the currently implemented AWEOS userland.
# IMPORTANT: /linux is a vendored, strictly read-only kernel tree.

SHELL := /bin/bash
BUILD_DIR ?= $(PWD)/build
KERNEL_SRC := $(PWD)/linux
KERNEL_BUILD_DIR := $(BUILD_DIR)/linux-x86_64
ISO_PATH := $(BUILD_DIR)/AWEOS-x86_64.iso
ROOTFS_IMG := $(BUILD_DIR)/rootfs.img
ROOTFS_DIR := $(BUILD_DIR)/rootfs
INITRAMFS := $(BUILD_DIR)/aweos-initramfs.cpio.gz
LIMINE_TOOL ?= $(shell command -v limine 2>/dev/null || true)

RUST_BINS := aweui aweui-installer aweui-settings aweui-control-center aweui-file-manager \
             aweui-terminal aweui-system-monitor aweui-diagnostics aweui-text-editor \
             aweui-calculator aweui-firstboot-setup aweui-user-app-template
SHELL_SCRIPTS := $(shell find scripts -maxdepth 1 -type f -name '*.sh' -print | sort)

.PHONY: all build verify-linux verify-linux-readonly rust-build userland kernel rootfs \
        initramfs finalize-rootfs iso disk-image image check test test-rust test-shell test-qemu \
        validate-rootfs verify-artifacts clean

all: build

build: verify-linux rust-build kernel rootfs initramfs finalize-rootfs iso disk-image verify-artifacts

verify-linux verify-linux-readonly:
	@./scripts/verify-linux-readonly.sh

rust-build:
	@mkdir -p "$(BUILD_DIR)"
	@cargo build --workspace --release
	@set -euo pipefail; \
	for binary in $(RUST_BINS); do \
		{ test -f "target/release/$$binary" && test -s "target/release/$$binary" && test -x "target/release/$$binary"; } || { echo "ERROR: missing Rust binary target/release/$$binary" >&2; exit 1; }; \
		cp "target/release/$$binary" "$(BUILD_DIR)/$$binary"; \
	done

userland: rust-build

kernel: verify-linux
	@mkdir -p "$(KERNEL_BUILD_DIR)"
	@./scripts/config-kernel.sh "$(KERNEL_SRC)" "$(KERNEL_BUILD_DIR)"
	@$(MAKE) -C "$(KERNEL_SRC)" O="$(KERNEL_BUILD_DIR)" -j"$$(nproc)" bzImage
	@test -f "$(KERNEL_BUILD_DIR)/arch/x86/boot/bzImage" && test -s "$(KERNEL_BUILD_DIR)/arch/x86/boot/bzImage"

rootfs: rust-build
	@AWEOS_DESKTOP=${AWEOS_DESKTOP:-ayui} ./scripts/build-rootfs.sh "$(BUILD_DIR)"
	@bash ./scripts/validate-rootfs-layout.sh "$(BUILD_DIR)"

validate-rootfs:
	@bash ./scripts/validate-rootfs-layout.sh "$(BUILD_DIR)"

validate-gnome:
	@bash ./scripts/validate-gnome-session.sh "$(BUILD_DIR)"

initramfs: rootfs
	@./scripts/build-initramfs.sh "$(BUILD_DIR)"

# Atomic: scripts/finalize-rootfs.sh validates every input first, builds
# rootfs.img to a temp file, and renames it into place only on success,
# so a failed finalize never destroys the previous image.
finalize-rootfs: initramfs
	@bash ./scripts/finalize-rootfs.sh "$(BUILD_DIR)" "$(KERNEL_BUILD_DIR)/arch/x86/boot/bzImage" "$(INITRAMFS)" Bootloader/x86_64 "$(LIMINE_TOOL)"

iso: kernel finalize-rootfs
	@./scripts/build-iso.sh "$(BUILD_DIR)"
	@$(MAKE) verify-linux-readonly

disk-image: kernel finalize-rootfs
	@./scripts/build-disk-image.sh "$(BUILD_DIR)"

image: iso disk-image

check: verify-linux test-shell
	@cargo fmt --all -- --check
	@cargo check --workspace --all-targets

test: verify-linux test-shell test-rust

test-rust:
	@cargo test --workspace

test-shell:
	@set -euo pipefail; \
	if grep -nH '^successfully downloaded text file (SHA: ' README.md docs/AI-DEVELOPMENT-LOG.md scripts/*.sh; then \
		echo "ERROR: downloaded-file receipt metadata must not be committed as source text." >&2; exit 1; \
	fi
	@set -euo pipefail; \
	for script in $(SHELL_SCRIPTS); do \
		bash -n "$$script"; \
	done
	@bash ./scripts/test-transaction-fail-closed.sh
	@bash ./scripts/test-storage-discovery.sh
	@bash ./scripts/test-awepkg-safety.sh
	@bash ./scripts/test-awepkg-signing.sh
	@bash ./scripts/test-build-iso-safety.sh
	@bash ./scripts/test-build-disk-image-safety.sh
	@bash ./scripts/test-build-rootfs-initramfs-safety.sh
	@bash ./scripts/test-build-rootfs-gnome-safety.sh
	@bash ./scripts/test-rootfs-layout-validator.sh
	@bash ./scripts/test-qemu-runner-invocation.sh
	@bash ./scripts/test-qemu-fault-diagnostics.sh
	@bash ./scripts/test-attribute-fault-rip.sh
	@bash ./scripts/test-qemu-boot-readiness.sh
	@bash ./scripts/test-kernel-config-requirements.sh
	@bash ./scripts/test-docs-build-contract.sh
	@bash ./scripts/test-aweos-diagnostics.sh
	@bash ./scripts/test-aweos-info.sh
	@bash ./scripts/test-device-identity.sh
	@bash ./scripts/test-firstboot-identity.sh
	@bash ./scripts/test-device-approval.sh
	@bash ./scripts/test-awenet-status.sh
	@bash ./scripts/test-packages-status.sh
	@bash ./scripts/test-system-status.sh
	@bash ./scripts/test-aosin-safety.sh
	@bash ./scripts/test-iso-verify.sh
	@bash ./scripts/test-verify-sha256.sh
	@bash ./scripts/test-verify-linux-readonly.sh
	@bash ./scripts/test-makefile-atomic-guards.sh
	@bash ./scripts/test-gnome-session-validator.sh
	@bash ./scripts/test-presence-predicates.sh

test-qemu: iso
	# The runner is tracked without the executable bit; invoke it through Bash.
	@bash ./scripts/run-qemu-tests.sh "$(BUILD_DIR)"

verify-artifacts:
	@set -euo pipefail; \
	for artifact in \
		$(BUILD_DIR)/aweui $(BUILD_DIR)/aweui-installer $(BUILD_DIR)/aweui-settings \
		$(BUILD_DIR)/aweui-control-center $(BUILD_DIR)/aweui-file-manager $(BUILD_DIR)/aweui-terminal \
		$(BUILD_DIR)/aweui-system-monitor $(BUILD_DIR)/aweui-diagnostics $(BUILD_DIR)/aweui-text-editor \
		$(BUILD_DIR)/aweui-calculator $(BUILD_DIR)/aweui-firstboot-setup $(BUILD_DIR)/aweui-user-app-template \
		$(KERNEL_BUILD_DIR)/arch/x86/boot/bzImage $(INITRAMFS) $(ROOTFS_IMG) \
		$(ISO_PATH) $(BUILD_DIR)/AWEOS-x86_64-disk.img; do \
		{ test -f "$$artifact" && test -s "$$artifact"; } || { echo "ERROR: missing or empty artifact $$artifact" >&2; exit 1; }; \
	done

# Guarded: scripts/clean-build-dir.sh refuses empty/root/home/repository/
# system/unexpected BUILD_DIR values instead of rm -rf-ing them.
clean:
	@bash ./scripts/clean-build-dir.sh "$(BUILD_DIR)"
