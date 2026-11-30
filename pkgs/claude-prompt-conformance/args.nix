{
  final,
  inputs,
}: {
  inherit (inputs.llm-agents-codex.packages.${final.stdenv.hostPlatform.system}) codex;
  claudeCode = inputs.llm-agents.packages.${final.stdenv.hostPlatform.system}.claude-code;
  pkgs = final;
  pythonPackages = final.mcpPythonPackages;
}
