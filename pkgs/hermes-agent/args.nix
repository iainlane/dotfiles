{
  final,
  inputs,
}: {
  upstreamPackage = inputs.hermes-agent.packages.${final.stdenv.hostPlatform.system}.default;
  hermesSource = inputs.hermes-agent;
}
