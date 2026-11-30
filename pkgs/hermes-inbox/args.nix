{
  final,
  inputs,
}: {
  inherit (final) agentmail;
  hermesAgent = final.hermes-agent;
  hermesSource = inputs.hermes-agent;
  pkgs = final;
  pythonPackages = final.hermesPythonPackages;
}
