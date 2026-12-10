class DeployChannel < ActionCable::Channel::Base
  def subscribed
    stream_from(Deploy::CHANNEL)
  end

  def unsubscribed
    stop_all_streams
  end
end
