require 'json'
require 'net/http'

# Imports a run that k6/concurrency_run.rb saved. The server finds each order's trace by request id, and traces are
# written in batches, so if a few aren't there yet it says how many and this waits and tries again.
#
#   ruby k6/import_concurrency.rb k6/runs/concurrency-<run id>

SECRETS = File.join(__dir__, 'secrets.txt')
ATTEMPTS = 6
WAIT_SECONDS = 5

def synthetic_key
  ENV['SYNTHETIC_KEY'] || File.read(SECRETS)[/^synthetic-key=(.+)$/, 1]
end

folder = ARGV[0]
abort('usage: ruby k6/import_concurrency.rb k6/runs/concurrency-<run id>') unless folder

run = JSON.parse(File.read(File.join(folder, 'run.json')))
uri = URI("#{ENV.fetch('API', 'https://www.steakneggs.art')}/concurrency_runs")
headers = { 'Content-Type' => 'application/json', 'Synthetic-Key' => synthetic_key }

ATTEMPTS.times do |attempt|
  response = Net::HTTP.post(uri, run.to_json, headers)

  if response.is_a?(Net::HTTPSuccess)
    puts("imported #{run['run_id']}: #{run['buys'].size} buys and #{run['sells'].size} sells")
    exit
  end

  missing = response.code == '422' && JSON.parse(response.body)['missing']
  raise("#{response.code} #{response.body}") unless missing

  puts("#{missing} traces aren't written yet, trying again in #{WAIT_SECONDS}s (#{attempt + 1} of #{ATTEMPTS})")
  sleep(WAIT_SECONDS)
end

abort("gave up: some of #{run['run_id']}'s traces never arrived")
