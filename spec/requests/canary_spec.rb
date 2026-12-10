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

  def report_arrival(body, request_headers = headers)
    post('/canary/price/received', params: body.to_json, headers: request_headers)
  end

  it("publishes a test price on the price channel, to the canary run's own symbol") do
    expect { publish(run_id: run_id) }.to(have_broadcasted_to("price_channel:CANARY-#{run_id}").with(a_hash_including('run_id' => run_id, 't' => kind_of(Integer))))

    expect(response).to(have_http_status(202))
  end

  it('records when it published, on the clock it stamped the price with, before the price can arrive') do
    sent = nil
    expect { publish(run_id: run_id) }.to(have_broadcasted_to("price_channel:CANARY-#{run_id}").with { |data| sent = data['t'] })

    check = LivePriceCheck.find_by(run_id: run_id)
    expect((check.published_at.to_f * 1000).round).to(eq(sent))
    expect(check.round_trip_ms).to(be_nil)
  end

  it('keeps the first publish when a run publishes twice') do
    publish(run_id: run_id)
    first = LivePriceCheck.find_by(run_id: run_id).published_at

    publish(run_id: run_id)

    expect(response).to(have_http_status(202))
    expect(LivePriceCheck.where(run_id: run_id).pluck(:published_at)).to(eq([first]))
  end

  it('refuses a request without the synthetic key') do
    expect { publish({ run_id: run_id }, { 'CONTENT_TYPE' => 'application/json' }) }.not_to(have_broadcasted_to("price_channel:CANARY-#{run_id}"))

    expect(response).to(have_http_status(403))
    expect(LivePriceCheck.count).to(eq(0))
  end

  it("only takes a run id, so it can never publish to a real stock's price") do
    ['AAPL', '../AAPL', "#{run_id}x", '', nil, [run_id]].each do |given|
      expect { publish(run_id: given) }.not_to(have_broadcasted_to("price_channel:AAPL"))

      expect(response).to(have_http_status(400), "expected 400 for #{given.inspect}")
    end

    expect(LivePriceCheck.count).to(eq(0))
  end

  describe('when the canary says the price arrived') do
    before { publish(run_id: run_id) }

    it('records how long the round trip took, in whole milliseconds') do
      report_arrival(run_id: run_id, round_trip_ms: 38.6)

      expect(response).to(have_http_status(204))
      expect(LivePriceCheck.find_by(run_id: run_id).round_trip_ms).to(eq(39))
    end

    it('answers 404 for a run that never published') do
      report_arrival(run_id: 'a3e7d2c5-4f6b-4a8c-9d0e-1f2a3b4c5d6e', round_trip_ms: 38)

      expect(response).to(have_http_status(404))
    end

    it('refuses a receipt without the synthetic key') do
      report_arrival({ run_id: run_id, round_trip_ms: 38 }, { 'CONTENT_TYPE' => 'application/json' })

      expect(response).to(have_http_status(403))
      expect(LivePriceCheck.find_by(run_id: run_id).round_trip_ms).to(be_nil)
    end

    it("refuses a round trip that's missing, not a number, negative or over a minute, and a run id that isn't one") do
      [{ round_trip_ms: nil }, { round_trip_ms: '38' }, { round_trip_ms: -1 }, { round_trip_ms: 60_001 }, { round_trip_ms: [38] },
       { run_id: 'AAPL', round_trip_ms: 38 }].each do |given|
        report_arrival({ run_id: run_id }.merge(given))

        expect(response).to(have_http_status(400), "expected 400 for #{given.inspect}")
      end

      expect(LivePriceCheck.find_by(run_id: run_id).round_trip_ms).to(be_nil)
    end
  end
end
