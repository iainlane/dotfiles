{upstreamPackage}:
upstreamPackage.overrideAttrs (old: {
  passthru =
    (old.passthru or {})
    // {
      updateScript = null;
      maintenance = {
        source = "input";
        inputs = ["llm-agents"];
      };
    };
})
