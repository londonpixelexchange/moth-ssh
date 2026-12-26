"""Adapt error handling in the pinned Mosh client source before compilation."""
from pathlib import Path
import re


def replace(path, before, after, count=1):
    file = Path(path)
    source = file.read_text()
    if source.count(before) != count:
        raise SystemExit(f"Unexpected Mosh source in {path}: {before}")
    file.write_text(source.replace(before, after))


# Construct each socket in place without a temporary duplicate descriptor.
replace("network/network.cc", "socks.push_back( Socket( remote_addr.sa.sa_family ) );",
        "socks.emplace_back( remote_addr.sa.sa_family );", 2)

# Never throw from destructors. In this implementation ae_clear always returns
# AE_SUCCESS. A failed close must not be retried with a potentially reused fd.
replace("network/network.cc", "fatal_assert ( close( _fd ) == 0 );", "(void) close( _fd );")
replace("crypto/crypto.cc", "fatal_assert( ae_clear( ctx ) == AE_SUCCESS );", "(void) ae_clear( ctx );")
replace("crypto/crypto.cc", "exit( 1 );", 'throw std::runtime_error("Mosh runtime failure");', 3)

# If CommonCrypto setup fails halfway through construction, destroy only the
# resources acquired so far. Keep provider errors fatal to this session.
replace("crypto/ocb_internal.cc", """typedef struct {
    CCCryptorRef ref;
    uint8_t b[4096];
} KEY;""".replace("    ", "\t"), """struct KEY {
    CCCryptorRef ref = nullptr;
    uint8_t b[4096];
    ~KEY() { if (ref) CCCryptorRelease(ref); }
};""")
replace("crypto/ocb_internal.cc", "    ctx->decrypt_key = ocb_aes::KEY_new();", """    ctx->decrypt_key = ctx->encrypt_key = nullptr;
    try {
    ctx->decrypt_key = ocb_aes::KEY_new();""")
replace("crypto/ocb_internal.cc", """    #endif

    return AE_SUCCESS;
}""", """    #endif

    return AE_SUCCESS;
    } catch (...) {
        ae_clear(ctx);
        throw;
    }
}""")

# Bound remote resizes exactly as for the local grid.
replace("statesync/completeterminal.cc", "      act( Resize( input.", """      const auto &grid = input.instruction( i ).GetExtension( resize );
      if (grid.width() <= 0 || grid.height() <= 0 ||
          grid.width() > 4096 || grid.height() > 4096 ||
          grid.width() * grid.height() > 1048576)
        throw std::runtime_error("Invalid Mosh grid");
      act( Resize( input.""")

# Replace call sites in the embedded client only. Keep conditions and side
# effects active under NDEBUG. Leave upstream's recoverable dos_assert alone.
Path("moth_check.h").write_text("""#pragma once
#include <stdexcept>
#define MOTH_REQUIRE(expr) ((expr) ? (void)0 : throw std::runtime_error("Mosh session failure"))
""")
checks = re.compile(r"\b(?:fatal_)?assert(?=\s*\()")
for pattern in ("crypto/*.cc", "network/*.cc", "network/*.h", "terminal/*.cc",
                "statesync/*.cc", "frontend/terminaloverlay.*"):
    for file in Path().glob(pattern):
        source = file.read_text()
        updated = checks.sub("MOTH_REQUIRE", source)
        if updated != source:
            file.write_text('#include "moth_check.h"\n' + updated)
