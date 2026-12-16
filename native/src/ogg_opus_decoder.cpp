#include "ogg_opus_decoder.h"

#include <algorithm>
#include <cstring>
#include <new>
#include <vector>

#include <ogg/ogg.h>
#include <opus.h>

namespace revoice {

namespace {

constexpr ma_uint32 kOpusRate = 48000;
constexpr int kMaxPacketSamples = 5760;
constexpr ogg_int64_t kSeekPreroll = 3840;
constexpr std::size_t kReadChunk = 8192;

struct PageEntry {
  ma_int64 offset;
  ogg_int64_t granule;
};

struct PendingPacket {
  std::vector<unsigned char> data;
  int samples;
};

struct OggOpusSource {
  ma_data_source_base base;
  ma_read_proc on_read = nullptr;
  ma_seek_proc on_seek = nullptr;
  ma_tell_proc on_tell = nullptr;
  void* io = nullptr;
  ogg_sync_state sync{};
  ogg_stream_state stream{};
  bool stream_ready = false;
  long serial = 0;
  OpusDecoder* decoder = nullptr;
  int channels = 0;
  ogg_int64_t pre_skip = 0;
  ogg_int64_t end_granule = 0;
  std::vector<PageEntry> pages;
  std::vector<PendingPacket> pending;
  std::size_t pending_index = 0;
  ogg_int64_t pending_position = 0;
  ogg_int64_t previous_granule = -1;
  std::vector<float> pcm;
  int pcm_offset = 0;
  int pcm_count = 0;
  ogg_int64_t pcm_position = 0;
  ma_uint64 cursor = 0;
  ogg_int64_t discard_until = 0;
  bool end_of_stream = false;
  bool resynced = false;

  ~OggOpusSource() {
    if (decoder != nullptr) {
      opus_decoder_destroy(decoder);
    }
    if (stream_ready) {
      ogg_stream_clear(&stream);
    }
    ogg_sync_clear(&sync);
  }

  ma_uint64 length() const {
    return end_granule > pre_skip ? static_cast<ma_uint64>(end_granule - pre_skip) : 0;
  }

  bool seekBytes(ma_int64 offset) {
    if (on_seek(io, offset, ma_seek_origin_start) != MA_SUCCESS) {
      return false;
    }
    ogg_sync_reset(&sync);
    return true;
  }

  bool feed() {
    char* buffer = ogg_sync_buffer(&sync, static_cast<long>(kReadChunk));
    if (buffer == nullptr) {
      return false;
    }
    size_t got = 0;
    const ma_result result = on_read(io, buffer, kReadChunk, &got);
    if (got == 0 || (result != MA_SUCCESS && result != MA_AT_END)) {
      return false;
    }
    ogg_sync_wrote(&sync, static_cast<long>(got));
    return true;
  }

  bool nextPage(ogg_page& page) {
    for (;;) {
      const int result = ogg_sync_pageout(&sync, &page);
      if (result == 1) {
        return true;
      }
      if (result == 0 && !feed()) {
        return false;
      }
    }
  }

  bool readHeaders() {
    ogg_page page;
    ogg_packet packet;
    int headers = 0;
    while (headers < 2) {
      if (!nextPage(page)) {
        return false;
      }
      if (!stream_ready) {
        if (!ogg_page_bos(&page)) {
          return false;
        }
        serial = ogg_page_serialno(&page);
        if (ogg_stream_init(&stream, static_cast<int>(serial)) != 0) {
          return false;
        }
        stream_ready = true;
      }
      if (ogg_page_serialno(&page) != serial) {
        continue;
      }
      if (ogg_stream_pagein(&stream, &page) != 0) {
        return false;
      }
      while (headers < 2 && ogg_stream_packetout(&stream, &packet) == 1) {
        if (headers == 0) {
          if (packet.bytes < 19 || std::memcmp(packet.packet, "OpusHead", 8) != 0) {
            return false;
          }
          channels = packet.packet[9];
          pre_skip = static_cast<ogg_int64_t>(packet.packet[10] | (packet.packet[11] << 8));
          const int mapping = packet.packet[18];
          if (mapping != 0 || channels < 1 || channels > 2) {
            return false;
          }
        } else if (packet.bytes < 8 || std::memcmp(packet.packet, "OpusTags", 8) != 0) {
          return false;
        }
        ++headers;
      }
    }
    return true;
  }

  bool buildIndex() {
    ma_int64 offset = 0;
    if (on_seek(io, 0, ma_seek_origin_start) != MA_SUCCESS) {
      return false;
    }
    ogg_sync_reset(&sync);
    ma_int64 consumed = 0;
    ogg_page page;
    for (;;) {
      const int result = ogg_sync_pageseek(&sync, &page);
      if (result == 0) {
        if (!feed()) {
          break;
        }
        continue;
      }
      if (result < 0) {
        consumed += -result;
        continue;
      }
      offset = consumed;
      consumed += result;
      if (ogg_page_serialno(&page) != serial) {
        continue;
      }
      const ogg_int64_t granule = ogg_page_granulepos(&page);
      if (granule > 0) {
        pages.push_back({offset, granule});
        end_granule = std::max(end_granule, granule);
      }
      if (ogg_page_eos(&page)) {
        break;
      }
    }
    return true;
  }

