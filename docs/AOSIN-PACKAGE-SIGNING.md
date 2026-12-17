# AWEOS Package Signing (AOSIN / awepkg)

## Trust model

- The roots of trust for package installation are the RSA public key
  installed at `/etc/awepkg/trusted.pub` inside the AWEOS image plus any
  additional keys provisioned under `/etc/awepkg/trusted.d/*.pub`
  (NN-<name>.pub, sorted). A signature verifying against ANY provisioned
  anchor is accepted; with no anchor at all, installs fail closed.
- A `.awe` package is a tar.gz containing exactly:
  - `manifest.meta` (key=value metadata: PKG_NAME, PKG_VER, PKG_DESC, ARCH),
  - `payload.tar.gz` (the files to install, rooted at `root/`),
  - `manifest.sig` (RSA-SHA256 signature over `payload.tar.gz`).
- `awepkg install` refuses any package whose `manifest.sig` does not verify
  against the trust anchor, and refuses packages with unreadable archives,
  absolute member paths, `..` member paths, symlinks or `..` components in
  the extracted tree. `AWEOS_AWEPKG_ALLOW_UNSIGNED=1` skips ONLY the
  signature check, never path safety.
- The private signing key is NEVER committed, NEVER shipped, and NEVER
  generated on an installed system. Keep it offline.

## Key generation

```sh
awepkg keygen ./awepkg-keys
# -> awepkg-keys/awepkg-signing-private.pem (mode 0600, keep offline)
# -> awepkg-keys/awepkg-signing-public.pem  (this becomes the trust anchor)
```

Re-running `keygen` on an existing directory fails closed; keys are never
silently overwritten.

## Building and signing a package

```sh
# 1. Assemble the payload tree (everything under root/ is installed to /).
mkdir -p mypkg/root/usr/bin
cp myapp mypkg/root/usr/bin/
tar -czf payload.tar.gz -C mypkg root

# 2. Write manifest.meta.
cat > manifest.meta <<EOF
PKG_NAME=myapp
PKG_VER=1.0
PKG_DESC=My application
ARCH=x86_64
EOF

# 3. Sign the payload.
awepkg sign payload.tar.gz awepkg-keys/awepkg-signing-private.pem manifest.sig

# 4. Pack the .awe package.
tar -czf myapp-1.0.awe manifest.meta payload.tar.gz manifest.sig

# 5. Install (on the target system with its trust anchor).
awepkg install myapp-1.0.awe
```

`awepkg sign` verifies the produced signature against the public half of
the same key before reporting success, so a broken signing setup cannot
ship a package that later fails trust-anchor verification.

## Provisioning the trust anchor into an image

`scripts/build-rootfs.sh` provisions `/etc/awepkg/trusted.pub` from the
builder environment (never from committed files):

- `AWEOS_AWEPKG_TRUST_ANCHOR=<path-to-public.pem>`: validate the public key
  (fail-closed) and install it as the anchor. Use this for production
  releases with an operator-managed key.
- `AWEOS_AWEPKG_ROOTFS_KEYGEN=1`: generate a fresh throwaway keypair in
  `build/awepkg-keys/` and use its public half as the anchor. For
  development/testing images only; the private key stays in the build tree.
- `AWEOS_AWEPKG_TRUST_ANCHORS="key1.pem:key2.pem"`: each entry is
  validated (fail-closed) and installed into `/etc/awepkg/trusted.d/` as
  `NN-<basename>.pub`. This is the key-rotation path: provision the new
  signing key, re-sign packages, then remove the old key from trusted.d
  (a rebuild without it revokes it).
- With no anchor set at all, no anchor is installed and `awepkg install`
  stays fail-closed (refuses every signature-verified package).

## Test coverage

- `scripts/test-awepkg-safety.sh`: unsigned/tampered/traversal/symlink
  refusal, atomic metadata, safe removal.
- `scripts/test-awepkg-signing.sh`: keygen (modes, overwrite refusal),
  sign round-trip, missing-input failure, signed-package install against
  a provisioned anchor, tampered-payload refusal, multiple-anchor
  verification (trusted.d install, unprovisioned-key refusal, anchor
  removal revoking trust, garbage extra anchor not breaking the primary).

## Honest status

- Implemented: keygen, sign, fail-closed install verification,
  single- and multi-anchor trust-anchor provisioning by the image builder
  (`trusted.pub` + `trusted.d/`), anchor-rotation semantics (accept any
  provisioned anchor; removal revokes), `awepkg trust` reporting, and
  regression tests (CI-confirmed via `make test-shell`).
- Not implemented yet: a package repository/registry with remote
  revocation lists, AOSIN GUI discovery/store integration on top of
  these primitives, and sandboxed execution of package payloads. Do not
  treat package distribution as production-ready until those exist.
