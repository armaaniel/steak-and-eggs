require 'json'
require 'net/http'
require 'time'
require_relative '../.github/scripts/failure_excerpt'

SECRETS = File.join(__dir__, 'secrets.txt')
REPO = 'armaaniel/steak-and-eggs'
WORKFLOW = 'CI/CD'
JOBS = { 'scan_ruby' => 'scan_result', 'test' => 'test_result', 'deploy' => 'deploy_result' }.freeze
NEEDS_RESULTS = %w[success failure cancelled skipped].freeze
CANARY_STEP = 'Run the canary against the new version'
LOG_DAYS = 90

def synthetic_key
  ENV['SYNTHETIC_KEY'] || File.read(SECRETS)[/^synthetic-key=(.+)$/, 1]
end

def github(path)
  uri = URI("https://api.github.com/repos/#{REPO}/#{path}")
  request = Net::HTTP::Get.new(uri, 'Accept' => 'application/vnd.github+json')
  request['Authorization'] = "Bearer #{ENV['GITHUB_TOKEN']}" if ENV['GITHUB_TOKEN']
  response = Net::HTTP.start(uri.host, uri.port, use_ssl: true) { |http| http.request(request) }
  raise("GitHub answered #{response.code} for #{path}: #{response.body[0, 200]}") unless response.is_a?(Net::HTTPSuccess)

  JSON.parse(response.body)
end

def pushes_to_main
  runs = []
  (1..).each do |page|
    batch = github("actions/runs?branch=main&event=push&per_page=100&page=#{page}")['workflow_runs']
    break if batch.empty?

    runs.concat(batch)
  end
  runs.select { |run| run['name'] == WORKFLOW && run['status'] == 'completed' }.sort_by { |run| run['created_at'] }
end

def needs_result(conclusion)
  return 'skipped' if conclusion.nil?

  NEEDS_RESULTS.include?(conclusion) ? conclusion : 'failure'
end

def jobs(run)
  @jobs ||= {}
  @jobs[run['id']] ||= github("actions/runs/#{run['id']}/jobs")['jobs']
end

def results(run)
  return JOBS.values.to_h { |column| [column, 'success'] } if run['conclusion'] == 'success'

  conclusions = jobs(run).to_h { |job| [job['name'], job['conclusion']] }
  JOBS.to_h { |job, column| [column, needs_result(conclusions[job])] }
end

def job_log(job_id)
  uri = URI("https://api.github.com/repos/#{REPO}/actions/jobs/#{job_id}/logs")
  request = Net::HTTP::Get.new(uri)
  request['Authorization'] = "Bearer #{ENV.fetch('GITHUB_TOKEN')}"
  response = Net::HTTP.start(uri.host, uri.port, use_ssl: true) { |http| http.request(request) }
  return '' unless response.is_a?(Net::HTTPRedirection)

  log = Net::HTTP.get_response(URI(response['location']))
  log.is_a?(Net::HTTPSuccess) ? log.body : ''
end

def failure_stage(job)
  return 'scan' if job['name'] == 'scan_ruby'
  return 'test' if job['name'] == 'test'

  job['steps'].to_a.any? { |step| step['name'] == CANARY_STEP && step['conclusion'] == 'failure' } ? 'canary' : 'deploy'
end

def failures(run)
  jobs(run)
    .select { |job| job['conclusion'] == 'failure' }
    .to_h { |job| [failure_stage(job), FailureExcerpt.cut(job_log(job['id']))] }
    .reject { |_stage, excerpt| excerpt.empty? }
end

def payload(run)
  { sha: run['head_sha'], run_id: run['id'], message: run.dig('head_commit', 'message'),
    committed_at: run.dig('head_commit', 'timestamp'), pushed_at: run['created_at'] }.merge(results(run))
end

dry_run = ARGV.include?('--dry-run')
with_failures = ARGV.include?('--failures')
abort('--failures needs GITHUB_TOKEN, since GitHub only serves job logs to a token that can read Actions') if with_failures && !ENV['GITHUB_TOKEN']

uri = URI("#{ENV.fetch('API', 'https://www.steakneggs.art')}/deploys")
headers = { 'Content-Type' => 'application/json', 'Synthetic-Key' => (synthetic_key unless dry_run) }
runs = pushes_to_main
if with_failures
  logs_since = Time.now - (LOG_DAYS * 86_400)
  runs = runs.select { |run| run['conclusion'] != 'success' && Time.iso8601(run['created_at']) > logs_since }
end
posted = 0

runs.each do |run|
  body = payload(run)

  if with_failures
    body[:failures] = failures(run)
    next if body[:failures].empty?

    puts("#{run['head_sha'][0, 7]} #{run['created_at'][0, 10]} #{body[:failures].keys.join(', ')}")
  end

  if dry_run
    with_failures ? body[:failures].each { |stage, excerpt| puts("--- #{stage}\n#{excerpt}\n") } : puts(body.to_json)
    posted += 1
    next
  end

  response = Net::HTTP.post(uri, body.to_json, headers)
  raise("#{response.code} for #{run['head_sha'][0, 7]}") unless response.is_a?(Net::HTTPSuccess)

  posted += 1
end

if with_failures
  puts("#{dry_run ? 'would add' : 'added'} reasons to #{posted} of the #{runs.size} pushes CI held back in the last #{LOG_DAYS} days")
else
  held = runs.count { |run| run['conclusion'] != 'success' }
  puts("#{dry_run ? 'would import' : 'imported'} #{runs.size} pushes to main, #{held} held back by CI, from #{runs.first&.dig('created_at')} to #{runs.last&.dig('created_at')}")
end
