#!/usr/bin/env bash
# Reject AVX and non-fallback post-baseline instructions before they can fault under qemu64.
# TZCNT/LZCNT are deliberately not rejected: their F3 0F BC/BD encodings decode as
# BSF/BSR on older CPUs rather than #UD. Their zero-input semantic differences are
# a separate correctness concern and must not be relied on by an unguarded code path.
set -euo pipefail

if [ "$#" -ne 1 ]; then
    echo "usage: $0 <x86_64-elf>" >&2
    exit 2
fi
binary="$1"
[ -f "$binary" ] || { echo "ERROR: ELF is missing: $binary" >&2; exit 2; }
for tool in readelf objdump awk grep; do
    command -v "$tool" >/dev/null 2>&1 || { echo "ERROR: $tool is required" >&2; exit 2; }
done

header="$(readelf -h "$binary")" || {
    echo "ERROR: readelf could not inspect $binary." >&2
    exit 1
}
machine="$(printf '%s\n' "$header" | awk -F: '/Machine:/ {sub(/^[[:space:]]+/, "", $2); print $2}')"
[ "$machine" = "Advanced Micro Devices X86-64" ] || {
    echo "ERROR: expected an x86_64 ELF, got: ${machine:-unknown}" >&2
    exit 1
}
elf_type="$(printf '%s\n' "$header" | awk -F: '/Type:/ {sub(/^[[:space:]]+/, "", $2); split($2, fields, /[[:space:]]+/); print fields[1]; exit}')"

work_dir="$(mktemp -d "${TMPDIR:-/tmp}/aweos-isa-check.XXXXXX")"
trap 'rm -rf -- "$work_dir"' EXIT
disassembly="$work_dir/disassembly"
if ! objdump -d "$binary" >"$disassembly"; then
    echo "ERROR: objdump could not disassemble $binary." >&2
    exit 1
fi
if ! grep -Eq '^[[:space:]]*[[:xdigit:]]+:' "$disassembly"; then
    # Static archives legitimately contain data-only relocatable objects (for
    # example musl's __environ.lo). They are safe only when the ELF is ET_REL
    # and has no non-empty executable section. A malformed object or a final
    # executable with no disassembly must still fail closed.
    if [ "$elf_type" != "REL" ]; then
        echo "ERROR: objdump produced no instruction lines for non-relocatable ELF type ${elf_type:-unknown}: $binary." >&2
        exit 1
    fi

    sections="$work_dir/sections"
    if ! readelf -SW "$binary" >"$sections"; then
        echo "ERROR: readelf could not inspect section headers for $binary." >&2
        exit 1
    fi
    if awk '
        /^[[:space:]]*\[[[:space:]]*[0-9]+\]/ {
            line = $0
            sub(/^[[:space:]]*\[[[:space:]]*[0-9]+\][[:space:]]*/, "", line)
            split(line, fields, /[[:space:]]+/)
            size = fields[5]
            flags = fields[7]
            if (flags ~ /X/ && size !~ /^0+$/) found = 1
        }
        END { exit found ? 0 : 1 }
    ' "$sections"; then
        echo "ERROR: objdump produced no instruction lines for an ELF with non-empty executable sections: $binary." >&2
        exit 1
    fi

    echo "PASS: $binary is a data-only x86-64 relocatable ELF with no non-empty executable sections."
    exit 0
fi

if awk '
    # Symbol headers are separate objdump records, not instruction lines.
    # Track them explicitly so the allowlist can never silently degrade to <?>.
    /^[[:space:]]*[[:xdigit:]]+[[:space:]]+<[^>]+>:[[:space:]]*$/ {
        sym = $0
        sub(/^[^<]*</, "", sym)
        sub(/>:[[:space:]]*$/, "", sym)
        next
    }
    /^[[:space:]]*[[:xdigit:]]+:/ {
        instruction = $0
        sub(/^[[:space:]]*[[:xdigit:]]+:[[:space:]]*/, "", instruction)
        split(instruction, fields, /[[:space:]]+/)

        # objdump -d includes raw bytes before the mnemonic. Find the first
        # opcode byte after legacy/REX prefixes so EVEX (0x62) cannot be
        # mistaken for an allowlisted VEX2/VEX3 encoding.
        i = 1
        first_opcode = ""
        while (length(fields[i]) == 2 && fields[i] ~ /^[[:xdigit:]]+$/) {
            byte = tolower(fields[i])
            if (byte !~ /^(f0|f2|f3|2e|36|3e|26|64|65|66|67)$/ && byte !~ /^4[0-9a-f]$/) {
                first_opcode = byte
                break
            }
            i++
        }
        while (length(fields[i]) == 2 && fields[i] ~ /^[[:xdigit:]]+$/) i++
        mnemonic = tolower(fields[i])

        is_vex_mnemonic = (mnemonic ~ /^v[a-z][[:alnum:]]*$/ && mnemonic != "verr" && mnemonic != "verw")
        is_memchr_avx2_dispatch = (sym ~ /_6memchr4arch6x86_646memchr.*find_avx2$/)
        if (is_vex_mnemonic && is_memchr_avx2_dispatch &&
            (first_opcode == "c4" || first_opcode == "c5")) {
            next
        }

        if (is_vex_mnemonic ||
            mnemonic ~ /^(andn|bextr|blsi|blsmsk|blsr|mulx|pdep|pext|rorx|sarx|shlx|shrx|popcnt|movbe|crc32|rdrand|rdseed|adcx|adox|aesenc|aesenclast|aesdec|aesdeclast|aesimc|aeskeygenassist|pclmulqdq)$/) {
            print "ERROR: Unsupported non-baseline x86-64 instruction near symbol <" (sym ? sym : "?") ">: " $0 >"/dev/stderr"
            found = 1
        }
    }
    END { exit found ? 1 : 0 }

' "$disassembly"; then
    echo "PASS: $binary contains no detected AVX or non-fallback post-baseline instructions."
else
    echo "ERROR: $binary is not compatible with the guarded x86-64 baseline." >&2
    exit 1
fi
