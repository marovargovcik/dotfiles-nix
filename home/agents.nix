# Claude Code and Codex. Both may write to their own settings (trust prompts,
# plugin state), so declared settings are merged into writable files.
_:
let
  # tt's agent state (what tt send, tt ui, the status line, its notifications
  # and caffeine-agents read): each hook tags the tmux pane it runs in.
  ttHook = state: [
    {
      hooks = [
        {
          type = "command";
          command = "tt state ${state}";
          timeout = 5;
        }
      ];
    }
  ];
in
{
  programs.claude-code = {
    enable = true;
    mutableSettings = true;
    context = ./claude/CLAUDE.md;
    settings = {
      theme = "dark";
      editorMode = "vim";
      # Classic renderer: output stays in tmux's scrollback. Fullscreen draws in
      # the alternate screen, where copy mode (prefix+Esc) sees only one page.
      tui = "default";
      disableAgentView = true;
      hooks = {
        SessionStart = ttHook "start";
        UserPromptSubmit = ttHook "working";
        PostToolUse = ttHook "working";
        PermissionRequest = ttHook "blocked";
        PreToolUse = map (h: h // { matcher = "AskUserQuestion"; }) (ttHook "blocked");
        Notification = map (h: h // { matcher = "elicitation_dialog"; }) (ttHook "blocked");
        Stop = ttHook "done";
        # A turn an API error ended (a usage limit, an overload): no Stop, so the pane would stay working.
        StopFailure = ttHook "failed";
        SessionEnd = ttHook "clear";
      };
    };
  };

  programs.codex = {
    enable = true;
    mutableSettings = true;
    # The same instructions as Claude Code.
    context = ./claude/CLAUDE.md;
    hooks = ./codex/hooks.json;
    settings = {
      # Each Codex in its own process, not a shared background server: hooks then
      # run in the agent's pane and can tag it.
      features.daemon_auto_start = false;
      # Inline: output goes to tmux's scrollback, as with Claude Code's tui above.
      tui.alternate_screen = "never";
    };
  };
}
