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

    def merge(parts, totals, collected_profiles = nil)
      return parts.first if parts.size == 1
      return "#{parts.join("\n")}#{totals}" unless parts.all?(&:valid_encoding?)
      return merge_junit(parts) if parts.any? && parts.all? { |part| part =~ JUNIT_DOC }

      merge_json(parts, totals, collected_profiles) || "#{parts.join("\n")}#{totals}"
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
    def merge_json(parts, totals, collected_profiles = nil)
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
      profiles = rows.map { |row| row["profile"] }.select { |p| p.is_a?(Hash) }
      if profiles.size == rows.size
        merged["profile"] = merge_json_profiles(profiles, Array(collected_profiles))
      end
      merged["summary"] = summary
      merged["summary_line"] = totals.lines.last.chomp
      JSON.generate(merged)
    rescue JSON::ParserError
      nil
    end

    def merge_json_profiles(profiles, collected = [])
      limit = collected.map { |p| p[:count].to_i }.max ||
              profiles.map { |p| Array(p["examples"]).size }.max || 0
      examples = profiles.flat_map { |p| Array(p["examples"]) }.sort_by { |e| -e["run_time"].to_f }.first(limit)
      total_groups = collected.inject(0) { |sum, p| sum + p[:total_groups].to_i }
      groups = if total_groups > 1
        collected.flat_map { |p| Array(p[:groups]) }.sort_by { |g| -g[:average].to_f }.first(limit).map do |g|
          {"description" => g[:description], "total_time" => g[:total_time],
           "count" => g[:count], "average" => g[:average], "location" => g[:location]}
        end
      else
        profiles.flat_map { |p| Array(p["groups"]) }.sort_by { |g| -g["average"].to_f }.first(limit)
      end
      profile = {
        "examples" => examples,
        "slowest" => examples.inject(0.0) { |sum, ex| sum + ex["run_time"].to_f },
        "total" => profiles.inject(0.0) { |sum, pr| sum + pr["total"].to_f }
      }
      profile["groups"] = groups if profiles.any? { |p| p.key?("groups") } || !groups.empty?
      profile
    end

    def format_profile(profiles, bold: false)
      return "" if profiles.empty?

      limit = profiles.map { |p| p[:count].to_i }.max
      total_duration = profiles.inject(0.0) { |sum, p| sum + p[:duration].to_f }
      examples = profiles.flat_map { |p| Array(p[:examples]) }.sort_by { |e| -e[:run_time].to_f }.first(limit)
      slow_duration = examples.inject(0.0) { |sum, e| sum + e[:run_time].to_f }
      pct = total_duration > 0.0 ? format("%.1f", (slow_duration / total_duration) * 100.0) : "0.0"
      h = RSpec::Core::Formatters::Helpers

      out = +"\nTop #{examples.size} slowest examples (#{h.format_seconds(slow_duration)} seconds, #{pct}% of total time):\n"
      examples.each do |ex|
        secs = h.format_seconds(ex[:run_time].to_f)
        out << "  #{ex[:description]}\n"
        out << "    #{wrap_bold(secs, bold)} #{wrap_bold("seconds", bold)} #{ex[:location]}\n"
      end

      total_groups = profiles.inject(0) { |sum, p| sum + p[:total_groups].to_i }
      groups = profiles.flat_map { |p| Array(p[:groups]) }.sort_by { |g| -g[:average].to_f }.first(limit)
      if total_groups > 1 && !groups.empty?
        out << "\nTop #{groups.size} slowest example groups:\n"
        groups.each do |g|
          avg = "#{wrap_bold(h.format_seconds(g[:average].to_f), bold)} #{wrap_bold("seconds", bold)} average"
          tot = "#{h.format_seconds(g[:total_time].to_f)} seconds"
          cnt = h.pluralize(g[:count].to_i, "example")
          out << "  #{g[:description]}\n"
          out << "    #{avg} (#{tot} / #{cnt}) #{g[:location]}\n"
        end
      end
      out
    end

    def wrap_bold(text, enabled)
      enabled ? "\e[1m#{text}\e[0m" : text
    end
  end
end