  void resetDecoding() {
    ogg_stream_reset(&stream);
    opus_decoder_ctl(decoder, OPUS_RESET_STATE);
    pending.clear();
    pending_index = 0;
    pcm_offset = 0;
    pcm_count = 0;
    end_of_stream = false;
  }

  bool loadPage() {
    ogg_page page;
    ogg_packet packet;
    for (;;) {
      if (!nextPage(page)) {
        return false;
      }
      if (ogg_page_serialno(&page) != serial) {
        continue;
      }
      if (resynced) {
        resynced = false;
        if (ogg_page_continued(&page)) {
          previous_granule = -1;
        }
      }
      if (ogg_stream_pagein(&stream, &page) != 0) {
        continue;
      }
      pending.clear();
      pending_index = 0;
      int total = 0;
      for (;;) {
        const int result = ogg_stream_packetout(&stream, &packet);
        if (result == 0) {
          break;
        }
        if (result < 0) {
          continue;
        }
        const int samples = opus_packet_get_nb_samples(packet.packet, static_cast<opus_int32>(packet.bytes),
                                                       static_cast<opus_int32>(kOpusRate));
        if (samples <= 0) {
          continue;
        }
        PendingPacket entry;
        entry.data.assign(packet.packet, packet.packet + packet.bytes);
        entry.samples = samples;
        pending.push_back(std::move(entry));
        total += samples;
      }
      const ogg_int64_t granule = ogg_page_granulepos(&page);
      const bool eos = ogg_page_eos(&page) != 0;
      if (granule < 0) {
        if (previous_granule >= 0) {
          pending_position = previous_granule;
          previous_granule += total;
        } else {
          pending.clear();
        }
      } else {
        const ogg_int64_t backward = granule - total;
        if (previous_granule >= 0 && (eos || backward < previous_granule)) {
          pending_position = previous_granule;
        } else {
          pending_position = backward;
        }
        previous_granule = granule;
      }
      if (eos) {
        end_of_stream = true;
      }
      if (!pending.empty()) {
        return true;
      }
      if (end_of_stream) {
        return false;
      }
    }
  }

  bool decodeNext() {
    while (pending_index >= pending.size()) {
      if (end_of_stream || !loadPage()) {
        return false;
      }
    }
    const PendingPacket& packet = pending[pending_index++];
    const int decoded = opus_decode_float(decoder, packet.data.data(), static_cast<opus_int32>(packet.data.size()),
                                          pcm.data(), kMaxPacketSamples, 0);
    pcm_position = pending_position;
    pending_position += packet.samples;
    if (decoded <= 0) {
      pcm_offset = 0;
      pcm_count = 0;
      return true;
    }
    ogg_int64_t start = pcm_position;
    ogg_int64_t stop = pcm_position + decoded;
    const ogg_int64_t lower = std::max(pre_skip, discard_until);
    if (start < lower) {
      start = std::min(lower, stop);
    }
    if (end_granule > 0 && stop > end_granule) {
      stop = std::max(start, end_granule);
    }
    pcm_offset = static_cast<int>(start - pcm_position);
    pcm_count = static_cast<int>(stop - start);
    pcm_position = start;
    return true;
  }

  ma_result read(float* out, ma_uint64 frames, ma_uint64* frames_read) {
    ma_uint64 total = 0;
    while (total < frames) {
      if (pcm_count == 0) {
        if (!decodeNext()) {
          break;
        }
        continue;
      }
      const ma_uint64 take = std::min<ma_uint64>(frames - total, static_cast<ma_uint64>(pcm_count));
      if (out != nullptr) {
        std::memcpy(out + total * static_cast<ma_uint64>(channels),
                    pcm.data() + static_cast<std::size_t>(pcm_offset) * static_cast<std::size_t>(channels),
                    static_cast<std::size_t>(take) * static_cast<std::size_t>(channels) * sizeof(float));
      }
      pcm_offset += static_cast<int>(take);
      pcm_count -= static_cast<int>(take);
      pcm_position += static_cast<ogg_int64_t>(take);
      total += take;
    }
    cursor = pcm_position > pre_skip ? static_cast<ma_uint64>(pcm_position - pre_skip) : cursor + total;
    if (frames_read != nullptr) {
      *frames_read = total;
    }
    if (total == 0 && frames > 0) {
      return MA_AT_END;
    }
    return MA_SUCCESS;
  }

