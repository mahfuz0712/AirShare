# Air Share Transfer Protocol (ASTP) version 1

ASTP is the cross-platform transfer protocol used by iOS, Android and desktop over any IP link.
Android to Android additionally keeps its original Google Nearby Connections path, which is a separate,
incompatible protocol and is not changed.

Implementations: Swift in `ios/AirShare/Networking` and `ios/AirShare/Security`; Java (shared by Android and
desktop) in `shared/src/main/java/com/mux/airshare/astp`. Change both together and keep the CI interop tests passing.

## 1. Roles and identity
- The side that opens the TCP connection is the **sender (initiator)**.
- Each device has a long-term ECDSA P-256 key. `deviceId` = first 32 hex characters of SHA-256 of the
  65-byte uncompressed public key. It is derived by the peer, never taken from a message.
- `platform` is one of `ios`, `android`, `windows`, `macos`, `linux`.

## 2. Discovery
| Method | Detail |
|---|---|
| DNS-SD / mDNS | Type `_airshare-astp._tcp`, instance `AirShare-<first 12 of deviceId>`, TXT `id`, `name`, `pf`, `v=1` |
| BLE (iOS only today) | Service `6E8F0A10-7C1B-4F0E-9B3A-A1B5A5E0A517`, read characteristic `6E8F0A11-…` returning JSON `{id,name,pf,port,ips[]}` |
| Manual | `IPv4:port` typed by the user. Preferred port 47530, otherwise random |

Discovery data is unauthenticated hints. Identity is proven only by the handshake. Files never travel over BLE.

## 3. Framing
`u32 length (big endian) || body`. Handshake bodies are at most 128 bytes. All other bodies are AES-256-GCM
`ciphertext || 16-byte tag`, at most 256 KiB + 64. Nonce = 4 zero bytes || `u64` frame counter, counted from 0
separately per direction. Any decryption failure closes the connection.

## 4. Handshake (session negotiation)
```
M1  I→R  "ASTP" 0x01 0x01 || SHA-256(M3)                 commitment
M2  R→I  0x02 || ephemeral P-256 public (65) || nonce (32)
M3  I→R  0x03 || ephemeral P-256 public (65) || nonce (32)
```
The responder checks that M3 matches the commitment and rejects points not on the curve.
- `transcript = SHA-256(M1 || M2 || M3)` (frame bodies, without length prefixes)
- `shared` = ECDH X coordinate
- `keys = HKDF-SHA256(shared, salt=transcript, info="ASTP1 keys", 64)`: first 32 bytes I→R, last 32 R→I
- `code = uint32(HKDF(shared, transcript, "ASTP1 sas", 4)) mod 1 000 000`, six digits

Then, encrypted, initiator first:
```json
{"t":"auth","name":"Pixel","platform":"android","key":"<hex public key>","sig":"<hex DER ECDSA>"}
```
`sig` signs `"ASTP1 auth" || role (1 = initiator, 2 = responder) || transcript` with SHA-256.

## 5. Pairing and approval
Both screens show `code`. The sender is asked to confirm it for a device it has not paired with, before any
file name or text leaves the device. The receiver approves **every** transfer and is told when the device is new.
Accepted devices are remembered by `deviceId`, so a changed key appears as a new device. The commitment stops
an active attacker from searching for keys that produce matching codes. The protection against a
man in the middle depends on the users actually comparing the codes at first pairing.

## 6. Plaintext frames
First byte is the type.
- `0x01` control: UTF-8 JSON object with `t`.
- `0x02` data chunk: `u32 fileIndex || u64 offset || bytes` (1 to 256 KiB, normally 64 KiB).

## 7. Transfer
| Message | Direction | Fields |
|---|---|---|
| `offer` | S→R | `files`: `[{path,size,mime,sha256}]`, `text` |
| `accept` | R→S | `offsets`: one start offset per file |
| `reject` | R→S | |
| data | S→R | files in order, chunks contiguous from the offset |
| `fileEnd` | S→R | `i` |
| `fileResult` | R→S | `i`, `ok` |
| `done` | S→R, then R→S | every file received and verified; the receiver may still be saving |
| `cancel` | either | |

Progress is computed locally by each side from bytes written or received. There is no progress message.

## 8. Metadata validation
Receivers reject the whole offer if any rule fails:
- `path` relative, `/` separated, at most 16 segments and 1024 UTF-16 units; segment at most 200 UTF-8 bytes;
  no empty, `.` or `..` segment; no trailing dot or space; no control characters or `\ : * ? " < > |`; no Windows device names
- no two paths equal ignoring case
- `size` 0 to 2^40; `sha256` 64 lowercase hex; `mime` at most 127; `text` at most 32 KiB
- at most 1000 files (the whole message must also fit one frame); an offer needs a file or text

Received files are never opened or executed automatically.

## 9. Integrity and resume
Each file has a SHA-256 in the offer. The receiver keeps unfinished data in app-private storage keyed by
`<sender deviceId>-<sha256>`. On a later offer of the same content it returns that length as the offset, hashes
the existing bytes, appends the rest and verifies the whole file. A mismatch deletes the partial file.
If one offer holds the same hash twice, only the first occurrence may resume. Resume survives disconnects and
app restarts; iOS removes partial files older than seven days.

## 10. Timeouts and limits
Deadlines are wall-clock, not per read: handshake 15 s, offer 180 s, receiver decision 110 s, a stalled data
write 180 s. One session at a time. A sender that tapped a discovered device asks again if a different
`deviceId` answers.
Data sent by an unauthenticated peer is limited to the 128-byte handshake frames and one `auth` frame.
