# frozen_string_literal: true

require "rails_helper"

RSpec.describe "MessageService catalog i18n integrity" do
  MESSAGE_CLASSES = [
    MessageService::Access,
    MessageService::Admin::Analytics,
    MessageService::Admin::Asset,
    MessageService::Admin::Chat,
    MessageService::Admin::User,
    MessageService::Ai,
    MessageService::Asset,
    MessageService::Atom,
    MessageService::Auth,
    MessageService::Category,
    MessageService::Common,
    MessageService::Feedback,
    MessageService::Iam,
    MessageService::Log,
    MessageService::Notification,
    MessageService::Payment,
    MessageService::Recording,
    MessageService::Setting,
    MessageService::Speech,
    MessageService::User,
    MessageService::UserVersion,
    MessageService::Version
  ].freeze

  it "resolves every MessageService constant key in both English (:en) and Burmese (:my) locales" do
    missing = []

    MESSAGE_CLASSES.each do |klass|
      keys = klass.constants(false).filter_map do |const_name|
        val = klass.const_get(const_name)
        val.is_a?(String) ? [ const_name, val ] : nil
      end

      expect(keys).not_to be_empty, "Expected #{klass} to expose at least one string key"

      keys.each do |const_name, i18n_key|
        %i[en my].each do |locale|
          unless I18n.exists?(i18n_key, locale)
            missing << "#{klass}::#{const_name} -> '#{i18n_key}' missing in :#{locale}"
          end
        end
      end
    end

    expect(missing).to be_empty, "Missing I18n translations:\n#{missing.join("\n")}"
  end
end