  ma_result seek(ma_uint64 frame) {
    const ma_uint64 limit = length();
    if (frame > limit) {
      frame = limit;
    }
    const ogg_int64_t target = static_cast<ogg_int64_t>(frame) + pre_skip;
    const ogg_int64_t preroll_target = std::max<ogg_int64_t>(0, target - kSeekPreroll);
    ma_int64 offset = -1;
    ogg_int64_t known = -1;
    for (const PageEntry& page : pages) {
      if (page.granule <= preroll_target) {
        offset = page.offset;
        known = page.granule;
      } else {
        break;
      }
    }
    resetDecoding();
    if (offset < 0) {
      if (!seekBytes(0) || !readHeaders()) {
        return MA_ERROR;
      }
      previous_granule = 0;
    } else {
      if (!seekBytes(offset)) {
        return MA_ERROR;
      }
      ogg_page page;
      if (!nextPage(page)) {
        return MA_ERROR;
      }
      previous_granule = known;
      resynced = true;
    }
    discard_until = target;
    pcm_position = target;
    cursor = frame;
    return MA_SUCCESS;
  }
};

ma_result sourceRead(ma_data_source* source, void* out, ma_uint64 frames, ma_uint64* frames_read) {
  return static_cast<OggOpusSource*>(source)->read(static_cast<float*>(out), frames, frames_read);
}

ma_result sourceSeek(ma_data_source* source, ma_uint64 frame) {
  return static_cast<OggOpusSource*>(source)->seek(frame);
}

ma_result sourceFormat(ma_data_source* source, ma_format* format, ma_uint32* channels, ma_uint32* sample_rate,
                       ma_channel* channel_map, size_t channel_map_capacity) {
  auto* self = static_cast<OggOpusSource*>(source);
  if (format != nullptr) {
    *format = ma_format_f32;
  }
  if (channels != nullptr) {
    *channels = static_cast<ma_uint32>(self->channels);
  }
  if (sample_rate != nullptr) {
    *sample_rate = kOpusRate;
  }
  if (channel_map != nullptr) {
    ma_channel_map_init_standard(ma_standard_channel_map_vorbis, channel_map, channel_map_capacity,
                                 static_cast<ma_uint32>(self->channels));
  }
  return MA_SUCCESS;
}

ma_result sourceCursor(ma_data_source* source, ma_uint64* cursor) {
  *cursor = static_cast<OggOpusSource*>(source)->cursor;
  return MA_SUCCESS;
}

ma_result sourceLength(ma_data_source* source, ma_uint64* length) {
  *length = static_cast<OggOpusSource*>(source)->length();
  return MA_SUCCESS;
}

ma_data_source_vtable g_source_vtable = {sourceRead, sourceSeek, sourceFormat, sourceCursor, sourceLength, nullptr, 0};

ma_result backendInit(void* user_data, ma_read_proc on_read, ma_seek_proc on_seek, ma_tell_proc on_tell, void* io,
                      const ma_decoding_backend_config* config, const ma_allocation_callbacks* allocation,
                      ma_data_source** backend) {
  (void)user_data;
  (void)config;
  (void)allocation;
  if (on_read == nullptr || on_seek == nullptr || backend == nullptr) {
    return MA_INVALID_ARGS;
  }
  char magic[4] = {};
  size_t got = 0;
  if (on_read(io, magic, sizeof(magic), &got) != MA_SUCCESS || got != sizeof(magic) ||
      std::memcmp(magic, "OggS", 4) != 0) {
    return MA_INVALID_FILE;
  }
  auto* source = new (std::nothrow) OggOpusSource();
  if (source == nullptr) {
    return MA_OUT_OF_MEMORY;
  }
  ma_data_source_config base_config = ma_data_source_config_init();
  base_config.vtable = &g_source_vtable;
  if (ma_data_source_init(&base_config, &source->base) != MA_SUCCESS) {
    delete source;
    return MA_ERROR;
  }
  source->on_read = on_read;
  source->on_seek = on_seek;
  source->on_tell = on_tell;
  source->io = io;
  ogg_sync_init(&source->sync);
  bool ok = false;
  try {
    ok = source->seekBytes(0) && source->readHeaders() && source->buildIndex();
    if (ok) {
      int error = OPUS_OK;
      source->decoder = opus_decoder_create(static_cast<opus_int32>(kOpusRate), source->channels, &error);
      ok = source->decoder != nullptr && error == OPUS_OK;
    }
    if (ok) {
      source->pcm.assign(static_cast<std::size_t>(kMaxPacketSamples) * static_cast<std::size_t>(source->channels),
                         0.0f);
      ok = source->seek(0) == MA_SUCCESS;
    }
  } catch (...) {
    ok = false;
  }
  if (!ok) {
    ma_data_source_uninit(&source->base);
    delete source;
    return MA_INVALID_FILE;
  }
  *backend = &source->base;
  return MA_SUCCESS;
}

void backendUninit(void* user_data, ma_data_source* backend, const ma_allocation_callbacks* allocation) {
  (void)user_data;
  (void)allocation;
  auto* source = reinterpret_cast<OggOpusSource*>(backend);
  ma_data_source_uninit(&source->base);
  delete source;
}

ma_decoding_backend_vtable g_backend_vtable = {backendInit, nullptr, nullptr, nullptr, backendUninit};

}

ma_decoding_backend_vtable* oggOpusDecodingBackend() {
  return &g_backend_vtable;
}

}
