{
  cfg,
  firmwarePlatform,
  image,
  network,
  quadlet,
  serverVersion,
  uuidBuilder,
  volumes,
}: let
  runtimeDirectory = "unifi";
  runtimeEnvFile = "/run/${runtimeDirectory}/runtime.env";
  healthCheck = "curl --fail --silent --show-error --insecure --max-time 5 https://127.0.0.1/api/ping";

  # The controller's own ports, published on one address only. This host also
  # has a routed public address, and publishing on every address there serves
  # the admin UI, the unencrypted inform port, RabbitMQ and syslog to the
  # internet.
  publish = mapping: "${cfg.listenAddress}:${mapping}";

  defaultPorts = map publish [
    "${toString cfg.webPort}:443"
    "5005:5005"
    "5671:5671"
    "6789:6789"
    "8080:8080"
    "8444:8444"
    "8880:8880"
    "8881:8881"
    "8882:8882"
    "9543:9543"
    "28082:28082"
    "3478:3478/udp"
    "5514:5514/udp"
    "10001:10001/udp"
    "10003:10003/udp"
  ];
in {
  autoStart = true;

  containerConfig = {
    inherit image;
    networks = [network];
    publishPorts = defaultPorts ++ cfg.extraPorts;

    # UniFi OS runs its own init, which manages more processes than podman's
    # default limit allows, and needs raw sockets for device discovery.
    pidsLimit = 65536;
    addCapabilities = ["NET_RAW" "NET_ADMIN"];
    podmanArgs = ["--systemd=always"];

    healthCmd = healthCheck;
    healthInterval = "60s";
    healthTimeout = "5s";
    healthRetries = 3;
    healthOnFailure = "restart";

    # Network exposes HTTP endpoints before initialisation finishes. Its
    # internal systemd unit waits for the application's READY=1 notification.
    healthStartupCmd = "systemctl is-active --quiet unifi.service && ${healthCheck}";
    healthStartupInterval = "5s";
    healthStartupTimeout = "5s";
    healthStartupRetries = 0;
    healthStartupSuccess = 1;

    notify = "healthy";
    stopTimeout = 120;

    environments = {
      APP_MODEL = "UOSSERVER";
      APP_VERSION = serverVersion;
      PRODUCT_NAME = "uosserver";
      FIRMWARE_PLATFORM = firmwarePlatform;
    };

    environmentFiles = [runtimeEnvFile];

    volumes = quadlet.mounts (
      map (mount: {
        source.quadletVolume = mount.volume;
        inherit (mount) target;
      })
      volumes
    );
  };

  unitConfig = {
    Description = "UniFi OS Server";
    After = ["network-online.target"];
    Wants = ["network-online.target"];
  };

  serviceConfig = {
    RuntimeDirectory = runtimeDirectory;
    ExecStartPre = ["${uuidBuilder}"];
    TimeoutStartSec = "15min";
    TimeoutStopSec = 180;
  };
}
