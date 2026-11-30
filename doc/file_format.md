# File format, version 1

The format written by `encryptFile` and `encryptDataToFile`, and read by `decryptData`, `decryptFile` and
`decryptFileToData`. It's separate from the in-memory format of `encryptData`.

A file is a 9-byte prefix followed by a ciphertext of
[Tink](https://developers.google.com/tink)'s AES-GCM-HKDF streaming AEAD, with the prefix as associated data. Any
Tink implementation can read and write these files (see [Using Tink](#using-tink)). The construction is STREAM
(Hoang, Reyhanitabar, Rogaway, Vizár, 2015): AES-256-GCM per segment, with a per-file key and the segment position
in the nonce.

## Layout

Integers are big-endian.

| Offset | Size | Field |
| ---: | ---: | --- |
| 0 | 4 | Magic: `NFES` (`4E 46 45 53`) |
| 4 | 1 | Version: `01` |
| 5 | 4 | Segment size `S`: ciphertext bytes per full segment. The package writes 1 MiB (`00 10 00 00`). |
| 9 | 1 | Tink header length: `28` (40) |
| 10 | 32 | Salt, random per file |
| 42 | 7 | Nonce prefix, random per file |
| 49 | | Segments |

Bytes 0–8 are the prefix. Bytes 9–48 are Tink's header, and Tink's ciphertext starts at byte 9.

Each segment is `ciphertext | tag (16 bytes)`, AES-256-GCM, with no associated data per segment. Tink counts its
header as part of the first segment, so:

- Segment 0 is `S - 40` bytes and holds `S - 56` bytes of plaintext.
- Every later segment is `S` bytes and holds `S - 16` bytes of plaintext.
- The last segment is shorter or equal, and holds at least 1 byte of plaintext. A plaintext that exactly fills a
  segment ends with that segment, not with an extra empty one.
- An empty file is the 49 header bytes followed by one 16-byte tag.

The segment count isn't stored. It follows from the file length: the segment that ends at the end of the file is the
last one.

## Key and nonces

- File key: `HKDF-SHA256(ikm = the 32-byte key, salt = salt, info = the 9 prefix bytes)`, 32 bytes. A key per file
  means nonces can't repeat across files. Because the prefix is the `info`, changing any prefix byte makes the first
  segment fail.
- Segment `i` (from 0) uses the nonce `nonce prefix (7) | i as uint32 (4) | last (1)`, with `last` = `01` for the
  last segment and `00` otherwise. Because the position and the last flag are in the nonce, reordered, removed or
  added segments fail, and so do truncated or extended files.

## Decryption

`decryptData`, `decryptFile` and `decryptFileToData` read data in this format when all of these hold:

- bytes 0–4 are `NFES` `01`,
- `S` is between 4 KiB and 16 MiB (4096 to 16777216),
- byte 9 is `28`.

Anything else is read as the in-memory format (`nonce | ciphertext | tag`, as written by `encryptData`) and decrypted
in one piece, with the size limits of the in-memory format. If that fails and the data starts with `NFES`, the result
is `invalidInput`, since it's most likely data from a newer version of the package. Old files start with a random
nonce, so one passes all three checks above with a chance of about 1 in 2^56 (2^-40 for the first five bytes, 2^-8
for `S`, 2^-8 for byte 9). Such a file would be misread and fail to decrypt.

For files in this format:

- Fails with `invalidInput` when the file is shorter than 65 bytes (header plus one tag), or its last segment is
  shorter than 16 bytes. The 16 MiB cap on `S` limits how much memory a crafted file can make the reader allocate.
- Fails with `authenticationFailed` on the first segment whose tag doesn't match.

## Writing

Both methods write to a temporary file in the destination's folder and rename it when done. On failure the temporary
file is deleted, so a failed decryption never leaves plaintext on disk.

## Using Tink

The part from byte 9 on is exactly what Tink's `AesGcmHkdfStreaming` produces with these parameters:

| Tink parameter | Value |
| --- | --- |
| Key | the 32-byte key (as the input key material) |
| HKDF hash | SHA-256 (`HmacSha256`) |
| Derived key size | 32 |
| Ciphertext segment size | `S` from the prefix |
| First segment offset | 0 |
| Associated data | the 9 prefix bytes |

To decrypt, read and check the 9-byte prefix, then decrypt the rest of the stream with those parameters. To encrypt,
write the prefix, then Tink's encrypting stream. In Java:

```java
StreamingAead aead = new AesGcmHkdfStreaming(key, "HmacSha256", 32, segmentSize, 0);
InputStream plaintext = aead.newDecryptingStream(inputAfterPrefix, prefix);
```

## Test vectors

Generated with Tink (the Python package, which wraps Tink's C++ implementation), with `S` = 4 KiB: several segment
counts, a plaintext that exactly fills a segment, the empty file, and tampered variants. They live in the tests, like
the golden vectors for the in-memory format.
