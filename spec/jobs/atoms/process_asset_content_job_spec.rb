# frozen_string_literal: true

require "rails_helper"

RSpec.describe Atoms::ProcessAssetContentJob do
  let(:user) { create(:user) }

  before { ActiveJob::Base.queue_adapter.enqueued_jobs.clear }

  it "transcribes audio and summarizes with fallback when inline diarization is unavailable" do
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

    allow(StorageService::Client).to receive(:download) do |_key, path|
      File.binwrite(path, "AUDIO")
      path
    end
    allow(SpeechService::Client).to receive(:speech_to_text_from_file).and_return(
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
    end.not_to have_enqueued_job(Atoms::DiarizeTranscriptJob)

    expect(Atoms::SendReminderPushJob).not_to have_been_enqueued

    atom.reload
    expect(atom.status).to eq(AtomConstants::Status::COMPLETED)
    expect(atom.recording_status).to eq(AtomConstants::RecordingStatus::COMPLETED)
    expect(atom.metadata["diarization_queued"]).to be(false)
    expect(atom.transcript_segments.first["speaker"]).to eq("Blazing Fox")
    expect(atom.keywords).to eq([ "ManU", "budget" ])
    expect(atom.entities).to eq("people" => [ "Rex" ], "organizations" => [ "ManU" ])
    expect(atom.metadata["reminders"].first["title"]).to eq("ManU follow-up")
    expect(atom.metadata["reminders"].first["status"]).to eq(AtomConstants::ReminderStatus::PROPOSED)
    expect(SocketService::Client).not_to have_received(:broadcast)
    expect(NotificationService::Center).to have_received(:notify).with(
      hash_including(
        user_id: user.id,
        title: "Meeting ready - 1 reminder to confirm",
        push_body: 'We found a reminder in "Budget Review": "ManU follow-up". Tap to confirm and add it to your schedule.',
        data: hash_including(proposed_reminders_count: 1),
        send_socket: true,
        send_push: true
      )
    )
  end

  it "diarizes meeting audio before summarizing so summary receives speaker-labeled transcript" do
    atom = user.atoms.create!(
      title: "Uploaded Audio",
      source: AtomConstants::Source::MEETING,
      status: AtomConstants::Status::PROCESSING,
      recording_status: AtomConstants::RecordingStatus::PROCESSING
    )
    atom.assets.create!(
      name: "sync.m4a",
      title: "Voice Recording",
      format: AssetConstants::AssetFormat::AUDIO,
      type: AssetConstants::AssetType::GENERAL,
      storage_key: "uploads/sync.m4a",
      url: "https://storage.example.com/sync-diarized.m4a"
    )

    allow(StorageService::Client).to receive(:download) do |_key, path|
      File.binwrite(path, "RIFFDATA")
      path
    end
    allow(SpeechService::Diarizer).to receive(:diarize_audio_file).and_return(
      [
        { speaker: "Rex", text: "Let us review the Q2 plan.", start_s: 0.0, end_s: 2.0 },
        { speaker: "Mina", text: "Budget is approved.", start_s: 2.1, end_s: 4.0 }
      ]
    )
    allow(Ai::RunService).to receive(:execute_summarize).and_return({ text: "**Q2 Plan**\n- Budget approved." })
    allow(Ai::Providers::Client).to receive(:text_from).and_return("**Q2 Plan**\n- Budget approved.")
    allow(NotificationService::Center).to receive(:notify)

    expect do
      described_class.perform_now(atom.id, "en")
    end.not_to have_enqueued_job(Atoms::DiarizeTranscriptJob)

    expect(Ai::RunService).to have_received(:execute_summarize).with(
      hash_including(text: "Rex: Let us review the Q2 plan.\nMina: Budget is approved.")
    )

    atom.reload
    expect(atom.status).to eq(AtomConstants::Status::COMPLETED)
    expect(atom.metadata["diarized"]).to be(true)
    expect(atom.participants_count).to eq(2)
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
    allow(DocumentExtractionService).to receive(:extract_with_info).and_return(
      { text: "Q4 onboarding transfer checklist and account migration timeline.", truncated: false }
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
    expect(asset.extracted_text).to include("Nova").or include("migration")
    expect(asset.title).to eq("Nova Onboarding Checklist")
    expect(NotificationService::Center).to have_received(:notify).with(
      hash_including(
        user_id: user.id,
        push_body: "\"Nova Onboarding Checklist\" is ready to view or share.",
        send_socket: true,
        send_push: true
      )
    )
  end

  it "falls back to OCR when a PDF yields fewer than 40 non-whitespace characters" do
    atom = user.atoms.create!(
      title: "Scanned Receipt",
      source: AtomConstants::Source::ASSET,
      status: AtomConstants::Status::PROCESSING
    )
    atom.assets.create!(
      name: "prod/user/1234/scanned_receipt.pdf",
      title: "Scanned Receipt",
      format: AssetConstants::AssetFormat::DOC,
      type: AssetConstants::AssetType::GENERAL,
      extension: "pdf",
      storage_key: "prod/user/1234/scanned_receipt.pdf",
      url: "https://storage.example.com/scanned.pdf"
    )

    allow(StorageService::Client).to receive(:download) do |_key, path|
      File.binwrite(path, "%PDF-1.4")
      path
    end
    allow(DocumentExtractionService).to receive(:extract_with_info).and_return(
      { text: "  Page 1  ", truncated: false }
    )
    allow(Ai::DocumentOcrService).to receive(:extract).and_return(
      "Signed supplier contract and November invoice total $4,200."
    )
    summary_text = <<~SUMMARY
      **Signed Supplier Contract**
      - Total due: $4,200.

      Keywords: Contract, Invoice
      Entities: people: | organizations:
    SUMMARY
    allow(Ai::RunService).to receive(:execute_summarize).and_return({ text: summary_text })
    allow(Ai::Providers::Client).to receive(:text_from).and_return(summary_text)
    allow(SocketService::Client).to receive(:broadcast)
    allow(NotificationService::Center).to receive(:notify)

    described_class.perform_now(atom.id, "en")

    atom.reload
    expect(atom.status).to eq(AtomConstants::Status::COMPLETED)
    expect(atom.metadata.document_ocr_used).to be(true)
    expect(Ai::DocumentOcrService).to have_received(:extract)
    expect(atom.title).to eq("Signed Supplier Contract")
  end

  it "diarizes meeting audio before summarizing so summary receives speaker-labeled transcript" do
    atom = user.atoms.create!(
      title: "Uploaded Audio",
      source: AtomConstants::Source::MEETING,
      status: AtomConstants::Status::PROCESSING,
      recording_status: AtomConstants::RecordingStatus::PROCESSING
    )
    atom.assets.create!(
      name: "sync.m4a",
      title: "Voice Recording",
      format: AssetConstants::AssetFormat::AUDIO,
      type: AssetConstants::AssetType::GENERAL,
      storage_key: "uploads/sync.m4a",
      url: "https://storage.example.com/sync-diarized.m4a"
    )

    allow(StorageService::Client).to receive(:download) do |_key, path|
      File.binwrite(path, "RIFFDATA")
      path
    end
    allow(SpeechService::Diarizer).to receive(:diarize_audio_file).and_return(
      [
        { speaker: "Rex", text: "Let us review the Q2 plan.", start_s: 0.0, end_s: 2.0 },
        { speaker: "Mina", text: "Budget is approved.", start_s: 2.1, end_s: 4.0 }
      ]
    )
    allow(Ai::RunService).to receive(:execute_summarize).and_return({ text: "**Q2 Plan**\n- Budget approved." })
    allow(Ai::Providers::Client).to receive(:text_from).and_return("**Q2 Plan**\n- Budget approved.")
    allow(NotificationService::Center).to receive(:notify)

    expect do
      described_class.perform_now(atom.id, "en")
    end.not_to have_enqueued_job(Atoms::DiarizeTranscriptJob)

    expect(Ai::RunService).to have_received(:execute_summarize).with(
      hash_including(text: "Rex: Let us review the Q2 plan.\nMina: Budget is approved.")
    )

    atom.reload
    expect(atom.status).to eq(AtomConstants::Status::COMPLETED)
    expect(atom.metadata["diarized"]).to be(true)
    expect(atom.participants_count).to eq(2)
  end

  it "notifies with socket and push when credits are insufficient" do
    atom = user.atoms.create!(
      title: "Team Sync",
      source: AtomConstants::Source::MEETING,
      status: AtomConstants::Status::PROCESSING,
      recording_status: AtomConstants::RecordingStatus::COMPLETED
    )
    atom.assets.create!(
      name: "sync.m4a",
      title: "Voice Recording",
      format: AssetConstants::AssetFormat::AUDIO,
      type: AssetConstants::AssetType::GENERAL,
      storage_key: "uploads/sync.m4a",
      url: "https://storage.example.com/sync-credits.m4a"
    )
    allow(CreditsService).to receive(:sufficient_credits?).with(user).and_return(false)
    allow(NotificationService::Center).to receive(:notify)

    described_class.perform_now(atom.id, "en")

    expect(atom.reload.status).to eq(AtomConstants::Status::FAILED)
    expect(NotificationService::Center).to have_received(:notify).with(
      hash_including(
        user_id: user.id,
        title: "Not enough credits",
        operation_status: NotificationConstants::OperationStatus::FAILED,
        send_socket: true,
        send_push: true
      )
    )
  end

  it "downloads internal storage audio and charges transcribe credits when diarization succeeds" do
    user.update!(name: "Harris Owner", voice_sample: "b3duZXJfY2xpcA==")
    atom = user.atoms.create!(
      title: "Caption-Off Sync",
      source: AtomConstants::Source::MEETING,
      status: AtomConstants::Status::PROCESSING,
      recording_status: AtomConstants::RecordingStatus::PROCESSING,
      duration_secs: 240
    )
    atom.assets.create!(
      name: "caption-off.m4a",
      title: "Voice Recording",
      format: AssetConstants::AssetFormat::AUDIO,
      type: AssetConstants::AssetType::GENERAL,
      duration_secs: 240,
      storage_key: "recordings/caption-off.m4a",
      url: "https://storage.example.com/caption-off.m4a"
    )

    allow(StorageService::Client).to receive(:download) do |_key, path|
      File.binwrite(path, "AUDIO")
      path
    end
    allow(SpeechService::VoiceSampleService).to receive(:decode_to_pcm)
      .with("b3duZXJfY2xpcA==")
      .and_return("PCM_OWNER")
    allow(SpeechService::Diarizer).to receive(:diarize_audio_file).and_return(
      {
        segments: [ { speaker: "Blazing Fox", text: "Reviewed long roadmap.", start_s: 0.0, end_s: 230.0 } ],
        model: "gemini-3.8-flash",
        usage: { "promptTokenCount" => 5_000, "candidatesTokenCount" => 300, "totalTokenCount" => 5_300 },
        audio_seconds: 240.0
      }
    )
    allow(Ai::RunService).to receive(:start_transcribe).and_call_original
    allow(Ai::RunService).to receive(:finish_transcribe).and_call_original
    allow(Ai::RunService).to receive(:execute_summarize).and_return({ text: "**Roadmap**\n- Reviewed." })
    allow(Ai::Providers::Client).to receive(:text_from).and_return("**Roadmap**\n- Reviewed.")
    allow(NotificationService::Center).to receive(:notify)

    described_class.perform_now(atom.id, "en")

    expect(SpeechService::Diarizer).to have_received(:diarize_audio_file).with(
      hash_including(
        known_speakers: array_including("Harris Owner"),
        reference_samples: array_including({ label: "Harris Owner", pcm: "PCM_OWNER" })
      )
    )
    expect(Ai::RunService).to have_received(:finish_transcribe).with(
      anything,
      hash_including(audio_seconds: 240.0, model: "gemini-3.8-flash")
    )
    expect(atom.reload.transcript_segments.first["speaker"]).to eq("Harris Owner")
  end

  it "falls back from truncated diarization to full internal audio transcription" do
    atom = user.atoms.create!(
      title: "Multi-Hour Audio",
      source: AtomConstants::Source::MEETING,
      status: AtomConstants::Status::PROCESSING,
      recording_status: AtomConstants::RecordingStatus::PROCESSING,
      duration_secs: 3600
    )
    atom.assets.create!(
      name: "two-hour.m4a",
      title: "Voice Recording",
      format: AssetConstants::AssetFormat::AUDIO,
      type: AssetConstants::AssetType::GENERAL,
      duration_secs: 3600,
      storage_key: "recordings/two-hour.m4a",
      url: "https://storage.example.com/two-hour.m4a"
    )

    allow(StorageService::Client).to receive(:download) do |_key, path|
      File.binwrite(path, "AUDIO")
      path
    end
    allow(SpeechService::Diarizer).to receive(:diarize_audio_file).and_return(
      [ { speaker: "Rex", text: "Just the intro.", start_s: 0.0, end_s: 60.0 } ]
    )
    allow(SpeechService::Client).to receive(:speech_to_text_from_file).and_return(
      { text: "Complete full-hour transcript from internal object storage." }
    )
    allow(Ai::RunService).to receive(:execute_summarize).and_return({ text: "**Hour Summary**\n- Complete." })
    allow(Ai::Providers::Client).to receive(:text_from).and_return("**Hour Summary**\n- Complete.")
    allow(NotificationService::Center).to receive(:notify)

    described_class.perform_now(atom.id, "en")

    expect(SpeechService::Client).to have_received(:speech_to_text_from_file)
    expect(atom.reload.transcript_segments.first["text"]).to eq("Complete full-hour transcript from internal object storage.")
    expect(atom.status).to eq(AtomConstants::Status::COMPLETED)
  end
end
