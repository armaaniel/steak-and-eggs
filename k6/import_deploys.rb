require 'json'
require 'net/http'

SECRETS = File.join(__dir__, 'secrets.txt')
REPO = 'armaaniel/steak-and-eggs'
WORKFLOW = 'CI/CD'
JOBS = { 'scan_ruby' => 'scan_result', 'test' => 'test_result', 'deploy' => 'deploy_result' }.freeze
NEEDS_RESULTS = %w[success failure cancelled skipped].freeze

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

def results(run)
  return JOBS.values.to_h { |column| [column, 'success'] } if run['conclusion'] == 'success'

  conclusions = github("actions/runs/#{run['id']}/jobs")['jobs'].to_h { |job| [job['name'], job['conclusion']] }
  JOBS.to_h { |job, column| [column, needs_result(conclusions[job])] }
end

def payload(run)
  { sha: run['head_sha'], run_id: run['id'], message: run.dig('head_commit', 'message'),
    committed_at: run.dig('head_commit', 'timestamp'), pushed_at: run['created_at'] }.merge(results(run))
end

dry_run = ARGV.include?('--dry-run')
uri = URI("#{ENV.fetch('API', 'https://www.steakneggs.art')}/deploys")
headers = { 'Content-Type' => 'application/json', 'Synthetic-Key' => (synthetic_key unless dry_run) }
runs = pushes_to_main

runs.each do |run|
  body = payload(run)

  if dry_run
    puts(body.to_json)
    next
  end

  response = Net::HTTP.post(uri, body.to_json, headers)
  raise("#{response.code} for #{run['head_sha'][0, 7]}") unless response.is_a?(Net::HTTPSuccess)
end

held = runs.count { |run| run['conclusion'] != 'success' }
puts("#{dry_run ? 'would import' : 'imported'} #{runs.size} pushes to main, #{held} held back by CI, from #{runs.first&.dig('created_at')} to #{runs.last&.dig('created_at')}")
