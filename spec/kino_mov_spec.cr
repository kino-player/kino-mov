require "spec"
require "file_utils"
require "../src/kino-mov"

private FFMPEG  = File.exists?("/opt/homebrew/bin/ffmpeg") ? "/opt/homebrew/bin/ffmpeg" : Process.find_executable("ffmpeg")
private FFPROBE = File.exists?("/opt/homebrew/bin/ffprobe") ? "/opt/homebrew/bin/ffprobe" : Process.find_executable("ffprobe")

private def with_temp_dir(& : String ->) : Nil
  dir = File.tempname("kino_mov_spec")
  Dir.mkdir_p(dir)
  begin
    yield dir
  ensure
    FileUtils.rm_rf(dir)
  end
end

private def run_ffmpeg!(args : Array(String)) : Nil
  bin = FFMPEG || fail("ffmpeg executable not found")
  stderr = IO::Memory.new
  status = Process.run(bin, args, error: stderr)
  unless status.success?
    fail("ffmpeg failed (#{status.exit_code}): #{stderr}")
  end
end

private def run_ffprobe!(path : String) : String
  bin = FFPROBE || fail("ffprobe executable not found")
  stdout = IO::Memory.new
  stderr = IO::Memory.new
  status = Process.run(bin, ["-v", "error", "-show_format", "-show_streams", path], output: stdout, error: stderr)
  unless status.success?
    fail("ffprobe failed (#{status.exit_code}): #{stderr}")
  end
  stdout.to_s
end

# Extracts raw SPS, PPS, and first AVCC sample from an ffmpeg-generated H.264 clip
# so Writer tests produce real, ffprobe-decodable H.264 streams.
private def sample_h264_and_aac_from_ffmpeg(dir : String) : NamedTuple(
  sps: Bytes,
  pps: Bytes,
  video_samples: Array(Kino::MP4::Sample),
  video_timescale: UInt32,
  aac_config: Bytes,
  aac_samples: Array(Kino::MP4::Sample),
)
  src = File.join(dir, "src.mov")
  run_ffmpeg!([
    "-y",
    "-f", "lavfi", "-i", "testsrc=size=64x48:rate=10:duration=0.4",
    "-f", "lavfi", "-i", "sine=frequency=440:duration=0.4:sample_rate=48000",
    "-c:v", "libx264", "-g", "10", "-bf", "0", "-pix_fmt", "yuv420p",
    "-c:a", "aac", "-b:a", "96k",
    src,
  ])

  sps = Bytes.empty
  pps = Bytes.empty
  video_samples = [] of Kino::MP4::Sample
  video_timescale = 10_240_u32
  aac_config = Bytes.empty
  aac_samples = [] of Kino::MP4::Sample

  Kino::MOV::Reader.open(src) do |reader|
    v = reader.first_video_track || fail("expected video track")
    a = reader.first_audio_track || fail("expected audio track")
    video_timescale = v.timescale
    aac_config = a.codec_config

    # Parse SPS & PPS out of avcC
    avcc = v.codec_config
    sps_len = IO::ByteFormat::BigEndian.decode(UInt16, avcc[6, 2]).to_i32
    sps = avcc[8, sps_len].dup
    pps_off = 8 + sps_len + 1
    pps_len = IO::ByteFormat::BigEndian.decode(UInt16, avcc[pps_off, 2]).to_i32
    pps = avcc[pps_off + 2, pps_len].dup

    reader.each_sample(v.id) { |s| video_samples << s }
    reader.each_sample(a.id) { |s| aac_samples << s }
  end

  {
    sps:             sps,
    pps:             pps,
    video_samples:   video_samples,
    video_timescale: video_timescale,
    aac_config:      aac_config,
    aac_samples:     aac_samples,
  }
end

