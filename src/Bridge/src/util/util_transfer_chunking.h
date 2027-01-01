/*
 * Copyright (c) 2022-2023, NVIDIA CORPORATION. All rights reserved.
 *
 * Permission is hereby granted, free of charge, to any person obtaining a
 * copy of this software and associated documentation files (the "Software"),
 * to deal in the Software without restriction, including without limitation
 * the rights to use, copy, modify, merge, publish, distribute, sublicense,
 * and/or sell copies of the Software, and to permit persons to whom the
 * Software is furnished to do so, subject to the following conditions:
 *
 * The above copyright notice and this permission notice shall be included in
 * all copies or substantial portions of the Software.
 *
 * THE SOFTWARE IS PROVIDED "AS IS", WITHOUT WARRANTY OF ANY KIND, EXPRESS OR
 * IMPLIED, INCLUDING BUT NOT LIMITED TO THE WARRANTIES OF MERCHANTABILITY,
 * FITNESS FOR A PARTICULAR PURPOSE AND NONINFRINGEMENT.  IN NO EVENT SHALL
 * THE AUTHORS OR COPYRIGHT HOLDERS BE LIABLE FOR ANY CLAIM, DAMAGES OR OTHER
 * LIABILITY, WHETHER IN AN ACTION OF CONTRACT, TORT OR OTHERWISE, ARISING
 * FROM, OUT OF OR IN CONNECTION WITH THE SOFTWARE OR THE USE OR OTHER
 * DEALINGS IN THE SOFTWARE.
 */
#ifndef UTIL_TRANSFER_CHUNKING_H_
#define UTIL_TRANSFER_CHUNKING_H_

#include <algorithm>
#include <cstddef>
#include <cstdint>

namespace bridge_util {

  // A rectangular surface region travels over a size-prefixed circular data
  // queue. The queue is a fixed-size ring (96 MiB for the client->server
  // direction), so a single blob can never be larger than the ring: the ring
  // handler treats that as an unrecoverable "write larger than buffer" error
  // and terminates the host process.
  //
  // This header holds the pure planning logic that decides whether a transfer
  // is sent as one blob (the historical wire format, byte-identical for every
  // size that worked before) or split into several row-aligned blobs.
  //
  // Wire formats:
  //   single : [size][row0][row1]...[rowN-1]
  //   chunked: [chunkCount] then chunkCount blobs, each [size][rows...]
  //
  // Chunk boundaries always fall on a row boundary and every chunk holds a
  // whole number of rows, so both ends can walk the payload with the same
  // per-row copy they already use and no extra staging copy is required.

  struct TransferChunkLimits {
    // Payload capacity of the data ring in bytes (the command-queue area is
    // already excluded by the channel). Used to bound the chunk size.
    size_t ringBytes = 0;
    // Largest transfer that is still sent as ONE blob. Kept well below the
    // ring so that ordinary textures keep the historical representation.
    size_t singleBlobMaxBytes = 0;
    // Preferred payload of one blob when the transfer has to be split.
    size_t targetChunkBytes = 0;
  };

  struct TransferChunkPlan {
    size_t rowSize = 0;       // bytes per row, contiguous (no padding between rows)
    size_t numRows = 0;       // rows in the transferred region
    size_t rowsPerChunk = 0;  // rows in every chunk except possibly the last
    size_t chunkCount = 1;    // number of blobs to send
    bool chunked = false;     // true => the extended wire format is used
    bool fits = true;         // false => not even one row fits the ring

    size_t totalBytes() const {
      return static_cast<size_t>(static_cast<uint64_t>(rowSize) * numRows);
    }

    // Rows carried by chunk `index` (the last chunk is usually shorter).
    size_t rowsInChunk(const size_t index) const {
      const size_t first = index * rowsPerChunk;
      if (first >= numRows) return 0;
      return std::min(rowsPerChunk, numRows - first);
    }

    size_t bytesInChunk(const size_t index) const {
      return rowsInChunk(index) * rowSize;
    }
  };

  // Decides the transfer shape.
  //
  //  * rowSize:  bytes of one row (calcRowSize)
  //  * numRows:  number of rows (calcStride over the region height)
  //  * limits:   ring capacity and the two byte budgets
  //
  // The result is deterministic and depends only on its arguments, so the
  // receiving side can re-derive the same numbers from the metadata that is
  // already on the wire (row size + rectangle) and cross-check the producer.
  inline TransferChunkPlan planTransfer(const size_t rowSize,
                                        const size_t numRows,
                                        const TransferChunkLimits& limits) {
    TransferChunkPlan plan;
    plan.rowSize = rowSize;
    plan.numRows = numRows;
    if (rowSize == 0 || numRows == 0) {
      // Empty transfer: keep the historical single (zero-length) blob.
      plan.rowsPerChunk = numRows;
      plan.chunkCount = 1;
      return plan;
    }

    // A blob length travels as a single 32-bit word, so it can never exceed
    // that even if the ring were larger.
    constexpr uint64_t kMaxBlobBytes = 0xFFFFFFFFull;
    const uint64_t total = static_cast<uint64_t>(rowSize) * static_cast<uint64_t>(numRows);
    const uint64_t singleMax = std::min<uint64_t>(limits.singleBlobMaxBytes, kMaxBlobBytes);
    if (total <= singleMax) {
      // Historical path: one blob, no chunk count, no flag.
      plan.rowsPerChunk = numRows;
      plan.chunkCount = 1;
      return plan;
    }

    const uint64_t ringBytes = static_cast<uint64_t>(limits.ringBytes);
    // At most half the ring, so the consumer can drain the previous chunk
    // while the next one is being produced.
    const uint64_t halfRing = ringBytes / 2;
    uint64_t budget = std::min<uint64_t>(limits.targetChunkBytes, halfRing);
    if (budget == 0) budget = halfRing;
    if (budget == 0) budget = static_cast<uint64_t>(rowSize);

    uint64_t rowsPerChunk = budget / static_cast<uint64_t>(rowSize);
    if (rowsPerChunk == 0) rowsPerChunk = 1;
    const uint64_t chunkBytes = rowsPerChunk * static_cast<uint64_t>(rowSize);

    plan.chunked = true;
    plan.rowsPerChunk = static_cast<size_t>(rowsPerChunk);
    plan.chunkCount = static_cast<size_t>((static_cast<uint64_t>(numRows) + rowsPerChunk - 1) / rowsPerChunk);
    // A chunk must fit the ring as one contiguous blob; if a single row is
    // already too large there is no way to move the data and the caller has
    // to fail cleanly instead of letting the ring terminate the process.
    plan.fits = (chunkBytes <= kMaxBlobBytes) && (ringBytes == 0 || chunkBytes <= ringBytes);
    return plan;
  }

  // Convenience: the limits used by the surface upload path (client -> server).
  inline TransferChunkLimits makeUploadChunkLimits(const size_t ringBytes) {
    TransferChunkLimits limits;
    limits.ringBytes = ringBytes;
    limits.singleBlobMaxBytes = std::min<size_t>(ringBytes / 4, static_cast<size_t>(16) << 20);
    limits.targetChunkBytes = std::min<size_t>(ringBytes / 8, static_cast<size_t>(4) << 20);
    return limits;
  }

} // namespace bridge_util

#endif // UTIL_TRANSFER_CHUNKING_H_
