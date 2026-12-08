# frozen_string_literal: true

require "rails_helper"

RSpec.describe Atoms::ProcessAssetContentJob do
  let(:user) { create(:user) }

  before { ActiveJob::Base.queue_adapter.enqueued_jobs.clear }

  it "transcribes audio, stores keywords/entities/proposed metadata reminders without auto-scheduling pushes, and queues diarization" do
    next_time = 2.hours.from_now.utc.change(sec: 0)
    atom = user.atoms.create!(
      title: "Uploaded Audio",
      source: AtomConstants::Source::MEETING,
      status: AtomConstants::Status::PROCESSING,
      recording_status: AtomConstants::RecordingStatus::PROCESSING,
      metadata: { "timezone" => "+00:00" }
    )
    atom.assets.create!(
      name: "sync.m4a",
      title: "sync.m4a",
      format: AssetConstants::AssetFormat::AUDIO,
      type: AssetConstants::AssetType::GENERAL,
      storage_key: "uploads/sync.m4a",
      url: "https://storage.example.com/sync.m4a"
    )

    allow(SpeechService::Client).to receive(:speech_to_text_from_url).and_return(
      { text: "Let us finalize the ManU budget and meet again later." }
    )
    summary_text = <<~SUMMARY
      **Budget Review**
      - Finalized ManU spend.

      ```toon
      reminders[1]{title,kind,date,time,window}:
        "ManU follow-up",meeting,#{next_time.strftime('%Y-%m-%d')},#{next_time.strftime('%H:%M')},exact
      ```

      Keywords: ManU, budget
      Entities: people: Rex | organizations: ManU
    SUMMARY
    allow(Ai::RunService).to receive(:execute_summarize).and_return({ text: summary_text })
    allow(Ai::Providers::Client).to receive(:text_from).and_return(summary_text)
    allow(SocketService::Client).to receive(:broadcast)
    allow(NotificationService::Center).to receive(:notify)

    expect do
      described_class.perform_now(atom.id, "en")
    end.to have_enqueued_job(Atoms::DiarizeTranscriptJob).with(atom.id)

    expect(Atoms::SendReminderPushJob).not_to have_been_enqueued

    atom.reload
    expect(atom.status).to eq(AtomConstants::Status::COMPLETED)
    expect(atom.recording_status).to eq(AtomConstants::RecordingStatus::COMPLETED)
    expect(atom.transcript_segments.first["speaker"]).to eq("Blazing Fox")
    expect(atom.keywords).to eq([ "ManU", "budget" ])
    expect(atom.entities).to eq("people" => [ "Rex" ], "organizations" => [ "ManU" ])
    expect(atom.metadata["reminders"].first["title"]).to eq("ManU follow-up")
    expect(atom.metadata["reminders"].first["status"]).to eq(AtomConstants::ReminderStatus::PROPOSED)
    expect(SocketService::Client).not_to have_received(:broadcast)
    expect(NotificationService::Center).to have_received(:notify).with(
      hash_including(
        user_id: user.id,
        send_socket: true,
        send_push: true
      )
    )
  end

  it "downloads and summarizes uploaded DOC assets, updates title, and sends completion push" do
    atom = user.atoms.create!(
      title: "Nova Transfer Pack",
      source: AtomConstants::Source::ASSET,
      status: AtomConstants::Status::PROCESSING
    )
    asset = atom.assets.create!(
      name: "prod/user/1234/general_nova_transfer_pack_1796750211.pdf",
      title: "Nova Transfer Pack",
      format: AssetConstants::AssetFormat::DOC,
      type: AssetConstants::AssetType::GENERAL,
      extension: "pdf",
      storage_key: "prod/user/1234/general_nova_transfer_pack_1796750211.pdf",
      url: "https://storage.example.com/nova.pdf"
    )

    allow(StorageService::Client).to receive(:download) do |_key, path|
      File.binwrite(path, "%PDF-1.4")
      path
    end
    allow(DocumentExtractionService).to receive(:extract).and_return(
      "Q4 onboarding transfer checklist and account migration timeline."
    )
    summary_text = <<~SUMMARY
      **Nova Onboarding Checklist**
      - Complete account migration timeline.

      Keywords: Nova, Onboarding
      Entities: people: | organizations: Nova
    SUMMARY
    allow(Ai::RunService).to receive(:execute_summarize).and_return({ text: summary_text })
    allow(Ai::Providers::Client).to receive(:text_from).and_return(summary_text)
    allow(SocketService::Client).to receive(:broadcast)
    allow(NotificationService::Center).to receive(:notify)

    described_class.perform_now(atom.id, "en")

    atom.reload
    asset.reload
    expect(atom.status).to eq(AtomConstants::Status::COMPLETED)
    expect(atom.title).to eq("Nova Onboarding Checklist")
    expect(asset.extracted_text).to include("Nova" ).or include("migration")
    expect(asset.title).to eq("Nova Onboarding Checklist")
    expect(NotificationService::Center).to have_received(:notify).with(
      hash_including(
        user_id: user.id,
        send_socket: true,
        send_push: true
      )
    )
  end
end
