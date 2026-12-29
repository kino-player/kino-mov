require "kino-mp4"
require "./kino-mov/metadata"
require "./kino-mov/reader"
require "./kino-mov/writer"

module Kino::MOV
  # Raised when QuickTime MOV demuxing or muxing fails.
  class Error < Exception
  end
end
