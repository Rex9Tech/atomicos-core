# frozen_string_literal: true

require "rails_helper"

RSpec.describe AdminAuthService do
  let(:memory_store) { ActiveSupport::Cache::MemoryStore.new }
  let!(:super_admin) do
    create(:user, :super_admin, username: "rex_admin", password: "Password123!", password_confirmation: "Password123!")
  end
  let!(:member) do
    create(:user, username: "ordinary_user", password: "Password123!", password_confirmation: "Password123!")
  end

  before do
    allow(Rails).to receive(:cache).and_return(memory_store)
  end

  describe ".authenticate" do
    it "authenticates super_admin case-insensitively by username and rejects email or non-super-admins" do
      expect(described_class.authenticate(username: "REX_ADMIN", password: "Password123!", ip: "10.0.0.1")).to eq(super_admin)
      expect(described_class.authenticate(username: super_admin.email, password: "Password123!", ip: "10.0.0.2")).to be_nil
      expect(described_class.authenticate(username: member.username, password: "Password123!", ip: "10.0.0.3")).to be_nil
      expect(described_class.authenticate(username: "", password: "Password123!", ip: "10.0.0.4")).to be_nil
    end

    it "locks out an IP after IP_MAX_FAILED_ATTEMPTS and blocks valid credentials during lockout" do
      ip = "192.168.1.99"
      described_class::IP_MAX_FAILED_ATTEMPTS.times do
        expect(described_class.authenticate(username: "unknown_user", password: "bad", ip: ip)).to be_nil
      end

      # Even valid credentials from locked-out IP are rejected
      expect(described_class.authenticate(username: super_admin.username, password: "Password123!", ip: ip)).to be_nil
    end
  end

  describe ".http_basic_authenticate" do
    it "invokes controller basic auth and sets @current_user and Current.auditor" do
      controller = double("Controller", request: instance_double(ActionDispatch::Request, remote_ip: "127.0.0.1"))
      allow(controller).to receive(:authenticate_or_request_with_http_basic) do |_realm, &blk|
        blk.call(super_admin.username, "Password123!")
      end

      result = described_class.http_basic_authenticate(controller)

      expect(result).to be(true)
      expect(controller.instance_variable_get(:@current_user)).to eq(super_admin)
      expect(Current.auditor).to eq(super_admin)
    ensure
      Current.reset
    end
  end
end
