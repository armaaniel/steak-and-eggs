require 'json'
require 'time'

def read_json(out, name)
  path = File.join(out, name)
  return nil unless File.exist?(path)

  JSON.parse(File.read(path))
end

def metrics_by_minute(results)
  minutes = Hash.new { |hash, minute| hash[minute] = {} }

  results.each do |result|
    next if result['Id'].end_with?('_10s')

    result['Timestamps'].zip(result['Values']).each do |timestamp, value|
      minutes[Time.parse(timestamp).utc][result['Id']] = value
    end
  end

  minutes.sort.to_h
end

def number(value, pattern = '%.0f', scale: 1)
  return '-' if value.nil?

  format(pattern, value * scale)
end

def healthy_range(row)
  low = row['healthy_min']
  high = row['healthy_max']
  return '-' if low.nil?
  return number(low) if low == high

  "#{number(low)}-#{number(high)}"
end

def short_task(arn)
  arn.to_s.split('/').last.to_s[0, 8]
end

def timeline_events(out, from, to)
  events = []

  (read_json(out, 'scaling_activities.json') || {}).fetch('ScalingActivities', []).each do |activity|
    reasons = (activity['NotScaledReasons'] || []).map { |reason| reason['Code'] }
    detail = "#{activity['Description']} #{activity['StatusCode']}"
    detail += " (not scaled: #{reasons.join(', ')})" if reasons.any?
    events << [Time.parse(activity['StartTime']).utc, 'scaling', detail]
  end

  (read_json(out, 'service_events.json') || []).each do |event|
    events << [Time.parse(event['createdAt']).utc, 'ecs', event['message']]
  end

  (read_json(out, 'tasks.json') || []).each do |task|
    name = short_task(task['task'])
    events << [Time.parse(task['startedAt']).utc, 'task', "#{name} started in #{task['availabilityZone']}"] if task['startedAt']
    events << [Time.parse(task['stoppingAt']).utc, 'task', "#{name} stopping: #{task['stoppedReason']} (#{task['stopCode']})"] if task['stoppingAt']
  end

  events.select { |at, _, _| at >= from && at <= to }.sort_by(&:first)
end

def print_k6_summary(summary)
  metrics = summary['metrics'] || {}
  requests = metrics['http_reqs'] || {}
  duration = metrics['http_req_duration'] || {}
  failed = metrics['http_req_failed'] || {}
  dropped = metrics['dropped_iterations'] || {}
  vus = metrics['vus_max'] || {}

  puts('k6')
  puts("  requests #{number(requests['count'])} at #{number(requests['rate'], '%.1f')}/s, failed #{number(failed['value'], '%.2f%%', scale: 100)}")
  puts("  duration med #{number(duration['med'], '%.1f')} ms, p95 #{number(duration['p(95)'], '%.1f')} ms, p99 #{number(duration['p(99)'], '%.1f')} ms, max #{number(duration['max'], '%.0f')} ms")
  puts("  dropped iterations #{number(dropped['count'])}, vus max #{number(vus['max'] || vus['value'])}")
  puts
end

out = ARGV.fetch(0)
window = read_json(out, 'window.json')
from = Time.parse(window['from']).utc
to = Time.parse(window['to']).utc
start = Time.parse(window['start']).utc
minutes = metrics_by_minute((read_json(out, 'metrics.json') || {}).fetch('MetricDataResults', []))

puts("run #{File.basename(out)}, k6 #{window['start']} to #{window['end']}")
puts

summary = read_json(out, 'k6_summary.json')
print_k6_summary(summary) if summary

puts('load balancer')
puts('minute   min  healthy  unhealthy    req/s  per task  p50 ms  p99 ms  target 5xx   502   503   504')
minutes.each do |minute, row|
  printf("%s  %4s  %7s  %9s  %7s  %8s  %6s  %6s  %10s  %4s  %4s  %4s\n",
         minute.strftime('%H:%M'), number((minute - start) / 60.0, '%+.0f'), healthy_range(row), number(row['unhealthy_max']),
         number(row['requests'], '%.1f', scale: 1 / 60.0), number(row['requests_per_target'], '%.1f', scale: 1 / 60.0),
         number(row['response_p50'], '%.0f', scale: 1000), number(row['response_p99'], '%.0f', scale: 1000),
         number(row['target_5xx']), number(row['elb_502']), number(row['elb_503']), number(row['elb_504']))
end
puts

puts('resources')
puts('minute   min  cpu avg %  cpu max %  app cpu max %  mem max %  db cpu %  db credits  db write iops  db conns  cache cpu %')
minutes.each do |minute, row|
  printf("%s  %4s  %9s  %9s  %13s  %9s  %8s  %10s  %13s  %8s  %11s\n",
         minute.strftime('%H:%M'), number((minute - start) / 60.0, '%+.0f'),
         number(row['cpu_avg'], '%.1f'), number(row['cpu_max'], '%.1f'), number(row['app_cpu_max'], '%.1f'), number(row['memory_max'], '%.1f'),
         number(row['db_cpu'], '%.1f'), number(row['db_credits'], '%.1f'), number(row['db_write_iops'], '%.0f'),
         number(row['db_connections']), number(row['cache_cpu'], '%.1f'))
end
puts

puts('timeline')
timeline_events(out, from, to).each do |at, kind, detail|
  printf("%s  %+5.1f min  %-7s  %s\n", at.strftime('%H:%M:%S'), (at - start) / 60.0, kind, detail)
end
