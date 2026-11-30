{
  description = "Rustanka package definitions";

  outputs = _: {
    lib.packages = {
      benchmarks-quick-against-release = {
        command = "cargo bench -- --quick";
      };
      jrsonnet = {
        command = "cargo run --bin jrsonnet";
      };
      rtk = {
        command = "cargo run --bin rtk";
      };
    };
  };
}
