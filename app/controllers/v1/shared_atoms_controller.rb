# frozen_string_literal: true

require "erb"

# app/controllers/v1/shared_atoms_controller.rb
module V1
  class SharedAtomsController < V1::ApplicationController
    skip_before_action :authenticate_user!
    skip_before_action :authorize_action!, raise: false

    # GET /v1/shared-atoms/:token
    def show
      atom = find_shared_atom
      unless atom
        render_json_response(
          status_code: 404,
          message: MessageService::Atom.t(MessageService::Atom::ATOM_NOT_FOUND),
          error: MessageService::Atom.t(MessageService::Atom::ATOM_NOT_FOUND)
        )
        return
      end

      render_json_response(
        status_code: 200,
        message: MessageService::Atom.t(MessageService::Atom::ATOM_FETCHED),
        data: { shared_atom: SharedAtomSerializer.record_attributes(atom) }
      )
    end

    # GET /v1/shared-atoms/:token/preview
    def read_preview
      token = share_token_params[:token].to_s
      atom = find_shared_atom(token)
      meta = Atoms::SharePreviewService.build_metadata(atom, token: token)

      expires_in 5.minutes, public: true
      render html: build_preview_html(meta).html_safe, layout: false, content_type: "text/html; charset=utf-8"
    end

    # GET /v1/shared-atoms/:token/og-image.png
    def read_og_image
      atom = find_shared_atom
      png_bytes = Atoms::SharePreviewService.render_og_image_png(atom)

      expires_in 1.hour, public: true
      send_data png_bytes, type: "image/png", disposition: "inline"
    end

    private

    def find_shared_atom(token = share_token_params[:token].to_s)
      return nil if token.blank?

      Atom.kept.find_by(share_token: token)
    end

    def build_preview_html(meta)
      esc = ->(value) { ERB::Util.html_escape(value.to_s) }
      title = esc.call(meta[:title])
      description = esc.call(meta[:description])
      site_name = esc.call(meta[:site_name])
      canonical_url = esc.call(meta[:canonical_url])
      og_image_url = esc.call(meta[:og_image_url])
      width = Atoms::SharePreviewService::IMAGE_WIDTH
      height = Atoms::SharePreviewService::IMAGE_HEIGHT

      <<~HTML
        <!doctype html>
        <html lang="en">
          <head>
            <meta charset="UTF-8" />
            <title>#{title}</title>
            <meta name="description" content="#{description}" />
            <link rel="canonical" href="#{canonical_url}" />
            <meta property="og:type" content="article" />
            <meta property="og:site_name" content="#{site_name}" />
            <meta property="og:title" content="#{title}" />
            <meta property="og:description" content="#{description}" />
            <meta property="og:url" content="#{canonical_url}" />
            <meta property="og:image" content="#{og_image_url}" />
            <meta property="og:image:width" content="#{width}" />
            <meta property="og:image:height" content="#{height}" />
            <meta name="twitter:card" content="summary_large_image" />
            <meta name="twitter:title" content="#{title}" />
            <meta name="twitter:description" content="#{description}" />
            <meta name="twitter:image" content="#{og_image_url}" />
          </head>
          <body>
            <main>
              <h1>#{title}</h1>
              <p>#{description}</p>
            </main>
          </body>
        </html>
      HTML
    end

    def share_token_params
      params.permit(:token)
    end
  end
end
