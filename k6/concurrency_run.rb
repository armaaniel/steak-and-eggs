require 'bigdecimal'
require 'fileutils'
require 'json'
require 'net/http'
require 'securerandom'
require 'time'

# Fires 50 simultaneous 1-share buys at an account funded for exactly 10 shares, then 50 simultaneous sells,
# reading the account through the app's own pages after each burst. Every order carries the run id and its own request id,
# so the import can find its trace. Run it with the market closed, so the price can't move mid-test.
# The account is kept as evidence; its password is random and never saved, so nobody can sign in to it.
#
#   ruby k6/concurrency_run.rb            # against production
#   API=http://127.0.0.1:3000 ruby k6/concurrency_run.rb
#   DELETE_ACCOUNT=1 ruby k6/concurrency_run.rb

API = ENV.fetch('API', 'https://www.steakneggs.art')
SECRETS = File.join(__dir__, 'secrets.txt')
SYMBOL = 'AAPL'
ORDERS = 50
SHARES = 10
OPEN_TIMEOUT = 10
READ_TIMEOUT = 60

def synthetic_key
  ENV['SYNTHETIC_KEY'] || File.read(SECRETS)[/^synthetic-key=(.+)$/, 1]
end

def market_open?
  zone = ENV['TZ']
  ENV['TZ'] = 'America/New_York'
  now = Time.now.localtime
  ENV['TZ'] = zone
  return false if now.saturday? || now.sunday?

  minutes = now.hour * 60 + now.min
  minutes >= 9 * 60 + 30 && minutes < 16 * 60
end

def epoch_ms
  Process.clock_gettime(Process::CLOCK_REALTIME, :millisecond)
end

def connect
  uri = URI(API)
  Net::HTTP.start(uri.host, uri.port, use_ssl: uri.scheme == 'https', open_timeout: OPEN_TIMEOUT, read_timeout: READ_TIMEOUT)
end

def build(method, path, token: nil, body: nil, headers: {})
  request = { get: Net::HTTP::Get, post: Net::HTTP::Post, delete: Net::HTTP::Delete }.fetch(method).new(URI("#{API}#{path}"))
  request['Content-Type'] = 'application/json'
  request['authToken'] = token if token
  headers.each { |name, value| request[name] = value }
  request.body = body.to_json if body
  request
end

def call(method, path, **options)
  response = connect.request(build(method, path, **options))
  raise("#{method.upcase} #{path} returned #{response.code}: #{response.body}") unless response.is_a?(Net::HTTPSuccess)

  response.body.to_s.empty? ? {} : JSON.parse(response.body)
end

def synthetic_headers(run_id)
  { 'Synthetic-Key' => synthetic_key, 'Synthetic-Source' => 'concurrency', 'Synthetic-Run-Id' => run_id }
end

def price
  BigDecimal(call(:get, "/stocks/#{SYMBOL}/stockprice").fetch('price').to_s)
end

def decimal(value)
  BigDecimal(value.to_s)
end

# the account as its owner sees it: the balance, the position, and every transaction, totalled into a ledger
# that has to agree with the balance (deposits - withdrawals - buys + sells)
def account(token, run_id)
  headers = synthetic_headers(run_id)
  balance = decimal(call(:get, '/portfoliodata', token: token, headers: headers).fetch('balance'))
  position = call(:get, "/stocks/#{SYMBOL}/userdata", token: token, headers: headers)['position']
  transactions = call(:get, '/activitydata', token: token, headers: headers)
  totals = transactions.group_by { |transaction| transaction['transaction_type'] }
                       .transform_values { |rows| rows.sum { |transaction| decimal(transaction['value']) } }
  deposits, withdrawals, buys, sells = %w[Deposit Withdraw Buy Sell].map { |type| totals.fetch(type, BigDecimal('0')) }

  { balance: balance.to_s('F'), shares: position ? position['shares'] : 0,
    trades: transactions.count { |transaction| %w[Buy Sell].include?(transaction['transaction_type']) },
    ledger: { deposits: deposits.to_s('F'), withdrawals: withdrawals.to_s('F'), buys: buys.to_s('F'), sells: sells.to_s('F'),
              balance: (deposits - withdrawals - buys + sells).to_s('F') } }
end

# every thread opens its connection first, then they all send at once
def burst(side, token, run_id)
  ready = Queue.new
  go = Queue.new

  threads = Array.new(ORDERS) do
    Thread.new do
      request_id = SecureRandom.uuid
      http = connect
      request = build(:post, "/stocks/#{SYMBOL}/#{side}", token: token, body: { quantity: 1 },
                                                           headers: synthetic_headers(run_id).merge('X-Load-Request-Id' => request_id))
      ready << true
      go.pop

      sent_at = epoch_ms
      response = http.request(request)
      { request_id: request_id, status: response.code.to_i, body: JSON.parse(response.body), sent_at: sent_at, received_at: epoch_ms }
    rescue StandardError => e
      { request_id: request_id, status: 0, body: { error: e.message }, sent_at: sent_at, received_at: epoch_ms }
    ensure
      http&.finish if http&.started?
    end
  end

  ORDERS.times { ready.pop }
  ORDERS.times { go << true }
  threads.map(&:value).sort_by { |order| order[:sent_at] }
end

def summarize(side, orders, after)
  statuses = orders.map { |order| order[:status] }.tally
  matches = decimal(after[:balance]) == decimal(after[:ledger][:balance])
  span = orders.map { |order| order[:received_at] }.max - orders.map { |order| order[:sent_at] }.min
  puts("#{side}: #{statuses.sort.to_h} · balance #{after[:balance]} · ledger #{after[:ledger][:balance]} · " \
       "#{matches ? 'matches' : 'DOES NOT MATCH'} · #{after[:shares]} #{SYMBOL} · #{span} ms")
end

abort('The market is open, so the price could move mid-test. Run it after 4 pm or before 9:30 am ET, or set FORCE=1.') if market_open? && !ENV['FORCE']

run_id = SecureRandom.uuid
username = "cc_#{SecureRandom.hex(6)}"
password = SecureRandom.hex(16)
out = File.join(__dir__, 'runs', "concurrency-#{run_id}")
FileUtils.mkdir_p(out)

started_at = Time.now.utc
price_before = price
deposit = price_before * SHARES

token = call(:post, '/signup', body: { username: username, password: password }).fetch('token')
call(:post, '/deposit', token: token, body: { amount: deposit.to_s('F') })
funded = account(token, run_id)

buys = burst('buy', token, run_id)
after_buys = account(token, run_id)
summarize('buys', buys, after_buys)

sells = burst('sell', token, run_id)
after_sells = account(token, run_id)
summarize('sells', sells, after_sells)

price_after = price
call(:delete, '/delete_account', token: token) if ENV['DELETE_ACCOUNT']

ended_at = Time.now.utc

result = { run_id: run_id, api: API, username: username, symbol: SYMBOL, shares: SHARES, orders: ORDERS,
           price: price_before.to_s('F'), price_after: price_after.to_s('F'), deposit: deposit.to_s('F'),
           started_at: started_at.iso8601(3), ended_at: ended_at.iso8601(3),
           funded: funded, buys: buys, after_buys: after_buys, sells: sells, after_sells: after_sells }

File.write(File.join(out, 'run.json'), JSON.pretty_generate(result))
puts("price #{price_before.to_s('F')} → #{price_after.to_s('F')}#{price_before == price_after ? '' : ' (MOVED, the results are not exact)'}")
puts("saved #{out}/run.json")
