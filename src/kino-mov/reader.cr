require "kino-mp4"
require "./metadata"

module Kino::MOV
  # Returns `true` if *bytes* appear to be a QuickTime `.mov` container.
  #
  # Distinguishes QuickTime (`qt  ` brand, `wide` placeholder atom, or classic
  # headerless QuickTime `moov`/`mdat`/`free`/`skip`/`pnot`) from ISO BMFF MP4.
  def self.detect?(bytes : Bytes) : Bool
    return false if bytes.size < 8

    raw_size = IO::ByteFormat::BigEndian.decode(UInt32, bytes[0, 4]).to_u64
    box_type = String.new(bytes[4, 4])

    case box_type
    when "ftyp"
      return false if bytes.size < 12
      major = String.new(bytes[8, 4])
      return true if major == "qt  "

      limit = raw_size >= 16 ? {raw_size.to_i32, bytes.size}.min : bytes.size
      pos = 16
      while pos + 4 <= limit
        return true if String.new(bytes[pos, 4]) == "qt  "
        pos += 4
      end
      false
    when "wide"
      raw_size == 8_u64
    when "moov", "mdat", "free", "skip", "pnot"
      raw_size == 0_u64 || raw_size == 1_u64 || raw_size >= 8_u64
    else
      false
    end
  end

  # Extracts the UTF-8 text payload from a `tx3g` or QuickTime `text` subtitle
  # sample (2-byte big-endian length prefix followed by UTF-8 text and optional
  # trailing modifier atoms).
  def self.decode_text_sample(bytes : Bytes) : String
    return "" if bytes.size < 2
    text_len = IO::ByteFormat::BigEndian.decode(UInt16, bytes[0, 2]).to_i32
    return "" if text_len == 0
    actual_len = {text_len, bytes.size - 2}.min
    String.new(bytes[2, actual_len])
  end

  # Encodes *text* as a `tx3g` / QuickTime `text` subtitle sample payload
  # (2-byte big-endian length prefix followed by UTF-8 bytes).
  def self.encode_text_sample(text : String) : Bytes
    utf8 = text.to_slice
    if utf8.size > UInt16::MAX
      raise Error.new("Subtitle text payload exceeds 65535 bytes (#{utf8.size})")
    end
    buf = Bytes.new(2 + utf8.size)
    IO::ByteFormat::BigEndian.encode(utf8.size.to_u16, buf[0, 2])
    buf[2, utf8.size].copy_from(utf8) unless utf8.empty?
    buf
  end

  # Pure-Crystal QuickTime (`.mov`) demuxer wrapping `Kino::MP4::Reader` with
  # QuickTime brand detection, `udta`/`meta` metadata parsing, timecode &
  # subtitle track helpers, and sample iteration/seeking.
  class Reader
    getter mp4 : Kino::MP4::Reader
    getter metadata : Metadata

    def initialize(io : IO)
      @mp4 = begin
        Kino::MP4::Reader.new(io)
      rescue ex : Kino::MP4::Error
        raise Error.new(ex.message, cause: ex)
      end
      @metadata = Metadata::Parser.parse(@mp4.udta, @mp4.meta)
    end

    def self.open(path : String, & : Reader -> T) : T forall T
      File.open(path, "rb") do |file|
        yield new(file)
      end
    end

    def major_brand : String?
      @mp4.major_brand
    end

    def minor_version : UInt32
      @mp4.minor_version
    end

    def compatible_brands : Array(String)
      @mp4.compatible_brands
    end

    # Returns `true` if the container identifies as QuickTime (`qt  ` brand or
    # classic QuickTime without an `ftyp` box).
    def quicktime? : Bool
      brand = @mp4.major_brand
      brand.nil? || brand == "qt  " || @mp4.compatible_brands.includes?("qt  ")
    end

    # Returns `true` if the container has a non-QuickTime ISO BMFF major brand.
    def iso_bmff? : Bool
      brand = @mp4.major_brand
      !brand.nil? && brand != "qt  "
    end

    def timescale : UInt32
      @mp4.timescale
    end

    def duration : UInt64
      @mp4.duration
    end

    def duration_seconds : Float64
      @mp4.duration_seconds
    end

    def fragmented? : Bool
      @mp4.fragmented?
    end

    def seekable? : Bool
      @mp4.seekable?
    end

    def tracks : Array(Kino::MP4::TrackInfo)
      @mp4.tracks
    end

    def video_tracks : Array(Kino::MP4::TrackInfo)
      @mp4.video_tracks
    end

    def first_video_track : Kino::MP4::TrackInfo?
      @mp4.first_video_track
    end

    def audio_tracks : Array(Kino::MP4::TrackInfo)
      @mp4.audio_tracks
    end

    def first_audio_track : Kino::MP4::TrackInfo?
      @mp4.first_audio_track
    end

    def subtitle_tracks : Array(Kino::MP4::TrackInfo)
      @mp4.subtitle_tracks
    end

    def first_subtitle_track : Kino::MP4::TrackInfo?
      @mp4.first_subtitle_track
    end

    def timecode_tracks : Array(Kino::MP4::TrackInfo)
      @mp4.tracks.select { |track| track.handler_type == "tmcd" }
    end

    def first_timecode_track : Kino::MP4::TrackInfo?
      @mp4.tracks.find { |track| track.handler_type == "tmcd" }
    end

    def track(track_id : UInt32) : Kino::MP4::TrackInfo?
      @mp4.track(track_id)
    end

    def read_sample(track_id : UInt32) : Kino::MP4::Sample?
      @mp4.read_sample(track_id)
    rescue ex : Kino::MP4::Error
      raise Error.new(ex.message, cause: ex)
    end

    def read_next_sample : Kino::MP4::Sample?
      @mp4.read_next_sample
    rescue ex : Kino::MP4::Error
      raise Error.new(ex.message, cause: ex)
    end

    def seek(track_id : UInt32, timestamp : Int64) : Bool
      @mp4.seek(track_id, timestamp)
    rescue ex : Kino::MP4::Error
      raise Error.new(ex.message, cause: ex)
    end

    def each_sample(track_id : UInt32, & : Kino::MP4::Sample ->) : Nil
      @mp4.each_sample(track_id) { |sample| yield sample }
    rescue ex : Kino::MP4::Error
      raise Error.new(ex.message, cause: ex)
    end

    def each_sample(& : Kino::MP4::Sample ->) : Nil
      @mp4.each_sample { |sample| yield sample }
    rescue ex : Kino::MP4::Error
      raise Error.new(ex.message, cause: ex)
    end
  end
end
