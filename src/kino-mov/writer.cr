require "kino-mp4"

module Kino::MOV
  # Video codecs supported by `Kino::MOV::Writer`.
  enum VideoCodec
    # H.264 / AVC (`avc1` with `avcC`)
    H264
    # H.265 / HEVC (`hvc1` with `hvcC`)
    HEVC
    # Apple ProRes 422 Proxy (`apco`)
    ProResProxy
    # Apple ProRes 422 LT (`apcs`)
    ProResLT
    # Apple ProRes 422 (`apcn`)
    ProRes422
    # Apple ProRes 422 HQ (`apch`)
    ProRes422HQ
    # Apple ProRes 4444 (`ap4h`)
    ProRes4444
    # Apple ProRes 4444 XQ (`ap4x`)
    ProRes4444XQ

    def fourcc : String
      case self
      when H264         then "avc1"
      when HEVC         then "hvc1"
      when ProResProxy  then "apco"
      when ProResLT     then "apcs"
      when ProRes422    then "apcn"
      when ProRes422HQ  then "apch"
      when ProRes4444   then "ap4h"
      when ProRes4444XQ then "ap4x"
      else                   raise Error.new("Unsupported video codec: #{self}")
      end
    end

    def prores? : Bool
      case self
      when ProResProxy, ProResLT, ProRes422, ProRes422HQ, ProRes4444, ProRes4444XQ
        true
      else
        false
      end
    end

    def depth : UInt16
      (self == ProRes4444 || self == ProRes4444XQ) ? 0x0020_u16 : 0x0018_u16
    end

    def compressor_name : String
      case self
      when ProResProxy  then "Apple ProRes 422 Proxy"
      when ProResLT     then "Apple ProRes 422 LT"
      when ProRes422    then "Apple ProRes 422"
      when ProRes422HQ  then "Apple ProRes 422 HQ"
      when ProRes4444   then "Apple ProRes 4444"
      when ProRes4444XQ then "Apple ProRes 4444 XQ"
      else                   ""
      end
    end

    def self.from_fourcc?(fourcc : String) : self?
      case fourcc
      when "avc1" then H264
      when "hvc1" then HEVC
      when "apco" then ProResProxy
      when "apcs" then ProResLT
      when "apcn" then ProRes422
      when "apch" then ProRes422HQ
      when "ap4h" then ProRes4444
      when "ap4x" then ProRes4444XQ
      else             nil
      end
    end
  end

  # Audio codecs supported by `Kino::MOV::Writer`.
  enum AudioCodec
    # MPEG-4 AAC (`mp4a` with `esds` AudioSpecificConfig)
    AAC
    # Apple Lossless (`alac` with 24-byte magic cookie)
    ALAC
    # 16-bit signed little-endian PCM (`sowt`)
    SOWT
    # 16-bit signed big-endian PCM (`twos`)
    TWOS
    # 32-bit IEEE floating-point PCM (`fl32`)
    FL32

    def fourcc : String
      case self
      when AAC  then "mp4a"
      when ALAC then "alac"
      when SOWT then "sowt"
      when TWOS then "twos"
      when FL32 then "fl32"
      else           raise Error.new("Unsupported audio codec: #{self}")
      end
    end

    def pcm? : Bool
      self == SOWT || self == TWOS || self == FL32
    end

    def default_bits_per_sample : Int32
      self == FL32 ? 32 : 16
    end
  end

  # Configuration for a video track in QuickTime `.mov` (H.264, HEVC, or Apple ProRes).
  struct VideoTrackConfig
    getter codec : VideoCodec
    getter width : Int32
    getter height : Int32
    getter timescale : UInt32
    getter sps : Bytes
    getter pps : Bytes
    getter codec_config : Bytes

    # Backwards-compatible H.264/AVC (`avc1`) constructor taking raw SPS and PPS NAL units.
    def initialize(@width : Int32, @height : Int32, @timescale : UInt32, @sps : Bytes, @pps : Bytes)
      raise ArgumentError.new("Video dimensions must be positive") unless @width > 0 && @height > 0
      raise ArgumentError.new("Video timescale must be positive") unless @timescale > 0
      raise ArgumentError.new("H.264 SPS must be at least 4 bytes") if @sps.size < 4
      raise ArgumentError.new("H.264 PPS cannot be empty") if @pps.empty?
      @codec = VideoCodec::H264
      @codec_config = Bytes.empty
    end

    # Multi-codec video track constructor:
    # - `VideoCodec::H264`: raw `avcC` payload (at least 7 bytes)
    # - `VideoCodec::HEVC`: raw `hvcC` `HEVCDecoderConfigurationRecord` (at least 23 bytes)
    # - Apple ProRes (`ProResProxy`, `ProResLT`, `ProRes422`, `ProRes422HQ`,
    #   `ProRes4444`, `ProRes4444XQ`): no `codec_config` required
    def initialize(
      @codec : VideoCodec,
      @width : Int32,
      @height : Int32,
      @timescale : UInt32,
      @codec_config : Bytes = Bytes.empty,
    )
      raise ArgumentError.new("Video dimensions must be positive") unless @width > 0 && @height > 0
      raise ArgumentError.new("Video timescale must be positive") unless @timescale > 0
      if @codec == VideoCodec::H264 && @codec_config.size < 7
        raise ArgumentError.new("H.264 avcC config must be at least 7 bytes")
      end
      if @codec == VideoCodec::HEVC && @codec_config.size < 23
        raise ArgumentError.new("HEVC hvcC config must be at least 23 bytes")
      end
      @sps = Bytes.empty
      @pps = Bytes.empty
    end

    def self.h264(width : Int32, height : Int32, timescale : UInt32, sps : Bytes, pps : Bytes) : self
      new(width, height, timescale, sps, pps)
    end

    def self.hevc(width : Int32, height : Int32, timescale : UInt32, hvcc : Bytes) : self
      new(VideoCodec::HEVC, width, height, timescale, hvcc)
    end

    def self.prores(codec : VideoCodec, width : Int32, height : Int32, timescale : UInt32) : self
      raise ArgumentError.new("Expected a ProRes video codec, got #{codec}") unless codec.prores?
      new(codec, width, height, timescale)
    end
  end

  # Configuration for an audio track in QuickTime `.mov` (AAC, ALAC, or PCM).
  struct AudioTrackConfig
    getter codec : AudioCodec
    getter sample_rate : Int32
    getter channels : Int32
    getter bits_per_sample : Int32
    getter codec_config : Bytes
    getter bitrate : UInt32

    def initialize(
      @codec : AudioCodec,
      @sample_rate : Int32,
      @channels : Int32,
      @codec_config : Bytes = Bytes.empty,
      bits_per_sample : Int32? = nil,
      @bitrate : UInt32 = 192_000_u32,
    )
      @bits_per_sample = bits_per_sample || @codec.default_bits_per_sample
      raise ArgumentError.new("Audio sample rate must be positive") unless @sample_rate > 0
      raise ArgumentError.new("Audio channels must be positive") unless @channels > 0
      raise ArgumentError.new("Audio bits_per_sample must be positive") unless @bits_per_sample > 0
      if @codec == AudioCodec::AAC && @codec_config.empty?
        raise ArgumentError.new("AAC track requires non-empty AudioSpecificConfig")
      end
      if @codec == AudioCodec::ALAC && @codec_config.size < 24
        raise ArgumentError.new("ALAC track requires at least 24-byte magic cookie")
      end
    end

    def bytes_per_sample : Int32
      @bits_per_sample // 8
    end

    def bytes_per_frame : Int32
      bytes_per_sample * @channels
    end
  end

  # Configuration for a `tx3g` subtitle track in QuickTime `.mov`.
  struct SubtitleTrackConfig
    getter timescale : UInt32
    getter language : String
    getter width : Int32
    getter height : Int32

    def initialize(
      @timescale : UInt32 = 1000_u32,
      @language : String = "und",
      @width : Int32 = 0,
      @height : Int32 = 0,
    )
      raise ArgumentError.new("Subtitle timescale must be positive") unless @timescale > 0
    end
  end

  # Pure-Crystal QuickTime (`.mov`) muxer producing valid `ftyp` (`qt  `),
  # `wide` + `mdat`, and `moov` files with video (H.264 `avc1`, HEVC `hvc1`,
  # Apple ProRes `apco`/`apcs`/`apcn`/`apch`/`ap4h`/`ap4x`), audio (AAC, ALAC,
  # PCM `sowt`/`twos`/`fl32`), and subtitle (`tx3g`) tracks.
  class Writer
    private record SampleEntry, offset : UInt64, size : UInt32, duration : UInt32, keyframe : Bool, cts_offset : Int32 = 0
    private record PcmChunk, offset : UInt64, frame_count : UInt32

    getter path : String?
    getter video_config : VideoTrackConfig?
    getter audio_config : AudioTrackConfig?
    getter subtitle_config : SubtitleTrackConfig?
    getter metadata : Hash(String, String)
    getter video_samples = 0
    getter audio_samples = 0
    getter subtitle_samples = 0
    getter? finished = false
    getter? closed = false

    @io : IO?
    @mdat_path : String? = nil
    @mdat_io : IO? = nil
    @mdat_bytes = 0_u64
    @video_entries = [] of SampleEntry
    @audio_entries = [] of SampleEntry
    @pcm_chunks = [] of PcmChunk
    @pcm_total_frames = 0_u64
    @subtitle_entries = [] of SampleEntry

    # Opens a `Kino::MOV::Writer`, yields it to the block, finishes it on normal
    # completion, and always closes it when the block exits. Returns the
    # block's value.
    def self.open(*args, **kwargs, &)
      writer = new(*args, **kwargs)
      begin
        result = yield writer
        writer.finish unless writer.finished? || writer.closed?
        result
      ensure
        writer.close
      end
    end

    # Creates a QuickTime `.mov` writer targeting a file at *path*.
    def initialize(
      path : String,
      @video_config : VideoTrackConfig? = nil,
      @audio_config : AudioTrackConfig? = nil,
      @subtitle_config : SubtitleTrackConfig? = nil,
      metadata : Hash(String, String) = {} of String => String,
    )
      raise ArgumentError.new("MOV output path cannot be empty") if path.empty?
      @path = path
      @io = nil
      @metadata = metadata.dup
      Dir.mkdir_p(File.dirname(path))
      mdat_path = "#{path}.#{Process.pid}.#{object_id}.mdat"
      @mdat_path = mdat_path
      @mdat_io = File.open(mdat_path, "wb")
    end

    # Creates a QuickTime `.mov` writer targeting any Crystal `IO`.
    def initialize(
      io : IO,
      @video_config : VideoTrackConfig? = nil,
      @audio_config : AudioTrackConfig? = nil,
      @subtitle_config : SubtitleTrackConfig? = nil,
      metadata : Hash(String, String) = {} of String => String,
    )
      @path = nil
      @io = io
      @metadata = metadata.dup
      @mdat_io = IO::Memory.new
    end

    # Writes one raw H.264/HEVC NAL unit (no Annex-B start code), prepending the
    # 4-byte big-endian length prefix.
    def write_video_nal(nal : Bytes, duration : UInt32, *, keyframe : Bool, cts_offset : Int32 = 0) : Nil
      raise ArgumentError.new("Video NAL unit cannot be empty") if nal.empty?
      avcc = Bytes.new(4 + nal.size)
      IO::ByteFormat::BigEndian.encode(nal.size.to_u32, avcc[0, 4])
      avcc[4, nal.size].copy_from(nal)
      write_video_sample(avcc, duration, keyframe: keyframe, cts_offset: cts_offset)
    end

    # Writes one encoded video sample (AVCC/HVCC length-prefixed access unit or
    # Apple ProRes frame).
    def write_video_sample(avcc_payload : Bytes, duration : UInt32, *, keyframe : Bool = true, cts_offset : Int32 = 0) : Nil
      ensure_open!
      raise Error.new("Video track configuration must be set before writing video samples") unless @video_config
      raise ArgumentError.new("Video sample cannot be empty") if avcc_payload.empty?
      raise ArgumentError.new("Sample duration must be positive") unless duration > 0

      offset = append_mdat(avcc_payload)
      @video_entries << SampleEntry.new(offset, avcc_payload.size.to_u32, duration, keyframe, cts_offset)
      @video_samples += 1
    end

    # Writes one audio packet (for AAC/ALAC) or one chunk of interleaved PCM
    # samples (for `sowt`/`twos`/`fl32`).
    #
    # For PCM tracks, *duration* is optional and defaults to the number of PCM
    # frames in *payload* (`payload.size // bytes_per_frame`).
    def write_audio_sample(payload : Bytes, duration : UInt32? = nil) : Nil
      ensure_open!
      ac = @audio_config || raise Error.new("Audio track configuration must be set before writing audio samples")
      raise ArgumentError.new("Audio sample cannot be empty") if payload.empty?

      if ac.codec.pcm?
        bpf = ac.bytes_per_frame
        if payload.size % bpf != 0
          raise ArgumentError.new("PCM payload size (#{payload.size}) must be a multiple of frame size (#{bpf})")
        end
        frames = (payload.size // bpf).to_u32
        raise ArgumentError.new("PCM payload must contain at least one frame") unless frames > 0
        offset = append_mdat(payload)
        @pcm_chunks << PcmChunk.new(offset, frames)
        @pcm_total_frames += frames.to_u64
        @audio_samples += frames.to_i32
      else
        dur = duration || raise ArgumentError.new("Sample duration is required for #{ac.codec} audio")
        raise ArgumentError.new("Sample duration must be positive") unless dur > 0
        offset = append_mdat(payload)
        @audio_entries << SampleEntry.new(offset, payload.size.to_u32, dur, true)
        @audio_samples += 1
      end
    end

    # Writes one UTF-8 subtitle cue as a `tx3g` text sample.
    def write_subtitle_sample(text : String, duration : UInt32) : Nil
      write_raw_subtitle_sample(Kino::MOV.encode_text_sample(text), duration)
    end

    # Writes one pre-encoded `tx3g` subtitle sample payload.
    def write_raw_subtitle_sample(payload : Bytes, duration : UInt32) : Nil
      ensure_open!
      raise Error.new("Subtitle track configuration must be set before writing subtitle samples") unless @subtitle_config
      raise ArgumentError.new("Subtitle sample cannot be empty") if payload.empty?
      raise ArgumentError.new("Sample duration must be positive") unless duration > 0

      offset = append_mdat(payload)
      @subtitle_entries << SampleEntry.new(offset, payload.size.to_u32, duration, true)
      @subtitle_samples += 1
    end

    # Finalizes the QuickTime `.mov` output (`ftyp` + `wide` + `mdat` + `moov`).
    def finish : Nil
      return if @finished
      raise Error.new("MOV writer was aborted") if @closed

      close_mdat_staging

      if @video_entries.empty? && @audio_entries.empty? && @pcm_chunks.empty? && @subtitle_entries.empty?
        cleanup_temp
        @finished = true
        return
      end

      ftyp = build_ftyp
      wide = build_wide
      mdat_header_size = (@mdat_bytes + 8_u64 <= UInt32::MAX) ? 8_u64 : 16_u64
      mdat_data_offset = ftyp.size.to_u64 + wide.size.to_u64 + mdat_header_size
      use_co64 = (mdat_data_offset + @mdat_bytes) > UInt32::MAX
      moov = build_moov(mdat_data_offset, use_co64: use_co64)

      write_mov = ->(out_io : IO) do
        out_io.write(ftyp)
        out_io.write(wide)
        if mdat_header_size == 8_u64
          write_u32(out_io, (@mdat_bytes + 8_u64).to_u32)
          out_io << "mdat"
        else
          write_u32(out_io, 1_u32)
          out_io << "mdat"
          write_u64(out_io, @mdat_bytes + 16_u64)
        end
        if mp = @mdat_path
          File.open(mp, "rb") { |src_io| IO.copy(src_io, out_io) }
        elsif mem = @mdat_io.as?(IO::Memory)
          out_io.write(mem.to_slice)
        end
        out_io.write(moov)
        out_io.flush
        nil
      end

      if p = @path
        File.open(p, "wb") { |out_io| write_mov.call(out_io) }
      elsif out_io = @io
        write_mov.call(out_io)
      end

      @finished = true
    ensure
      cleanup_temp
    end

    # Aborts an unfinished write and cleans up temporary staging files.
    def close : Nil
      return if @closed
      @closed = true
      close_mdat_staging
      cleanup_temp
    end

    private def ensure_open! : Nil
      raise Error.new("MOV writer is already closed") if @closed || @finished
    end

    private def append_mdat(payload : Bytes) : UInt64
      mdat = @mdat_io || raise Error.new("MOV staging stream is closed")
      offset = @mdat_bytes
      mdat.write(payload)
      @mdat_bytes += payload.size.to_u64
      offset
    end

    private def close_mdat_staging : Nil
      if io = @mdat_io
        if io.is_a?(File)
          @mdat_io = nil
          io.flush rescue nil
          io.close rescue nil
        end
      end
    end

    private def cleanup_temp : Nil
      if mp = @mdat_path
        File.delete?(mp)
        @mdat_path = nil
      end
    end

    private def build_ftyp : Bytes
      box("ftyp") do |io|
        io << "qt  "
        write_u32(io, 0x00000200_u32)
        io << "qt  "
      end
    end

    private def build_wide : Bytes
      box("wide") { }
    end

    private def build_moov(mdat_data_offset : UInt64, *, use_co64 : Bool) : Bytes
      has_video = !@video_entries.empty? && !@video_config.nil?
      has_audio = (!@audio_entries.empty? || !@pcm_chunks.empty?) && !@audio_config.nil?
      has_subtitle = !@subtitle_entries.empty? && !@subtitle_config.nil?

      video_ticks = @video_entries.sum(&.duration.to_u64)
      video_ms = if has_video && (vc = @video_config)
                   ((video_ticks * 1000_u64) // vc.timescale.to_u64).to_u32
                 else
                   0_u32
                 end

      audio_ticks = 0_u64
      audio_ms = 0_u32
      if has_audio && (ac = @audio_config)
        audio_ticks = ac.codec.pcm? ? @pcm_total_frames : @audio_entries.sum(&.duration.to_u64)
        audio_ms = ((audio_ticks * 1000_u64) // ac.sample_rate.to_u64).to_u32
      end

      sub_ticks = @subtitle_entries.sum(&.duration.to_u64)
      sub_ms = if has_subtitle && (sc = @subtitle_config)
                 ((sub_ticks * 1000_u64) // sc.timescale.to_u64).to_u32
               else
                 0_u32
               end

      movie_ms = {video_ms, audio_ms, sub_ms}.max
      next_track_id = 1_u32
      traks = [] of Bytes

      if has_video && (vc = @video_config)
        traks << build_video_trak(next_track_id, vc, video_ms, video_ticks, mdat_data_offset, use_co64: use_co64)
        next_track_id += 1_u32
      end

      if has_audio && (ac = @audio_config)
        traks << build_audio_trak(next_track_id, ac, audio_ms, audio_ticks, mdat_data_offset, use_co64: use_co64)
        next_track_id += 1_u32
      end

      if has_subtitle && (sc = @subtitle_config)
        sub_w = sc.width > 0 ? sc.width : (@video_config.try(&.width) || 0)
        sub_h = sc.height > 0 ? sc.height : (@video_config.try(&.height) || 0)
        traks << build_subtitle_trak(next_track_id, sc, sub_w, sub_h, sub_ms, sub_ticks, mdat_data_offset, use_co64: use_co64)
        next_track_id += 1_u32
      end

      box("moov") do |io|
        io.write(build_mvhd(movie_ms, next_track_id))
        traks.each { |trak| io.write(trak) }
        unless @metadata.empty?
          udta = build_udta(@metadata)
          io.write(udta) unless udta.empty?
        end
      end
    end

    private def build_mvhd(duration_ms : UInt32, next_track_id : UInt32) : Bytes
      full_box("mvhd", 0_u8, 0_u32) do |io|
        write_u32(io, 0_u32)          # creation_time
        write_u32(io, 0_u32)          # modification_time
        write_u32(io, 1000_u32)       # timescale (ms)
        write_u32(io, duration_ms)    # duration
        write_u32(io, 0x00010000_u32) # rate 1.0
        write_u16(io, 0x0100_u16)     # volume 1.0
        write_zeros(io, 10)           # reserved
        write_unity_matrix(io)
        write_zeros(io, 24) # pre_defined
        write_u32(io, next_track_id)
      end
    end

    private def build_video_trak(
      track_id : UInt32,
      vc : VideoTrackConfig,
      duration_ms : UInt32,
      duration_ticks : UInt64,
      mdat_data_offset : UInt64,
      *,
      use_co64 : Bool,
    ) : Bytes
      box("trak") do |io|
        io.write(build_tkhd(track_id, duration_ms, volume: 0_u16, width: vc.width, height: vc.height))
        io.write(box("mdia") do |mdia|
          mdia.write(build_mdhd(vc.timescale, duration_ticks, "und"))
          mdia.write(build_hdlr("vide", "VideoHandler"))
          mdia.write(box("minf") do |minf|
            minf.write(full_box("vmhd", 0_u8, 1_u32) { |v| write_zeros(v, 8) })
            minf.write(build_dinf)
            minf.write(box("stbl") do |stbl|
              stbl.write(build_video_stsd(vc))
              stbl.write(build_stts(@video_entries))
              stbl.write(build_ctts(@video_entries)) if @video_entries.any? { |entry| entry.cts_offset != 0 }
              stbl.write(build_stss(@video_entries)) unless vc.codec.prores?
              stbl.write(build_stsc_single(@video_entries.empty?))
              stbl.write(build_stsz(@video_entries))
              stbl.write(build_chunk_offsets(@video_entries.map(&.offset), mdat_data_offset, use_co64: use_co64))
            end)
          end)
        end)
      end
    end

    private def build_audio_trak(
      track_id : UInt32,
      ac : AudioTrackConfig,
      duration_ms : UInt32,
      duration_ticks : UInt64,
      mdat_data_offset : UInt64,
      *,
      use_co64 : Bool,
    ) : Bytes
      box("trak") do |io|
        io.write(build_tkhd(track_id, duration_ms, volume: 0x0100_u16, width: 0, height: 0))
        io.write(box("mdia") do |mdia|
          mdia.write(build_mdhd(ac.sample_rate.to_u32, duration_ticks, "und"))
          mdia.write(build_hdlr("soun", "SoundHandler"))
          mdia.write(box("minf") do |minf|
            minf.write(full_box("smhd", 0_u8, 0_u32) { |s| write_zeros(s, 4) })
            minf.write(build_dinf)
            minf.write(box("stbl") do |stbl|
              stbl.write(build_audio_stsd(ac))
              if ac.codec.pcm?
                stbl.write(build_pcm_stts(@pcm_total_frames))
                stbl.write(build_pcm_stsc(@pcm_chunks))
                stbl.write(build_pcm_stsz(ac.bytes_per_frame.to_u32, @pcm_total_frames))
                stbl.write(build_chunk_offsets(@pcm_chunks.map(&.offset), mdat_data_offset, use_co64: use_co64))
              else
                stbl.write(build_stts(@audio_entries))
                stbl.write(build_stsc_single(@audio_entries.empty?))
                stbl.write(build_stsz(@audio_entries))
                stbl.write(build_chunk_offsets(@audio_entries.map(&.offset), mdat_data_offset, use_co64: use_co64))
              end
            end)
          end)
        end)
      end
    end

    private def build_subtitle_trak(
      track_id : UInt32,
      sc : SubtitleTrackConfig,
      width : Int32,
      height : Int32,
      duration_ms : UInt32,
      duration_ticks : UInt64,
      mdat_data_offset : UInt64,
      *,
      use_co64 : Bool,
    ) : Bytes
      box("trak") do |io|
        io.write(build_tkhd(track_id, duration_ms, volume: 0_u16, width: width, height: height))
        io.write(box("mdia") do |mdia|
          mdia.write(build_mdhd(sc.timescale, duration_ticks, sc.language))
          mdia.write(build_hdlr("sbtl", "SubtitleHandler"))
          mdia.write(box("minf") do |minf|
            minf.write(full_box("nmhd", 0_u8, 0_u32) { })
            minf.write(build_dinf)
            minf.write(box("stbl") do |stbl|
              stbl.write(build_tx3g_stsd)
              stbl.write(build_stts(@subtitle_entries))
              stbl.write(build_stsc_single(@subtitle_entries.empty?))
              stbl.write(build_stsz(@subtitle_entries))
              stbl.write(build_chunk_offsets(@subtitle_entries.map(&.offset), mdat_data_offset, use_co64: use_co64))
            end)
          end)
        end)
      end
    end

    private def build_tkhd(track_id : UInt32, duration_ms : UInt32, *, volume : UInt16,
                           width : Int32, height : Int32) : Bytes
      full_box("tkhd", 0_u8, 3_u32) do |io|
        write_u32(io, 0_u32)
        write_u32(io, 0_u32)
        write_u32(io, track_id)
        write_u32(io, 0_u32)
        write_u32(io, duration_ms)
        write_zeros(io, 8)
        write_u16(io, 0_u16)
        write_u16(io, 0_u16)
        write_u16(io, volume)
        write_u16(io, 0_u16)
        write_unity_matrix(io)
        write_u32(io, width.to_u32 << 16)
        write_u32(io, height.to_u32 << 16)
      end
    end

    private def build_mdhd(timescale : UInt32, duration : UInt64, language : String) : Bytes
      lang_bits = encode_iso639_language(language)
      if duration <= UInt32::MAX
        full_box("mdhd", 0_u8, 0_u32) do |io|
          write_u32(io, 0_u32)
          write_u32(io, 0_u32)
          write_u32(io, timescale)
          write_u32(io, duration.to_u32)
          write_u16(io, lang_bits)
          write_u16(io, 0_u16)
        end
      else
        full_box("mdhd", 1_u8, 0_u32) do |io|
          write_u64(io, 0_u64)
          write_u64(io, 0_u64)
          write_u32(io, timescale)
          write_u64(io, duration)
          write_u16(io, lang_bits)
          write_u16(io, 0_u16)
        end
      end
    end

    private def encode_iso639_language(lang : String) : UInt16
      return 0x55C4_u16 unless lang.bytesize == 3
      b0 = lang.byte_at(0)
      b1 = lang.byte_at(1)
      b2 = lang.byte_at(2)
      return 0x55C4_u16 unless b0.in?(0x61_u8..0x7A_u8) && b1.in?(0x61_u8..0x7A_u8) && b2.in?(0x61_u8..0x7A_u8)
      (((b0 - 0x60_u8).to_u16 << 10) | ((b1 - 0x60_u8).to_u16 << 5) | (b2 - 0x60_u8).to_u16)
    end

    private def build_hdlr(handler_type : String, name : String) : Bytes
      full_box("hdlr", 0_u8, 0_u32) do |io|
        io << "mhlr"
        io << handler_type
        write_zeros(io, 12)
        io.write_byte(name.bytesize.to_u8)
        io << name
      end
    end

    private def build_dinf : Bytes
      box("dinf") do |io|
        io.write(full_box("dref", 0_u8, 0_u32) do |dref|
          write_u32(dref, 1_u32)
          dref.write(full_box("url ", 0_u8, 1_u32) { })
        end)
      end
    end

    private def build_video_stsd(vc : VideoTrackConfig) : Bytes
      full_box("stsd", 0_u8, 0_u32) do |io|
        write_u32(io, 1_u32)
        io.write(box(vc.codec.fourcc) do |entry|
          write_zeros(entry, 6)
          write_u16(entry, 1_u16)
          if vc.codec.prores?
            write_u16(entry, 0_u16) # version
            write_u16(entry, 0_u16) # revision_level
            entry << "appl"
            write_u32(entry, 0_u32)          # temporal_quality
            write_u32(entry, 0x00000200_u32) # spatial_quality (normal)
          else
            write_zeros(entry, 16)
          end
          write_u16(entry, vc.width.to_u16)
          write_u16(entry, vc.height.to_u16)
          write_u32(entry, 0x00480000_u32)
          write_u32(entry, 0x00480000_u32)
          write_u32(entry, 0_u32)
          write_u16(entry, 1_u16)
          write_compressor_name(entry, vc.codec.compressor_name)
          write_u16(entry, vc.codec.depth)
          write_u16(entry, 0xFFFF_u16)
          case vc.codec
          when VideoCodec::H264
            entry.write(vc.codec_config.empty? ? build_avcc(vc.sps, vc.pps) : box("avcC", &.write(vc.codec_config)))
          when VideoCodec::HEVC
            entry.write(box("hvcC", &.write(vc.codec_config)))
          else
            # ProRes codecs carry frame parameters inline; no extra config atom needed.
          end
        end)
      end
    end

    private def write_compressor_name(io : IO, name : String) : Nil
      if name.empty?
        write_zeros(io, 32)
        return
      end
      bytes = name.to_slice
      len = {bytes.size, 31}.min
      io.write_byte(len.to_u8)
      io.write(bytes[0, len])
      write_zeros(io, 31 - len)
    end

    private def build_avcc(sps : Bytes, pps : Bytes) : Bytes
      box("avcC") do |io|
        io.write_byte(1_u8)
        io.write_byte(sps[1])
        io.write_byte(sps[2])
        io.write_byte(sps[3])
        io.write_byte(0xFF_u8)
        io.write_byte(0xE1_u8)
        write_u16(io, sps.size.to_u16)
        io.write(sps)
        io.write_byte(1_u8)
        write_u16(io, pps.size.to_u16)
        io.write(pps)
      end
    end

    private def build_audio_stsd(ac : AudioTrackConfig) : Bytes
      full_box("stsd", 0_u8, 0_u32) do |io|
        write_u32(io, 1_u32)
        case ac.codec
        when AudioCodec::AAC
          io.write(build_aac_entry(ac))
        when AudioCodec::ALAC
          io.write(build_alac_entry(ac))
        else
          io.write(build_pcm_entry(ac))
        end
      end
    end

    private def build_aac_entry(ac : AudioTrackConfig) : Bytes
      box("mp4a") do |mp4a|
        write_zeros(mp4a, 6)
        write_u16(mp4a, 1_u16)
        write_zeros(mp4a, 8)
        write_u16(mp4a, ac.channels.to_u16)
        write_u16(mp4a, 16_u16)
        write_u16(mp4a, 0_u16)
        write_u16(mp4a, 0_u16)
        write_u32(mp4a, ac.sample_rate.to_u32 << 16)
        mp4a.write(build_esds(ac))
      end
    end

    private def build_alac_entry(ac : AudioTrackConfig) : Bytes
      box("alac") do |entry|
        write_zeros(entry, 6)
        write_u16(entry, 1_u16)
        write_zeros(entry, 8)
        write_u16(entry, ac.channels.to_u16)
        write_u16(entry, ac.bits_per_sample.to_u16)
        write_u16(entry, 0_u16)
        write_u16(entry, 0_u16)
        write_u32(entry, ac.sample_rate.to_u32 << 16)
        entry.write(full_box("alac", 0_u8, 0_u32) { |cfg| cfg.write(ac.codec_config) })
      end
    end

    private def build_pcm_entry(ac : AudioTrackConfig) : Bytes
      box(ac.codec.fourcc) do |entry|
        write_zeros(entry, 6)
        write_u16(entry, 1_u16) # data_reference_index
        write_u16(entry, 1_u16) # QuickTime sound sample description version 1
        write_u16(entry, 0_u16) # revision_level
        write_u32(entry, 0_u32) # vendor
        write_u16(entry, ac.channels.to_u16)
        write_u16(entry, ac.bits_per_sample.to_u16)
        write_u16(entry, 0_u16) # compression_id
        write_u16(entry, 0_u16) # packet_size
        write_u32(entry, ac.sample_rate.to_u32 << 16)
        # QuickTime v1 16-byte extension
        write_u32(entry, 1_u32)                      # samples_per_packet
        write_u32(entry, ac.bytes_per_sample.to_u32) # bytes_per_packet
        write_u32(entry, ac.bytes_per_frame.to_u32)  # bytes_per_frame
        write_u32(entry, ac.bytes_per_sample.to_u32) # bytes_per_sample
      end
    end

    private def build_tx3g_stsd : Bytes
      full_box("stsd", 0_u8, 0_u32) do |io|
        write_u32(io, 1_u32)
        io.write(box("tx3g") do |tx3g|
          write_zeros(tx3g, 6)
          write_u16(tx3g, 1_u16)          # data_reference_index
          write_u32(tx3g, 0_u32)          # display_flags
          tx3g.write_byte(1_u8)           # horizontal_justification (center)
          tx3g.write_byte(0xFF_u8)        # vertical_justification (bottom = -1)
          write_zeros(tx3g, 4)            # background_color_rgba
          write_zeros(tx3g, 8)            # default_text_box (top, left, bottom, right)
          write_u16(tx3g, 0_u16)          # start_char
          write_u16(tx3g, 0_u16)          # end_char
          write_u16(tx3g, 1_u16)          # font_id
          tx3g.write_byte(0_u8)           # face_style_flags
          tx3g.write_byte(18_u8)          # font_size
          write_u32(tx3g, 0xFFFFFFFF_u32) # text_color_rgba (white)
          tx3g.write(box("ftab") do |ftab|
            write_u16(ftab, 1_u16)
            write_u16(ftab, 1_u16)
            ftab.write_byte(5_u8)
            ftab << "Serif"
          end)
        end)
      end
    end

    private def build_esds(ac : AudioTrackConfig) : Bytes
      asc = ac.codec_config
      dec_specific = descriptor(0x05_u8) { |io| io.write(asc) }
      dec_config = descriptor(0x04_u8) do |io|
        io.write_byte(0x40_u8) # MPEG-4 Audio
        io.write_byte(0x15_u8) # AudioStream
        io.write_byte(0x00_u8)
        io.write_byte(0x18_u8)
        io.write_byte(0x00_u8)
        write_u32(io, ac.bitrate)
        write_u32(io, ac.bitrate)
        io.write(dec_specific)
      end
      sl_config = descriptor(0x06_u8) { |io| io.write_byte(0x02_u8) }
      es_descr = descriptor(0x03_u8) do |io|
        write_u16(io, 2_u16)
        io.write_byte(0_u8)
        io.write(dec_config)
        io.write(sl_config)
      end
      full_box("esds", 0_u8, 0_u32) { |io| io.write(es_descr) }
    end

    private def descriptor(tag : UInt8, & : IO ->) : Bytes
      body = IO::Memory.new
      yield body
      payload = body.to_slice
      out_io = IO::Memory.new(payload.size + 5)
      out_io.write_byte(tag)
      size = payload.size
      if size < 128
        out_io.write_byte(size.to_u8)
      else
        bytes = [] of UInt8
        loop do
          bytes << (size & 0x7F).to_u8
          size >>= 7
          break if size == 0
        end
        bytes.reverse_each.with_index do |b, idx|
          out_io.write_byte(idx < bytes.size - 1 ? (b | 0x80_u8) : b)
        end
      end
      out_io.write(payload)
      out_io.to_slice
    end

    private def build_stts(entries : Array(SampleEntry)) : Bytes
      runs = [] of Tuple(UInt32, UInt32)
      entries.each do |entry|
        if !runs.empty? && runs.last[1] == entry.duration
          runs[-1] = {runs.last[0] + 1_u32, entry.duration}
        else
          runs << {1_u32, entry.duration}
        end
      end
      full_box("stts", 0_u8, 0_u32) do |io|
        write_u32(io, runs.size.to_u32)
        runs.each do |(count, delta)|
          write_u32(io, count)
          write_u32(io, delta)
        end
      end
    end

    private def build_pcm_stts(total_frames : UInt64) : Bytes
      full_box("stts", 0_u8, 0_u32) do |io|
        write_u32(io, 1_u32)
        write_u32(io, total_frames.to_u32)
        write_u32(io, 1_u32)
      end
    end

    private def build_ctts(entries : Array(SampleEntry)) : Bytes
      runs = [] of Tuple(UInt32, Int32)
      entries.each do |entry|
        if !runs.empty? && runs.last[1] == entry.cts_offset
          runs[-1] = {runs.last[0] + 1_u32, entry.cts_offset}
        else
          runs << {1_u32, entry.cts_offset}
        end
      end
      full_box("ctts", 1_u8, 0_u32) do |io|
        write_u32(io, runs.size.to_u32)
        runs.each do |(count, offset)|
          write_u32(io, count)
          io.write_bytes(offset, IO::ByteFormat::BigEndian)
        end
      end
    end

    private def build_stss(entries : Array(SampleEntry)) : Bytes
      sync = [] of UInt32
      entries.each_with_index do |entry, idx|
        sync << (idx + 1).to_u32 if entry.keyframe
      end
      full_box("stss", 0_u8, 0_u32) do |io|
        write_u32(io, sync.size.to_u32)
        sync.each { |num| write_u32(io, num) }
      end
    end

    private def build_stsc_single(empty : Bool) : Bytes
      full_box("stsc", 0_u8, 0_u32) do |io|
        if empty
          write_u32(io, 0_u32)
        else
          write_u32(io, 1_u32)
          write_u32(io, 1_u32)
          write_u32(io, 1_u32)
          write_u32(io, 1_u32)
        end
      end
    end

    private def build_pcm_stsc(chunks : Array(PcmChunk)) : Bytes
      runs = [] of Tuple(UInt32, UInt32)
      chunks.each_with_index do |chunk, idx|
        if runs.empty? || runs.last[1] != chunk.frame_count
          runs << {(idx + 1).to_u32, chunk.frame_count}
        end
      end
      full_box("stsc", 0_u8, 0_u32) do |io|
        write_u32(io, runs.size.to_u32)
        runs.each do |(first_chunk, samples_per_chunk)|
          write_u32(io, first_chunk)
          write_u32(io, samples_per_chunk)
          write_u32(io, 1_u32)
        end
      end
    end

    private def build_stsz(entries : Array(SampleEntry)) : Bytes
      full_box("stsz", 0_u8, 0_u32) do |io|
        write_u32(io, 0_u32)
        write_u32(io, entries.size.to_u32)
        entries.each { |entry| write_u32(io, entry.size) }
      end
    end

    private def build_pcm_stsz(bytes_per_frame : UInt32, total_frames : UInt64) : Bytes
      full_box("stsz", 0_u8, 0_u32) do |io|
        write_u32(io, bytes_per_frame)
        write_u32(io, total_frames.to_u32)
      end
    end

    private def build_chunk_offsets(offsets : Array(UInt64), mdat_data_offset : UInt64, *, use_co64 : Bool) : Bytes
      if use_co64
        full_box("co64", 0_u8, 0_u32) do |io|
          write_u32(io, offsets.size.to_u32)
          offsets.each { |off| write_u64(io, mdat_data_offset + off) }
        end
      else
        full_box("stco", 0_u8, 0_u32) do |io|
          write_u32(io, offsets.size.to_u32)
          offsets.each { |off| write_u32(io, (mdat_data_offset + off).to_u32) }
        end
      end
    end

    private UDTA_TAG_MAP = {
      "title"         => Bytes[0xA9, 'n'.ord.to_u8, 'a'.ord.to_u8, 'm'.ord.to_u8],
      "artist"        => Bytes[0xA9, 'A'.ord.to_u8, 'R'.ord.to_u8, 'T'.ord.to_u8],
      "album"         => Bytes[0xA9, 'a'.ord.to_u8, 'l'.ord.to_u8, 'b'.ord.to_u8],
      "creation_date" => Bytes[0xA9, 'd'.ord.to_u8, 'a'.ord.to_u8, 'y'.ord.to_u8],
      "comment"       => Bytes[0xA9, 'c'.ord.to_u8, 'm'.ord.to_u8, 't'.ord.to_u8],
      "encoder"       => Bytes[0xA9, 's'.ord.to_u8, 'w'.ord.to_u8, 'r'.ord.to_u8],
      "genre"         => Bytes[0xA9, 'g'.ord.to_u8, 'e'.ord.to_u8, 'n'.ord.to_u8],
      "copyright"     => Bytes[0xA9, 'c'.ord.to_u8, 'p'.ord.to_u8, 'y'.ord.to_u8],
      "writer"        => Bytes[0xA9, 'w'.ord.to_u8, 'r'.ord.to_u8, 't'.ord.to_u8],
      "description"   => Bytes[0xA9, 'd'.ord.to_u8, 'e'.ord.to_u8, 's'.ord.to_u8],
    }

    private def build_udta(tags : Hash(String, String)) : Bytes
      atoms = IO::Memory.new
      tags.each do |key, value|
        tag_bytes = UDTA_TAG_MAP[key]?
        next unless tag_bytes
        utf8 = value.to_slice
        next if utf8.empty? || utf8.size > UInt16::MAX
        write_u32(atoms, (12 + utf8.size).to_u32)
        atoms.write(tag_bytes)
        write_u16(atoms, utf8.size.to_u16)
        write_u16(atoms, 0x55C4_u16) # "und"
        atoms.write(utf8)
      end
      return Bytes.empty if atoms.size == 0
      box("udta") { |io| io.write(atoms.to_slice) }
    end

    private def box(type : String, & : IO::Memory ->) : Bytes
      body = IO::Memory.new
      yield body
      payload = body.to_slice
      out_io = IO::Memory.new(payload.size + 8)
      write_u32(out_io, (payload.size + 8).to_u32)
      out_io << type
      out_io.write(payload)
      out_io.to_slice
    end

    private def full_box(type : String, version : UInt8, flags : UInt32, & : IO::Memory ->) : Bytes
      box(type) do |io|
        write_u32(io, (version.to_u32 << 24) | (flags & 0x00FFFFFF_u32))
        yield io
      end
    end

    private def write_unity_matrix(io : IO) : Nil
      write_u32(io, 0x00010000_u32)
      write_u32(io, 0_u32)
      write_u32(io, 0_u32)
      write_u32(io, 0_u32)
      write_u32(io, 0x00010000_u32)
      write_u32(io, 0_u32)
      write_u32(io, 0_u32)
      write_u32(io, 0_u32)
      write_u32(io, 0x40000000_u32)
    end

    private def write_u16(io : IO, value : UInt16) : Nil
      io.write_bytes(value, IO::ByteFormat::BigEndian)
    end

    private def write_u32(io : IO, value : UInt32) : Nil
      io.write_bytes(value, IO::ByteFormat::BigEndian)
    end

    private def write_u64(io : IO, value : UInt64) : Nil
      io.write_bytes(value, IO::ByteFormat::BigEndian)
    end

    private def write_zeros(io : IO, count : Int32) : Nil
      count.times { io.write_byte(0_u8) }
    end
  end
end
