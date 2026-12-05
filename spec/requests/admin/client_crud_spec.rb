# frozen_string_literal: true

require "rails_helper"
require "base64"

RSpec.describe "Admin Client CRUD (Administrate)", type: :request do
  let(:admin) { create(:user, :super_admin) }
  let(:headers) do
    encoded = Base64.strict_encode64("#{admin.username}:password123")
    { "HTTP_AUTHORIZATION" => "Basic #{encoded}" }
  end

  describe "Admin::Client::VersionsController" do
    it "supports index, create, and update without corrupting typed metadata" do
      get "/admin/client/versions", headers: headers
      expect(response).to have_http_status(:ok)

      expect do
        post "/admin/client/versions",
             params: {
               client_version: {
                 number: "2.1.0",
                 title: "AtomicOS 2.1",
                 description: "Initial release",
                 is_force_update: "0",
                 status: VersionConstants::Status::DRAFT
               }
             },
             headers: headers
      end.to change(Client::Version, :count).by(1)
      expect(response).to have_http_status(:found)

      version = Client::Version.find_by!(number: "2.1.0")
      version.update!(metadata: { release_notes: "Kept notes", min_os_version: "16.0" })

      patch "/admin/client/versions/#{version.id}",
            params: {
              client_version: {
                number: "2.1.0",
                title: "AtomicOS 2.1 Updated",
                description: "Updated release",
                is_force_update: "1",
                status: VersionConstants::Status::DRAFT,
                metadata: { release_notes: "Kept notes", min_os_version: "16.0" }.to_json
              }
            },
            headers: headers

      expect(response).to have_http_status(:see_other)
      version.reload
      expect(version.title).to eq("AtomicOS 2.1 Updated")
      expect(version.metadata.release_notes).to eq("Kept notes")
      expect(version.metadata.min_os_version).to eq("16.0")
    end
  end

  describe "Admin::Client::LogsController" do
    it "supports index, create, and update without failing on JSONB/audit fields" do
      get "/admin/client/logs", headers: headers
      expect(response).to have_http_status(:ok)

      expect do
        post "/admin/client/logs",
             params: {
               client_log: {
                 message: "Audio socket closed",
                 severity: "error",
                 platform: "web",
                 environment: "production",
                 occurrence_count: "1"
               }
             },
             headers: headers
      end.to change(Client::Log, :count).by(1)
      expect(response).to have_http_status(:found)

      log = Client::Log.order(:created_at).last
      log.update!(context: { "component" => "Recorder" })

      patch "/admin/client/logs/#{log.id}",
            params: {
              client_log: {
                message: "Audio socket closed (resolved)",
                severity: "warning",
                platform: "web",
                environment: "production",
                occurrence_count: "2"
              }
            },
            headers: headers

      expect(response).to have_http_status(:see_other)
      log.reload
      expect(log.message).to eq("Audio socket closed (resolved)")
      expect(log.context).to eq("component" => "Recorder")
    end
  end
end
