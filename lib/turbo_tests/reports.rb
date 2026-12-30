# frozen_string_literal: true

require "json"

module TurboTests
  # Joins the workers' parts of one `--out` report into a single file.
  module Reports
    XML_DECL = /\A<\?xml[^>]*\?>\s*/.freeze
    JUNIT_DOC = /\A(?:<\?xml[^>]*\?>\s*)?<testsuites?\b.*<\/testsuites?>\s*\z/m.freeze
    OUTER_SUITES = /\A<testsuites\b[^>]*>\s*(.*?)\s*<\/testsuites>\s*\z/m.freeze

    module_function

    def empty(formatter_name)
      case formatter_name.to_s
      when /junit/i
        "<?xml version=\"1.0\" encoding=\"UTF-8\"?>\n<testsuites/>\n"
      when "json", "j"
        JSON.generate(
          "version" => RSpec::Core::Version::STRING,
          "examples" => [],
          "summary" => {
            "duration" => 0.0,
            "example_count" => 0,
            "failure_count" => 0,
            "pending_count" => 0,
            "errors_outside_of_examples_count" => 0
          },
          "summary_line" => "0 examples, 0 failures"
        )
      else
        ""
      end
    end

    def merge(parts, totals)
      return parts.first if parts.size == 1
      return "#{parts.join("\n")}#{totals}" unless parts.all?(&:valid_encoding?)
      return merge_junit(parts) if parts.any? && parts.all? { |part| part =~ JUNIT_DOC }

      merge_json(parts, totals) || "#{parts.join("\n")}#{totals}"
    end

    def merge_junit(parts)
      decl = parts.first[XML_DECL] || "<?xml version=\"1.0\" encoding=\"UTF-8\"?>\n"
      suites = parts.map do |part|
        body = part.sub(XML_DECL, "").strip
        match = OUTER_SUITES.match(body)
        match ? match[1] : body
      end.reject(&:empty?)
      "#{decl}<testsuites>\n#{suites.join("\n")}\n</testsuites>\n"
    end

    # Keeps top-level keys when all workers agree (version, --seed) and concatenates messages.
    def merge_json(parts, totals)
      rows = parts.map { |part| JSON.parse(part) }
      valid = rows.any? && rows.all? do |row|
        row.is_a?(Hash) && row["examples"].is_a?(Array) && row["summary"].is_a?(Hash)
      end
      return unless valid

      summary = rows.map { |row| row["summary"] }.inject do |a, b|
        a.merge(b) { |key, x, y| key == "duration" ? [x, y].max : x + y }
      end
      merged = rows.first.select { |key, value| rows.all? { |row| row[key] == value } }
      messages = rows.flat_map { |row| Array(row["messages"]) }
      merged["messages"] = messages if rows.any? { |row| row.key?("messages") }
      merged["examples"] = rows.flat_map { |row| row["examples"] }
      merged["summary"] = summary
      merged["summary_line"] = totals.lines.last.chomp
      JSON.generate(merged)
    rescue JSON::ParserError
      nil
    end
  end
end
