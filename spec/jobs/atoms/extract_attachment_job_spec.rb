# frozen_string_literal: true

require "rails_helper"

RSpec.describe Atoms::ExtractAttachmentJob, type: :job do
  let(:user) { create(:user) }
  let(:atom) { user.atoms.create!(title: "Project Spec", source: AtomConstants::Source::NOTE, status: AtomConstants::Status::COMPLETED) }

  it "extracts document text onto the attached asset and broadcasts atom update" do
    asset = atom.assets.create!(
      creator: user,
      name: "spec.pdf",
      title: "Architecture Spec",
      type: AssetConstants::AssetType::ATTACHMENT,
      format: AssetConstants::AssetFormat::DOC,
      extension: "pdf",
      storage_key: "uploads/spec.pdf",
      url: "https://storage.example.com/spec.pdf"
    )

    allow(Atoms::ProcessAssetContentJob).to receive(:extract_document_text).and_return("API rate limit is 60 req/min.")
    allow(SocketService::Client).to receive(:broadcast)

    described_class.perform_now(asset.id, atom.id)

    expect(asset.reload.extracted_text).to eq("API rate limit is 60 req/min.")
    expect(SocketService::Client).to have_received(:broadcast).with(
      hash_including(
        user_id: user.id,
        data: hash_including(type: NotificationConstants::NotificationType::ATOM_UPDATED, atom_id: atom.id, silent: true)
      )
    )
  end
end
