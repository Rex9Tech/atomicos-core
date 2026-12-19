# app/controllers/v1/speech_controller.rb
class V1::SpeechController < V1::ApplicationController
  # POST /speech/tts
  def create_tts
    tts = tts_params
    if tts[:message_id].present?
      enqueue_message_tts(tts[:message_id])
    else
      synthesize_tts(tts)
    end
  end

  # POST /speech/stt
  def create_stt
    stt = stt_params
    audio = stt[:audio]
    audio_url = stt[:audio_url]

    if audio.blank? && audio_url.blank?
      render_json_response(
        status_code: 422,
        message: speech_message(MessageService::Speech::AUDIO_REQUIRED),
        error: speech_message(MessageService::Speech::AUDIO_PARAMETER_MISSING)
      )
      return
    end
    return unless ensure_sufficient_credits!

    # Optional per-record language (BCP-47); providers fall back to their
    # configured default when absent (and the argument is omitted entirely).
    language = stt[:language].presence
    language_opts = language ? { language: language } : {}

    route = SpeechService::Client.batch_transcribe_route
    run = Ai::RunService.start_transcribe(
      user: current_user,
      provider: route[:provider],
      model: route[:model],
      metadata: { AiConstants::RequestMetadata::FLOW => AiConstants::RunFlow::SPEECH_STT }
    )
    started_at = Process.clock_gettime(Process::CLOCK_MONOTONIC)

    result = if audio.present?
      SpeechService::Client.speech_to_text_from_file(audio: audio, **language_opts)
    else
      SpeechService::Client.speech_to_text_from_url(audio_url: audio_url, **language_opts)
    end
    latency_ms = ((Process.clock_gettime(Process::CLOCK_MONOTONIC) - started_at) * 1000).round

    if result[:error]
      Ai::RunService.finish_transcribe(run, latency_ms: latency_ms, error: result[:error])
      render_json_response(
        status_code: 500,
        message: speech_message(MessageService::Speech::SERVICE_ERROR),
        error: result[:error]
      )
    else
      transcript = result[:text].to_s
      audio_seconds = result[:duration_seconds].to_f.positive? ? result[:duration_seconds].to_f : 15.0
      Ai::RunService.finish_transcribe(
        run,
        audio_seconds: audio_seconds,
        transcript_chars: transcript.length,
        latency_ms: latency_ms,
        usage: result[:usage],
        model: result[:model]
      )
      render_json_response(
        status_code: 200,
        message: speech_message(MessageService::Speech::TRANSCRIBED),
        data: { text: result[:text] }
      )
    end
  end

  private

  def ensure_sufficient_credits!
    return true if CreditsService.sufficient_credits?(current_user)

    render_json_response(
      status_code: 422,
      message: MessageService::Ai.t(MessageService::Ai::INSUFFICIENT_CREDITS),
      error: MessageService::Ai.t(MessageService::Ai::INSUFFICIENT_CREDITS),
      data: { insufficient_credits: true, credits: current_user.reload.credits.to_f.round(CreditConstants::Pricing::PRECISION) }
    )
    false
  end

  def enqueue_message_tts(message_id)
    message = owned_chat_message(message_id)
    unless message
      render_json_response(
        status_code: 404,
        message: speech_message(MessageService::Speech::MESSAGE_NOT_FOUND),
        error: speech_message(MessageService::Speech::MESSAGE_NOT_FOUND)
      )
      return
    end
    return unless ensure_sufficient_credits!

    result = SpeechService::Client.enqueue_message_tts(message)

    render_json_response(
      status_code: 200,
      message: speech_message(MessageService::Speech::TTS_QUEUED),
      data: {
        message_id: message.id,
        room_id: message.room_id,
        status: Chat::Message::STATUSES[:queued],
        job_id: result[:job_id]
      }
    )
  rescue SolidQueue::Job::EnqueueError, ActiveJob::EnqueueError => error
    Rails.error.report(error)
    render_json_response(
      status_code: 503,
      message: speech_message(MessageService::Speech::QUEUE_FAILED),
      error: speech_message(MessageService::Speech::QUEUE_FAILED)
    )
  end

  def synthesize_tts(tts)
    text = tts[:text]

    if text.blank?
      render_json_response(
        status_code: 422,
        message: speech_message(MessageService::Speech::TEXT_REQUIRED),
        error: speech_message(MessageService::Speech::TEXT_PARAMETER_MISSING)
      )
      return
    end
    return unless ensure_sufficient_credits!

    voice = tts[:voice_name].presence || SettingService.get(SettingConstants::Keys::SPEECH_AZURE_VOICE)
    started_at = Process.clock_gettime(Process::CLOCK_MONOTONIC)
    result = SpeechService::Client.text_to_speech(
      text: text,
      voice_name: tts[:voice_name].presence
    )
    latency_ms = ((Process.clock_gettime(Process::CLOCK_MONOTONIC) - started_at) * 1000).round

    if result[:error]
      Ai::RunService.record_direct_run!(
        user: current_user,
        feature: AiConstants::RunFeature::TTS,
        provider: AiConstants::Provider::AZURE,
        model: voice.to_s.presence || "azure-tts",
        status: AiConstants::RunStatus::FAILED,
        input_chars: text.to_s.length,
        latency_ms: latency_ms,
        error: result[:error],
        metadata: { AiConstants::RequestMetadata::FLOW => AiConstants::RunFlow::SPEECH_TTS }
      )
      render_json_response(
        status_code: 500,
        message: speech_message(MessageService::Speech::SERVICE_ERROR),
        error: result[:error]
      )
    else
      Ai::RunService.record_direct_run!(
        user: current_user,
        feature: AiConstants::RunFeature::TTS,
        provider: AiConstants::Provider::AZURE,
        model: voice.to_s.presence || "azure-tts",
        input_chars: SpeechService::Client.sanitize_for_speech(text).length,
        latency_ms: latency_ms,
        metadata: { AiConstants::RequestMetadata::FLOW => AiConstants::RunFlow::SPEECH_TTS }
      )
      send_data result[:bytes],
        type: result[:content_type],
        filename: result[:filename],
        disposition: "inline"
    end
  end

  def owned_chat_message(message_id)
    Chat::Message
      .joins(:room)
      .merge(Chat::Room.for_user(current_user))
      .find_by(id: message_id)
  end

  def tts_params
    params.permit(:message_id, :text, :voice_name)
  end

  def stt_params
    params.permit(:audio, :audio_url, :language)
  end

  def speech_message(key, **options)
    MessageService::Speech.t(key, **options)
  end
end
