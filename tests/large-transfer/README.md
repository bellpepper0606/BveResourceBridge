# large-transfer

A self-contained regression suite for **surface transfer capacity**: it drives the
real `IDirect3D9`/`IDirect3DDevice9` API and checks that surfaces larger than the
bridge's data ring are uploaded and applied correctly, byte for byte.

## Why

A surface is uploaded to the server on `UnlockRect` and read back on a READONLY
`LockRect`. Both directions travel over a fixed-size circular data queue
(`clientChannelMemSize`, default 96 MiB). Before 1.0.2-beta a single surface was
always sent as ONE size-prefixed blob, so a surface larger than the ring aborted
the host process:

```
The host application has tried to write data larger than one of the
RTX Remix Bridge's buffers.
Buffer Option: clientChannelMemSize
```

A single command can never carry more than one ring's worth of payload, because
the server only starts reading a command's data after its header is published.
1.0.2-beta therefore splits an oversized upload into a sequence of
`IDirect3DSurface9_UnlockRectChunk` parts, each throttled by a server response,
while the server keeps ONE real `LockRect` open across the whole sequence and
completes it with a single `UnlockRect`. Transfers that already fit keep the
historical single-blob wire format, so ordinary textures are unchanged.

The planning logic lives in `src/Bridge/src/util/util_transfer_chunking.h`
(row-aligned split, sizes derived from the ring capacity) and is independent of
the D3D9 API, so the same rules apply to any ring configuration.

## Build

```
build-large-transfer.cmd <builddir>
```

Locates VS via `vswhere`, imports `vcvars32`, compiles `large_transfer.cpp`
(`/W4 /O2 /MT /utf-8`) and links `d3d9.lib user32 gdi32`. Output lands in
`<builddir>\bin\large_transfer-x86.exe`. The build writes only under the given
`<builddir>`.

## Run

```
# stock (system d3d9.dll) - the reference behavior
.\run-large-transfer.ps1 -Stock -Exe <builddir>\bin\large_transfer-x86.exe

# bridge client/server pair (fixed expected SHAs are REQUIRED)
.\run-large-transfer.ps1 -ClientDll <d3d9.dll> -ServerExe <NvRemixBridge.exe> `
    -ExpectClientSha <sha256> -ExpectServerSha <sha256>
```

The runner stages the client as `d3d9.dll` next to the exe and the server as
`.trex\NvRemixBridge.exe` (the layout the product uses), verifies the hashes
before and after the run, and refuses to run alongside another BVE/bridge test.
Exit codes: `0` = all gates pass, `2` = a gate failed, `3` = preflight HOLD.

Recorded but not judged: `va-usage.csv` (committed/reserved bytes of the x86
process at each checkpoint) and `perf.txt` (200 x 1 MiB uploads).

## Coverage - 17 cases

| Case | What it checks |
|---|---|
| `upload-1024x8192` (32 MiB) | first size that exceeds the 16 MiB single-blob budget |
| `upload-4096x4096` (64 MiB) | 4:4 aspect, split into many parts |
| `upload-2048x16384` (128 MiB) | the size that aborted the host process before 1.0.2-beta |
| `upload-8192x8192` (256 MiB) | largest size the D3D9 limits allow |
| `boundary-single-max` (16 MiB - 16 KiB) | still one blob |
| `boundary-single-plus-row` | one row over the single-blob budget: split path, last part is one row |
| `boundary-chunk-exact` (32 MiB) | exactly N parts, no remainder |
| `boundary-chunk-plus-one` | N parts plus a one-row remainder |
| `odd-width-1000x9000` | row length not a multiple of the part budget |
| `partial-rect` | a sub-rectangle lock/unlock of a larger surface |
| `offscreen-plain-2048x2048` | offscreen-plain surface (not a texture) |
| `compressed-dxt1-4096x4096` | block-compressed rows |
| `compressed-dxt5-2048x2048` | block-compressed rows, 16 bytes per block |
| `discard-plain-2048x2048` | `D3DLOCK_DISCARD` twice in a row |
| `ring-wrap` | six mid-size transfers in a row, wrapping the ring |
| `recreate` | create/upload/verify/release repeated four times |
| `perf-normal-512x512x200` | 200 x 1 MiB uploads, timed |

## Verification rule

Content is compared **byte for byte** with the pattern the test wrote. For a
surface whose full-surface response does not fit the response ring (the response
is deliberately a single blob, because the client learns about it from a command
header that is published after the payload), the test copies four 64x64 regions
into a small offscreen-plain surface with `StretchRect` on the server and reads
THAT back. Both the source and the destination are then in `D3DPOOL_DEFAULT`
(offscreen-plain), which is the only combination the stock runtime accepts as a
`StretchRect` source and that is also lockable.

## Known limits of this suite

- The 256 MiB case needs a GPU driver that can allocate that surface; if
  creation fails the case FAILs with the reported HRESULT instead of being
  skipped, so a configuration change cannot silently reduce coverage.
- `D3DPOOL_DEFAULT` + `D3DUSAGE_DYNAMIC` textures are rejected by the stock
  runtime's `LockRect` on the measured configuration (the server's real lock
  returns `D3DERR_INVALIDCALL`), so `DISCARD` is exercised on an offscreen-plain
  surface in the same pool instead.
- The suite is not part of CI: it needs a real D3D9 device.
