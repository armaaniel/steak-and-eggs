class AutoscaleRun < ApplicationRecord
  FULL_CAPACITY = 0.99

  def self.ordered
    order(:started_at)
  end

  def peak
    plan.map { |stage| stage['target'] }.max
  end

  def offered_at(time)
    elapsed = time - started_at
    return 0.0 if elapsed.negative?

    rate = stages['start_rate'].to_f

    plan.each do |stage|
      if elapsed < stage['seconds']
        return rate + (stage['target'] - rate) * elapsed / stage['seconds']
      end

      elapsed -= stage['seconds']
      rate = stage['target'].to_f
    end

    0.0
  end

  def minute_rows
    minutes.map do |minute|
      at = Time.iso8601(minute['at'])
      minute.symbolize_keys.merge(at: at, offered: offered_at(at + 30).round(1))
    end
  end

  def event_rows
    events.map { |event| event.symbolize_keys.merge(at: Time.iso8601(event['at'])) }
  end

  def cpu_point_rows
    cpu_points.map { |point| point.symbolize_keys.merge(at: Time.iso8601(point['at'])) }
  end

  def one_task_capacity
    minute_rows.select { |minute| one_task_serving?(minute) }.filter_map { |minute| minute[:served] }.max
  end

  def saturated_at
    capacity = one_task_capacity
    return nil unless capacity

    elapsed = 0.0
    rate = stages['start_rate'].to_f

    plan.each do |stage|
      if stage['target'] > rate && capacity.between?(rate, stage['target'])
        return started_at + elapsed + (capacity - rate) / (stage['target'] - rate) * stage['seconds']
      end

      elapsed += stage['seconds']
      rate = stage['target'].to_f
    end

    nil
  end

  def first_scale_out_at
    event_rows.select { |event| event[:kind] == 'scale' && event[:desired].to_i > 1 && event[:at] >= started_at }.map { |event| event[:at] }.min
  end

  def full_capacity_at
    minute_rows.select { |minute| minute[:at] >= started_at && minute[:served].to_f >= peak * FULL_CAPACITY }.map { |minute| minute[:at] }.min
  end

  def seconds_to_first_scale_out
    seconds_after_saturation(first_scale_out_at)
  end

  def seconds_to_full_capacity
    seconds_after_saturation(full_capacity_at)
  end

  def scale_outs
    scales = event_rows.select { |event| event[:kind] == 'scale' && event[:at].between?(started_at, ended_at) }

    scales.each_with_object([]) do |event, steps|
      steps << event if event[:desired].to_i > (steps.last ? steps.last[:desired].to_i : 1)
    end
  end

  def step_tasks
    scale_outs.map { |event| event[:desired].to_i }
  end

  def step_gaps
    scale_outs.each_cons(2).map { |earlier, later| (later[:at] - earlier[:at]).round }
  end

  def seconds_between_steps
    gaps = step_gaps.sort
    return nil if gaps.empty?

    middle = gaps.size / 2
    gaps.size.odd? ? gaps[middle] : ((gaps[middle - 1] + gaps[middle]) / 2.0).round
  end

  # each scale-out split into phases, in seconds: until ECS created the tasks, until the slowest was running,
  # until AWS marked the scale-out complete, and until the next scale-out decision
  def steps
    outs = scale_outs

    outs.each_with_index.map do |event, index|
      created, running, done = %i[tasks_created_at tasks_running_at ended_at].map { |key| seconds_after(event[:at], event[key]) }
      following = outs[index + 1] && seconds_after(event[:at], outs[index + 1][:at])

      { tasks: event[:desired].to_i,
        at: event[:at],
        scheduling_seconds: created,
        starting_seconds: difference(running, created),
        completing_seconds: difference(done, running),
        waiting_seconds: difference(following, done),
        running_from_logs: event[:running_from_logs] == true }
    end
  end

  def kills
    event_rows.count { |event| event[:kind] == 'kill' }
  end

  def max_tasks
    minute_rows.select { |minute| minute[:at].between?(started_at, ended_at) }.filter_map { |minute| minute[:healthy_max] }.max
  end

  def total_requests
    summary['requests']
  end

  def failed_requests
    summary['failed']
  end

  def dropped_requests
    summary['dropped']
  end

  def served_requests
    total_requests && total_requests - failed_requests.to_i
  end

  def offered_requests
    total_requests && dropped_requests && total_requests + dropped_requests
  end

  private

  def plan
    stages['stages'] || []
  end

  def one_task_serving?(minute)
    minute[:at] >= started_at &&
      (minute[:healthy_max] || minute[:healthy]).to_i <= 1 &&
      minute[:unhealthy].to_i.zero? &&
      minute[:elb_5xx].to_i.zero?
  end

  def seconds_after(from, time)
    return nil unless time

    time = Time.iso8601(time) if time.is_a?(String)
    (time - from).round
  end

  def difference(later, earlier)
    later && earlier && later - earlier
  end

  def seconds_after_saturation(time)
    saturated = saturated_at
    return nil unless time && saturated

    (time - saturated).round
  end
end
