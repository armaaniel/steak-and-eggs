require 'rails_helper'

RSpec.describe('Canary', type: :request) do
  let(:run_id) { 'b2f6c1d4-3e5a-4f7b-9c8d-0e1f2a3b4c5d' }
  let(:headers) { { 'Synthetic-Key' => 'test-key', 'CONTENT_TYPE' => 'application/json' } }

  before do
    allow(ENV).to(receive(:[]).and_call_original)
    allow(ENV).to(receive(:[]).with('SYNTHETIC_KEY').and_return('test-key'))
  end

  def publish(body, request_headers = headers)
    post('/canary/price', params: body.to_json, headers: request_headers)
  end

  it("publishes a test price on the price channel, to the canary run's own symbol") do
    expect { publish(run_id: run_id) }.to(have_broadcasted_to("price_channel:CANARY-#{run_id}").with(a_hash_including('run_id' => run_id, 't' => kind_of(Integer))))

    expect(response).to(have_http_status(202))
  end

  it('refuses a request without the synthetic key') do
    expect { publish({ run_id: run_id }, { 'CONTENT_TYPE' => 'application/json' }) }.not_to(have_broadcasted_to("price_channel:CANARY-#{run_id}"))

    expect(response).to(have_http_status(403))
  end

  it("only takes a run id, so it can never publish to a real stock's price") do
    ['AAPL', '../AAPL', "#{run_id}x", '', nil, [run_id]].each do |given|
      expect { publish(run_id: given) }.not_to(have_broadcasted_to("price_channel:AAPL"))

      expect(response).to(have_http_status(400), "expected 400 for #{given.inspect}")
    end
  end
end