describe Kino::MOV do
  describe ".detect?" do
    it "detects QuickTime ftyp with qt major brand" do
      buf = IO::Memory.new
      buf.write_bytes(20_u32, IO::ByteFormat::BigEndian)
      buf << "ftyp"
      buf << "qt  "
      buf.write_bytes(0x00000200_u32, IO::ByteFormat::BigEndian)
      buf << "qt  "
      Kino::MOV.detect?(buf.to_slice).should be_true
    end

    it "detects QuickTime ftyp with qt in compatible brands" do
      buf = IO::Memory.new
      buf.write_bytes(24_u32, IO::ByteFormat::BigEndian)
      buf << "ftyp"
      buf << "isom"
      buf.write_bytes(0_u32, IO::ByteFormat::BigEndian)
      buf << "isom"
      buf << "qt  "
      Kino::MOV.detect?(buf.to_slice).should be_true
    end

    it "detects classic headerless QuickTime starting with wide atom" do
      buf = IO::Memory.new
      buf.write_bytes(8_u32, IO::ByteFormat::BigEndian)
      buf << "wide"
      Kino::MOV.detect?(buf.to_slice).should be_true
    end

    it "returns false for pure ISO BMFF MP4" do
      buf = IO::Memory.new
      buf.write_bytes(24_u32, IO::ByteFormat::BigEndian)
      buf << "ftyp"
      buf << "isom"
      buf.write_bytes(0x00000200_u32, IO::ByteFormat::BigEndian)
      buf << "isom"
      buf << "mp41"
      Kino::MOV.detect?(buf.to_slice).should be_false
    end

    it "returns false for truncated or non-MOV data" do
      Kino::MOV.detect?(Bytes[0, 1, 2]).should be_false
      Kino::MOV.detect?("RIFF\x00\x00\x00\x00WAVE".to_slice).should be_false
    end
  end

  describe ".decode_text_sample and .encode_text_sample" do
    it "round-trips UTF-8 subtitle text" do
      encoded = Kino::MOV.encode_text_sample("Hello QuickTime 🎬")
      Kino::MOV.decode_text_sample(encoded).should eq("Hello QuickTime 🎬")
    end

    it "ignores trailing tx3g modifier atoms such as styl" do
      text_bytes = Kino::MOV.encode_text_sample("Styled cue")
      with_styl = IO::Memory.new
      with_styl.write(text_bytes)
      with_styl.write_bytes(20_u32, IO::ByteFormat::BigEndian)
      with_styl << "styl"
      12.times { with_styl.write_byte(0_u8) }
      Kino::MOV.decode_text_sample(with_styl.to_slice).should eq("Styled cue")
    end

    it "returns empty string for empty or short payloads" do
      Kino::MOV.decode_text_sample(Bytes.empty).should eq("")
      Kino::MOV.decode_text_sample(Bytes[0x00, 0x00]).should eq("")
    end
  end

  describe Kino::MOV::Reader do
    it "demuxes ffmpeg-generated QuickTime MOV with H.264, PCM sowt, and udta metadata" do
      with_temp_dir do |dir|
        mov_path = File.join(dir, "h264_sowt.mov")
        run_ffmpeg!([
          "-y",
          "-f", "lavfi", "-i", "testsrc=size=128x96:rate=10:duration=0.5",
          "-f", "lavfi", "-i", "sine=frequency=440:duration=0.5:sample_rate=48000",
          "-c:v", "libx264", "-pix_fmt", "yuv420p",
          "-c:a", "pcm_s16le", "-ac", "2",
          "-metadata", "title=QuickTime PCM Test",
          "-metadata", "artist=Kino Suite",
          "-metadata", "date=2026",
          mov_path,
        ])

        raw = File.read(mov_path).to_slice
        Kino::MOV.detect?(raw).should be_true

        Kino::MOV::Reader.open(mov_path) do |reader|
          reader.major_brand.should eq("qt  ")
          reader.quicktime?.should be_true
          reader.iso_bmff?.should be_false
          reader.metadata.title.should eq("QuickTime PCM Test")
          reader.metadata.artist.should eq("Kino Suite")
          reader.metadata.creation_date.should eq("2026")

          video = reader.first_video_track || fail("expected video track")
          video.codec.should eq("avc1")
          video.width.should eq(128)
          video.height.should eq(96)
          video.sample_count.should eq(5)

          audio = reader.first_audio_track || fail("expected audio track")
          audio.codec.should eq("sowt")
          audio.sample_rate.should eq(48_000)
          audio.channels.should eq(2)
          audio.bits_per_sample.should eq(16)
          audio.sample_count.should eq(24_000)

          v_count = 0
          reader.each_sample(video.id) do |sample|
            sample.data.size.should be > 0
            v_count += 1
          end
          v_count.should eq(5)

          first_pcm = reader.read_sample(audio.id) || fail("expected PCM sample")
          first_pcm.data.size.should eq(4) # stereo 16-bit frame
        end
      end
    end

    it "demuxes ffmpeg-generated QuickTime MOV with H.264 + AAC and supports seeking" do
      with_temp_dir do |dir|
        mov_path = File.join(dir, "h264_aac.mov")
        run_ffmpeg!([
          "-y",
          "-f", "lavfi", "-i", "testsrc=size=64x48:rate=20:duration=0.6",
          "-f", "lavfi", "-i", "sine=frequency=440:duration=0.6:sample_rate=48000",
          "-c:v", "libx264", "-g", "5", "-pix_fmt", "yuv420p",
          "-c:a", "aac", "-b:a", "96k",
          mov_path,
        ])

        Kino::MOV::Reader.open(mov_path) do |reader|
          reader.quicktime?.should be_true
          video = reader.first_video_track || fail("expected video track")
          audio = reader.first_audio_track || fail("expected audio track")
          audio.codec.should eq("mp4a")
          audio.sample_rate.should eq(48_000)

          frames = [] of Kino::MP4::Sample
          reader.each_sample(video.id) { |s| frames << s }
          frames.size.should eq(12)
          frames.count(&.keyframe?).should be >= 2

          non_key = frames.find { |f| !f.keyframe? } || fail("expected non-keyframe")
          reader.seek(video.id, non_key.dts).should be_true
          resumed = reader.read_sample(video.id) || fail("expected sample after seek")
          resumed.keyframe?.should be_true
          resumed.dts.should be <= non_key.dts
        end
      end
    end

    it "demuxes ffmpeg-generated QuickTime MOV with mov_text subtitles and extracts text" do
      with_temp_dir do |dir|
        srt_path = File.join(dir, "subs.srt")
        File.write(srt_path, <<-SRT)
        1
        00:00:00,000 --> 00:00:00,500
        Hello QuickTime!

        2
        00:00:00,500 --> 00:00:01,000
        Second subtitle line
        SRT

        mov_path = File.join(dir, "with_subs.mov")
        run_ffmpeg!([
          "-y",
          "-f", "lavfi", "-i", "testsrc=size=128x96:rate=10:duration=1.0",
          "-i", srt_path,
          "-c:v", "libx264", "-pix_fmt", "yuv420p",
          "-c:s", "mov_text",
          mov_path,
        ])

        Kino::MOV::Reader.open(mov_path) do |reader|
          reader.subtitle_tracks.size.should eq(1)
          sub_track = reader.first_subtitle_track || fail("expected subtitle track")
          sub_track.subtitle?.should be_true
          ["text", "tx3g"].should contain(sub_track.codec)

          texts = [] of String
          reader.each_sample(sub_track.id) do |sample|
            text = Kino::MOV.decode_text_sample(sample.data)
            texts << text unless text.empty?
          end
          texts.should eq(["Hello QuickTime!", "Second subtitle line"])
        end
      end
    end

    it "parses QuickTime moov/meta keys+ilst metadata and detects timecode tracks" do
      with_temp_dir do |dir|
        mov_path = File.join(dir, "qt_meta_tmcd.mov")
        run_ffmpeg!([
          "-y",
          "-f", "lavfi", "-i", "testsrc=size=64x48:rate=25:duration=0.4",
          "-c:v", "libx264", "-pix_fmt", "yuv420p",
          "-timecode", "01:02:03:04",
          "-movflags", "use_metadata_tags",
          "-metadata", "com.apple.quicktime.title=Apple QT Title",
          "-metadata", "com.apple.quicktime.artist=Apple QT Artist",
          mov_path,
        ])

        Kino::MOV::Reader.open(mov_path) do |reader|
          reader.metadata.title.should eq("Apple QT Title")
          reader.metadata.artist.should eq("Apple QT Artist")
          reader.timecode_tracks.size.should eq(1)
          tmcd = reader.first_timecode_track || fail("expected timecode track")
          tmcd.handler_type.should eq("tmcd")
        end
      end
    end
  end

  describe Kino::MOV::Writer do
    it "writes valid QuickTime MOV with video, PCM sowt, tx3g subtitles, and metadata, validated by ffprobe" do
      with_temp_dir do |dir|
        src = sample_h264_and_aac_from_ffmpeg(dir)
        out_path = File.join(dir, "written_pcm_sub.mov")

        v_cfg = Kino::MOV::VideoTrackConfig.new(64, 48, src[:video_timescale], src[:sps], src[:pps])
        a_cfg = Kino::MOV::AudioTrackConfig.new(Kino::MOV::AudioCodec::SOWT, 48_000, 2)
        s_cfg = Kino::MOV::SubtitleTrackConfig.new(timescale: 1000_u32, language: "eng")

        writer = Kino::MOV::Writer.new(
          out_path,
          video_config: v_cfg,
          audio_config: a_cfg,
          subtitle_config: s_cfg,
          metadata: {"title" => "Written MOV", "artist" => "Kino Writer", "creation_date" => "2026-12-29"}
        )

        src[:video_samples].each do |sample|
          writer.write_video_sample(sample.data, sample.duration, keyframe: sample.keyframe?)
        end

        # Write 0.4s of stereo 16-bit PCM (19200 frames in 2 chunks of 9600 frames)
        pcm_chunk = Bytes.new(9600 * 4, 0_u8)
        writer.write_audio_sample(pcm_chunk)
        writer.write_audio_sample(pcm_chunk)

        writer.write_subtitle_sample("First caption", 200_u32)
        writer.write_subtitle_sample("Second caption", 200_u32)
        writer.finish

        # Verify top-level box order starts with ftyp(qt  ) + wide + mdat
        raw = File.read(out_path).to_slice
        Kino::MOV.detect?(raw).should be_true
        ftyp_size = IO::ByteFormat::BigEndian.decode(UInt32, raw[0, 4]).to_i32
        String.new(raw[4, 4]).should eq("ftyp")
        String.new(raw[8, 4]).should eq("qt  ")
        String.new(raw[ftyp_size + 4, 4]).should eq("wide")
        String.new(raw[ftyp_size + 12, 4]).should eq("mdat")

        # Round-trip via Kino::MOV::Reader
        Kino::MOV::Reader.open(out_path) do |reader|
          reader.major_brand.should eq("qt  ")
          reader.quicktime?.should be_true
          reader.metadata.title.should eq("Written MOV")
          reader.metadata.artist.should eq("Kino Writer")
          reader.metadata.creation_date.should eq("2026-12-29")

          v = reader.first_video_track || fail("expected video")
          a = reader.first_audio_track || fail("expected audio")
          s = reader.first_subtitle_track || fail("expected subtitle")

          v.codec.should eq("avc1")
          v.sample_count.should eq(src[:video_samples].size)

          a.codec.should eq("sowt")
          a.sample_rate.should eq(48_000)
          a.channels.should eq(2)
          a.bits_per_sample.should eq(16)
          a.sample_count.should eq(19_200)

          s.codec.should eq("tx3g")
          s.language.should eq("eng")
          sub_texts = [] of String
          reader.each_sample(s.id) { |sample| sub_texts << Kino::MOV.decode_text_sample(sample.data) }
          sub_texts.should eq(["First caption", "Second caption"])
        end

        # Validate with ffprobe
        probe = run_ffprobe!(out_path)
        probe.should contain("major_brand=qt  ")
        probe.should contain("codec_name=h264")
        probe.should contain("codec_name=pcm_s16le")
        probe.should contain("codec_name=mov_text")
        probe.should contain("TAG:title=Written MOV")
        probe.should contain("TAG:artist=Kino Writer")
      end
    end

    it "writes valid QuickTime MOV with H.264 + AAC, validated by ffprobe" do
      with_temp_dir do |dir|
        src = sample_h264_and_aac_from_ffmpeg(dir)
        out_path = File.join(dir, "written_aac.mov")

        v_cfg = Kino::MOV::VideoTrackConfig.new(64, 48, src[:video_timescale], src[:sps], src[:pps])
        a_cfg = Kino::MOV::AudioTrackConfig.new(Kino::MOV::AudioCodec::AAC, 48_000, 1, src[:aac_config])

        writer = Kino::MOV::Writer.new(out_path, video_config: v_cfg, audio_config: a_cfg)
        src[:video_samples].each { |s| writer.write_video_sample(s.data, s.duration, keyframe: s.keyframe?) }
        src[:aac_samples].each { |s| writer.write_audio_sample(s.data, s.duration) }
        writer.finish

        Kino::MOV::Reader.open(out_path) do |reader|
          a = reader.first_audio_track || fail("expected AAC track")
          a.codec.should eq("mp4a")
          a.sample_count.should eq(src[:aac_samples].size)
        end

        probe = run_ffprobe!(out_path)
        probe.should contain("codec_name=h264")
        probe.should contain("codec_name=aac")
      end
    end

    it "writes valid QuickTime MOV with twos, fl32, and alac audio tracks, validated by ffprobe" do
      with_temp_dir do |dir|
        # 1. twos (16-bit big-endian PCM)
        twos_path = File.join(dir, "twos.mov")
        twos_writer = Kino::MOV::Writer.new(
          twos_path,
          audio_config: Kino::MOV::AudioTrackConfig.new(Kino::MOV::AudioCodec::TWOS, 44_100, 2)
        )
        twos_writer.write_audio_sample(Bytes.new(4410 * 4, 0_u8))
        twos_writer.finish

        Kino::MOV::Reader.open(twos_path) do |reader|
          a = reader.first_audio_track || fail("expected twos track")
          a.codec.should eq("twos")
          a.sample_rate.should eq(44_100)
          a.channels.should eq(2)
          a.bits_per_sample.should eq(16)
        end
        run_ffprobe!(twos_path).should contain("codec_name=pcm_s16be")

        # 2. fl32 (32-bit IEEE float PCM)
        fl32_path = File.join(dir, "fl32.mov")
        fl32_writer = Kino::MOV::Writer.new(
          fl32_path,
          audio_config: Kino::MOV::AudioTrackConfig.new(Kino::MOV::AudioCodec::FL32, 48_000, 1)
        )
        fl32_writer.write_audio_sample(Bytes.new(4800 * 4, 0_u8))
        fl32_writer.finish

        Kino::MOV::Reader.open(fl32_path) do |reader|
          a = reader.first_audio_track || fail("expected fl32 track")
          a.codec.should eq("fl32")
          a.sample_rate.should eq(48_000)
          a.bits_per_sample.should eq(32)
        end
        run_ffprobe!(fl32_path).should contain("codec_name=pcm_f32be")

        # 3. ALAC (extract real ALAC magic cookie & packets via ffmpeg)
        alac_src = File.join(dir, "alac_src.mov")
        run_ffmpeg!([
          "-y",
          "-f", "lavfi", "-i", "sine=frequency=440:duration=0.3:sample_rate=44100",
          "-ac", "2", "-c:a", "alac",
          alac_src,
        ])
        alac_cookie = Bytes.empty
        alac_samples = [] of Kino::MP4::Sample
        Kino::MOV::Reader.open(alac_src) do |reader|
          a = reader.first_audio_track || fail("expected ALAC source track")
          alac_cookie = a.codec_config
          reader.each_sample(a.id) { |s| alac_samples << s }
        end

        alac_out = File.join(dir, "alac_out.mov")
        alac_writer = Kino::MOV::Writer.new(
          alac_out,
          audio_config: Kino::MOV::AudioTrackConfig.new(Kino::MOV::AudioCodec::ALAC, 44_100, 2, alac_cookie)
        )
        alac_samples.each { |s| alac_writer.write_audio_sample(s.data, s.duration) }
        alac_writer.finish

        Kino::MOV::Reader.open(alac_out) do |reader|
          a = reader.first_audio_track || fail("expected ALAC output track")
          a.codec.should eq("alac")
          a.sample_rate.should eq(44_100)
          a.channels.should eq(2)
          a.sample_count.should eq(alac_samples.size)
        end
        run_ffprobe!(alac_out).should contain("codec_name=alac")
      end
    end

    it "writes valid QuickTime MOV with all Apple ProRes profiles (apco/apcs/apcn/apch/ap4h/ap4x), verified by Reader, ffprobe, and ffmpeg" do
      with_temp_dir do |dir|
        prores_cases = [
          {Kino::MOV::VideoCodec::ProResProxy, "apco", "0", "yuv422p10le"},
          {Kino::MOV::VideoCodec::ProResLT, "apcs", "1", "yuv422p10le"},
          {Kino::MOV::VideoCodec::ProRes422, "apcn", "2", "yuv422p10le"},
          {Kino::MOV::VideoCodec::ProRes422HQ, "apch", "3", "yuv422p10le"},
          {Kino::MOV::VideoCodec::ProRes4444, "ap4h", "4", "yuva444p10le"},
          {Kino::MOV::VideoCodec::ProRes4444XQ, "ap4x", "5", "yuva444p10le"},
        ]

        prores_cases.each do |codec, fourcc, profile_num, pix_fmt|
          src_path = File.join(dir, "src_#{fourcc}.mov")
          out_path = File.join(dir, "out_#{fourcc}.mov")
          run_ffmpeg!([
            "-y", "-v", "error",
            "-f", "lavfi", "-i", "testsrc=size=64x48:rate=10:duration=0.3",
            "-c:v", "prores_ks", "-profile:v", profile_num, "-pix_fmt", pix_fmt,
            src_path,
          ])

          v_ts = 10_240_u32
          samples = [] of Kino::MP4::Sample
          Kino::MOV::Reader.open(src_path) do |reader|
            vt = reader.first_video_track || fail("expected #{fourcc} source track")
            vt.codec.should eq(fourcc)
            v_ts = vt.timescale
            reader.each_sample(vt.id) { |sample| samples << sample }
          end

          v_cfg = Kino::MOV::VideoTrackConfig.prores(codec, 64, 48, v_ts)
          writer = Kino::MOV::Writer.new(out_path, video_config: v_cfg)
          samples.each { |sample| writer.write_video_sample(sample.data, sample.duration) }
          writer.finish

          Kino::MOV::Reader.open(out_path) do |reader|
            reader.major_brand.should eq("qt  ")
            vt = reader.first_video_track || fail("expected #{fourcc} output track")
            vt.codec.should eq(fourcc)
            vt.width.should eq(64)
            vt.height.should eq(48)
            vt.sample_count.should eq(samples.size)

            roundtrip = [] of Bytes
            reader.each_sample(vt.id) do |sample|
              sample.keyframe?.should be_true
              roundtrip << sample.data
            end
            roundtrip.should eq(samples.map(&.data))
          end

          File.open(out_path, "rb") do |file|
            mp4_reader = Kino::MP4::Reader.new(file)
            mp4_reader.first_video_track.try(&.codec).should eq(fourcc)
          end

          probe = run_ffprobe!(out_path)
          probe.should contain("major_brand=qt  ")
          probe.should contain("codec_name=prores")
          probe.should contain("codec_tag_string=#{fourcc}")
          run_ffmpeg!(["-v", "error", "-i", out_path, "-f", "null", "-"])
        end
      end
    end

    it "writes valid QuickTime MOV with HEVC (hvc1/hvcC) + PCM sowt audio, verified by Reader, ffprobe, and ffmpeg" do
      with_temp_dir do |dir|
        src_path = File.join(dir, "src_hevc.mov")
        out_path = File.join(dir, "out_hevc.mov")
        run_ffmpeg!([
          "-y", "-v", "error",
          "-f", "lavfi", "-i", "testsrc=size=64x48:rate=10:duration=0.4",
          "-c:v", "libx265", "-tag:v", "hvc1", "-pix_fmt", "yuv420p",
          src_path,
        ])

        hvcc = Bytes.empty
        v_ts = 10_240_u32
        samples = [] of Kino::MP4::Sample
        Kino::MOV::Reader.open(src_path) do |reader|
          vt = reader.first_video_track || fail("expected HEVC source track")
          vt.codec.should eq("hvc1")
          hvcc = vt.codec_config
          v_ts = vt.timescale
          reader.each_sample(vt.id) { |sample| samples << sample }
        end

        v_cfg = Kino::MOV::VideoTrackConfig.hevc(64, 48, v_ts, hvcc)
        a_cfg = Kino::MOV::AudioTrackConfig.new(Kino::MOV::AudioCodec::SOWT, 48_000, 2)
        writer = Kino::MOV::Writer.new(out_path, video_config: v_cfg, audio_config: a_cfg)
        samples.each do |sample|
          writer.write_video_sample(sample.data, sample.duration, keyframe: sample.keyframe?, cts_offset: sample.cts_offset.to_i32)
        end
        writer.write_audio_sample(Bytes.new(19_200 * 4, 0_u8))
        writer.finish

        Kino::MOV::Reader.open(out_path) do |reader|
          reader.major_brand.should eq("qt  ")
          vt = reader.first_video_track || fail("expected HEVC output track")
          at = reader.first_audio_track || fail("expected sowt output track")
          vt.codec.should eq("hvc1")
          vt.width.should eq(64)
          vt.height.should eq(48)
          vt.codec_config.should eq(hvcc)
          vt.sample_count.should eq(samples.size)
          at.codec.should eq("sowt")

          roundtrip = [] of Bytes
          reader.each_sample(vt.id) { |sample| roundtrip << sample.data }
          roundtrip.should eq(samples.map(&.data))
        end

        File.open(out_path, "rb") do |file|
          mp4_reader = Kino::MP4::Reader.new(file)
          vt = mp4_reader.first_video_track || fail("expected HEVC track in MP4::Reader")
          vt.codec.should eq("hvc1")
          vt.codec_config.should eq(hvcc)
        end

        probe = run_ffprobe!(out_path)
        probe.should contain("major_brand=qt  ")
        probe.should contain("codec_name=hevc")
        probe.should contain("codec_tag_string=hvc1")
        probe.should contain("codec_name=pcm_s16le")
        run_ffmpeg!(["-v", "error", "-i", out_path, "-f", "null", "-"])
      end
    end

    it "supports block-scoped .open with auto-finish, idempotent manual finish, and close on exception" do
      a_cfg = Kino::MOV::AudioTrackConfig.new(Kino::MOV::AudioCodec::SOWT, 48_000, 2)
      pcm = Bytes.new(480 * 4, 0_u8)

      io = IO::Memory.new
      captured : Kino::MOV::Writer? = nil
      result = Kino::MOV::Writer.open(io, audio_config: a_cfg) do |writer|
        captured = writer
        writer.write_audio_sample(pcm)
        :mov_ok
      end
      result.should eq(:mov_ok)
      captured.not_nil!.finished?.should be_true
      captured.not_nil!.closed?.should be_true
      Kino::MOV.detect?(io.to_slice).should be_true

      io2 = IO::Memory.new
      size_after_manual = 0
      Kino::MOV::Writer.open(io2, audio_config: a_cfg) do |writer|
        writer.write_audio_sample(pcm)
        writer.finish
        size_after_manual = io2.size
      end
      io2.size.should eq(size_after_manual)

      with_temp_dir do |dir|
        path = File.join(dir, "aborted.mov")
        aborted : Kino::MOV::Writer? = nil
        expect_raises(Exception, "mov boom") do
          Kino::MOV::Writer.open(path, audio_config: a_cfg) do |writer|
            aborted = writer
            writer.write_audio_sample(pcm)
            raise "mov boom"
          end
        end
        aborted.not_nil!.finished?.should be_false
        aborted.not_nil!.closed?.should be_true
        Dir.children(dir).should be_empty
      end
    end
  end
end
