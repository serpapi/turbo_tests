# frozen_string_literal: true

require "json"

module TurboTests
  # Prefixed JSON-lines wire format for worker control/summary rows on stdout.
  module Protocol
    PREFIX_ENV = "RSPEC_FORMATTER_OUTPUT_ID"

    class Reader
      def initialize(prefix)
        @prefix = prefix.b
      end

      def parse_line(line)
        line = line.b
        marker = line.index(@prefix)
        return [[:output, line]] unless marker

        row = Protocol.decode(line[(marker + @prefix.length)..-1])
        return [[:output, line]] unless row

        items = []
        items << [:output, line[0...marker]] if marker > 0
        items << [:row, row]
        items
      end
    end

    class LineBuffer
      NEWLINE = "\n".b.freeze

      def initialize
        @buffer = "".b
      end

      def <<(chunk)
        @buffer << chunk.b
        self
      end

      def each_line
        start = 0
        while (newline = @buffer.index(NEWLINE, start))
          yield @buffer.byteslice(start, newline + 1 - start)
          start = newline + 1
        end
        return if start == 0

        if start == @buffer.bytesize
          @buffer.clear
        else
          @buffer = @buffer.byteslice(start, @buffer.bytesize - start)
        end
      end

      def flush
        rest = @buffer
        @buffer = "".b
        rest
      end
    end

    def self.decode(text)
      unless text.encoding == Encoding::UTF_8 && text.valid_encoding?
        text = text.dup.force_encoding(Encoding::UTF_8)
        text = text.scrub unless text.valid_encoding?
      end
      row = JSON.parse(text, symbolize_names: true)
      row.is_a?(Hash) && row.key?(:type) ? row : nil
    rescue JSON::ParserError
      nil
    end

    def self.encode(row)
      "#{JSON.generate(row)}\n"
    end
  end
end
