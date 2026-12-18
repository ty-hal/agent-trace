# Reference copy; the canonical cask is Casks/agenttrace.rb in your Homebrew tap.
# frozen_string_literal: true

cask "agenttrace" do
  version "1.1"
  sha256 "6fb3a4c760a387a4da3c47e767fef6308c9a0362b5546e980f4355202986d743"

  url "https://github.com/ty-hal/agent-trace/releases/download/v#{version}/AgentTrace-#{version}.zip"
  name "Agent Trace"
  desc "Menu-bar monitor for AI agent sessions and usage limits"
  homepage "https://github.com/ty-hal/agent-trace"

  depends_on macos: :tahoe

  app "AgentTrace.app", target: "Agent Trace.app"
end
