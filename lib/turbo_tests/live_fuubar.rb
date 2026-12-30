# frozen_string_literal: true

module TurboTests
  # Drives one parent-side Fuubar progress bar across parallel RSpec workers.
  class LiveFuubar
    FUUBAR_NAME = /\A(?:::)?Fuubar\z/.freeze
    SCALAR_OPTION_KEYS = %i[format progress_mark remainder_mark throttle_rate length starting_at title].freeze

    Renumbered = Struct.new(:text) do
      def fully_formatted(number, _colorizer = nil)
        text
          .sub(/\A((?:\e\[[0-9;]*m)*\n[ \t]*)1\)/) { "#{Regexp.last_match(1)}#{number})" }
          .gsub(/^([ \t]+)1\.(\d+\) )/) { "#{Regexp.last_match(1)}#{number}.#{Regexp.last_match(2)}" }
      end
    end

    def self.match?(name)
      name.to_s =~ FUUBAR_NAME ? true : false
    end

    def initialize(out, worker_count, rspec_options = {})
      load_fuubar!(rspec_options)
      @out = out
      @saved_config = apply_display_config(out, rspec_options)
      @formatter = ::Fuubar.new(out)
      @unstarted = worker_count
      @started = false
      @total = 0
      @worker_bar_opts = nil
      @queue = []
      @pending = []
      @reruns = []
      @seed = nil
    end

    def handle_row(slot, row)
      case row[:type].to_s
      when "start"
        return if slot.live_started

        slot.live_started = true
        @total += row[:count].to_i
        @worker_bar_opts ||= row[:bar_options] if row[:bar_options].is_a?(Hash) && !row[:bar_options].empty?
        @unstarted -= 1
        start_bar! if @unstarted <= 0
      when "tick", "failed", "message"
        @started ? dispatch(row) : (@queue << row)
      when "pending"
        @pending.concat(Array(row[:items]))
      when "rerun"
        text = row[:text].to_s
        @reruns << text unless text.empty?
      when "seed"
        @seed ||= row[:text].to_s
      end
    end

    def worker_exited(slot)
      return if slot.live_started

      slot.live_started = true
      @unstarted -= 1
      start_bar! if @unstarted <= 0 && (@total > 0 || !@queue.empty?)
    end

    def finish
      bar = @formatter.respond_to?(:progress) ? @formatter.progress : nil
      bar.stop if bar && @started && bar.respond_to?(:stopped?) && !bar.stopped?
      @formatter.close(RSpec::Core::Notifications::NullNotification)
      pending_dump
    ensure
      restore_display_config
    end

    def rerun_footer
      @reruns.empty? ? "" : "\nFailed examples:\n\n#{@reruns.join("\n")}\n"
    end

    def seed_footer
      @seed && !@seed.empty? ? "\n#{@seed}\n" : ""
    end

    private

    def load_fuubar!(rspec_options)
      return if defined?(::Fuubar)

      Array(rspec_options[:requires]).each { |req| require(req) if req.to_s =~ /fuubar/i }
      require "fuubar" unless defined?(::Fuubar)
    rescue LoadError => e
      raise Error, "cannot load Fuubar: #{e.message}"
    end

    def apply_display_config(out, rspec_options)
      cfg = RSpec.configuration
      saved = {output_stream: cfg.output_stream, tty: cfg.tty?}
      saved[:color] = cfg.color if cfg.respond_to?(:color)
      saved[:color_mode] = cfg.color_mode if cfg.respond_to?(:color_mode)
      if cfg.respond_to?(:fuubar_progress_bar_options)
        saved[:fuubar_opts] = cfg.fuubar_progress_bar_options.dup
      end

      cfg.output_stream = out
      cfg.tty = true if rspec_options[:tty]
      if rspec_options.key?(:color_mode) && cfg.respond_to?(:color_mode=)
        cfg.color_mode = rspec_options[:color_mode]
      elsif rspec_options.key?(:color) && cfg.respond_to?(:color=)
        cfg.color = rspec_options[:color]
      elsif out.respond_to?(:tty?) && out.tty? && !cfg.respond_to?(:color_mode=)
        cfg.color = true
      end
      saved
    end

    def restore_display_config
      return unless @saved_config

      cfg = RSpec.configuration
      cfg.output_stream = @saved_config[:output_stream]
      cfg.tty = @saved_config[:tty] if cfg.respond_to?(:tty=)
      cfg.color = @saved_config[:color] if @saved_config.key?(:color) && cfg.respond_to?(:color=)
      cfg.color_mode = @saved_config[:color_mode] if @saved_config.key?(:color_mode) && cfg.respond_to?(:color_mode=)
      if @saved_config.key?(:fuubar_opts) && cfg.respond_to?(:fuubar_progress_bar_options=)
        cfg.fuubar_progress_bar_options = @saved_config[:fuubar_opts]
      end
      @saved_config = nil
    end

    def start_bar!
      return if @started

      @started = true
      if @worker_bar_opts && RSpec.configuration.respond_to?(:fuubar_progress_bar_options=)
        merged = RSpec.configuration.fuubar_progress_bar_options.dup
        SCALAR_OPTION_KEYS.each do |key|
          merged[key] = @worker_bar_opts[key] if @worker_bar_opts.key?(key)
        end
        RSpec.configuration.fuubar_progress_bar_options = merged
      end
      @formatter.start(RSpec::Core::Notifications::StartNotification.new(@total))
      @queue.each { |row| dispatch(row) }
      @queue.clear
    end

    def dispatch(row)
      case row[:type].to_s
      when "tick"
        advance(row[:passed].to_i, row[:pending].to_i)
      when "failed"
        bar = @formatter.respond_to?(:progress) ? @formatter.progress : nil
        bar.total = bar.progress + 1 if bar && bar.total && bar.progress + 1 > bar.total
        @formatter.example_failed(Renumbered.new(row[:text].to_s))
      when "message"
        @formatter.message(RSpec::Core::Notifications::MessageNotification.new(row[:text].to_s))
      end
    end

    def advance(passed, pending)
      delta = passed + pending
      return if delta <= 0

      bar = @formatter.respond_to?(:progress) ? @formatter.progress : nil
      fast_counts = bar && @formatter.respond_to?(:passed_count=) && @formatter.respond_to?(:pending_count=) &&
                    @formatter.passed_count.is_a?(Integer) && @formatter.pending_count.is_a?(Integer)
      if fast_counts
        target = bar.progress + delta
        bar.total = target if bar.total && target > bar.total
        if pending > 0
          @formatter.passed_count += passed
          @formatter.pending_count += pending - 1
          bar.progress += delta - 1 if delta > 1
          @formatter.example_pending(nil)
        else
          @formatter.passed_count += passed - 1
          bar.progress += delta - 1 if delta > 1
          @formatter.example_passed(nil)
        end
      else
        passed.times { @formatter.example_passed(nil) }
        pending.times { @formatter.example_pending(nil) }
      end
    end

    def pending_dump
      return "" if @pending.empty?

      out = +"\nPending: (Failures listed here are expected and do not affect your suite's status)\n"
      @pending.each_with_index do |item, idx|
        out << Renumbered.new(item.to_s).fully_formatted(idx + 1)
      end
      out
    end
  end
end
