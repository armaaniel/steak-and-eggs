require 'rails_helper'
require 'net/http'

RSpec.describe(HealthListener) do
  let(:now) { [1000.0] }
  let(:stats) { { requests_count: 10, busy_threads: 0, max_threads: 5 } }
  let(:listener) { HealthListener.new(port: 0, stats: -> { stats }, clock: -> { now.first }) }

  describe("#healthy?") do
    it("is healthy while any thread is free, however long since a request finished") do
      listener.healthy?
      now[0] += 600

      expect(listener.healthy?).to(be(true))
    end

    it("stays healthy with every thread busy as long as requests keep finishing") do
      stats[:busy_threads] = 5
      listener.healthy?

      10.times do
        now[0] += 30
        stats[:requests_count] += 50
        expect(listener.healthy?).to(be(true))
      end
    end

    it("is stalled once every thread is busy and no request has finished for a minute") do
      stats[:busy_threads] = 5
      listener.healthy?

      now[0] += 59
      expect(listener.healthy?).to(be(true))

      now[0] += 1
      expect(listener.healthy?).to(be(false))
    end

    it("recovers as soon as a request finishes again") do
      stats[:busy_threads] = 5
      listener.healthy?
      now[0] += 120
      expect(listener.healthy?).to(be(false))

      stats[:requests_count] += 1
      expect(listener.healthy?).to(be(true))
    end
  end

  describe("#start") do
    it("answers 200 on its own port, and 503 once stalled") do
      port = TCPServer.open('127.0.0.1', 0) { |server| server.addr[1] }
      HealthListener.new(port: port, stats: -> { stats }, clock: -> { now.first }).start

      expect(Net::HTTP.get_response(URI("http://127.0.0.1:#{port}/")).code).to(eq('200'))

      stats[:busy_threads] = 5
      now[0] += 61

      response = Net::HTTP.get_response(URI("http://127.0.0.1:#{port}/"))
      expect(response.code).to(eq('503'))
      expect(response.body).to(eq('stalled'))
    end
  end
end
