require 'socket'
require 'io/wait'

class HealthListener
  STALLED_AFTER = 60
  READ_TIMEOUT = 2
  HEALTHY = "HTTP/1.1 200 OK\r\nContent-Length: 2\r\nConnection: close\r\n\r\nok".freeze
  STALLED = "HTTP/1.1 503 Service Unavailable\r\nContent-Length: 7\r\nConnection: close\r\n\r\nstalled".freeze

  def initialize(port:, stats: -> { Puma.stats_hash }, clock: -> { Process.clock_gettime(Process::CLOCK_MONOTONIC) })
    @port = Integer(port)
    @stats = stats
    @clock = clock
    @last_count = nil
    @progressed_at = clock.call
  end

  def start
    server = TCPServer.new('0.0.0.0', @port)
    $stdout.puts("health listener on #{@port}")
    Thread.new { serve(server) }
  end

  def healthy?
    stats = @stats.call
    now = @clock.call

    if stats[:requests_count] != @last_count
      @last_count = stats[:requests_count]
      @progressed_at = now
    end

    return true if stats[:busy_threads] < stats[:max_threads]

    now - @progressed_at < STALLED_AFTER
  end

  private

  def serve(server)
    loop do
      answer(server.accept)
    rescue IOError, SystemCallError
      next
    rescue => e
      Sentry.capture_exception(e)
    end
  end

  def answer(client)
    client.readpartial(4096) if client.wait_readable(READ_TIMEOUT)

    if healthy?
      client.write(HEALTHY)
    else
      client.write(STALLED)
    end
  ensure
    client.close
  end
end
