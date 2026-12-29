module Kino::MOV
  # QuickTime metadata parsed from `moov`/`udta` and `moov`/`meta` boxes.
  #
  # Supports:
  # - Classic QuickTime `udta` international text atoms (`\xA9nam`, `\xA9ART`,
  #   `\xA9day`, `\xA9alb`, `\xA9cmt`, `\xA9swr`, `\xA9too`, `\xA9gen`, etc.)
  # - iTunes-style `udta`/`meta`/`ilst` atoms
  # - QuickTime Metadata Format `moov`/`meta`/`keys` + `ilst` (`mdta` handler)
  struct Metadata
    # Normalized metadata tags keyed by canonical names such as `"title"`,
    # `"artist"`, `"album"`, `"creation_date"`, `"comment"`, `"encoder"`,
    # `"genre"`, `"copyright"`, `"writer"`, and `"description"`.
    getter tags : Hash(String, String)

    def initialize(@tags : Hash(String, String) = {} of String => String)
    end

    def title : String?
      @tags["title"]?
    end

    def artist : String?
      @tags["artist"]?
    end

    def album : String?
      @tags["album"]?
    end

    def creation_date : String?
      @tags["creation_date"]?
    end

    def comment : String?
      @tags["comment"]?
    end

    def encoder : String?
      @tags["encoder"]?
    end

    def genre : String?
      @tags["genre"]?
    end

    def copyright : String?
      @tags["copyright"]?
    end

    def writer : String?
      @tags["writer"]?
    end

    def description : String?
      @tags["description"]?
    end

    def [](key : String) : String
      @tags[key]
    end

    def []?(key : String) : String?
      @tags[key]?
    end

    def empty? : Bool
      @tags.empty?
    end

    # :nodoc:
    module Parser
      extend self

      private ATOM_KEY_MAP = {
        0xA96E616D_u32 => "title",         # ©nam
        0xA9415254_u32 => "artist",        # ©ART
        0xA9616C62_u32 => "album",         # ©alb
        0xA9646179_u32 => "creation_date", # ©day
        0xA9636D74_u32 => "comment",       # ©cmt
        0xA9737772_u32 => "encoder",       # ©swr
        0xA9746F6F_u32 => "encoder",       # ©too
        0xA967656E_u32 => "genre",         # ©gen
        0xA9637079_u32 => "copyright",     # ©cpy
        0xA9777274_u32 => "writer",        # ©wrt
        0xA9646573_u32 => "description",   # ©des
        0x64657363_u32 => "description",   # desc
        0x63707274_u32 => "copyright",     # cprt
      }

      private QT_KEY_MAP = {
        "com.apple.quicktime.title"        => "title",
        "com.apple.quicktime.artist"       => "artist",
        "com.apple.quicktime.author"       => "artist",
        "com.apple.quicktime.album"        => "album",
        "com.apple.quicktime.creationdate" => "creation_date",
        "com.apple.quicktime.comment"      => "comment",
        "com.apple.quicktime.software"     => "encoder",
        "com.apple.quicktime.genre"        => "genre",
        "com.apple.quicktime.copyright"    => "copyright",
        "com.apple.quicktime.description"  => "description",
        "com.apple.quicktime.displayname"  => "title",
      }

      private FOURCC_META = 0x6D657461_u32 # "meta"
      private FOURCC_KEYS = 0x6B657973_u32 # "keys"
      private FOURCC_ILST = 0x696C7374_u32 # "ilst"
      private FOURCC_DATA = 0x64617461_u32 # "data"
      private FOURCC_HDLR = 0x68646C72_u32 # "hdlr"

      def parse(udta : Bytes?, meta : Bytes?) : Metadata
        tags = {} of String => String
        parse_udta(udta, tags) if udta
        parse_meta(meta, tags) if meta
        Metadata.new(tags)
      end

      private def parse_udta(bytes : Bytes, tags : Hash(String, String)) : Nil
        each_atom(bytes) do |fourcc, payload|
          if fourcc == FOURCC_META
            parse_meta(payload, tags)
          elsif key = ATOM_KEY_MAP[fourcc]?
            if text = decode_qt_udta_text(payload)
              tags[key] = text unless text.empty?
            end
          end
        end
      end

      private def parse_meta(bytes : Bytes, tags : Hash(String, String)) : Nil
        return if bytes.size < 8

        # ISO/iTunes `meta` is a FullBox (4-byte version/flags); QuickTime
        # `moov/meta` may omit the 4-byte header and start directly with `hdlr`.
        offset = 0
        if bytes.size >= 12 && u32(bytes, 0) == 0_u32
          inner_type = u32(bytes, 8)
          if inner_type == FOURCC_HDLR || inner_type == FOURCC_KEYS || inner_type == FOURCC_ILST
            offset = 4
          end
        end

        body = bytes[offset, bytes.size - offset]
        keys = [] of String
        ilst_payload : Bytes? = nil

        each_atom(body) do |fourcc, payload|
          case fourcc
          when FOURCC_KEYS
            keys = parse_keys(payload)
          when FOURCC_ILST
            ilst_payload = payload
          end
        end

        if ilst = ilst_payload
          parse_ilst(ilst, keys, tags)
        end
      end

      private def parse_keys(payload : Bytes) : Array(String)
        keys = [] of String
        return keys if payload.size < 8
        count = u32(payload, 4).to_i32
        pos = 8
        count.times do
          break if pos + 8 > payload.size
          key_size = u32(payload, pos).to_i32
          break if key_size < 8 || pos + key_size > payload.size
          name_len = key_size - 8
          keys << String.new(payload[pos + 8, name_len])
          pos += key_size
        end
        keys
      end

      private def parse_ilst(payload : Bytes, keys : Array(String), tags : Hash(String, String)) : Nil
        each_atom(payload) do |fourcc, item_payload|
          text = extract_ilst_data_text(item_payload)
          next unless text && !text.empty?

          if !keys.empty? && fourcc >= 1_u32 && fourcc.to_i32 <= keys.size
            raw_key = keys[fourcc.to_i32 - 1]
            normalized = QT_KEY_MAP[raw_key]? || raw_key
            tags[normalized] = text
          elsif mapped = ATOM_KEY_MAP[fourcc]?
            tags[mapped] = text
          end
        end
      end

      private def extract_ilst_data_text(item_payload : Bytes) : String?
        each_atom(item_payload) do |fourcc, data_payload|
          next unless fourcc == FOURCC_DATA
          next if data_payload.size <= 8
          # data box: type_indicator(4) + locale(4) + value
          type_indicator = u32(data_payload, 0) & 0x00FFFFFF_u32
          # 1 = UTF-8, 0 = implicit/UTF-8 text
          if type_indicator == 1_u32 || type_indicator == 0_u32
            return String.new(data_payload[8, data_payload.size - 8])
          end
        end
        nil
      end

      private def decode_qt_udta_text(payload : Bytes) : String?
        return if payload.size < 4
        text_len = IO::ByteFormat::BigEndian.decode(UInt16, payload[0, 2]).to_i32
        return if text_len <= 0 || 4 + text_len > payload.size
        String.new(payload[4, text_len])
      end

      private def each_atom(bytes : Bytes, & : UInt32, Bytes ->) : Nil
        pos = 0
        while pos + 8 <= bytes.size
          raw_size = u32(bytes, pos).to_u64
          fourcc = u32(bytes, pos + 4)
          header_size = 8_u64

          total_size = case raw_size
                       when 0_u64
                         (bytes.size - pos).to_u64
                       when 1_u64
                         break if pos + 16 > bytes.size
                         header_size = 16_u64
                         IO::ByteFormat::BigEndian.decode(UInt64, bytes[pos + 8, 8])
                       else
                         raw_size
                       end

          break if total_size < header_size
          payload_len = (total_size - header_size).to_i32
          break if pos + header_size.to_i32 + payload_len > bytes.size

          yield fourcc, bytes[pos + header_size.to_i32, payload_len]
          pos += total_size.to_i32
        end
      end

      private def u32(bytes : Bytes, offset : Int32) : UInt32
        IO::ByteFormat::BigEndian.decode(UInt32, bytes[offset, 4])
      end
    end
  end
end
