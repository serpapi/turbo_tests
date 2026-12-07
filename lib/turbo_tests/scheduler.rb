# frozen_string_literal: true

module TurboTests
  # Greedy LPT (longest processing time first) static group scheduler.
  class Scheduler
    Job = Struct.new(:id, :files, :weight, :group)
    DEFAULT_WEIGHT = 1.0

    attr_reader :weights

    def initialize(files, runtimes, workers:, groups: nil, only_group: [], group_by: :runtime)
      @entries = files.map { |entry| Array(entry) }
      @runtimes = runtimes || {}
      @workers = [workers.to_i, 1].max
      @groups_count = [(groups || @workers).to_i, 1].max
      @only_group = Array(only_group)
      @group_by = group_by || :runtime
      @weights = compute_weights
      @jobs = build_jobs
    end

    def jobs
      @jobs
    end

    def entries_count
      @selected_entries_count
    end

    def static_groups
      group_indexes.map { |group| entries_at(group) }
    end

    private

    def compute_weights
      paths = @entries.map { |entry| Files.path_of(entry.first) }
      case @group_by
      when :filesize
        file_sizes(paths)
      when :found
        paths.map { DEFAULT_WEIGHT }
      else
        known = paths.map { |path| @runtimes[path] }
        values = known.compact
        return fallback_sizes(paths) if values.empty?

        avg = values.inject(0.0) { |sum, v| sum + v } / values.size
        known.map { |v| v.nil? ? avg : v.to_f }
      end
    end

    def file_sizes(paths)
      paths.map do |path|
        begin
          File.size(path).to_f
        rescue SystemCallError
          0.0
        end
      end
    end

    def fallback_sizes(paths)
      sizes = file_sizes(paths)
      sizes.any? { |size| size > 0 } ? sizes : paths.map { DEFAULT_WEIGHT }
    end

    def build_jobs
      groups = group_indexes
      if @only_group.empty?
        @selected_entries_count = @entries.size
        jobs = []
        groups.each_with_index do |group, idx|
          next if group.empty?

          jobs << Job.new(idx + 1, entries_at(group), group.inject(0.0) { |s, i| s + @weights[i] }, idx + 1)
        end
        return jobs
      end

      selected = @only_group.flat_map { |g| groups[g - 1] || [] }
      @selected_entries_count = selected.size
      return [] if selected.empty?

      sub = lpt_groups(selected, [@workers, selected.size].min)
      jobs = []
      sub.each_with_index do |group, idx|
        next if group.empty?

        jobs << Job.new(idx + 1, entries_at(group), group.inject(0.0) { |s, i| s + @weights[i] }, idx + 1)
      end
      jobs
    end

    def group_indexes
      @group_indexes ||= lpt_groups((0...@entries.size).to_a, @groups_count)
    end

    def lpt_groups(indexes, count)
      groups = Array.new(count) { [] }
      return groups if indexes.empty?

      if @group_by == :found
        indexes.each_with_index { |i, pos| groups[pos % count] << i }
        return groups
      end

      totals = Array.new(count, 0.0)
      indexes.sort_by { |i| [-@weights[i], i] }.each do |i|
        target = 0
        target_total = totals[0]
        target_size = groups[0].size
        g = 1
        while g < count
          total = totals[g]
          size = groups[g].size
          if total < target_total || (total == target_total && size < target_size)
            target = g
            target_total = total
            target_size = size
          end
          g += 1
        end
        groups[target] << i
        totals[target] += @weights[i]
      end
      groups
    end

    def entries_at(indexes)
      indexes.flat_map { |i| @entries[i] }
    end
  end
end
