require 'json'
require 'net/http'
require 'time'

SCRIPT = File.join(__dir__, 'http_load_autoscale.js')
SECRETS = File.join(__dir__, 'secrets.txt')

def read_json(folder, name)
  path = File.join(folder, name)
  File.exist?(path) ? JSON.parse(File.read(path)) : nil
end

def seconds(duration)
  duration.scan(/(\d+)(h|m|s)/).sum { |amount, unit| amount.to_i * { 'h' => 3600, 'm' => 60, 's' => 1 }.fetch(unit) }
end

def stages(folder)
  options = read_json(folder, 'options.json') || JSON.parse(`k6 inspect #{SCRIPT}`)
  scenario = options.fetch('scenarios').fetch('autoscale')

  { start_rate: scenario['startRate'],
    stages: scenario['stages'].map { |stage| { target: stage['target'], seconds: seconds(stage['duration']) } } }
end

def series(metrics, id)
  result = metrics.fetch('MetricDataResults').find { |row| row['Id'] == id }
  return {} unless result

  result['Timestamps'].zip(result['Values']).to_h { |at, value| [Time.parse(at).utc, value] }
end

def rounded(value, digits = 1)
  value&.round(digits)
end

def per_second(per_minute)
  per_minute && per_minute / 60.0
end

def in_ms(seconds)
  seconds && seconds * 1000
end

def minutes(metrics)
  ids = %w[requests requests_per_target healthy_min healthy_max unhealthy_max response_p50 response_p99 target_5xx elb_502 elb_503 elb_504 cpu_max app_cpu_max db_cpu]
  data = ids.to_h { |id| [id, series(metrics, id)] }

  data['healthy_min'].keys.sort.map do |at|
    elb = %w[elb_502 elb_503 elb_504].filter_map { |id| data[id][at] }

    { at: at.iso8601,
      served: rounded(per_second(data['requests'][at])),
      per_task: rounded(per_second(data['requests_per_target'][at])),
      healthy: data['healthy_min'][at]&.to_i,
      healthy_max: data['healthy_max'][at]&.to_i,
      unhealthy: data['unhealthy_max'][at]&.to_i,
      p50_ms: rounded(in_ms(data['response_p50'][at])),
      p99_ms: rounded(in_ms(data['response_p99'][at])),
      elb_5xx: (elb.sum.to_i if elb.any?),
      target_5xx: data['target_5xx'][at]&.to_i,
      cpu_max: rounded(data['cpu_max'][at]),
      app_cpu_max: rounded(data['app_cpu_max'][at]),
      db_cpu: rounded(data['db_cpu'][at]) }
  end
end

def cpu_points(metrics)
  series(metrics, 'app_cpu_10s').sort.map { |at, value| { at: at.iso8601, max: rounded(value) } }
end

def utc(time)
  time && Time.parse(time).utc
end

# run 5's tasks.json was overwritten after ECS forgot its tasks, so its step tasks were rebuilt into tasks_from_logs.json
# from the service events that started them and their first log lines (see the run's evidence folder in the resume repo)
def read_tasks(folder)
  tasks = read_json(folder, 'tasks.json') || []
  known = tasks.map { |task| task['task'].split('/').last }

  tasks + (read_json(folder, 'tasks_from_logs.json') || []).reject { |task| known.include?(task['task']) }
end

# each run starts from one task, set by hand, so the count starts at one instead of following earlier runs' activities.
# a scale-out's tasks are the earliest ones created while its activity ran, so a replacement for a killed task isn't counted
def with_step_tasks(scales, tasks)
  desired = 1

  scales.sort_by { |scale| scale[:at] }.map do |scale|
    added = scale[:desired] - desired
    desired = scale[:desired]
    step = scale.except(:ended_at)
    next step unless added.positive? && scale[:ended_at]

    created = tasks.select { |task| utc(task['createdAt']).between?(scale[:at], scale[:ended_at]) }.sort_by { |task| utc(task['createdAt']) }.first(added)
    running = created.map { |task| utc(task['startedAt']) }
    next step if created.empty? || running.any?(&:nil?)

    timings = { ended_at: scale[:ended_at].iso8601, tasks_created_at: utc(created.first['createdAt']).iso8601, tasks_running_at: running.max.iso8601 }
    timings[:running_from_logs] = true if created.any? { |task| task['source'] == 'logs' }

    step.merge(timings)
  end
end

def events(folder, from, to)
  tasks = read_tasks(folder)

  scales = (read_json(folder, 'scaling_activities.json') || {}).fetch('ScalingActivities', []).filter_map do |activity|
    desired = activity['Description'][/Setting desired count to (\d+)/, 1]
    next unless desired && activity['StatusCode'] == 'Successful'

    { at: utc(activity['StartTime']), kind: 'scale', desired: desired.to_i, policy: activity['Cause'].to_s[/triggered policy (\S+)/, 1], ended_at: utc(activity['EndTime']) }
  end

  scales = with_step_tasks(scales.select { |scale| scale[:at].between?(from, to) }, tasks)

  kills = tasks.filter_map do |task|
    next unless task['stoppingAt'] && task['stoppedReason'].to_s.include?('failed ELB health checks')

    { at: Time.parse(task['stoppingAt']).utc, kind: 'kill', task: task['task'].split('/').last[0, 8] }
  end

  (scales + kills).select { |event| event[:at].between?(from, to) }.sort_by { |event| event[:at] }.map { |event| event.merge(at: event[:at].iso8601) }
end

def synthetic_key
  ENV['SYNTHETIC_KEY'] || File.read(SECRETS)[/^synthetic-key=(.+)$/, 1]
end

def summary(folder)
  metrics = read_json(folder, 'k6_summary.json').fetch('metrics')
  duration = metrics.fetch('http_req_duration')

  { requests: metrics.dig('http_reqs', 'count'),
    failed: metrics.dig('http_req_failed', 'passes'),
    dropped: metrics.dig('dropped_iterations', 'count') || 0,
    p50_ms: rounded(duration['med']),
    p95_ms: rounded(duration['p(95)']),
    p99_ms: rounded(duration['p(99)']),
    max_ms: rounded(duration['max']) }
end

folder, label = ARGV
abort('usage: ruby k6/import_autoscale.rb k6/runs/autoscale-<run id> "what changed"') unless folder && label

window = read_json(folder, 'window.json')
metrics = read_json(folder, 'metrics.json')
from = Time.parse(window['from']).utc
to = Time.parse(window['to']).utc

payload = { run_id: File.basename(folder).delete_prefix('autoscale-'),
            label: label,
            started_at: window['start'],
            ended_at: window['end'],
            stages: stages(folder),
            summary: summary(folder),
            minutes: minutes(metrics),
            events: events(folder, from, to),
            cpu_points: cpu_points(metrics) }

if ENV['DRY_RUN']
  puts(JSON.pretty_generate(payload))
  exit
end

uri = URI("#{ENV.fetch('API', 'https://www.steakneggs.art')}/autoscale_runs")
headers = { 'Content-Type' => 'application/json', 'Synthetic-Key' => synthetic_key }
response = Net::HTTP.post(uri, payload.to_json, headers)
raise("#{response.code} #{response.body}") unless response.is_a?(Net::HTTPSuccess)

puts("imported #{payload[:run_id]}: #{payload[:minutes].size} minutes, #{payload[:events].size} events, #{payload[:cpu_points].size} cpu points")
