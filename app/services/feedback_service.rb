# app/services/feedback_service.rb

class FeedbackService
  LOG_PREFIX = "[Feedback]".freeze

  class << self
    def keywords_for(key)
      I18n.available_locales.flat_map do |locale|
        Array(I18n.t("feedback.triage.#{key}", locale: locale, default: []))
      end.uniq.compact
    end

    def bug_keywords
      keywords_for(:bug_keywords)
    end

    def feature_keywords
      keywords_for(:feature_keywords)
    end

    def improvement_keywords
      keywords_for(:improvement_keywords)
    end

    def critical_keywords
      keywords_for(:critical_keywords)
    end

    def urgent_keywords
      keywords_for(:urgent_keywords)
    end

    def infer_category(content)
      return FeedbackConstants::Category::GENERAL if content.blank?

      normalized = normalize_text(content)

      if bug_keywords.any? { |kw| match_keyword?(normalized, kw) }
        FeedbackConstants::Category::BUG
      elsif feature_keywords.any? { |kw| match_keyword?(normalized, kw) }
        FeedbackConstants::Category::FEATURE_REQUEST
      elsif improvement_keywords.any? { |kw| match_keyword?(normalized, kw) }
        FeedbackConstants::Category::IMPROVEMENT
      else
        FeedbackConstants::Category::GENERAL
      end
    end

    def infer_priority(content, rating)
      normalized = normalize_text(content)

      # 1. Critical cues: security, hack, data leaks, fatal
      if critical_keywords.any? { |kw| match_keyword?(normalized, kw) }
        return FeedbackConstants::Priority::CRITICAL
      end

      # 2. Urgent cues: emergency, lost money, charged twice, cannot login
      if urgent_keywords.any? { |kw| match_keyword?(normalized, kw) }
        return FeedbackConstants::Priority::URGENT
      end

      # 3. Critical sentiment cues: very low rating (1-2) with bug cues
      if rating.present? && rating <= 2 && bug_keywords.any? { |kw| match_keyword?(normalized, kw) }
        return FeedbackConstants::Priority::HIGH
      end

      if bug_keywords.any? { |kw| match_keyword?(normalized, kw) }
        FeedbackConstants::Priority::HIGH
      elsif improvement_keywords.any? { |kw| match_keyword?(normalized, kw) }
        FeedbackConstants::Priority::MEDIUM
      else
        FeedbackConstants::Priority::LOW
      end
    end

    FEEDBACK_REWARD_SOURCE = "feedback_reward".freeze

    def create(params, user: nil, platform: "web")
      create_with_reward(params, user: user, platform: platform)[:feedback]
    end

    def create_with_reward(params, user: nil, platform: "web")
      content = params[:content].to_s.strip
      rating = params[:rating].presence&.to_i
      submitted_email = params[:email].to_s.strip.presence

      category = params[:category].presence || infer_category(content)
      priority = params[:priority].presence || infer_priority(content, rating)

      raw_version = params[:app_version].to_s.strip.presence
      matched_version = Client::Version.lookup_by_number(raw_version) if raw_version
      meta = (params[:metadata] || {}).to_h
      meta["app_version"] = raw_version if raw_version.present? && matched_version.nil?
      meta["submitted_email"] = submitted_email if submitted_email.present?

      feedback = Feedback.new(
        user: user,
        content: content,
        rating: rating,
        category: category,
        priority: priority,
        status: FeedbackConstants::Status::NEW,
        platform: platform,
        version_id: matched_version&.id,
        os: params[:os],
        device: params[:device],
        browser: params[:browser],
        page: params[:page],
        metadata: meta
      )

      feedback.save!
      reward = user&.confirmed_at.present? ? grant_feedback_reward(feedback) : { granted: false, credits: 0, already_claimed: false }
      { feedback: feedback, reward: reward }
    end

    def grant_feedback_reward(feedback)
      user = feedback.user
      return { granted: false, credits: 0, already_claimed: false } if user.nil? || user.confirmed_at.nil?

      setting = AppSetting.current
      reward_credits = CreditsService.round_credits(setting.feedback_reward_credits)
      unless setting.feedback_reward_enabled? && reward_credits.positive?
        return { granted: false, credits: 0, already_claimed: false }
      end

      already_claimed = false
      granted = false
      user.with_lock do
        if CreditTransaction.exists?(user_id: user.id, kind: CreditConstants::Kind::GRANT, source: FEEDBACK_REWARD_SOURCE)
          already_claimed = true
        else
          CreditsService.grant!(
            user: user,
            amount: reward_credits,
            source: FEEDBACK_REWARD_SOURCE,
            metadata: { "feedback_id" => feedback.id }
          )
          granted = true
        end
      end

      return { granted: false, credits: 0, already_claimed: true } if already_claimed

      { granted: granted, credits: reward_credits.to_f.round(CreditConstants::Pricing::PRECISION), already_claimed: false }
    rescue StandardError => e
      Rails.logger.error("#{LOG_PREFIX} Failed to grant feedback reward for user=#{user&.id}: #{e.class}: #{e.message}")
      { granted: false, credits: 0, already_claimed: false }
    end

    private

    def normalize_text(content)
      content.to_s.downcase.gsub(/[\s-]+/, "_")
    end

    def match_keyword?(normalized_text, keyword)
      kw = keyword.to_s.downcase.gsub(/[\s-]+/, "_")
      normalized_text.include?(kw)
    end
  end
end
