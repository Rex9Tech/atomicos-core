# frozen_string_literal: true

# app/controllers/v1/shared_atoms_controller.rb
module V1
  class SharedAtomsController < V1::ApplicationController
    skip_before_action :authenticate_user!
    skip_before_action :authorize_action!, raise: false

    # GET /v1/shared-atoms/:token
    def show
      atom = Atom.kept.find_by(share_token: share_token_params[:token].to_s)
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

    private

    def share_token_params
      params.permit(:token)
    end
  end
end
