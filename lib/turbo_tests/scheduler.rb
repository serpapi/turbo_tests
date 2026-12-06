# frozen_string_literal: true

module TurboTests
  # Decides which files a worker runs next.
  #
  # dynamic (default): one job per file, heaviest first, so the slowest files
  # start early and the tail is made of short jobs. Files whose recorded
  # runtime is below chunk_seconds are packed together into ~chunk_seconds
  # jobs to save per-job overhead.
  #
  # static: greedy LPT (longest processing time first) split into `groups`
  # groups, the 2.x shape: each group is one job for its own worker. With
  # only_group the selected groups' files are dispatched dynamically.
  class Scheduler
    Job = Struct.new(:id, :files, :weight, :group)

    DEFAULT_WEIGHT = 1.0

    attr_reader :mode, :weights

    def initialize(files, runtimes, workers:, mode: :dynamic, groups: nil, only_group: [], chunk_seconds: 1.0, group_by: :runtime)
      @entries = files.map { |entry| Array(entry) }
      @runtimes = runtimes || {}
      @workers = [workers.to_i, 1].max
      @mode = mode
      @groups_count = [(groups || @workers).to_i, 1].max
      @only_group = Array(only_group)
      @chunk_seconds = chunk_seconds.to_f
      @group_by = group_by || :runtime
      @next_id = 0
      @outstanding = {}
      @weights = compute_weights
      @chunk_target = chunk_target
      @queue = build_queue
    end

    # The files this run covers (after --only-group selection).
    def files
      @queue.flat_map(&:files) + @outstanding.values.flat_map(&:files)
    end

    def entries_count
      @selected_entries_count
    end

    # [[files of group 1], [files of group 2], ...]
    def static_groups
      group_indexes.map { |group| entries_at(group) }
    end

    # Dynamic mode hands out the head of the queue. Static mode (without
    # --only-group) is the 2.x shape: worker i runs group i (and i+workers,
    # ... when there are more groups than workers), nothing else.
    def next_job(worker_id = nil)
      return nil if @queue.empty?

      index = 0
      if @mode == :static && @only_group.empty? && worker_id
        index = @queue.index { |job| (job.group - 1) % @workers == worker_id - 1 }
        return nil unless index
      end
      job = @queue.delete_at(index)
      @outstanding[job.id] = job
      job
    end

    def report(job, _duration)
      @outstanding.delete(job.id)
    end

    def cancel
      @queue.clear
    end

    def pending?
      !@queue.empty?
    end

    def done?
      @queue.empty? && @outstanding.empty?
    end

    def size
      @queue.size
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
        @known_runtime = known.map { |v| !v.nil? }
        return unknown_weights(paths) if values.empty?

        fallback = values.inject(0.0) { |sum, v| sum + v } / values.size
        known.map { |v| v.nil? ? fallback : v.to_f }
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

    # Nothing recorded yet: static groups are split by file size, as 2.x
    # (parallel_tests) did on a fresh checkout.
    def unknown_weights(paths)
      sizes = @mode == :static ? file_sizes(paths) : []
      sizes.any? { |size| size > 0 } ? sizes : paths.map { DEFAULT_WEIGHT }
    end

    def build_queue
      if @mode == :static
        groups = group_indexes
        if @only_group.empty?
          jobs = []
          groups.each_with_index do |group, index|
            next if group.empty?

            jobs << new_job(entries_at(group), group.inject(0.0) { |s, i| s + @weights[i] }, index + 1)
          end
          @selected_entries_count = @entries.size
          return jobs
        end

        selected = @only_group.flat_map { |g| groups[g - 1] || [] }
        @selected_entries_count = selected.size
        return dynamic_jobs(selected)
      end

      @selected_entries_count = @entries.size
      dynamic_jobs((0...@entries.size).to_a)
    end

    def dynamic_jobs(indexes)
      if unknown_batchable?(indexes)
        batch_size = (indexes.size.to_f / (@workers * 4)).ceil
        jobs = []
        indexes.each_slice(batch_size) do |slice|
          jobs << new_job(entries_at(slice), slice.inject(0.0) { |sum, i| sum + @weights[i] })
        end
        return jobs
      end

      ordered = @group_by == :found ? indexes : sort_by_weight(indexes)
      jobs = []
      chunk = []
      chunk_weight = 0.0
      flush = lambda do
        jobs << new_job(entries_at(chunk), chunk_weight) unless chunk.empty?
        chunk = []
        chunk_weight = 0.0
      end
      ordered.each do |i|
        if chunkable?(i)
          chunk << i
          chunk_weight += @weights[i]
          flush.call if chunk_weight >= @chunk_target
        else
          flush.call
          jobs << new_job(@entries[i], @weights[i])
        end
      end
      flush.call
      jobs
    end

    def unknown_batchable?(indexes)
      @group_by == :runtime && @chunk_seconds > 0 && @known_runtime && @known_runtime.none? &&
        indexes.size > @workers * 4
    end

    def entries_at(indexes)
      indexes.flat_map { |i| @entries[i] }
    end

    def chunkable?(index)
      @group_by == :runtime && @chunk_seconds > 0 && @known_runtime && @known_runtime[index] &&
        @weights[index] < @chunk_target
    end

    # Packed jobs stay small enough to leave about four jobs per worker, so
    # a suite of tiny files still spreads over every worker.
    def chunk_target
      total = @weights.inject(0.0) { |sum, weight| sum + weight }
      [@chunk_seconds, total / (@workers * 4)].min
    end

    # Descending by weight; equal weights keep discovery order.
    def sort_by_weight(indexes)
      indexes.sort_by { |i| [-@weights[i], i] }
    end

    def group_indexes
      @group_indexes ||= lpt_groups(@entries, @groups_count)
    end

    def lpt_groups(entries, count)
      groups = Array.new(count) { [] }
      return groups if entries.empty?

      indexes = (0...entries.size).to_a
      if @group_by == :found
        indexes.each_with_index { |i, position| groups[position % count] << i }
        return groups
      end

      totals = Array.new(count, 0.0)
      sort_by_weight(indexes).each do |i|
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

    def new_job(files, weight, group = nil)
      @next_id += 1
      Job.new(@next_id, files, weight, group)
    end
  end
end
