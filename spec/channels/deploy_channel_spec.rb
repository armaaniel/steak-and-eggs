require 'rails_helper'

RSpec.describe(DeployChannel, type: :channel) do
  it('streams every change to a push, so the Deploys page can refetch it') do
    subscribe

    expect(subscription).to(be_confirmed)
    expect(subscription).to(have_stream_from('deploys'))
  end
end
