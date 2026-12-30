#pragma once
#include <stdint.h>

typedef struct {
    uint8_t hybrid, composite_host, composite_user;
    uint32_t exchanges;
} MothReport;

// Blocking loopback test. Borrowed UTF-8 C strings. Empty password for clear keys.
// Policy 0 automatic, 1 hybrid exchange, 2 hybrid exchange and composite keys.
// Returns zero on success. The caller owns the report.
int32_t moth_probe(uint16_t port, const char *user, const char *secret,
                   const char *password, const char *host_public_key,
                   uint8_t policy, MothReport *report);

typedef struct MothDemo MothDemo;
MothDemo *moth_demo_open(void);
// Serial calls only. Supply a 2048-byte output buffer. Close after any error.
int32_t moth_demo_send(MothDemo *, const char *, uint8_t *, MothReport *);
void moth_demo_close(MothDemo *);

#include <stddef.h>
#include <stdbool.h>
typedef struct MothLive MothLive;
// Strings borrowed until return. Use the handle serially and close once.
typedef struct {
    const char *host, *user, *pin, *password, *identity;
    uint16_t port;
    uint8_t policy;
} MothEndpoint;
// Outer jump first, destination last. One to five entries.
// 0 SSH, 1 Telnet, 2 Mosh, 3 Eternal Terminal, 4 read-only pinned SFTP. Zero disables SSH keepalives.
typedef struct {
    uint32_t keepalive;
    uint16_t et_port;
    uint8_t transport;
    uint8_t tmux_mode; // 0 plain, 1 separate, 2 named, 3 attach only
} MothOptions;
bool moth_resume(MothLive *);
MothLive *moth_open_route(const MothEndpoint *endpoints, size_t count, MothOptions options, const char *session, uint32_t cols, uint32_t rows);
MothLive *moth_open_route_pixels(const MothEndpoint *endpoints, size_t count, MothOptions options, const char *session, uint32_t cols, uint32_t rows, uint32_t pixels_x, uint32_t pixels_y);
bool moth_resize(MothLive *, uint32_t cols, uint32_t rows, uint32_t pixels_x, uint32_t pixels_y);
// Zero length requests a resize, or a rekey with both dimensions zero.
bool moth_input_closed(MothLive *);
bool moth_write(MothLive *, const uint8_t *, size_t, uint32_t, uint32_t);
// First-hop failures: -16 name lookup, -17 refused, -18 unreachable, -19 other TCP.
// -1 timeout, -2 SSH setup. No server-provided error text is returned.
// 16384-byte buffer. 1 data, 2 unknown host, 3 mismatch, 4 KEX, 5 ready, 6 zero-based route index, 10–12 public key installation result, negative end.
int32_t moth_poll(MothLive *, uint8_t *, size_t *);
void moth_close(MothLive *);

// Open a loopback listener for the specified port on the final SSH host.
// Port: 0 pending, positive local port, negative stopped. Stop releases it.
// SFTP operations: list (0), read (1), exclusive create (2),
// detailed list (3), mkdir (4). Max 8 MiB per file. Detailed entries
// insert big-endian size (8, UINT64_MAX if unknown) and modification
// time (4, Unix seconds, 0 if unknown) immediately after the kind.
// Poll returns -1 while pending, -2 on failure, otherwise the byte count.
// Lists contain NUL-terminated UTF-8 names prefixed with d or f.
typedef struct MothFileJob MothFileJob;
MothFileJob *moth_sftp_start(MothLive *, uint8_t, const uint8_t *, size_t, const uint8_t *, size_t);
size_t moth_sftp_progress(const MothFileJob *, size_t *total);
int32_t moth_sftp_poll(MothFileJob *, uint8_t *, size_t);
void moth_sftp_free(MothFileJob *);

typedef struct MothForward MothForward;
MothForward *moth_forward_start(MothLive *, uint16_t);
MothForward *moth_forward_bind(MothLive *, uint16_t remote, uint16_t local);
uint16_t moth_forward_stats(const MothForward *, uint64_t *sent, uint64_t *received);
int32_t moth_forward_port(MothForward *);
void moth_forward_stop(MothForward *);

typedef struct MothCommand MothCommand;
MothCommand *moth_command_start(MothLive *, const uint8_t *, size_t);
// Provide 65536 bytes. 1 writes stdout followed by stderr and both lengths
// plus exit status. 0 pending, -1 failed. Free the job in all cases.
int32_t moth_command_poll(MothCommand *, uint8_t *, size_t *, size_t *, uint32_t *);
void moth_command_free(MothCommand *);

// 0 import OpenSSH, 1 Ed25519, 2-4 NIST 256/384/521, 5-6 RSA 3072/4096,
// 7 ML-DSA-44+Ed25519, 8 ML-DSA-87+P384. Nonempty passphrase required.
// Caller provides 65536, 16384 and 128 bytes respectively, disjoint from
// each other and the inputs. Both functions clear all three buffers before
// writing a result. Zero on success, nonzero with cleared outputs on failure.
int32_t moth_identity(uint8_t kind, const char *input, const char *password,
                      uint8_t *encrypted, uint8_t *public_key, uint8_t *fingerprint);

// Import and storage passphrases are independent. An empty storage passphrase
// returns a clear OpenSSH key for device Keychain storage only. Same sizes above.
int32_t moth_prepare_identity(uint8_t kind, const char *input, const char *input_password,
                              const char *storage_password, uint8_t *secret,
                              uint8_t *public_key, uint8_t *fingerprint);

// SSH only. Public line and SHA256 fingerprint are borrowed until return.
// Poll events 10 installed, 11 already present, 12 unconfirmed.
bool moth_install_public_key(const MothLive *, const char *line, const char *fingerprint);
