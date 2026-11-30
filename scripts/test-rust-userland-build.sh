#!/usr/bin/env bash
# Exercise the production Rust-userland build wrapper without downloading crates.
set -euo pipefail

command -v cc >/dev/null 2>&1 || { echo "ERROR: cc is required." >&2; exit 2; }
command -v objdump >/dev/null 2>&1 || { echo "ERROR: objdump is required." >&2; exit 2; }

SCRIPT_DIR="$(cd -- "$(dirname -- "${BASH_SOURCE[0]}")" && pwd -P)"
REPO_ROOT="$(cd -- "$SCRIPT_DIR/.." && pwd -P)"
if ! grep -Fqx 'sha2 = { version = "0.9", features = ["force-soft"] }' "$REPO_ROOT/AWEUI/installer/Cargo.toml"; then
    echo "ERROR: installer must force sha2 0.9's portable backend for the x86-64 baseline." >&2
    exit 1
fi
TMP="$(mktemp -d "${TMPDIR:-/tmp}/aweos-rust-userland-test.XXXXXX")"
trap 'rm -rf -- "$TMP"' EXIT

mkdir -p "$TMP/fake-bin"
cat > "$TMP/fake-bin/cargo" <<'FAKE'
#!/usr/bin/env bash
set -euo pipefail
[ "$1" = "build" ] && [ "$2" = "--workspace" ] && [ "$3" = "--release" ] || {
    echo "ERROR: unexpected cargo arguments: $*" >&2
    exit 2
}
printf '%s\n' "${RUSTFLAGS:-}" > "$AWEOS_TEST_RUSTFLAGS_FILE"
mkdir -p "$CARGO_TARGET_DIR/release"
cat > "$AWEOS_TEST_WORKDIR/baseline.S" <<'ASM'
.text
.globl _start
_start:
    nop
    ret
ASM
cc -nostdlib -no-pie -Wl,-e,_start "$AWEOS_TEST_WORKDIR/baseline.S" -o "$AWEOS_TEST_WORKDIR/baseline.elf"
for binary in $AWEOS_TEST_BINS; do
    cp "$AWEOS_TEST_WORKDIR/baseline.elf" "$CARGO_TARGET_DIR/release/$binary"
    chmod 0755 "$CARGO_TARGET_DIR/release/$binary"
done
if [ "${AWEOS_TEST_ISA:-baseline}" = "avx" ]; then
    cat > "$AWEOS_TEST_WORKDIR/avx.S" <<'ASM'
.text
.globl _start
_start:
    vmovdqa %xmm0, %xmm1
    ret
ASM
    cc -nostdlib -no-pie -mavx -Wl,-e,_start "$AWEOS_TEST_WORKDIR/avx.S" -o "$CARGO_TARGET_DIR/release/aweui"
    chmod 0755 "$CARGO_TARGET_DIR/release/aweui"
fi
FAKE
chmod 0755 "$TMP/fake-bin/cargo"

BINS="aweui aweui-installer aweui-settings aweui-control-center aweui-file-manager aweui-terminal aweui-system-monitor aweui-diagnostics aweui-text-editor aweui-calculator aweui-firstboot-setup aweui-user-app-template"

env PATH="$TMP/fake-bin:$PATH" \
    CARGO_TARGET_DIR="$TMP/target" \
    AWEOS_RUST_CPU_FLAGS="-C target-cpu=x86-64" \
    AWEOS_TEST_BINS="$BINS" \
    AWEOS_TEST_WORKDIR="$TMP" \
    AWEOS_TEST_RUSTFLAGS_FILE="$TMP/rustflags" \
    RUSTFLAGS="-C debuginfo=0" \
    bash "$SCRIPT_DIR/build-rust-userland.sh" "$TMP/out"

for binary in $BINS; do
    [ -x "$TMP/out/$binary" ] || {
        echo "ERROR: Rust-userland wrapper did not stage $binary." >&2
        exit 1
    }
done
grep -Fq -- '-C debuginfo=0' "$TMP/rustflags"
grep -Fq -- '-C target-cpu=x86-64' "$TMP/rustflags"

rm -rf "$TMP/target" "$TMP/out"
if env PATH="$TMP/fake-bin:$PATH" \
    CARGO_TARGET_DIR="$TMP/target" \
    AWEOS_RUST_CPU_FLAGS="-C target-cpu=x86-64" \
    AWEOS_TEST_BINS="$BINS" \
    AWEOS_TEST_WORKDIR="$TMP" \
    AWEOS_TEST_RUSTFLAGS_FILE="$TMP/rustflags-avx" \
    AWEOS_TEST_ISA=avx \
    RUSTFLAGS="" \
    bash "$SCRIPT_DIR/build-rust-userland.sh" "$TMP/out" >"$TMP/avx.out" 2>&1; then
    echo "ERROR: Rust-userland wrapper accepted an AVX executable." >&2
    exit 1
fi
grep -Fq 'Unsupported non-baseline x86-64 instruction' "$TMP/avx.out"

echo "PASS: Rust-userland build preserves RUSTFLAGS, applies the x86-64 baseline, stages all binaries, and rejects AVX output."
