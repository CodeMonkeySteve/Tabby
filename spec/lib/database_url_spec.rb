# frozen_string_literal: true

require 'rails_helper'
require 'database_url'

RSpec.describe DatabaseUrl do
  describe '.from_env' do
    let(:credentials_url) { 'postgres://tabby:secret@db.example.com:5432/tabby' }

    before { allow(Kreds).to receive(:fetch!).with(:postgresql, :url).and_return(credentials_url) }

    it 'uses the credentials URL, with its host replaced by POSTGRESQL_HOST' do
      expect(described_class.from_env({})).to eq credentials_url
      expect(described_class.from_env('POSTGRESQL_HOST' => '')).to eq credentials_url
      expect(described_class.from_env('POSTGRESQL_HOST' => '10.0.0.5')).to eq 'postgres://tabby:secret@10.0.0.5:5432/tabby'
    end

    it 'prefers POSTGRESQL_URL, still replacing its host' do
      env = { 'POSTGRESQL_URL' => 'postgres://other@localhost/tabby_dev' }
      expect(described_class.from_env(env)).to eq 'postgres://other@localhost/tabby_dev'
      expect(described_class.from_env(env.merge('POSTGRESQL_HOST' => 'media.lan'))).to eq 'postgres://other@media.lan/tabby_dev'
    end
  end
end
