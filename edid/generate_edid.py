#!/usr/bin/env python3
"""Generate the optimized 256-byte EDID for Bigme B13 Pro (ICND 8001D0).

Transformations applied on top of the exact factory EDID:
1. Swap DTD[0] (1920x1440@60Hz) and DTD[2] (3200x2400@60Hz) so macOS Apple Silicon
   DCP treats 3200x2400@60Hz (exact factory timing: 497.75 MHz, 3360x2469 total)
   as the Preferred / Native Timing.
2. Fix physical dimensions from misreported 60x45 cm (29.5") to 27x20 cm / 270x203 mm
   (exact 13.3" 4:3) so macOS recognizes the panel as ~300 PPI Retina and defaults to
   1600x1200 (2x HiDPI).
3. Switch DP color bit depth in Block 0 byte 20 from 10-bit (0xb5) to 8-bit (0xa5):
   lowers link bandwidth by 25% (14.93 -> 11.95 Gbps) and avoids pointless 10-bit
   quantization/dithering on a 4-bit/16-level E-Ink panel.
4. Clean CTA-861 Block 1:
   - Clear YCbCr 4:4:4 & 4:2:2 capability bits (0xf1 -> 0xc1) so macOS sticks to RGB Full.
   - Strip bogus HDR10/PQ Static Metadata (415 nits) & BT.2020 Colorimetry blocks so
     macOS never activates HDR/EDR tone-mapping on E-Ink.
5. Recompute Block 0 & Block 1 VESA EDID checksums.
"""

import os
import sys

HERE = os.path.dirname(os.path.abspath(__file__))
FACTORY_PATH = os.path.join(HERE, "ICND_8001D0_factory.edid.bin")
OUTPUT_PATH = os.path.join(HERE, "ICND_8001D0_b13pro_optimized.edid.bin")


def parse_dtd(d: bytes):
    pclk = (d[0] | (d[1] << 8)) * 10000
    ha = d[2] | ((d[4] & 0xF0) << 4)
    hb = d[3] | ((d[4] & 0x0F) << 8)
    va = d[5] | ((d[7] & 0xF0) << 4)
    vb = d[6] | ((d[7] & 0x0F) << 8)
    hmm = d[12] | ((d[14] & 0xF0) << 4)
    vmm = d[13] | ((d[14] & 0x0F) << 8)
    hz = pclk / ((ha + hb) * (va + vb))
    return ha, va, hz, pclk / 1e6, hmm, vmm


def main() -> int:
    with open(FACTORY_PATH, "rb") as f:
        orig = bytearray(f.read())

    assert len(orig) == 256, f"Expected 256-byte EDID, got {len(orig)}"
    assert sum(orig[:128]) % 256 == 0, "Factory Block 0 checksum invalid"
    assert sum(orig[128:256]) % 256 == 0, "Factory Block 1 checksum invalid"

    mod = bytearray(orig)

    # 1. Swap DTD[0] (1920x1440) and DTD[2] (3200x2400)
    dtd0_1920 = bytearray(orig[54:72])
    dtd2_3200 = bytearray(orig[90:108])
    assert parse_dtd(dtd0_1920)[:2] == (1920, 1440)
    assert parse_dtd(dtd2_3200)[:2] == (3200, 2400)

    # 2. Fix physical dimensions to 13.3" 4:3 (270x203 mm, 27x20 cm)
    h_mm, v_mm = 270, 203
    dtd2_3200[12] = h_mm & 0xFF
    dtd2_3200[13] = v_mm & 0xFF
    dtd2_3200[14] = (((h_mm >> 8) & 0x0F) << 4) | ((v_mm >> 8) & 0x0F)

    mod[54:72] = dtd2_3200
    mod[90:108] = dtd0_1920
    mod[21] = 27  # cm
    mod[22] = 20  # cm

    # 3. 8-bit DisplayPort color depth (0xa5 instead of 10-bit 0xb5)
    mod[20] = 0xA5
    mod[127] = (256 - (sum(mod[:127]) % 256)) % 256

    # 4. Clean CTA-861 Block 1 (force RGB, remove fake HDR10/BT.2020)
    b1 = bytearray(orig[128:256])
    dtd_off = b1[2]
    pos = 4
    kept_blocks = bytearray()
    while pos < dtd_off:
        hdr = b1[pos]
        tag = (hdr >> 5) & 7
        length = hdr & 0x1F
        block = b1[pos : pos + 1 + length]
        if tag == 7 and length >= 1 and block[1] in (5, 6):
            pass  # Drop BT.2020 Colorimetry (ext=5) and HDR Static Metadata (ext=6)
        else:
            kept_blocks.extend(block)
        pos += 1 + length

    new_b1 = bytearray(128)
    new_b1[0] = 0x02  # CTA-861 extension tag
    new_b1[1] = 0x03  # revision 3
    new_b1[2] = 4 + len(kept_blocks)
    new_b1[3] = b1[3] & ~0x30  # Clear YCbCr 4:4:4 (bit 5) & YCbCr 4:2:2 (bit 4)
    new_b1[4 : 4 + len(kept_blocks)] = kept_blocks
    new_b1[127] = (256 - (sum(new_b1[:127]) % 256)) % 256
    mod[128:256] = new_b1

    # 5. Final checksum verification
    assert sum(mod[:128]) % 256 == 0
    assert sum(mod[128:256]) % 256 == 0

    with open(OUTPUT_PATH, "wb") as f:
        f.write(mod)

    print("Generated:", OUTPUT_PATH)
    print("  DTD[0] (Preferred):", parse_dtd(mod[54:72]))
    print("  DTD[1]:            ", parse_dtd(mod[72:90]))
    print("  DTD[2]:            ", parse_dtd(mod[90:108]))
    print(f"  Image size:         {mod[21]}x{mod[22]} cm, Byte20=0x{mod[20]:02x}, CTA flags=0x{new_b1[3]:02x}")
    return 0


if __name__ == "__main__":
    sys.exit(main())
