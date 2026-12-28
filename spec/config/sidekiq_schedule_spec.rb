require 'rails_helper'

RSpec.describe 'config/sidekiq.yml schedule' do
  let(:schedule) { YAML.load(ERB.new(Rails.root.join('config/sidekiq.yml').read).result)[:scheduler][:schedule] }

  # Without a zone, Fugit falls back to whatever Rails' Time.zone is.
  it 'names the zone of every cron' do
    schedule.each do |name, job|
      expect(Fugit::Cron.parse(job['cron'])&.timezone&.name).to eq('America/New_York'), "#{name} has no zone"
    end
  end

  it 'points every job at a class that exists' do
    schedule.each_value { |job| expect { job['class'].constantize }.not_to raise_error }
  end

  # RandomShareJob only logs a warning for a network it doesn't know.
  it 'only shares on networks that exist' do
    shares = schedule.select { |_, job| job['class'] == 'RandomShareJob' }

    expect(shares).not_to be_empty
    shares.each do |name, job|
      expect(job['args'][1] - Entry::SHARE_NETWORKS).to be_empty, "#{name} names an unknown network"
    end
  end
end
